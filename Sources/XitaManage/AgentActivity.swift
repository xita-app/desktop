import SwiftUI
import XitaCoreBridge

/* 사이드바 에이전트 섹션용 — 지금 활동 중인 에이전트 세션 (새)
 * 변경 전 정책: 사이드바에 활동 중인 에이전트가 없었다. 각 제품 채팅에 들어가야 그 에이전트가 도는지 알 수 있었다.
 * 변경 후 정책: 5초마다 xitad 의 세션 목록(`/v1/sessions`)을 읽어 활동 중인 세션을 사이드바에 보여 준다(muxy 식 에이전트 대시보드).
 *   점이 초록이면 지금 턴이 도는 중, 주황이면 최근 대화(쉬는 중). 활동이 끝나면 목록에서 사라진다.
 * 변경 이유: 각 채팅 에이전트의 현황을 한번에 볼 수 있는 에이전트 섹션 (소유자 2026-11-12).
 * 영향 범위: 본 창 사이드바 표시만. 읽기 전용. */
@MainActor
final class AgentActivityStore: ObservableObject {
    static let shared = AgentActivityStore()

    struct Active: Identifiable, Equatable {
        let id: String
        let title: String
        let folder: String
        let cwd: String
        let updated: Date
        /// 데몬이 알려준 실제 실행 상태 (옛 데몬은 nil)
        let busy: Bool?
        /* 답을 기다리는 카드 (새, 2026-11-19, C8+D2)
         * 변경 전 정책: 포함 규칙이 busy 또는 5분 안이라, 질문·승인을 기다리는 대화는 기록이 멈춰 5분 뒤 목록에서
         *   사라졌다. 사람이 답해야 한다는 표시도 없었다.
         * 변경 후 정책: 대기 카드가 있으면 시각과 무관하게 남기고 맨 앞에 두며, 종류를 배지 문구로 보인다.
         * 변경 이유: 답을 기다리는 대화가 목록에서 사라져 멈춘 줄 몰랐다 (소유자 지시 2026-11-19).
         * 영향 범위: 사이드바 포함 규칙·정렬·표시. 옛 데몬(waiting 0)은 지금과 같다. */
        /// 답을 기다리는 카드 수
        let waiting: Int
        /// 첫 대기 카드 종류 (`question` · `approval`)
        let waitingKind: String?

        /// 대기 배지 문구 (웹과 같은 말). 없으면 nil
        var waitingLabel: String? {
            guard waiting > 0 else { return nil }
            return waitingKind == "approval" ? "승인 대기" : "질문 대기"
        }

        /* 점을 시각 추정이 아니라 실제 상태로 (변경, 2026-11-18)
         * 변경 전 정책: 초록점을 "45초 안에 말이 오갔나"로 견적했다. 데몬이 주는 busy 를 읽지 않아, 에이전트가
         *   죽거나 끝났어도 최대 5분간 활동 중으로 보였다.
         * 변경 후 정책: 데몬의 busy 를 그대로 쓴다. busy 를 주지 않는 옛 데몬에서만 지금처럼 45초로 견적한다.
         * 변경 이유: 사이드바가 실제 실행 상태를 보여줘야 한다 (소유자 요청 2026-11-18, D1).
         * 영향 범위: 점 색과 목록 포함 규칙만. 세션 자체는 건드리지 않는다. */
        /// 지금 턴이 도는 중 — 데몬이 알려주면 그것, 모르면 방금(45초 안) 말이 오간 것으로 견적
        var hot: Bool { busy ?? (Date().timeIntervalSince(updated) < 45) }
    }

    @Published private(set) var active: [Active] = []

    private var started = false

    func startIfNeeded() {
        guard !started else { return }
        started = true
        Task { await loop() }
    }

    private func loop() async {
        while !Task.isCancelled {
            let rows = await Task.detached { XitaBridge().allSessions() }.value
            active = Self.visible(rows)
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// 사이드바에 보일 세션만 골라 순서를 정한다 (도는 중 먼저, 그다음 최근 대화순)
    static func visible(_ rows: [AgentSessionRow], now: Date = Date()) -> [Active] {
        let cutoff = now.addingTimeInterval(-300)
        return rows.compactMap { row -> Active? in
            guard !row.empty, let u = row.updatedAt, !row.id.isEmpty else { return nil }
            // 도는 중이거나 답을 기다리는 세션은 시각과 무관하게 보인다 — 기록이 움직이지 않는다.
            // 쉬는 세션은 지금처럼 5분 안에 움직인 것만 남는다.
            guard row.waiting > 0 || row.busy == true || u > cutoff else { return nil }
            return Active(
                id: row.id,
                title: row.title.isEmpty ? "대화" : row.title,
                folder: (row.cwd as NSString).lastPathComponent,
                cwd: row.cwd,
                updated: u,
                busy: row.busy,
                waiting: row.waiting,
                waitingKind: row.waitingKind
            )
        }
        .sorted {
            if ($0.waiting > 0) != ($1.waiting > 0) { return $0.waiting > 0 }
            if ($0.busy == true) != ($1.busy == true) { return $0.busy == true }
            return $0.updated > $1.updated
        }
    }

    /// 활동 중 세션을 눌렀을 때 갈 곳 — 저장소 폴더가 제품과 이어지면 그 제품의 채팅으로.
    /* 변경 전 정책: 카드 순서대로 돌며 path==repo · path가 repo 아래 · repo가 path 아래 중
     *              첫 매칭을 반환했다.
     * 변경 후 정책: 가장 구체적인(저장소 경로가 가장 긴) 매칭을 고른다. 세션 폴더가 여러 제품의
     *              공통 상위일 때(모노레포 래퍼 등) 엉뚱한 제품이 아니라 실제 속한 제품을 연다.
     * 변경 이유: 사이드바 채팅을 누르면 엉뚱한 제품이 열림 (소유자 2026-11-27).
     * 영향 범위: 활동 세션 → 제품 매칭만. 매칭이 없으면 nil(에이전트 화면)은 그대로. */
    static func productMatch(cwd: String, cards: [PortfolioCard]) -> PortfolioCard? {
        let path = (cwd as NSString).expandingTildeInPath
        var best: PortfolioCard?
        var bestLen = -1
        for c in cards {
            let r = (c.repoPath as NSString).expandingTildeInPath
            guard !r.isEmpty else { continue }
            if path == r || path.hasPrefix(r + "/") || r.hasPrefix(path + "/") {
                if r.count > bestLen { best = c; bestLen = r.count }
            }
        }
        return best
    }
}
