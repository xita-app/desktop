import Foundation
import XCTest
import XitaCoreBridge
@testable import XitaManage

/// 사이드바 에이전트 점이 데몬의 실제 실행 상태(busy)를 따르는지 (2026-11-18, D1)
/// 옛 동작: busy 를 읽지 않고 updated_at 시각으로 견적 — 죽은 에이전트가 최대 5분간 초록/주황으로 남고,
/// 오래 생각하는 턴은 기록이 안 움직여 목록에서 빠질 수 있었다.
@MainActor
final class AgentActivityBusyTests: XCTestCase {

    private func row(_ id: String, ago: TimeInterval, busy: Bool?, empty: Bool = false) -> AgentSessionRow {
        AgentSessionRow(
            id: id, title: "대화 \(id)", cwd: "/tmp/repo",
            updatedAt: Date().addingTimeInterval(-ago), empty: empty, busy: busy
        )
    }

    /// 답을 기다리는 세션 행 (C8+D2)
    private func waitingRow(_ id: String, ago: TimeInterval, kind: String?, cards: Int = 1) -> AgentSessionRow {
        AgentSessionRow(
            id: id, title: "대화 \(id)", cwd: "/tmp/repo",
            updatedAt: Date().addingTimeInterval(-ago), empty: false, busy: true,
            waiting: cards, waitingKind: kind
        )
    }

    /// 질문·승인을 기다리는 대화는 5분이 지나도 남고 맨 앞에 보인다 (C8+D2)
    func testWaitingSessionsStayVisibleAndComeFirst() {
        // 오래 멈춰 있어도 답을 기다리면 목록에 남는다 — 옛 규칙이라면 사라졌을 자리
        let old = AgentActivityStore.visible([waitingRow("q", ago: 3600, kind: "question")])
        XCTAssertEqual(old.count, 1, "기다리는 대화는 시각과 무관하게 남는다")
        XCTAssertEqual(old[0].waitingLabel, "질문 대기")

        // 승인 대기는 다른 문구 (웹과 같다)
        let ap = AgentActivityStore.visible([waitingRow("a", ago: 10, kind: "approval")])
        XCTAssertEqual(ap[0].waitingLabel, "승인 대기")

        // 종류를 모르는 옛 데몬도 질문 대기로 보인다 (카드가 있다는 사실은 안다)
        let unknown = AgentActivityStore.visible([waitingRow("u", ago: 10, kind: nil)])
        XCTAssertEqual(unknown[0].waitingLabel, "질문 대기")

        // 대기 중인 행이 도는 중·최근 대화보다 앞이다
        let sorted = AgentActivityStore.visible([
            row("recent", ago: 3, busy: false),
            row("running", ago: 60, busy: true),
            waitingRow("waiting", ago: 7200, kind: "question"),
        ])
        XCTAssertEqual(sorted.map(\.id), ["waiting", "running", "recent"])

        // 카드가 없으면 배지도 없고, 옛 규칙 그대로다
        let none = AgentActivityStore.visible([row("plain", ago: 900, busy: false)])
        XCTAssertTrue(none.isEmpty, "쉬고 오래된 세션은 지금처럼 빠진다")
        XCTAssertNil(AgentActivityStore.visible([row("r", ago: 5, busy: true)])[0].waitingLabel)
    }

    func testBusyDrivesTheDotInsteadOfTimestamp() {
        // 방금 말이 오갔어도 데몬이 쉬는 중이면 초록이 아니다 — 옛 견적이라면 초록이었을 자리
        let idle = AgentActivityStore.visible([row("a", ago: 5, busy: false)])
        XCTAssertEqual(idle.count, 1, "최근 대화는 계속 보인다")
        XCTAssertFalse(idle[0].hot, "쉬는 중이면 초록점이 아니다")

        // 오래 멈춰 있어도 실제로 도는 중이면 초록이고 목록에 남는다
        let running = AgentActivityStore.visible([row("b", ago: 900, busy: true)])
        XCTAssertEqual(running.count, 1, "도는 중인 세션은 5분이 지나도 남는다")
        XCTAssertTrue(running[0].hot)
    }

    func testIdleSessionsStillFallOutOfTheFiveMinuteWindow() {
        let rows = [row("recent", ago: 60, busy: false), row("stale", ago: 301, busy: false)]
        XCTAssertEqual(AgentActivityStore.visible(rows).map(\.id), ["recent"])
    }

