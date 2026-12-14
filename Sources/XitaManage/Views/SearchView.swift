import SwiftUI
import XitaCoreBridge

/* 검색 화면 (새) — 웹 '검색'(#/search) 이식
 * 변경 전 정책: 앱의 찾기는 ⌘K 팔레트로 이름(제목)만 찾아 도약했다. 결정·문서·메모의 본문은 못 뒤졌다 — 본문 검색은 xita 웹에만 있었다.
 * 변경 후 정책: 사이드바 '검색' 화면에서 제품·할 일·결정·문서·메모 등의 제목과 본문을 찾는다(데몬 `/v1/portfolio/search`, 처음 50건).
 *   결과를 누르면 그 항목이 있는 화면으로 간다. ⌘K 팔레트에서 검색어를 넘겨 이 화면을 바로 열 수 있다.
 * 변경 이유: 2026-11-06 웹에만 이식된 기능을 앱에도 (소유자 2026-11-16).
 * 영향 범위: 새 화면 + 사이드바 메뉴. 읽기 전용 — 데몬 API 는 웹과 같은 것을 쓴다. ⌘K 팔레트의 이름 도약은 그대로. */
struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @State private var q = ""
    @State private var hits: [SearchHit] = []
    @State private var searched = false
    @State private var searching = false
    @State private var error: String?
    @State private var searchTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        XPage(title: "검색", subtitle: "제품·할 일·결정·문서·메모의 제목과 본문을 찾습니다.") {
            EmptyView()
        } content: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("찾을 말", text: $q)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit {
                        searchTask?.cancel()
                        Task { await search(q) }
                    }
                if searching { ProgressView().controlSize(.small) }
                if !q.isEmpty {
                    Button("지우기") {
                        q = ""
                        hits = []
                        searched = false
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.bottom, 4)
            if let error { ErrorBanner(text: error) }
            if searched {
                XSection("결과", count: hits.count) {
                    if hits.isEmpty {
                        Text("찾지 못했습니다.").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(hits, id: \.hitId) { h in
                                Button { selection = SearchLogic.target(h) } label: { row(h) }
                                    .buttonStyle(.plain)
                                    .padding(.vertical, 6)
                                if h.hitId != hits.last?.hitId { Divider() }
                            }
                            if hits.count >= 50 {
                                Text("처음 50건만 보여 줍니다.")
                                    .font(.caption).foregroundStyle(.tertiary).padding(.top, 8)
                            }
                        }
                    }
                }
            } else {
                Text("⌘K 는 이름으로 도약 — 여기서는 본문까지 찾습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
        }
        // 팔레트 등에서 넘겨 받은 검색어 — 화면이 이미 열려 있어도 받는다
        .onAppear { takePending() }
        .onChange(of: model.pendingSearchQuery) { _, _ in takePending() }
        // 치는 동안 잠깐 멈추면 알아서 찾는다 (Enter 는 바로)
        .onChange(of: q) { _, new in
            searchTask?.cancel()
            let trimmed = new.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                hits = []
                searched = false
                return
            }
            searchTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await search(trimmed)
            }
        }
        .task { focused = true }
    }

    private func row(_ h: SearchHit) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(h.name).font(.callout.weight(.medium)).lineLimit(1)
                if !h.snippet.isEmpty {
                    Text(h.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Text(meta(h))
                .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    private func meta(_ h: SearchHit) -> String {
        var parts = [SearchLogic.kindLabel(h.kind)]
        if let n = productName(h.product) { parts.append(n) }
        return parts.joined(separator: " · ")
    }

    /// 제품 id → 이름 (결과 줄 오른쪽에 붙인다)
    private func productName(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return model.portfolioCards.first { $0.id == id }?.name
    }

    private func takePending() {
        guard let pending = model.pendingSearchQuery else { return }
        model.pendingSearchQuery = nil
        if q != pending {
            q = pending // → onChange 가 찾는다
        } else {
            Task { await search(pending) }
        }
        focused = true
    }

    private func search(_ raw: String) async {
        let query = raw.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searching = true
        defer { searching = false }
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.portfolioSearch(query) } }.value
        switch r {
        case let .success(found):
            hits = found
            searched = true
            error = nil
        case let .failure(e):
            error = "검색하지 못했습니다 — \(ActivityView.message(e))"
        }
    }
}

/// 이 화면의 순수 계산 — 테스트로 확인한다
enum SearchLogic {
    /// 검색 대상 종류 → 사람 말 라벨 (웹 SEARCH_KIND 와 같은 것)
    static let kindLabels: [String: String] = [
        "product": "제품", "change": "할 일", "decision": "결정", "artifact": "문서", "workbench": "메모",
        "insight": "인사이트", "release": "출시", "capability": "기능", "milestone": "마일스톤", "reference": "참고 자료",
    ]

    static func kindLabel(_ kind: String) -> String { kindLabels[kind] ?? kind }

    /* 검색 결과 → 열 화면 (웹 searchHref 와 같은 규칙)
     * 제품 화면의 탭(work·releases·records)까지는 웹처럼 지정하지 못한다 — 앱은 제품 화면까지만 간다.
     * 대신 할 일·메모는 웹보다 바로 그 항목을 연다. */
    static func target(_ hit: SearchHit) -> AppModel.Selection {
        switch hit.kind {
        case "product":
            return .product(hit.id)
        case "workbench":
            return .workbench(hit.id)
        case "artifact" where hit.portfolio:
            return .doc(hit.id)
        case "change":
            return .change(hit.id)
        default:
            if let p = hit.product, !p.isEmpty { return .product(p) }
            return .docs
        }
    }
}
