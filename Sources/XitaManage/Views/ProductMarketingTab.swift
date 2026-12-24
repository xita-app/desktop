import SwiftUI
import AppKit
import XitaAgent
import XitaCoreBridge

/* 제품 마케팅 탭 (새, 2026-12-24)
 * 변경 전 정책: 없음. 홍보 콘텐츠는 채팅으로 따로 시켜야 했고 결과는 대화에만 남았다.
 * 변경 후 정책: 현황 › 마케팅. 채널(블로그·SNS·커뮤니티·숏폼 …)·개수·요청을 고르고 '만들기'를 누르면 데몬이 무인 세션으로
 *   실제 제품 기반 콘텐츠를 만든다. 만든 콘텐츠는 이 탭에 쌓이고 구역마다 복사, 이미지·영상 미리보기·열기·모두 받기,
 *   상태(초안·사용함·보관)·고치기·삭제를 한다. 만드는 동안 5초마다 다시 읽는다. 제품 브리프는 접어서 보고 고친다.
 * 변경 이유: 채널을 고르면 콘텐츠가 한 번에 나오고 복사해 바로 쓰게 (소유자 요청 2026-12-24). xita 웹 '마케팅'과 같은 짝.
 * 영향 범위: 제품 화면 현황의 새 하위 탭. 데이터는 xitad `/v1/marketing/…` 로만 읽고 쓴다. 게시는 하지 않는다. */