    func testOldDaemonWithoutBusyKeepsTheTimestampEstimate() {
        // busy 를 주지 않는 옛 데몬 — 지금과 같은 45초/5분 견적
        let fresh = AgentActivityStore.visible([row("a", ago: 10, busy: nil)])
        XCTAssertTrue(fresh[0].hot, "45초 안이면 초록")
        let warm = AgentActivityStore.visible([row("b", ago: 120, busy: nil)])
        XCTAssertFalse(warm[0].hot, "45초가 지났으면 주황")
        XCTAssertTrue(AgentActivityStore.visible([row("c", ago: 301, busy: nil)]).isEmpty, "5분이 지나면 사라진다")
    }

    func testRunningAgentsSortFirstAndEmptySessionsStayOut() {
        let rows = [
            row("idle-new", ago: 1, busy: false),
            row("running-old", ago: 800, busy: true),
            row("empty", ago: 1, busy: true, empty: true),
        ]
        XCTAssertEqual(AgentActivityStore.visible(rows).map(\.id), ["running-old", "idle-new"])
    }

    func testFolderAndFallbackTitle() {
        let a = AgentActivityStore.visible([
            AgentSessionRow(id: "x", title: "", cwd: "/Users/me/workspace/SampleApp",
                            updatedAt: Date(), empty: false, busy: true),
        ])
        XCTAssertEqual(a[0].folder, "SampleApp")
        XCTAssertEqual(a[0].title, "대화", "제목이 비면 기본 이름")
    }

    /// 터미널 종료 안내가 실패·중단을 구분한다 (데몬 exit 이벤트 payload)
    func testTerminalExitNoticeTellsFailure() {
        XCTAssertEqual(DaemonTerminal.exitNotice(#"{"code":0,"signal":null}"#), "[작업이 끝났습니다]")
        XCTAssertEqual(DaemonTerminal.exitNotice(#"{"code":3,"signal":null}"#), "[작업이 실패했습니다 (코드 3)]")
        XCTAssertEqual(DaemonTerminal.exitNotice(#"{"code":null,"signal":15}"#), "[작업이 중단되었습니다 (신호 15)]")
        XCTAssertEqual(DaemonTerminal.exitNotice(#"{"code":null,"signal":1}"#), "[작업이 중단되었습니다 (신호 1)]")
        XCTAssertEqual(DaemonTerminal.exitNotice(#"{"code":null,"signal":6}"#), "[작업이 실패했습니다 (신호 6)]", "크래시 신호는 실패")
        XCTAssertEqual(DaemonTerminal.exitNotice("{}"), "[작업이 끝났습니다]", "옛 데몬의 빈 payload")
        XCTAssertEqual(DaemonTerminal.exitNotice("깨진 값"), "[작업이 끝났습니다]", "못 읽으면 지금과 같은 문구")
    }

    /// 사람이 멈춘 실행은 실패와 갈라 보인다 (C2 결정 ⑤)
    func testInterruptedRunIsNotFailure() throws {
        let json = #"""
        [{"id":"r1","change":"c-1","exited":true,"state":"interrupted","exit_code":null,"exit_signal":15},
         {"id":"r2","change":"c-2","exited":true,"state":"interrupted","exit_code":null,"exit_signal":null},
         {"id":"r3","change":"c-3","exited":true,"state":"failed","exit_code":null,"exit_signal":6}]
        """#
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let runs = try d.decode([WorkRun].self, from: Data(json.utf8))
        XCTAssertTrue(runs[0].interrupted)
        XCTAssertFalse(runs[0].failed, "멈춤은 실패가 아니다")
        XCTAssertEqual(runs[0].endLabel, "중단됨 (신호 15)")
        XCTAssertEqual(runs[1].endLabel, "중단됨")
        XCTAssertTrue(runs[2].failed, "크래시 신호는 실패")
        XCTAssertEqual(runs[2].endLabel, "실패 (신호 6)")
    }

    /// 실행이 할 일에 남긴 확인 필요를 카드 배지 문구로 바꾼다 (C2)
    func testRunAttentionWording() {
        XCTAssertEqual(XUI.runAttention("failed"), "실행 실패")
        XCTAssertEqual(XUI.runAttention("unfinished"), "끝나지 않음")
        XCTAssertEqual(XUI.runAttention("retry_spent"), "재시도 소진")
        XCTAssertNil(XUI.runAttention(nil), "신호가 없으면 배지 없음")
        XCTAssertNil(XUI.runAttention(""), "빈 값도 배지 없음")
        XCTAssertNil(XUI.runAttention("모르는값"), "모르는 값은 붙이지 않는다")
    }
}