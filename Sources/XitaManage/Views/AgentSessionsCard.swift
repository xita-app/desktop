import SwiftUI
import XitaCoreBridge

/*
 * 변경 전 정책: 제품 화면에서는 그 제품 저장소에서 한 에이전트(xita cli) 대화를 알 수 없었다.
 * 변경 후 정책: 제품 개요에 저장소 폴더에서 시작한 세션(최근 8개, 제목·마지막 대화 시각)을 보여 주고,
 *   "이어가기"로 터미널에서 그 세션을 연다 (`cd <저장소> && xita -s <세션>` 을 담은 .command 파일).
 * 변경 이유: CLI 에서 한 작업과 제품 관리를 한 화면에서 잇게 (사용자 요청).
 * 영향 범위: 저장소 경로가 있는 제품의 개요 탭. 세션 목록은 xitad `/v1/sessions?dir=` 로 읽는다.
 */
/*
 * 이어가기를 채팅으로 (변경, 2026-11-14)
 * 변경 전 정책: "이어가기"는 터미널 앱을 열어 `xita -s <세션>` 으로 그 세션을 이었다.
 * 변경 후 정책: 이 제품 화면을 채팅으로 바꾸고 그 세션을 채팅에서 연다 (보고함 "대화에서 이어가기"와 같은 경로,
 *   DeskNav.openSession). 세션은 기록된 작업 폴더에서 이어진다. 터미널 파일은 만들지 않는다.
 * 변경 이유: 소유자 2026-11-14 — "이어가기 누르면 터미널이 열리는게 아니라 채팅에서 이어갈수 있게".
 * 영향 범위: 제품 개요의 에이전트 세션 카드 "이어가기" 단추. 목록 읽기는 그대로.
 */
struct AgentSessionsCard: View {
    let repo: String
    /// 이 카드가 붙은 제품 id — 그 제품 화면의 채팅에서 세션을 연다
    let product: String
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var rows: [AgentSessionRow] = []
    /// 목록을 읽어 오는 중 (2026-11-30) — 받기 전에는 "대화가 없습니다" 대신 진행 표시를 보인다
    @State private var loading = true

    var body: some View {
        XCard("에이전트 세션") {
            VStack(alignment: .leading, spacing: 4) {
                if loading {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("대화 목록 불러오는 중…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if rows.isEmpty {
                    Text("이 저장소에서 xita 로 나눈 대화가 아직 없습니다").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(rows.prefix(8)) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title.isEmpty ? r.id : r.title).lineLimit(1)
                            if let t = r.updatedAt {
                                Text(t.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("이어가기") { resume(r) }
                            .controlSize(.small)
                            .help("이 제품 화면의 채팅에서 이 대화를 이어 갑니다")
                    }
                }
            }
        }
        /* 목록 읽기를 메인 스레드 밖으로 (변경, 2026-11-30)
         * 변경 전 정책: `.onAppear` 에서 동기 브리지(세마포어로 기다리는 HTTP)를 불렀다. 데몬이 느리면 그동안 메인 스레드가
         *   멈춰 화면 전체가 얼었고, 받는 동안에는 "대화가 아직 없습니다" 가 먼저 보였다.
         * 변경 후 정책: `Task.detached` 로 밑단에서 읽고 결과만 메인에 반영한다(StartWorkSheet 와 같은 패턴). 받는 동안은 진행 표시.
         * 변경 이유: 앱 채팅 목록 로딩이 느리고 멈춘 것처럼 보임 (소유자 2026-11-30).
         * 영향 범위: 제품 개요의 에이전트 세션 카드. 읽는 데이터·이어가기 동작은 그대로. */
        .task {
            let bridge = XitaBridge()
            let dir = repo
            let loaded = await Task.detached(operation: { bridge.sessions(in: dir) }).value
            rows = loaded
            loading = false
        }
    }

    private func resume(_ r: AgentSessionRow) {
        DeskNav.openSession(r.id, product: product, model: model, openWindow: openWindow)
    }
}
