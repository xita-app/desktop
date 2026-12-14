import SwiftUI
import AppKit
import XitaCoreBridge

/* 메모함 화면
 * 변경 전 정책: 메모는 사이드바에 전부 나열되고, 담는 폼은 홈에 있었다.
 * 변경 후 정책: 메모함 화면 하나 — 위에 한 줄 담기, 아래 열린 메모(최근 것 먼저, 30일 넘은 것 표시), 정리된 메모는 접어 둔다.
 * 변경 이유: 사이드바를 짧게, 메모는 모아서 정리 (사용자 요청: 직관적인 관리).
 * 영향 범위: 표시만. 담기·상세는 기존 그대로. */
struct InboxView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @State private var title = ""
    @State private var showClosed = false
    @State private var planning: String?
    /// 우클릭 삭제를 확인받는 중인 메모
    @State private var deleting: AppModel.Item?
    /* 에이전트 메모도 볼지 (기본은 내 메모만, 2026-12-12) — 할 일 화면 토글과 같은 모양, 웹 state.memoShowAgent 와 같다 */
    @AppStorage("xita.inbox.showAgent") private var showAgent = false

    /* 메모함은 내가 남긴 메모 전용 (변경, 2026-11-27) — 에이전트(자가 관리)가 만든 product-idea 는 작업 보드의
     * '새 제품 아이디어'에서 본다. 여기선 개인 메모만 관리한다. 웹과 동일.
     * (변경, 2026-12-12) 열린 메모·정리된 메모(보관) 모두 에이전트가 작업하며 남긴 메모(origin=agent)를 기본으로 숨긴다.
     *   변경 전 정책: 출처를 보지 않아 에이전트 작업 일지 메모가 메모함 대부분을 차지했다.
     *   변경 이유: 앱·웹에는 사람이 보고 결정·관리할 것만 (사용자 2026-12-12). 영향 범위: 메모함 두 목록과 사이드바 숫자. */
    private func mine(_ w: AppModel.Item) -> Bool {
        w.kind != "product-idea" && (showAgent || !model.isAgentRecord(w))
    }

    private var open: [AppModel.Item] {
        model.workbenchItems
            .filter { mine($0) && !["promoted", "archived", "discarded"].contains($0.status.lowercased()) }
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    private var closed: [AppModel.Item] {
        model.workbenchItems.filter { mine($0) && ["promoted", "archived", "discarded"].contains($0.status.lowercased()) }
    }

    var body: some View {
        XPage(title: "메모함", subtitle: "먼저 담고, 나중에 제품의 할 일이나 새 제품으로 옮깁니다. 에이전트가 남긴 메모는 기본으로 숨깁니다") {
            Button { showAgent.toggle() } label: {
                Label(showAgent ? "에이전트 기록 숨기기" : "에이전트 기록 보기", systemImage: showAgent ? "eye.slash" : "eye")
            }
            .controlSize(.small)
            .help("에이전트가 작업하며 남긴 메모를 목록에 포함할지 (기본은 내가 담은 것만)")
        } content: {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                TextField("메모 한 줄 — Enter", text: $title)
                    .textFieldStyle(.plain)
                    .onSubmit(save)
            }
            .padding(.horizontal, XUI.pad).padding(.vertical, 12)
            .xCardSurface()

            if let err = model.lastError { ErrorBanner(text: err) }

            XSection("열린 메모", count: open.count) {
                if open.isEmpty {
                    XEmpty("비어 있습니다", icon: "tray")
                } else {
                    list(open)
                }
            }
            if !closed.isEmpty {
                DisclosureGroup(isExpanded: $showClosed) {
                    list(closed).padding(.top, 8)
                } label: {
                    Text("정리된 메모 \(closed.count)").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog(
            deleting.map { "'\($0.name)' 메모를 삭제할까요?" } ?? "메모를 삭제할까요?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { w in
            Button("삭제", role: .destructive) { delete(w) }
            Button("취소", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("되돌릴 수 없습니다.")
        }
    }

    /* 메모함 우클릭 삭제 (새, 2026-11-19)
     * 변경 전 정책: 메모는 상세 화면의 삭제 단추로만 지울 수 있었다.
     * 변경 후 정책: 목록 줄 우클릭 '삭제…' → 확인 → 기존 delete op(메모 상세와 같은 경로). 행에 최근 수정일시도 보인다.
     * 변경 이유: 메모함에서 우클릭 삭제와 항목별 최근 수정일시를 원함 (사용자 처리메모 4·2, 2026-11-19).
     * 영향 범위: 그 메모 문서 하나. 되돌리기가 없어 확인 창을 띄운다. */
    private func delete(_ w: AppModel.Item) {
        deleting = nil
        do {
            try model.deleteWorkbench(id: w.id)
            model.notice = AppModel.Notice(text: "'\(w.name)' 메모를 삭제했습니다", target: nil)
        } catch {
            model.lastError = "삭제하지 못했습니다 — \(error)"
        }
    }

    private func list(_ items: [AppModel.Item]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.1.id) { idx, w in
                if idx > 0 { XRowDivider(inset: 40) }
                HStack(spacing: 8) {
                    NavRow(icon: w.kind == "product-idea" ? "lightbulb" : w.isStale ? "clock.badge.exclamationmark" : "note.text",
                           color: w.kind == "product-idea" ? .purple : w.isStale ? .orange : .secondary,
                           title: w.name,
                           detail: [w.kind == "product-idea" ? "제품 아이디어" : nil, XUI.termStatus(w.status), w.isStale ? "30일 넘게 그대로" : nil,
                                    XUI.modifiedLabel(w.updatedISO)]
                               .compactMap { $0 }.joined(separator: " · ")) {
                        selection = .workbench(w.id)
                    }
                    if w.kind == "product-idea" && !["promoted", "archived", "discarded"].contains(w.status.lowercased()) {
                        Button(planning == w.id ? "여는 중…" : "기획 시작") { startPlan(w) }
                            .controlSize(.small).disabled(planning != nil)
                            .padding(.trailing, XUI.pad)
                    }
                }
                .contentShape(Rectangle())
                .contextMenu {
                    Button("열기") { selection = .workbench(w.id) }
                    Divider()
                    Button("삭제…", role: .destructive) { deleting = w }
                }
                .help(XUI.stamp(w.updatedISO).map { "마지막 수정 \($0)" } ?? "")
            }
        }
        .xCardSurface()
    }

    /* 제품 아이디어 → 기획 위저드 (새)
     * 변경 전 정책: 메모는 할 일·새 제품으로만 옮겼다.
     * 변경 후 정책: 자가 관리가 담은 제품 아이디어(kind product-idea)는 '기획 시작'으로 그 내용을 기획 위저드(xitad /v1/plans)에 넘기고
     *   xita 웹의 기획 화면을 연다. 메모는 promoted 로 둔다.
     * 변경 이유: 여러 출처에서 찾은 새 제품 제안을 기획 위저드까지 잇는다 (소유자 요청 2026-11-03).
     * 영향 범위: 메모함의 제품 아이디어 행. */
    private func startPlan(_ w: AppModel.Item) {
        planning = w.id
        let idea = "\(w.name)\n\n\(model.doc(type: "workbench", id: w.id)?.body ?? "")"
        Task {
            let bridge = XitaBridge()
            switch await Task.detached(operation: { Result { try bridge.startPlan(idea: idea) } }).value {
            case let .success(id):
                _ = try? model.applyMulti(target: "workbench", targetId: w.id, baseRevision: w.revision, kind: "update_field",
                                          fields: [AppModel.KV("status", "promoted"), AppModel.KV("plan", id)])
                try? model.refresh()
                if let url = XitaBridge.webConsoleURL(route: "/plan/\(id)") { NSWorkspace.shared.open(url) }
            case let .failure(e):
                model.lastError = "기획을 시작하지 못했습니다 — \(e)"
            }
            planning = nil
        }
    }

    private func save() {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        do { try model.capture(title: t, content: "") } catch {
            model.lastError = "메모를 담지 못했습니다 — \(error)"
            return
        }
        if model.lastError == nil { title = "" }
    }
}