struct ProductMarketingTab: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    let product: AppModel.Item

    @State private var data: MarketingView?
    @State private var loadError: String?
    @State private var picked: Set<String> = []
    @State private var count = 1
    @State private var note = ""
    @State private var starting = false
    @State private var briefText = ""
    @State private var briefOpen = false
    @State private var channelFilter = ""
    @State private var statusFilter = "open"
    @State private var editing: MarketingItem?
    @State private var deleting: MarketingItem?
    @State private var notice: String?
    /// 모델 선택기에 보일 provider 목록
    @State private var providers: ProviderList?
    /// 이 맥에서 마지막으로 고른 만들기 모델·추론 (빈 값 = 기본)
    @AppStorage("xita.marketing.model") private var pickModel = ""
    @AppStorage("xita.marketing.effort") private var pickEffort = ""

    private var running: MarketingRun? { data?.runs.first { $0.state == "running" } }

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.sectionGap) {
            if let loadError { ErrorBanner(text: loadError) }
            if let data {
                makeCard(data)
                if !data.runs.isEmpty { runsCard(data) }
                briefCard(data)
                contents(data)
            } else if loadError == nil {
                ProgressView().controlSize(.small)
            }
        }
        // 만드는 중이면 5초마다 다시 읽는다 (끝나면 멈춘다)
        .task(id: "\(product.id)|\(running?.id ?? "")") {
            await load()
            while !Task.isCancelled, running != nil {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                await load()
            }
        }
        .sheet(item: $editing) { it in
            MarketingEditSheet(item: it) { title, body in
                act("고치지 못했습니다") { _ = try XitaBridge().editMarketingItem(product.id, id: it.id, title: title, body: body) }
            }
        }
        .confirmationDialog(
            "이 콘텐츠를 삭제할까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { it in
            Button("삭제", role: .destructive) {
                act("삭제하지 못했습니다") { try XitaBridge().deleteMarketingItem(product.id, id: it.id) }
            }
        } message: { it in
            Text("'\(it.title)' 과 첨부한 이미지·영상을 지웁니다.")
        }
    }

    // ---- 읽기·쓰기 --------------------------------------------------------------

    private func load() async {
        let id = product.id
        if providers == nil { providers = await Task.detached { try? XitaBridge().providers() }.value }
        let r = await Task.detached { Result { try XitaBridge().marketing(id) } }.value
        switch r {
        case .success(let v):
            data = v
            loadError = nil
            if !briefOpen { briefText = v.brief?.body ?? "" }
        case .failure(let e):
            loadError = "마케팅 정보를 읽지 못했습니다 — \(e.localizedDescription)"
        }
    }

    /// 데몬 호출 하나 → 다시 읽기. 실패는 화면 위 빨간 줄
    private func act(_ failText: String, done: String? = nil, _ work: @escaping @Sendable () throws -> Void) {
        Task {
            let r = await Task.detached { Result { try work() } }.value
            if case .failure(let e) = r { loadError = "\(failText) — \(e.localizedDescription)" } else { notice = done }
            await load()
        }
    }

    private func generate() {
        let id = product.id, channels = Array(picked), n = count, text = note, m = pickModel, e = pickEffort
        starting = true
        Task {
            let r = await Task.detached {
                Result { try XitaBridge().generateMarketing(id, channels: channels, count: n, note: text, model: m, effort: e) }
            }.value
            starting = false
            switch r {
            case .success:
                note = ""
                picked = []
                notice = "만들기 시작했습니다. 끝나면 아래에 쌓입니다"
            case .failure(let e):
                loadError = "만들기를 시작하지 못했습니다 — \(e.localizedDescription)"
            }
            await load()
        }
    }

    // ---- 만들기 -----------------------------------------------------------------

    private func makeCard(_ d: MarketingView) -> some View {
        XCard("콘텐츠 만들기", trailing: AnyView(Text("실제 제품 기록·화면으로 만들고, 게시는 하지 않습니다").font(.caption).foregroundStyle(.secondary))) {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(d.channels) { c in
                        let on = picked.contains(c.id)
                        Button {
                            if on { picked.remove(c.id) } else { picked.insert(c.id) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                Text(c.label).lineLimit(1)
                            }
                            .font(.callout)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(on ? Color.accentColor : Color.primary)
                            .background((on ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04)), in: Capsule())
                            .overlay(Capsule().stroke(on ? Color.accentColor : Color.primary.opacity(0.12)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(c.hint)
                    }
                }
                HStack(spacing: 14) {
                    Text("채널마다").font(.callout).foregroundStyle(.secondary)
                    Picker("", selection: $count) {
                        ForEach(1...3, id: \.self) { Text("\($0)개").tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    // 공용 모델·추론 선택기 — '기본'은 설정 › 섹션별 모델의 마케팅 콘텐츠, 그것도 없으면 xita 기본 모델
                    ModelEffortPicker(
                        model: $pickModel, effort: $pickEffort, providers: providers,
                        efforts: d.model?.efforts ?? ModelChoices.efforts,
                        modelDefault: modelDefault(d), effortDefault: d.model.map { $0.effort.isEmpty ? "기본" : "기본 · 설정: \($0.effort)" } ?? "기본"
                    )
                }
                TextField("이번에 강조할 것 (선택) — 예: 연말 이벤트, 새로 넣은 위젯, 대학생 대상", text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                if !d.hasRepo {
                    Text("저장소 폴더가 없어 기록과 스토어 문구만으로 만듭니다 — 실제 화면 이미지는 넣기 어렵습니다.")
                        .font(.caption).foregroundStyle(XUI.caution)
                }
                HStack {
                    if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    else { Text("글·이미지·영상 초안이 아래에 쌓입니다. 몇 분 걸립니다.").font(.caption).foregroundStyle(.tertiary) }
                    Spacer()
                    Button(running != nil ? "만드는 중…" : "만들기") { generate() }
                        .buttonStyle(.borderedProminent)
                        .disabled(picked.isEmpty || running != nil || starting)
                }
            }
        }
    }

    /// 모델 '기본' 줄의 말: 섹션 설정 값, 없으면 xita 기본 모델
    private func modelDefault(_ d: MarketingView) -> String {
        if let v = d.model?.value, !v.isEmpty { return "기본 · 설정: \(v)" }
        guard let p = providers?.default?.provider, !p.isEmpty else { return "기본 모델" }
        return "기본 · xita 기본: \(p)/\(providers?.default?.model ?? "")"
    }

    private func runsCard(_ d: MarketingView) -> some View {
        let label = { (id: String) in d.channels.first { $0.id == id }?.label ?? id }
        return XCard("최근 만들기") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(d.runs.prefix(3))) { r in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            if r.state == "running" { ProgressView().controlSize(.small) }
                            XPill(Self.runLabel(r.state), color: Self.runColor(r.state))
                            Text(r.channels.map(label).joined(separator: " · ")).font(.callout.weight(.medium))
                            if r.count > 1 { Text("채널마다 \(r.count)개").font(.caption).foregroundStyle(.secondary) }
                            Text([r.model.flatMap { $0.isEmpty ? nil : $0 } ?? "기본 모델", r.effort ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(XUI.ago(r.state == "running" ? r.startedAt : r.finishedAt) ?? "").font(.caption).foregroundStyle(.tertiary)
                            Spacer()
                            if let sid = r.session {
                                Button("대화 보기") {
                                    DeskNav.openSession(sid, product: product.id, model: model, openWindow: openWindow)
                                }
                                .buttonStyle(.borderless)
                            }
                            if r.state == "running" {
                                Button("멈추기", role: .destructive) {
                                    act("멈추지 못했습니다", done: "멈추라고 했습니다") { try XitaBridge().cancelMarketingRun(product.id, run: r.id) }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        if !r.note.isEmpty { Text("요청 · \(r.note)").font(.caption).foregroundStyle(.secondary) }
                        if !r.report.isEmpty {
                            DisclosureGroup("보고 보기") {
                                Text(r.report).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.caption)
                        }
                    }
                    if r.id != d.runs.prefix(3).last?.id { Divider() }
                }
            }
        }
    }

    static func runLabel(_ s: String) -> String {
        ["running": "만드는 중", "done": "끝남", "failed": "실패", "stopped": "멈춤"][s] ?? s
    }

    static func runColor(_ s: String) -> Color {
        ["running": Color.blue, "done": .green, "failed": .red][s] ?? .secondary
    }

    private func briefCard(_ d: MarketingView) -> some View {
        XCard {
            DisclosureGroup(isExpanded: $briefOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    if d.brief == nil {
                        Text("처음 만들 때 AI 가 제품 기록과 저장소에서 확인한 사실로 씁니다. 직접 써 두면 그 내용을 기준으로 만듭니다.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    TextEditor(text: $briefText)
                        .font(.callout)
                        .frame(minHeight: 200)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    HStack {
                        Spacer()
                        Button("브리프 저장") {
                            let text = briefText
                            act("브리프를 저장하지 못했습니다", done: "브리프를 저장했습니다") { _ = try XitaBridge().saveMarketingBrief(product.id, body: text) }
                        }
                        .disabled(briefText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack {
                    Text("제품 브리프").font(.headline)
                    Text(d.brief == nil ? "아직 없음" : "타깃·확인된 사실·말투 — \(XUI.modified(d.brief?.updatedAt) ?? "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // ---- 콘텐츠 -----------------------------------------------------------------

    @ViewBuilder private func contents(_ d: MarketingView) -> some View {
        let shown = d.items.filter { it in
            (channelFilter.isEmpty || it.channel == channelFilter)
                && (statusFilter == "open" ? it.status != "ARCHIVED" : statusFilter == "all" || it.status == statusFilter)
        }
        let used = Set(d.items.map(\.channel))
        VStack(alignment: .leading, spacing: XUI.gap) {
            XSectionHeader(title: "콘텐츠", count: d.items.count) {
                if !d.items.isEmpty {
                    Picker("", selection: $channelFilter) {
                        Text("전체 채널").tag("")
                        ForEach(d.channels.filter { used.contains($0.id) }) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                    Picker("", selection: $statusFilter) {
                        Text("진행").tag("open")
                        Text("초안").tag("DRAFT")
                        Text("사용함").tag("USED")
                        Text("보관").tag("ARCHIVED")
                        Text("전체").tag("all")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            if d.items.isEmpty {
                XEmpty("아직 만든 콘텐츠가 없습니다. 위에서 채널을 고르고 만들기를 누르세요. 채팅에서 시켜도 여기에 쌓입니다.", icon: "megaphone")
            } else if shown.isEmpty {
                XEmpty("이 조건에 맞는 콘텐츠가 없습니다", icon: "line.3.horizontal.decrease.circle")
            }
            ForEach(shown) { it in
                MarketingItemCard(
                    product: product.id, item: it,
                    setStatus: { s in act("상태를 바꾸지 못했습니다") { _ = try XitaBridge().editMarketingItem(product.id, id: it.id, status: s) } },
                    edit: { editing = it },
                    delete: { deleting = it }
                )
            }
        }
    }
}

/// 콘텐츠 하나: 머리 · 첨부 · 복사 구역 · 동작
struct MarketingItemCard: View {
    let product: String
    let item: MarketingItem
    let setStatus: (String) -> Void
    let edit: () -> Void
    let delete: () -> Void
    @State private var copied: String?
    @State private var fileError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                XPill(item.channelLabel, color: .purple)
                Text(item.title).font(.headline).lineLimit(2)
                Spacer()
                XPill(Self.statusLabel(item.status), color: Self.statusColor(item.status))
            }
            let sub = [item.angle, XUI.modified(item.createdAt), item.usedAt.flatMap { XUI.modified($0) }.map { "\($0) 사용" }]
                .compactMap { $0 }.filter { !$0.isEmpty }
            if !sub.isEmpty { Text(sub.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            if !item.files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(item.files) { f in MarketingFileTile(file: f, onError: { fileError = $0 }) }
                    }
                }
                HStack {
                    if let fileError { Text(fileError).font(.caption).foregroundStyle(.red) }
                    Spacer()
                    Button("첨부 모두 받기…") { saveAll() }.buttonStyle(.borderless).font(.caption)
                }
            }
            ForEach(Array(item.sections.enumerated()), id: \.offset) { i, s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(s.title.isEmpty ? "본문" : s.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button(copied == "\(i)" ? "복사함" : "복사") { copy(s.text, key: "\(i)") }
                            .buttonStyle(.borderless).font(.caption)
                    }
                    Text(s.text)
                        .font(.callout)
                        .lineSpacing(XUI.lineSpacing)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 12) {
                Button(copied == "all" ? "복사함" : "전체 복사") { copy(item.body, key: "all") }
                if item.status == "USED" {
                    Button("초안으로") { setStatus("DRAFT") }
                } else {
                    Button("사용함 표시") { setStatus("USED") }
                }
                if item.status == "ARCHIVED" {
                    Button("꺼내기") { setStatus("DRAFT") }
                } else {
                    Button("보관") { setStatus("ARCHIVED") }
                }
                Spacer()
                Button("고치기") { edit() }.buttonStyle(.borderless)
                Button("삭제", role: .destructive) { delete() }.buttonStyle(.borderless)
            }
            .font(.callout)
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .xCardSurface()
    }

    static func statusLabel(_ s: String) -> String { ["DRAFT": "초안", "USED": "사용함", "ARCHIVED": "보관"][s] ?? s }
    static func statusColor(_ s: String) -> Color { ["DRAFT": Color.blue, "USED": .green][s] ?? .secondary }

    private func copy(_ text: String, key: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copied = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == key { copied = nil } }
    }

    /// 고른 폴더에 첨부를 모두 저장한다 (같은 이름은 덮어쓴다)
    private func saveAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "여기에 저장"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let files = item.files
        Task {
            let r = await Task.detached {
                Result {
                    for f in files {
                        try XitaBridge().marketingFileData(f.url).write(to: dir.appendingPathComponent(f.name))
                    }
                }
            }.value
            switch r {
            case .success: NSWorkspace.shared.activateFileViewerSelecting(files.map { dir.appendingPathComponent($0.name) })
            case .failure(let e): fileError = "받지 못했습니다 — \(e.localizedDescription)"
            }
        }
    }
}

/// 첨부 하나: 그림은 미리보기, 영상·자막은 아이콘. 누르면 기본 앱으로 연다
struct MarketingFileTile: View {
    let file: MarketingFile
    let onError: (String) -> Void
    @State private var image: NSImage?

    private var isImage: Bool { file.mime.hasPrefix("image/") }
    private var isVideo: Bool { file.mime.hasPrefix("video/") }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open() } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05))
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: isVideo ? "play.rectangle" : isImage ? "photo" : "doc.text")
                            .font(.title2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 108, height: 135)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .help("기본 앱으로 열기")
            Text(file.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1).frame(width: 108, alignment: .leading)
        }
        .task(id: file.url) {
            guard isImage else { return }
            let url = file.url
            let r = await Task.detached { Result { try XitaBridge().marketingFileData(url) } }.value
            if case .success(let d) = r { image = NSImage(data: d) }
        }
    }

    /// 임시 폴더에 받아 기본 앱(미리보기·QuickTime)으로 연다
    private func open() {
        let f = file
        Task {
            let r = await Task.detached {
                Result { () -> URL in
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xita-marketing", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let to = dir.appendingPathComponent(f.name)
                    try XitaBridge().marketingFileData(f.url).write(to: to)
                    return to
                }
            }.value
            switch r {
            case .success(let u): NSWorkspace.shared.open(u)
            case .failure(let e): onError("열지 못했습니다 — \(e.localizedDescription)")
            }
        }
    }
}

/// 제목·본문 고치기
struct MarketingEditSheet: View {
    let item: MarketingItem
    let save: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(item.channelLabel) 콘텐츠 고치기").font(.headline)
            TextField("제목", text: $title).textFieldStyle(.roundedBorder)
            Text("'## ' 로 시작하는 줄이 복사 구역의 제목이 됩니다").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .frame(minWidth: 640, minHeight: 420)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") {
                    save(title, text)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .onAppear {
            title = item.title
            text = item.body
        }
    }
}
