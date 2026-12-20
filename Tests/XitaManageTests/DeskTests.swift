import XCTest
import SwiftUI
import AppKit
@testable import XitaAgent
@testable import XitaManage
@testable import XitaCoreBridge

/// 보고함 (소유자 2026-11-13) — 실제 데몬(DaemonFixture)에 분석 보고서·자동 정리 기록을 깔아 두고
/// 브리지 해석 · 동작 왕복 · AppModel 보고함 상태 · 화면(실제 창)을 확인한다. discuss/process 는 LLM 없이 요청·오류 처리까지만.
@MainActor
final class DeskTests: DaemonCase {
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()
        model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo() // 제품 novel
        try seed()
    }

    // ---- 깔아 둘 데이터 ----

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    /// monitor/latest.json (제안 4개: 제품 있음 3·없음 1) + monitor/autopilot.jsonl (기록 2개, 최근)
    private func seed() throws {
        let mon = dir + "/monitor"
        try FileManager.default.createDirectory(atPath: mon, withIntermediateDirectories: true)
        let now = Date()
        let report: [String: Any] = [
            "at": Self.iso(now.addingTimeInterval(-600)), "source": "rule",
            "signals": [["key": "crash:novel", "product": "novel", "severity": "high", "title": "크래시율 높음", "detail": "1.2%"]],
            "advice": [
                ["id": "a1", "product": "novel", "kind": "revenue", "impact": "high", "title": "배너 위치 바꾸기",
                 "why": "eCPM 이 2주째 떨어졌습니다", "action": "배너를 하단으로 옮기기"],
                ["id": "a2", "product": "novel", "kind": "error", "impact": "medium", "title": "크래시 고치기",
                 "why": "NPE 12건", "action": "Main.kt 널 검사"],
                ["id": "a3", "product": NSNull(), "kind": "work", "impact": "low", "title": "포트폴리오 정리",
                 "why": "오래된 할 일이 많습니다", "action": "정리"],
                ["id": "a4", "product": "novel", "kind": "feature", "impact": "medium", "title": "오프라인 저장",
                 "why": "리뷰 요청 5건", "action": "초안 로컬 저장"],
            ],
            "errors": [String](),
        ]
        try JSONSerialization.data(withJSONObject: report).write(to: URL(fileURLWithPath: mon + "/latest.json"))
        let records: [[String: Any]] = [
            ["at": Self.iso(now.addingTimeInterval(-3600)), "kind": "move", "product": "novel", "target": "ai-recommendation",
             "name": "AI 추천", "from": "BUILD", "to": "SHIPPED", "reason": "커밋에 반영됨", "by": "xita", "op_id": "op-test-1"],
            ["at": Self.iso(now.addingTimeInterval(-1800)), "kind": "new", "product": "novel", "target": "novel-c-x",
             "name": "리뷰에서 온 할 일", "from": NSNull(), "to": "IDEA", "reason": "별점 2 리뷰 3건", "by": "xita", "op_id": "op-test-2"],
        ]
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try (lines.joined(separator: "\n") + "\n").write(toFile: mon + "/autopilot.jsonl", atomically: true, encoding: .utf8)
    }

    private func card(_ id: String, in d: DeskOverview) -> DeskCard? {
        d.allCards.first { $0.id == id }
    }

    // ---- 브리지 해석 ----

    /* 기록 삭제 (새, 2026-11-20) — 우클릭 삭제가 감시 로그에서 그 줄을 실제로 지우고, 확인 표시가 남아도 되살아나지 않는다 */
    func testDeleteRecordRemovesItPermanently() async throws {
        try seed()
        let model = AppModel(workspaceDir: dir)
        await model.reloadDesk()
        let before = try XitaBridge().desk()
        let records = before.reports.compactMap(\.record)
        XCTAssertEqual(records.count, 2, "기록 2개가 보인다")
        let key = try XCTUnwrap(records.first?.key)

        try await model.deskDeleteRecord(key: key)
        let after = try XitaBridge().desk()
        XCTAssertFalse(after.reports.compactMap(\.record).contains { $0.key == key }, "그 기록이 사라졌다")
        XCTAssertEqual(after.reports.compactMap(\.record).count, 1, "다른 기록은 그대로")
        let log = try String(contentsOfFile: dir + "/monitor/autopilot.jsonl", encoding: .utf8)
        XCTAssertEqual(log.split(separator: "\n").count, 1, "감시 로그에서 그 줄이 지워졌다")

        // 확인 표시를 남겨도 되살아나지 않는다 (로그에서 지웠으므로)
        try await model.deskAck(keys: [key])
        let again = try XitaBridge().desk()
        XCTAssertFalse(again.reports.compactMap(\.record).contains { $0.key == key }, "삭제는 영구적이다")
        // 없는 열쇠는 0개 삭제 (오류 아님)
        try await model.deskDeleteRecord(key: "없는열쇠")
    }

    func testBridgeDecodesCardsAndRecords() throws {
        let d = try XitaBridge().desk()
        XCTAssertEqual(d.counts, .init(decide: 4, working: 0, reports: 2))
        XCTAssertEqual(d.decide.compactMap(\.card).map(\.id), ["a1", "a2", "a3", "a4"])
        let a1 = try XCTUnwrap(card("a1", in: d))
        XCTAssertEqual(a1.product, "novel")
        XCTAssertEqual(a1.kind, "revenue")
        XCTAssertEqual(a1.impact, "high")
        XCTAssertEqual(a1.status, "new")
        XCTAssertEqual(a1.why, "eCPM 이 2주째 떨어졌습니다")
        XCTAssertNil(a1.session)
        XCTAssertNil(a1.report)
        XCTAssertNil(try XCTUnwrap(card("a3", in: d)).product, "제품 없는 제안")
        // 보고: 자동 정리 기록 둘, 새것부터
        let recs = d.reports.compactMap(\.record)
        XCTAssertEqual(recs.count, 2)
        XCTAssertEqual(recs.first?.kind, "new", "새 기록이 먼저")
        XCTAssertEqual(recs.first?.opId, "op-test-2", "op_id → opId (snake_case 해석)")
        XCTAssertNil(recs.first?.from)
        XCTAssertEqual(recs.last?.target, "ai-recommendation")
        XCTAssertEqual(recs.last?.from, "BUILD")
        XCTAssertFalse(recs.contains { $0.key.isEmpty }, "확인 열쇠가 있다")
        XCTAssertEqual(d.analysis?.source, "rule")
        XCTAssertNotNil(d.analysis?.at)
        XCTAssertEqual(d.analysis?.errors, [])
        XCTAssertTrue(d.past.isEmpty)
    }

    // ---- 동작 왕복 ----

    func testDeleteLaterTodoReopenRoundTrip() async throws {
        // 삭제는 이유가 있어야 한다 — 데몬 문구가 그대로 (코드 문자열 없이) 온다
        do {
            try await model.deskAct("a2", "delete")
            XCTFail("이유 없는 삭제는 실패해야 한다")
        } catch {
            let msg = AppModel.deskMessage(error)
            XCTAssertTrue(msg.contains("삭제 이유"), msg)
            XCTAssertFalse(msg.contains("xita-core"), "화면 문구에 내부 표시가 없다: \(msg)")
        }
        // 삭제(이유+메모) → 지난 것
        let del = try await model.deskAct("a2", "delete", reason: "wrong", note: "방향이 다름")
        XCTAssertEqual(del.card?.status, "deleted")
        var d = try XCTUnwrap(model.desk)
        XCTAssertEqual(d.counts.decide, 3)
        let gone = try XCTUnwrap(d.past.compactMap(\.card).first { $0.id == "a2" })
        XCTAssertEqual(gone.reason, "wrong")
        XCTAssertEqual(gone.note, "방향이 다름")
        XCTAssertEqual(XUI.deskPastLabel(gone), "삭제 · 방향이 틀림")
        // 다시 꺼내기 → 결정할 것 (새 것)
        try await model.deskAct("a2", "reopen")
        d = try XCTUnwrap(model.desk)
        XCTAssertEqual(d.counts.decide, 4)
        XCTAssertEqual(card("a2", in: d)?.status, "new")
        XCTAssertNil(card("a2", in: d)?.reason)

        // 나중에: 내일 → 지난 것(기한 전), 기한 없이 → 7일 뒤
        let tomorrow = DeskDates.later(days: 1)
        let later = try await model.deskAct("a2", "later", until: tomorrow)
        XCTAssertEqual(later.card?.until, tomorrow)
        d = try XCTUnwrap(model.desk)
        XCTAssertTrue(d.past.compactMap(\.card).contains { $0.id == "a2" && $0.status == "later" })
        XCTAssertEqual(DeskPhase.of(try XCTUnwrap(card("a2", in: d))), .past)
        try await model.deskAct("a2", "reopen")
        let week = try await model.deskAct("a2", "later")
        XCTAssertNotNil(week.card?.until, "기한을 안 주면 데몬이 7일 뒤로 정한다")
        // 바로 완료 (2026-12-09): '나중에' 상태에서도 버튼 하나로 완료 → 지난 것
        let done = try await model.deskAct("a2", "done")
        XCTAssertEqual(done.card?.status, "done")
        d = try XCTUnwrap(model.desk)
        XCTAssertTrue(d.past.compactMap(\.card).contains { $0.id == "a2" && $0.status == "done" })
        // 모르는 제안
        do {
            try await model.deskAct("zz-none", "todo")
            XCTFail("모르는 제안")
        } catch {
            XCTAssertTrue(AppModel.deskMessage(error).contains("모르는 제안"), AppModel.deskMessage(error))
        }

        // 할 일로: 제품 있음 → 할 일(목록에 바로 보인다), 제품 없음 → 메모함
        let todo = try await model.deskAct("a1", "todo")
        let change = try XCTUnwrap(todo.change)
        XCTAssertEqual(model.item("changes", change)?.product, "novel", "만든 할 일이 목록에 바로 있다")
        XCTAssertEqual(model.deskTarget(change: change, product: nil), .change(change))
        XCTAssertEqual(model.docFields(type: "change", id: change)["intent"], "eCPM 이 2주째 떨어졌습니다")
        let memo = try await model.deskAct("a3", "todo")
        let memoId = try XCTUnwrap(memo.change)
        XCTAssertEqual(model.deskTarget(change: memoId, product: nil), .workbench(memoId))
        d = try XCTUnwrap(model.desk)
        XCTAssertEqual(d.past.compactMap(\.card).filter { $0.status == "todo" }.map(\.id).sorted(), ["a1", "a3"])
        XCTAssertEqual(d.decide.compactMap(\.card).map(\.id), ["a4"], "남은 결정할 것")
    }

    func testAckOneAndAll() async throws {
        await model.reloadDesk()
        let keys = (model.desk?.reports ?? []).compactMap(\.record).map(\.key)
        XCTAssertEqual(keys.count, 2)
        try await model.deskAck(keys: [keys[0]])
        XCTAssertEqual(model.desk?.counts.reports, 1)
        XCTAssertEqual(model.desk?.reports.compactMap(\.record).map(\.key), [keys[1]])
        try await model.deskAck(keys: [], all: true)
        XCTAssertEqual(model.desk?.counts.reports, 0)
        XCTAssertTrue(model.desk?.reports.isEmpty ?? false)
    }

    func testDiscussAndProcessRequestsAndErrors() async throws {
        // 멈추기는 처리 줄에 있을 때만
        do {
            try await model.deskAct("a4", "cancel")
            XCTFail("새 제안은 멈출 수 없다")
        } catch {
            XCTAssertTrue(AppModel.deskMessage(error).contains("할 수 없습니다"), AppModel.deskMessage(error))
        }
        // 물어보기: 세션이 열리고 대화 중 (첫 턴은 데몬이 뒤에서 돌린다 — 모델이 없어도 요청은 성공)
        let ask = try await model.deskAct("a1", "discuss")
        let sid = try XCTUnwrap(ask.session)
        XCTAssertEqual(ask.card?.status, "discussing")
        XCTAssertEqual(card("a1", in: try XCTUnwrap(model.desk))?.session, sid)
        let again = try await model.deskAct("a1", "discuss")
        XCTAssertEqual(again.session, sid, "이미 있으면 같은 세션")
        // 즉시 처리: 줄에 선다 → (모델이 없어) 실패 보고로 끝난다
        let queued = try await model.deskAct("a2", "process")
        XCTAssertEqual(queued.card?.status, "queued")
        var reported: DeskCard?
        for _ in 0..<100 {
            await model.reloadDesk()
            if let c = model.desk?.reports.compactMap(\.card).first(where: { $0.id == "a2" }) { reported = c; break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let r = try XCTUnwrap(reported, "처리가 보고로 끝나야 한다")
        XCTAssertEqual(r.status, "reported")
        XCTAssertEqual(r.report?.ok, false)
        XCTAssertFalse(DeskCard.resultLine(r.report?.text ?? "").isEmpty)
        XCTAssertNotNil(r.anySession, "처리 세션을 대화에서 이어 볼 수 있다")
        XCTAssertEqual(model.desk?.counts.working, 0)
        // 처리 줄에 있는 동안은 다른 동작이 막힌다 — 끝난 뒤엔 확인(done)으로 지난 것
        try await model.deskAct("a2", "done")
        let pastCard = try XCTUnwrap(model.desk?.past.compactMap(\.card).first { $0.id == "a2" })
        XCTAssertEqual(pastCard.status, "done")
        XCTAssertNotNil(pastCard.anySession, "지난 것 카드에서도 연결된 세션을 유지해 대화 보기를 띄울 수 있다")
        XCTAssertEqual(XUI.deskPastLabel(pastCard), "확인함")
    }

    // ---- AppModel 보고함 상태 ----

    func testAppModelDeskStateAndCounts() async throws {
        XCTAssertNil(model.desk)
        await model.reloadDesk()
        let d = try XCTUnwrap(model.desk)
        XCTAssertNil(model.deskError)
        // 결정할 것 = 보고함 제안뿐 (승인·검토 신호는 보고함에서 뺐다 — 플래너 인박스, 2026-11-20)
        XCTAssertEqual(model.deskDecideCount, d.counts.decide)
        XCTAssertEqual(model.deskBadge, model.deskDecideCount + d.counts.reports)
        // 리뷰 단계 할 일이 생겨도 보고함 '결정할 것' 수는 늘지 않는다 (승인·검토 줄 제거)
        let before = model.deskDecideCount
        let id = try model.createChange(productId: "novel", title: "리뷰 볼 할 일")
        for s in ["BUILD", "REVIEW"] { try model.setStage(itemId: id, targetType: "changes", status: s) }
        XCTAssertEqual(model.item("changes", id)?.status, "REVIEW")
        XCTAssertEqual(model.deskDecideCount, before)
        // loadPortfolio 도 보고함을 읽는다
        model.desk = nil
        model.loadPortfolio()
        for _ in 0..<50 where model.desk == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNotNil(model.desk, "현황 읽기가 보고함도 읽는다")
    }

    // ---- 화면 (실제 창에서 오류 없이 그려진다) ----

    /// 실제 창(NSHostingView)에 올려 그린다. 다크·라이트 둘 다
    private func render<V: View>(_ view: V, name: String, size: NSSize = NSSize(width: 1100, height: 900), dark: Bool = false) async throws -> Int {
        let host = NSHostingView(rootView: view.environmentObject(model).frame(width: size.width, height: size.height))
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        defer { win.close() }
        host.layoutSubtreeIfNeeded()
        // .task(보고함 읽기·자동 정리 읽기)가 한 번 돌고 다시 그려지게
        try await Task.sleep(nanoseconds: 400_000_000)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "\(name) render failed")
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), "\(name) png failed")
        try png.write(to: URL(fileURLWithPath: "/tmp/xita-desk-\(name).png"))
        return png.count
    }

    func testDeskViewRendersEveryTab() async throws {
        // 탭마다 내용이 있게: 처리 보고 하나 + 지난 것 하나
        _ = try await model.deskAct("a3", "delete", reason: "unneeded")
        _ = try await model.deskAct("a2", "process")
        for _ in 0..<100 where model.desk?.reports.compactMap(\.card).isEmpty ?? true {
            await model.reloadDesk()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertFalse(model.desk?.reports.compactMap(\.card).isEmpty ?? true, "처리 보고가 있어야 한다")
        let saved = UserDefaults.standard.string(forKey: DeskTab.storageKey)
        defer { UserDefaults.standard.set(saved, forKey: DeskTab.storageKey) }
        for tab in DeskTab.allCases {
            UserDefaults.standard.set(tab.rawValue, forKey: DeskTab.storageKey)
            for dark in [false, true] {
                let bytes = try await render(DeskView(selection: .constant(.advice)), name: "\(tab.rawValue)\(dark ? "-dark" : "")", dark: dark)
                XCTAssertGreaterThan(bytes, 20_000, "\(tab) 탭이 비어 보인다")
            }
        }
        XCTAssertNil(model.deskError, "보고함을 읽다 오류가 나면 안 된다")
    }

    func testHomeSummaryAndProductSectionRender() async throws {
        await model.reloadDesk()
        let home = try await render(DeskSummaryCard().padding(), name: "home-summary", size: NSSize(width: 1000, height: 820))
        XCTAssertGreaterThan(home, 20_000)
        let homeDark = try await render(HomeView(selection: .constant(.home)), name: "home-dark", dark: true)
        XCTAssertGreaterThan(homeDark, 20_000)
        // 한 장 카드: 각 칸 모양
        let d = try XCTUnwrap(model.desk)
        let a1 = try XCTUnwrap(card("a1", in: d))
        for phase in [DeskPhase.decide, .working, .reported, .past] {
            let bytes = try await render(DeskCardView(card: a1, phase: phase).padding(), name: "card-\(phase)", size: NSSize(width: 760, height: 260))
            XCTAssertGreaterThan(bytes, 5_000)
        }
    }

    func testChatBarShowsForProposalSession() async throws {
        await model.reloadDesk()
        let chat = ChatSession(cwd: nil, product: "novel") { nil }
        // 제목이 '제안 논의: ' 로 시작하는 세션 — 보고함 카드 제목과 이어진다
        chat.sessions = [SessionRow(id: "s1", title: "제안 논의: 배너 위치 바꾸기\n\n- 제품: Novel"), SessionRow(id: "s2", title: "그냥 대화")]
        chat.sessionID = "s1"
        XCTAssertEqual(chat.proposalTitle, "배너 위치 바꾸기")
        let withBar = try await render(DeskChatBar(chat: chat), name: "chatbar", size: NSSize(width: 900, height: 30), dark: true)
        XCTAssertGreaterThan(withBar, 1_000)
        chat.sessionID = "s2"
        XCTAssertNil(chat.proposalTitle, "보통 대화엔 막대가 없다")
        // 환경값으로 끼운 막대가 채팅 화면에서 그려진다
        chat.sessionID = "s1"
        let full = try await render(ChatView().environmentObject(chat).environment(\.chatTopBar, .desk), name: "chat-with-bar",
                                    size: NSSize(width: 900, height: 500))
        XCTAssertGreaterThan(full, 10_000)
    }

    // ---- 순수 규칙 ----

    func testResultLineAndLabels() {
        XCTAssertEqual(DeskCard.resultLine("## 결과\n배너를 하단으로 옮겼습니다\n## 한 일\n- a"), "배너를 하단으로 옮겼습니다")
        XCTAssertEqual(DeskCard.resultLine("## 결과 (한 줄)\n- 고쳤습니다\n"), "고쳤습니다")
        XCTAssertEqual(DeskCard.resultLine("## 결과: 이미 되어 있었습니다"), "이미 되어 있었습니다")
        XCTAssertEqual(DeskCard.resultLine("llm: Auth: 선택된 모델이 없다"), "llm: Auth: 선택된 모델이 없다", "머리가 없으면 첫 줄")
        XCTAssertEqual(DeskCard.resultLine("\n\n# 보고\n본문"), "보고")
        XCTAssertEqual(DeskCard.resultLine(""), "")
        // 상태 말 — 원시값이 화면에 나가지 않는다
        for s in ["new", "discussing", "queued", "processing", "reported", "done", "todo", "later", "deleted"] {
            XCTAssertNotEqual(XUI.termStatus(s), s, "termStatus 미등록: \(s)")
        }
        XCTAssertEqual(XUI.deskReasonLabel("unneeded"), "필요 없음")
        XCTAssertEqual(XUI.deskReasonLabel("already"), "이미 함")
        XCTAssertEqual(XUI.deskReasonLabel("wrong"), "방향이 틀림")
        XCTAssertNil(XUI.deskReasonLabel(nil))
        XCTAssertEqual(XUI.recordKindLabel("move"), "할 일")
        XCTAssertEqual(XUI.recordKindLabel("something-new"), "자동 정리", "모르는 종류는 원시값 대신")
        var c = DeskCard(id: "x", status: "later")
        c.until = DeskDates.later(days: 3)
        XCTAssertEqual(DeskPhase.of(c), .past)
        XCTAssertTrue(XUI.deskPastLabel(c).hasPrefix("나중에 · "))
        c.until = DeskDates.later(days: -1)
        XCTAssertEqual(DeskPhase.of(c), .decide, "기한이 지나면 다시 올라온다")
        XCTAssertEqual(DeskDates.short("2026-11-20"), "11월 20일")
        XCTAssertEqual(DeskPhase.of(DeskCard(id: "y", status: "processing")), .working)
        // 확인할 보고 묶음: 이어진 기록은 한 묶음
        let rec = { (k: String) in DeskItem.record(DeskRecord(key: k)) }
        let segs = DeskSegment.split([rec("r1"), rec("r2"), .advice(DeskCard(id: "c1", status: "reported")), rec("r3")])
        XCTAssertEqual(segs.map(\.id), ["records:r1", "advice:c1", "records:r3"])
        XCTAssertEqual(DeskCardView.processMessage("Novel"),
                       "AI 가 Novel 저장소에서 바로 처리하고 보고합니다. 로컬 커밋까지 하고 푸시·배포 같은 바깥 일은 하지 않습니다.")
    }
}
