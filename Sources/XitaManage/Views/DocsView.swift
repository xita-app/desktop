import SwiftUI
import AppKit
import UniformTypeIdentifiers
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
    /* 가이드·에셋 올리기 (새, 2026-12-21)
     * 변경 전 정책: 문서 화면은 읽기만 했다 — 가이드로 쓸 지침과 참고 파일을 올릴 길이 없었다.
     * 변경 후 정책: 도구 모음에서 글 파일(.md·.txt)을 가이드로, 아무 파일이나 에셋으로 올린다(8MB 까지). 에셋은 목록의 '에셋' 묶음에
     *   보이고 고르면 오른쪽에서 미리 본다(그림). 우클릭으로 지운다(파일도 함께). 가이드는 '가이드' 묶음에 보인다.
     * 변경 이유: 기획을 시작할 때 골라 쓸 가이드·에셋을 미리 올려 두게 (소유자 2026-12-21).
     * 영향 범위: 문서 화면의 도구 모음·목록·오른쪽 화면. 데이터는 xitad(`/v1/portfolio/guides`·`/v1/portfolio/assets`)로만 받는다. */
    @State private var assets: [LibraryEntry] = []
    /// 오른쪽에서 연 에셋 (문서 대신)
    @State private var openedAsset: LibraryEntry?
    @State private var assetImage: NSImage?
    @State private var deletingAsset: LibraryEntry?
    @State private var busy = false
    /// 수정 중인 가이드 문서 (본문까지 읽은 것) — 시트로 연다 (새, 2026-12-23)
    @State private var editingGuide: PortfolioDoc?

    private static let kindLabels = [
        "runbook": "운영 문서", "playbook": "플레이북", "policy": "정책", "reference": "참고", "design-system": "디자인 시스템",
        "spec": "기획서", "plan": "기획", "ideas": "아이디어", "backlog": "백로그", "overview": "개요", "owner-todo": "내 할 일",
        "review": "리뷰", "worklog": "작업 기록", "guide": "가이드", "doc": "문서",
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
                                    // 가이드는 이름·본문을 고칠 수 있다 (새, 2026-12-23) — 목록 행에는 본문이 없어 읽어서 연다
                                    if d.kind == "guide" { Button("수정…") { editGuide(d) } }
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
                if !assets.isEmpty {
                    Section {
                        ForEach(assets) { a in
                            Button { openAsset(a) } label: { AssetListRow(asset: a) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("열기") { openAsset(a) }
                                    Divider()
                                    Button("삭제…", role: .destructive) { deletingAsset = a }
                                }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle").font(.caption2)
                            Text("에셋")
                            Spacer(minLength: 4)
                            Text("\(assets.count)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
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
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { importGuide() } label: { Label("가이드 올리기", systemImage: "text.badge.plus") }
                    .help("기획을 시작할 때 골라 쓰는 지침 문서를 올립니다 (.md·.txt)")
                    .disabled(busy)
                Button { importAssets() } label: { Label("에셋 올리기", systemImage: "photo.badge.plus") }
                    .help("기획에 참고할 그림·파일을 올립니다 (8MB 까지)")
                    .disabled(busy)
            }
        }
        .task { await loadList() }
        .task(id: selected) { await loadDoc() }
        // 문서를 고르면 열려 있던 에셋을 닫는다
        .onChange(of: selected) { _, id in
            if id != nil {
                openedAsset = nil
                assetImage = nil
            }
        }
        .confirmationDialog(
            deletingAsset.map { "'\($0.name)' 에셋을 삭제할까요?" } ?? "에셋을 삭제할까요?",
            isPresented: Binding(get: { deletingAsset != nil }, set: { if !$0 { deletingAsset = nil } }),
            titleVisibility: .visible, presenting: deletingAsset
        ) { a in
            Button("삭제", role: .destructive) { deleteAsset(a) }
            Button("취소", role: .cancel) { deletingAsset = nil }
        } message: { _ in
            Text("파일도 함께 삭제됩니다.")
        }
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
        /* 가이드 수정 시트 (새, 2026-12-23)
         * 변경 전 정책: 가이드는 파일로 올리기만 했고 이름·본문을 고칠 수 없었다 — 바꾸려면 지우고 다시 올려야 했다.
         * 변경 후 정책: 가이드 문서의 '수정…' 단추나 목록 우클릭으로 이름·본문을 고쳐 저장한다. 같은 가이드 문서(id)를 고친다.
         * 변경 이유: 등록해 둔 가이드의 내용·오타를 고칠 수 있게 (소유자 요청 2026-12-23).
         * 영향 범위: 가이드 문서 하나. 다른 종류의 문서·에셋은 그대로다. */
        .sheet(item: $editingGuide) { g in
            GuideEditSheet(guide: g) { e in
                model.notice = AppModel.Notice(text: "'\(e.name)' 가이드를 고쳤습니다", target: nil)
                Task {
                    await loadList()
                    await loadDoc()
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let error {
            ContentUnavailableView("문서를 읽지 못했습니다", systemImage: "exclamationmark.triangle", description: Text(error))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let a = openedAsset {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(a.name).font(.title3.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 8) {
                        XPill("에셋", color: .secondary, icon: "photo.on.rectangle")
                        if let m = a.mime, !m.isEmpty { Text(m).font(.caption).foregroundStyle(.secondary) }
                        if let s = a.size { Text(ByteCountFormatter.string(fromByteCount: Int64(s), countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("삭제…", role: .destructive) { deletingAsset = a }.controlSize(.small)
                    }
                    Text("기획을 시작할 때 고르면 기획 내내 참고합니다. 그림은 기획 AI 에 매 단계 함께 보입니다.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, XUI.pageInset)
                .padding(.top, XUI.pageTop)
                .padding(.bottom, 14)
                Divider()
                ScrollView {
                    Group {
                        if let img = assetImage {
                            Image(nsImage: img).resizable().scaledToFit()
                        } else if a.image == true {
                            ProgressView().padding(.top, 60)
                        } else {
                            ContentUnavailableView("미리 볼 수 없는 파일", systemImage: "doc", description: Text(a.file ?? ""))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(XUI.pageInset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
                        Spacer()
                        // 가이드는 이름·본문을 고칠 수 있다 (새, 2026-12-23)
                        if opened.kind == "guide" {
                            Button("수정…") { editingGuide = opened }.controlSize(.small)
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
        let r = await Task.detached(operation: { Result { (try bridge.portfolioDocs(), try bridge.portfolioAssets()) } }).value
        switch r {
        case let .success(lists):
            docs = lists.0
            assets = lists.1
            if selected == nil { selected = initial }
        case let .failure(e):
            error = "\(e)"
        }
    }

    /// 가이드 올리기 — 글 파일(.md·.txt)을 고르면 이름은 파일 이름(확장자 제외), 본문은 파일 내용
    private func importGuide() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md"), UTType(filenameExtension: "markdown")].compactMap { $0 }
        panel.prompt = "올리기"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let body = try String(contentsOf: url, encoding: .utf8)
                let name = url.deletingPathExtension().lastPathComponent
                let g = try await Task.detached { try XitaBridge().uploadGuide(name: name, body: body) }.value
                model.notice = AppModel.Notice(text: "'\(g.name)' 가이드를 올렸습니다", target: nil)
            } catch let e {
                error = "가이드를 올리지 못했습니다 — \(e.localizedDescription)"
            }
            await loadList()
        }
    }

    /// 에셋 올리기 — 고른 파일을 차례로 올린다(8MB 까지). 못 올린 것만 모아 알린다
    private func importAssets() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "올리기"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            var failed: [String] = []
            for url in panel.urls {
                do {
                    let data = try Data(contentsOf: url)
                    guard data.count <= 8_000_000 else { throw XitaBridgeError.daemon("8MB 보다 큽니다") }
                    let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    let dataURL = "data:\(mime);base64,\(data.base64EncodedString())"
                    _ = try await Task.detached { try XitaBridge().uploadAsset(name: url.lastPathComponent, dataURL: dataURL) }.value
                } catch {
                    failed.append("\(url.lastPathComponent) — \(error.localizedDescription)")
                }
            }
            if failed.isEmpty {
                model.notice = AppModel.Notice(text: "에셋 \(panel.urls.count)개를 올렸습니다", target: nil)
            } else {
                error = "올리지 못한 에셋\n" + failed.joined(separator: "\n")
            }
            await loadList()
        }
    }

    private func openAsset(_ a: LibraryEntry) {
        selected = nil
        opened = nil
        openedAsset = a
        assetImage = nil
        guard a.image == true else { return }
        Task {
            let r = await Task.detached { Result { try XitaBridge().assetData(a.id) } }.value
            if case let .success(data) = r, openedAsset?.id == a.id { assetImage = NSImage(data: data) }
        }
    }

    /// 가이드 수정 시트를 연다 (새, 2026-12-23) — 목록 행에는 본문이 없어 데몬에서 본문까지 읽어 연다 (빈 본문으로 덮어쓰지 않게)
    private func editGuide(_ d: PortfolioDoc) {
        if d.body != nil {
            editingGuide = d
            return
        }
        Task {
            switch await Task.detached(operation: { Result { try XitaBridge().portfolioDoc(d.id) } }).value {
            case let .success(full): editingGuide = full
            case let .failure(e): error = "가이드를 읽지 못했습니다 — \(e)"
            }
        }
    }

    /// 에셋을 지우고 목록을 다시 읽는다 (보고 있던 에셋이면 미리 보기도 닫는다)
    private func deleteAsset(_ a: LibraryEntry) {
        deletingAsset = nil
        do {
            try XitaBridge().deleteAsset(a.id)
            if openedAsset?.id == a.id {
                openedAsset = nil
                assetImage = nil
            }
            assets.removeAll { $0.id == a.id }
            model.notice = AppModel.Notice(text: "'\(a.name)' 에셋을 삭제했습니다", target: nil)
            Task { await loadList() }
        } catch let e {
            error = "에셋을 삭제하지 못했습니다 — \(e)"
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
        case "guide": return "text.book.closed"
        default: return "doc.text"
        }
    }

    /// 종류별 색 — 운영·정책은 파랑, 기획·아이디어는 주황, 리뷰·가이드는 초록, 나머지는 회색
    static func kindColor(_ kind: String) -> Color {
        switch kind {
        case "runbook", "playbook", "policy", "reference": return .blue
        case "design-system": return .purple
        case "spec", "plan", "ideas", "backlog", "overview": return .orange
        case "owner-todo", "review", "guide": return .green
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

/// 에셋 목록 한 줄 — 그림·파일 아이콘과 이름 (미리 보기는 오른쪽 화면에서)
private struct AssetListRow: View {
    let asset: LibraryEntry

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: asset.image == true ? "photo" : "doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(asset.name).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .help(asset.name)
    }
}

/// 가이드 수정 시트 — 이름과 본문을 고쳐 저장하면 같은 가이드 문서를 고친다 (새, 2026-12-23)
private struct GuideEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let guide: PortfolioDoc
    let onSaved: (LibraryEntry) -> Void
    @State private var name: String
    @State private var bodyText: String
    @State private var error: String?
    @State private var saving = false

    init(guide: PortfolioDoc, onSaved: @escaping (LibraryEntry) -> Void) {
        self.guide = guide
        self.onSaved = onSaved
        _name = State(initialValue: guide.name)
        _bodyText = State(initialValue: guide.body ?? "")
    }

    private var canSave: Bool {
        !saving
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("가이드 수정").font(.headline)
            TextField("이름", text: $name).textFieldStyle(.roundedBorder)
            Text("본문 (마크다운)").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $bodyText)
                .font(.body.monospaced())
                .frame(minHeight: 320)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Text("저장하면 이 가이드를 고칩니다 — 기획에 걸어 둔 가이드도 그대로 이어집니다")
                    .font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("취소") { dismiss() }
                Button("저장") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(18)
        .frame(minWidth: 600, minHeight: 480)
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let g = try await Task.detached { try XitaBridge().updateGuide(id: guide.id, name: n, body: b) }.value
                onSaved(g)
                dismiss()
            } catch {
                self.error = "가이드를 고치지 못했습니다 — \(error.localizedDescription)"
            }
        }
    }
}