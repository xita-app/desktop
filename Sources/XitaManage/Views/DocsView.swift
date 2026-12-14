import SwiftUI
import AppKit
import XitaAgent
import XitaCoreBridge

/* 문서 화면 (새)
 * 변경 전 정책: 제품 화면에 그 제품 문서의 이름만 보였고, 어느 제품에도 속하지 않은 운영 문서(새 앱 절차·광고 ID 등)는 볼 곳이 없었다.
 * 변경 후 정책: 사이드바 '문서'에서 포트폴리오 문서를 종류별로 보고, 고르면 본문을 읽는다. 제품 화면 문서와 ⌘K 도 여기로 온다.
 * 변경 이유: planner 문서는 workspace 로 옮겨졌지만 볼 화면이 옛 웹 콘솔에만 있었다 (포트폴리오 도구 이식, 2026-11-06).
 * 영향 범위: 읽기만 한다. 데이터는 xitad 로만 받는다. */
struct DocsView: View {
    /// 처음 열 문서 (제품 화면·⌘K 에서 곧장 올 때)
    var initial: String?
    @EnvironmentObject private var model: AppModel
    @State private var docs: [PortfolioDoc] = []
    @State private var selected: String?
    @State private var opened: PortfolioDoc?
    @State private var error: String?
    /// 우클릭 삭제를 확인받는 중인 문서
    @State private var deleting: PortfolioDoc?

    private static let kindLabels = [
        "runbook": "운영 문서", "playbook": "플레이북", "policy": "정책", "reference": "참고", "design-system": "디자인 시스템",
        "spec": "기획서", "plan": "기획", "ideas": "아이디어", "backlog": "백로그", "overview": "개요", "owner-todo": "내 할 일",
        "review": "리뷰", "worklog": "작업 기록", "doc": "문서",
    ]

    private var kinds: [String] {
        var seen: [String] = []
        for d in docs where !seen.contains(d.kind) { seen.append(d.kind) }
        return seen
    }

    /* 문서 목록 표시 (변경, 2026-11-19)
     * 변경 전 정책: 종류별 묶음 안에 문서 이름 한 줄만 보였다 — 아이콘·제품·수정일시가 없어 무엇인지, 언제 바뀐 것인지 알 수 없었다.
     * 변경 후 정책: 행마다 종류 아이콘(제 색) + 이름 + 부제(제품 · 최근 수정일시), 묶음 머리에 개수. 오른쪽 본문 위에도 이름·종류·수정일시 머리를 둔다.
     *   우클릭으로 삭제(확인 창)할 수 있다.
     * 변경 이유: 문서 리스트 디자인이 밋밋하고 항목의 최근 수정일시가 안 보인다 (사용자 처리메모 5·2·4, 2026-11-19).
     * 영향 범위: 문서 화면 표시와 삭제 op 하나. 읽기·선택·본문 렌더링은 그대로. */
    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selected) {
                ForEach(kinds, id: \.self) { kind in
                    let rows = docs.filter { $0.kind == kind }
                    Section {
                        ForEach(rows) { d in
                            DocListRow(doc: d).tag(d.id)
                                .contextMenu {
                                    Button("열기") { selected = d.id }
                                    Divider()
                                    Button("삭제…", role: .destructive) { deleting = d }
                                }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: Self.kindIcon(kind)).font(.caption2)
                            Text(Self.kindLabels[kind] ?? kind)
                            Spacer(minLength: 4)
                            Text("\(rows.count)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .frame(width: 300)
            Divider()
            content
        }
        .navigationTitle("문서")
        .task { await loadList() }
        .task(id: selected) { await loadDoc() }
        .confirmationDialog(
            deleting.map { "'\($0.name)' 문서를 삭제할까요?" } ?? "문서를 삭제할까요?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { doc in
            Button("삭제", role: .destructive) { delete(doc) }
            Button("취소", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("문서 파일이 삭제됩니다.")
        }
    }

    @ViewBuilder private var content: some View {
        if let error {
            ContentUnavailableView("문서를 읽지 못했습니다", systemImage: "exclamationmark.triangle", description: Text(error))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let opened {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(opened.name).font(.title3.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 8) {
                        XPill(Self.kindLabels[opened.kind] ?? opened.kind,
                              color: Self.kindColor(opened.kind), icon: Self.kindIcon(opened.kind))
                        if let p = opened.product, !p.isEmpty {
                            Text(model.item("products", p)?.name ?? p).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let m = XUI.modifiedLabel(opened.updatedAt) {
                            Text(m).font(.caption).foregroundStyle(.secondary)
                                .help(XUI.stamp(opened.updatedAt).map { "마지막 수정 \($0)" } ?? "")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, XUI.pageInset)
                .padding(.top, XUI.pageTop)
                .padding(.bottom, 14)
                Divider()
                ScrollView {
                    MarkdownView(text: opened.body ?? "")
                        .padding(.horizontal, XUI.pageInset)
                        .padding(.vertical, XUI.pageTop)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView(docs.isEmpty ? "아직 문서가 없습니다" : "문서를 고르세요", systemImage: "doc.text")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadList() async {
        let bridge = XitaBridge()
        switch await Task.detached(operation: { Result { try bridge.portfolioDocs() } }).value {
        case let .success(list):
            docs = list
            if selected == nil { selected = initial }
        case let .failure(e):
            error = "\(e)"
        }
    }

    private func loadDoc() async {
        guard let id = selected else {
            opened = nil
            return
        }
        let bridge = XitaBridge()
        switch await Task.detached(operation: { Result { try bridge.portfolioDoc(id) } }).value {
        case let .success(d):
            opened = d
            error = nil
        case let .failure(e):
            error = "\(e)"
        }
    }

    /// 문서 하나를 지우고 목록을 다시 읽는다 (지금 읽던 문서면 본문도 비운다)
    private func delete(_ doc: PortfolioDoc) {
        deleting = nil
        do {
            try model.deleteArtifact(id: doc.id)
            if selected == doc.id {
                selected = nil
                opened = nil
            }
            docs.removeAll { $0.id == doc.id }
            model.notice = AppModel.Notice(text: "'\(doc.name)' 문서를 삭제했습니다", target: nil)
            Task { await loadList() }
        } catch let e {
            error = "문서를 삭제하지 못했습니다 — \(e)"
        }
    }

    /// 종류별 아이콘 — 묶음 머리와 행이 같은 것을 쓴다
    static func kindIcon(_ kind: String) -> String {
        switch kind {
        case "runbook": return "book.closed"
        case "playbook": return "map"
        case "policy": return "checkmark.shield"
        case "reference": return "bookmark"
        case "design-system": return "paintpalette"
        case "spec": return "doc.richtext"
        case "plan", "ideas": return "lightbulb"
        case "backlog": return "tray.full"
        case "overview": return "square.grid.2x2"
        case "owner-todo": return "checklist"
        case "review": return "eye"
        case "worklog": return "clock.arrow.circlepath"
        default: return "doc.text"
        }
    }

    /// 종류별 색 — 운영·정책은 파랑, 기획·아이디어는 주황, 리뷰는 초록, 나머지는 회색
    static func kindColor(_ kind: String) -> Color {
        switch kind {
        case "runbook", "playbook", "policy", "reference": return .blue
        case "design-system": return .purple
        case "spec", "plan", "ideas", "backlog", "overview": return .orange
        case "owner-todo", "review": return .green
        case "worklog": return .teal
        default: return .secondary
        }
    }
}

/// 문서 목록 한 줄 — 종류 아이콘 · 이름 · 제품과 최근 수정일시
private struct DocListRow: View {
    let doc: PortfolioDoc

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: DocsView.kindIcon(doc.kind))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DocsView.kindColor(doc.kind))
                .frame(width: 24, height: 24)
                .background(DocsView.kindColor(doc.kind).opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(doc.name).font(.callout).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .help(XUI.stamp(doc.updatedAt).map { "마지막 수정 \($0)" } ?? doc.name)
    }

    private var subtitle: String {
        [doc.product.flatMap { $0.isEmpty ? nil : $0 }, XUI.modifiedLabel(doc.updatedAt)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}