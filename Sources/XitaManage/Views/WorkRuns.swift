import SwiftUI
import AppKit
import SwiftTerm
import XitaAgent
import XitaCoreBridge

/* 만드는 중 — 데몬이 띄운 작업 터미널 (새)
 * 변경 전 정책: '작업 시작'은 Terminal.app 창을 따로 열었고, 앱은 그 작업을 볼 수 없었다. 모델·effort 는 고를 수 없었다 (기본 모델).
 * 변경 후 정책: 작업 시작 전에 모델·effort 를 고르는 창을 띄우고, 데몬(`/v1/runs`)이 PTY 에서 xita 를 띄운다.
 *   제품 화면 위 '현황 | 만드는 중 | 채팅' 의 '만드는 중'에서 할 일별 터미널을 앱 안에 붙여 보고 입력한다.
 *   터미널은 데몬 출력(SSE)을 그리고 키 입력을 데몬으로 보낸다. 앱을 닫았다 열어도 데몬이 떠 있으면 다시 붙는다.
 *   Shift+Enter 는 ESC+CR 로 보내 xita 입력창에서 개행이 된다.
 * 변경 이유: 사용자 포커스가 xita 를 벗어나지 않게 (소유자 요청 2026-11-02).
 * 영향 범위: 할 일 목록 '작업 시작', 할 일 화면 '보내고 에이전트 시작', 제품 화면. */
@MainActor
final class RunStore: ObservableObject {
    static let shared = RunStore()

    @Published var runs: [WorkRun] = []
    /// 제품 → 보고 있는 할 일 id
    @Published var focus: [String: String] = [:]
    @Published var error: String?
    /// 합치지 않은 분리 폴더 (옛 데몬이면 비어 있다)
    @Published var worktrees: [Worktree] = []
    private var views: [String: DaemonTerminal] = [:]

    private init() {
        // SwiftTerm 은 Shift+Enter 를 그냥 Enter 로 보낸다. xita 입력창은 Option+Enter(ESC CR)를 개행으로 받으므로 바꿔 보낸다
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 36, e.modifierFlags.contains(.shift), let t = e.window?.firstResponder as? DaemonTerminal {
                t.sendInput("\u{1b}\r")
                return nil
            }
            return e
        }
    }

    func refresh() async {
        let bridge = XitaBridge()
        switch await Task.detached(operation: { Result { try bridge.workRuns() } }).value {
        case let .success(r):
            runs = r
            error = nil
        case let .failure(e):
            error = "작업 터미널 목록을 읽지 못했습니다 — 데몬이 최신인지 확인하세요 (\(e))"
        }
        let list = await Task.detached(operation: { (try? bridge.worktrees()) ?? [] }).value
        if list != worktrees { worktrees = list }
    }

    /// 합치기·버리기. 실패하면 이유를 돌려준다
    func act(on w: Worktree, merge: Bool) async -> String? {
        let bridge = XitaBridge()
        let r = await Task.detached(operation: {
            Result { try merge ? bridge.mergeWorktree(w.id) : bridge.discardWorktree(w.id) }
        }).value
        await refresh()
        if case let .failure(e) = r { return "\(merge ? "합치지" : "버리지") 못했습니다 — \(e.localizedDescription)" }
        return nil
    }

    func run(for change: String) -> WorkRun? { runs.first { $0.change == change } }

    /// 막 시작한 실행을 그 제품의 '만드는 중'에서 보이게
    func show(_ run: WorkRun, product: String) {
        runs.removeAll { $0.change == run.change }
        runs.insert(run, at: 0)
        if views[run.id] == nil { views = views.filter { _, v in runs.contains { $0.id == v.runId } } }
        focus[product] = run.change
        WorkspaceStore.shared.modes[product] = .work
        NotificationCenter.default.post(name: .xitaNavigate, object: AppModel.Selection.product(product))
    }

    func terminal(for run: WorkRun) -> DaemonTerminal {
        if let v = views[run.id] { return v }
        let v = DaemonTerminal(runId: run.id)
        views[run.id] = v
        return v
    }

    func close(_ run: WorkRun) async {
        let bridge = XitaBridge()
        _ = await Task.detached { Result { try bridge.closeRun(run.id) } }.value
        views[run.id]?.stop()
        views[run.id] = nil
        await refresh()
    }
}

/// 데몬 PTY 에 붙은 터미널: 출력은 `/v1/runs/{id}/stream`(SSE, base64), 입력·크기는 POST
final class DaemonTerminal: TerminalView, TerminalViewDelegate {
    let runId: String
    private var reader: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private(set) var exited = false

    /* 터미널 종료 안내가 실패를 구분 (변경, 2026-11-18)
     * 변경 전 정책: 실행이 끝나면 정상이든 실패든 "[작업이 끝났습니다]" 만 찍었다.
     * 변경 후 정책: 데몬 exit 이벤트의 종료 코드·신호로 실패를 가려 "[작업이 실패했습니다 (코드 N)]" 로 찍는다.
     * 변경 이유: 터미널만 보는 소유자가 실패를 알아챌 수 없었다 (소유자 요청 2026-11-18, C1).
     * 영향 범위: 종료 안내 한 줄. payload 를 못 읽거나 옛 데몬이면 지금과 같은 문구. 웹도 같은 문구를 쓴다. */
    /// exit 이벤트 payload(`{"code":…,"signal":…}`)로 끝난 뜻을 알린다
    static func exitNotice(_ payload: String) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            return "[작업이 끝났습니다]"
        }
        // 멈춤 신호는 사람이 끝낸 것 — 실패와 갈라 알린다 (C2 결정 ⑤)
        if let signal = obj["signal"] as? Int {
            if [1, 2, 9, 15].contains(signal) { return "[작업이 중단되었습니다 (신호 \(signal))]" }
            return "[작업이 실패했습니다 (신호 \(signal))]"
        }
        if let code = obj["code"] as? Int, code != 0 { return "[작업이 실패했습니다 (코드 \(code))]" }
        return "[작업이 끝났습니다]"
    }

    init(runId: String) {
        self.runId = runId
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        terminalDelegate = self
        connect()
    }

    required init?(coder: NSCoder) { nil }

    func stop() {
        reader?.cancel()
        reader = nil
    }

    private func request(_ path: String) -> URLRequest {
        var req = URLRequest(url: XitaBridge.base.appendingPathComponent(path), timeoutInterval: 3600)
        if let t = XitaBridge.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return req
    }

    /// 붙을 때마다 데몬이 최근 출력부터 다시 보내므로 화면을 비우고 그린다. 끊기면 1초 뒤 다시 붙는다
    private func connect() {
        reader = Task { @MainActor [weak self] in
            // 데몬이 다시 뜨는 동안(실행을 이어 띄우기 전)은 404 가 잠깐 나온다. 20초 동안 계속 없을 때만 닫힌 것으로 본다
            var missing = 0
            while let self, !Task.isCancelled, !self.exited {
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: self.request("v1/runs/\(self.runId)/stream"))
                    if (resp as? HTTPURLResponse)?.statusCode == 404 {
                        missing += 1
                        if missing >= 20 {
                            self.feed(text: "\r\n[이 작업 터미널은 닫혔습니다]\r\n")
                            self.exited = true
                            return
                        }
                        try? await Task.sleep(for: .seconds(1))
                        continue
                    }
                    missing = 0
                    var event = "", first = true
                    for try await line in bytes.lines {
                        if line.hasPrefix("event:") {
                            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if event == "exit" {
                                self.exited = true
                                self.feed(text: "\r\n\(Self.exitNotice(payload))\r\n")
                                return
                            }
                            guard event == "data", let d = Data(base64Encoded: payload) else { continue }
                            if first {
                                self.getTerminal().resetToInitialState()
                                first = false
                            }
                            self.feed(byteArray: ArraySlice([UInt8](d)))
                        }
                    }
                } catch {}
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// 키 입력은 순서대로 하나씩 보낸다
    private func post(_ path: String, _ body: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = request(path)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let prev = sending
        sending = Task {
            await prev?.value
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    /* 입력 몰림 묶어 보내기
     * 변경 전 정책: 입력(키·SGR 마우스) 한 조각마다 POST 를 하나씩 순서대로 기다렸다 보냈다. 휠을 돌리면 한 번에 3~수십 개 이벤트가
     *   몰려 요청이 줄을 서서, 데몬 왕복이 조금만 밀려도 터미널이 입력·스크롤을 한참 뒤에 따라왔다.
     * 변경 후 정책: 12ms 안에 몰린 입력은 한 요청로 묶는다(순서 유지). 크기 변경(resize)은 바로 보낸다.
     * 변경 이유: '만드는 중' 터미널에서 휠 스크롤이 바로 반응하지 않는다 (소유자 2026-11-06).
     * 영향 범위: 작업 터미널 입력 전송 품질만. 데몬 API·터미널 그리기는 그대로. */
    private var inputBuffer = [UInt8]()
    private var inputFlush: Task<Void, Never>?

    func sendInput(_ txt: String) {
        inputBuffer.append(contentsOf: txt.utf8)
        guard inputFlush == nil else { return }
        inputFlush = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.flushInput() }
        }
    }

    private func flushInput() {
        inputFlush = nil
        guard !inputBuffer.isEmpty else { return }
        let text = String(decoding: inputBuffer, as: UTF8.self)
        inputBuffer.removeAll(keepingCapacity: true)
        post("v1/runs/\(runId)/input", ["data": text])
    }

    // ---- TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        sendInput(String(decoding: data, as: UTF8.self))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        /* 크기 변경 묶어 보내기 (새)
         * 변경 전 정책: 폭을 드래그하는 동안 프레임마다 resize POST 가 나가, 데몬→TUI 재그림이 초당 수십 번 폭주했다.
         *   그 사이 짝은 크기(좁은 rows)가 잠깐 적용되며 SwiftTerm 버퍼가 밀려, 리사이즈할 때마다 출력이 한 줄씩 아래로 내려왔다.
         * 변경 후 정책: 80ms 안에 몰린 크기 변경은 버리고 마지막 값만 보낸다 (드래그를 멈춘 뒤 한 번).
         * 변경 이유: 채팅 오른쪽 터미널 폭을 줄였다 늘리면 출력 위치가 점점 내려온다 (소유자 2026-11-11).
         * 영향 범위: 작업 터미널 크기 전송 시점만. 최종 크기는 그대로 반영된다. */
        pendingSize = (newCols, newRows)
        guard resizeFlush == nil else { return }
        resizeFlush = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.flushResize() }
        }
    }

    private var pendingSize: (Int, Int)?
    private var resizeFlush: Task<Void, Never>?

    private func flushResize() {
        resizeFlush = nil
        guard let (c, r) = pendingSize else { return }
        pendingSize = nil
        post("v1/runs/\(runId)/resize", ["cols": c, "rows": r])
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        guard let s = String(data: content, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func clipboardRead(source: TerminalView) -> Data? {
        NSPasteboard.general.string(forType: .string)?.data(using: .utf8)
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let u = URL(string: link) { NSWorkspace.shared.open(u) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func bell(source: TerminalView) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

// ---- 작업 시작 창 --------------------------------------------------------------------

/// 작업 시작 전에 모델·effort·추가 지침을 고른다 (실행 명령이 xita 일 때만 쓰인다)
/// (2026-12-09) 할 일 자동정리는 이 시트 없이 바로 돈다 — 정리용 제목·안내·단추 이름 인자는 뺐다
struct StartWorkSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let change: AppModel.Item
    let start: (AppModel.RunChoice, String) -> Void
    /// 이미 다른 칸에서 지시를 받는 흐름(할 일 상세 '저장소로 보내기')에서는 추가 지침 칸을 감춘다
    var showInstruction: Bool = true

    @State private var providers = ProviderList()
    @State private var selection = ""
    @State private var effort = ""
    @State private var instruction = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("작업 시작").font(.title3.weight(.semibold))
                Text(change.name).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            let cmd = model.effectiveAgentCmd() ?? "xita"
            if (cmd.split(separator: " ").first.map(String.init).map { ($0 as NSString).lastPathComponent } ?? cmd) != "xita" {
                Text("실행 명령이 '\(cmd)' 라서 모델·effort 는 그 에이전트 설정을 따릅니다 (설정 › 에이전트에게 맡기기).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("모델").foregroundStyle(.secondary)
                    // 공용 선택기 (2026-12-24) — 메뉴는 공용, 라벨 폭 제한은 이 시트 그대로
                    ModelMenu(selection: $selection, groups: providers.modelGroups, defaultLabel: "기본 모델 (\(defaultModel))") { _ in
                        /* 긴 모델 이름이 시트 폭을 밀지 않게 (변경, 2026-11-30)
                         * 변경 전 정책: 라벨이 `.lineLimit(1)` + `.fixedSize()` 라 이상적인 폭을 그대로 요구했다.
                         *   긴 provider/model id 에서 모델 칸이 시트 오른쪽 여백까지 늘어나 테두리·화살표가 잘렸다
                         *   (실측: 포커스 링이 시트 밖 103px, 오른쪽 여백 10pt 안에 내용 508픽셀 침범).
                         * 변경 후 정책: 라벨 폭을 시트 안에서 제한하고 가운데를 … 처리한다(앞 provider 와 뒤 모델명이 보이게).
                         * 변경 이유: 할 일에서 열리는 모달(시트) 요소가 경계 밖으로 삐져나옴 (소유자 2026-11-30).
                         * 영향 범위: 작업 시작 시트의 모델 칸 표시만. 고르는 값·동작은 그대로. */
                        Text(selection.isEmpty ? "기본 모델 (\(defaultModel))" : selection)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 280, alignment: .leading)
                    }
                }
                GridRow {
                    Text("Effort").foregroundStyle(.secondary)
                    EffortMenu(selection: $effort)
                        .fixedSize()
                }
                if showInstruction {
                    GridRow(alignment: .top) {
                        Text("추가 지침").foregroundStyle(.secondary)
                        TextField("이번 작업에서 특별히 지킬 것 (선택)", text: $instruction)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            Text("xita 가 이 할 일을 만드는 중으로 옮기고 일을 시작합니다. 제품 화면 '만드는 중'에서 터미널을 보고 바로 말할 수 있습니다. 지원하지 않는 effort 는 한 단계씩 낮춰 씁니다.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("시작") {
                    let parts = selection.split(separator: "/", maxSplits: 1).map(String.init)
                    start(AppModel.RunChoice(provider: parts.first ?? "", model: parts.count > 1 ? parts[1] : "", effort: effort),
                          instruction)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            let bridge = XitaBridge()
            if case let .success(p) = await Task.detached(operation: { Result { try bridge.providers() } }).value {
                providers = p
            }
        }
    }

    private var defaultModel: String {
        guard let p = providers.default?.provider, !p.isEmpty else { return "설정 없음" }
        return "\(p)/\(providers.default?.model ?? "")"
    }
}

// ---- 만드는 중 화면 ------------------------------------------------------------------

/// 제품의 만드는 중 할 일과 작업 터미널
struct ProductWorkPane: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = RunStore.shared
    let product: AppModel.Item
    @State private var starting: AppModel.Item?
    @AppStorage("xita.work.listWidth") private var listWidth = 260.0

    var body: some View {
        let doing = model.changes(for: product.id).filter { ["BUILD", "REVIEW", "SHIP_READY"].contains($0.status) }
        let withRun = store.runs.filter { $0.product == product.id }
        // 실행이 있는 할 일 + 만드는 중 할 일 (실행이 남아 있으면 상태가 바뀌어도 보인다)
        let ids = withRun.map(\.change) + doing.map(\.id).filter { id in !withRun.contains { $0.change == id } }
        let focus = store.focus[product.id] ?? ids.first
        // 분할 보기(HSplitView)는 레이아웃 갱신 중 예외로 앱을 죽일 수 있어 가로 배치로 둔다 (채팅 화면과 같은 이유)
        HStack(spacing: 0) {
            List(selection: Binding(get: { focus }, set: { store.focus[product.id] = $0 })) {
                ForEach(ids, id: \.self) { id in
                    row(id).tag(id)
                }
            }
            .frame(width: listWidth)
            ResizeHandle(width: $listWidth, range: 200...420, fromLeft: true)
            Group {
                if let id = focus, let run = store.run(for: id) {
                    terminal(run)
                } else if let id = focus, let c = model.items.first(where: { $0.id == id }) {
                    VStack(spacing: 12) {
                        Image(systemName: "terminal").font(.system(size: 28)).foregroundStyle(.tertiary)
                        Text("이 할 일에 열린 작업 터미널이 없습니다").font(.callout).foregroundStyle(.secondary)
                        Button { starting = c } label: { Label("작업 시작", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "moon.zzz").font(.system(size: 28)).foregroundStyle(.tertiary)
                        Text("만드는 중인 할 일이 없습니다 — 할 일에서 '작업 시작'을 누르면 여기서 진행을 봅니다")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .top) {
            if let e = store.error { ErrorBanner(text: e).padding() }
        }
        .task {
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .sheet(item: $starting) { c in
            StartWorkSheet(change: c) { choice, instruction in
                do { try model.startWork(c, choice: choice, instruction: instruction) } catch { model.lastError = AppModel.runLimitNote(error) ?? "작업을 시작하지 못했습니다 — \(error)" }
            }
        }
    }

    private func row(_ id: String) -> some View {
        let c = model.items.first { $0.id == id }
        let run = store.run(for: id)
        return HStack(spacing: 8) {
            Image(systemName: run == nil ? "circle.dashed" : run!.running ? "terminal.fill" : run!.failed ? "xmark.octagon" : run!.interrupted ? "stop.circle" : "checkmark.circle")
                .foregroundStyle(run?.running == true ? Color.accentColor : run?.failed == true ? .red : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(c?.name ?? id).lineLimit(1)
                Text([c.map { XUI.termStatus($0.status) }, run.map { $0.running ? ($0.resumed == true ? "이어서 실행 중" : "실행 중") : $0.endLabel }, run?.model.flatMap { $0.isEmpty ? nil : $0 }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func terminal(_ run: WorkRun) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: run.running ? "circle.fill" : run.failed ? "xmark.octagon" : "stop.circle").font(.caption2)
                    .foregroundStyle(run.running ? .green : run.failed ? .red : .secondary)
                Text([run.agent == "xita" ? nil : run.agent, run.provider.flatMap { $0.isEmpty ? nil : "\($0)/\(run.model ?? "")" },
                      run.effort.flatMap { $0.isEmpty ? nil : "effort \($0)" }, run.cwd]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                if !run.running, let c = model.items.first(where: { $0.id == run.change }) {
                    Button { starting = c } label: { Label("다시 시작", systemImage: "arrow.clockwise") }
                        .controlSize(.small)
                }
                Button(role: .destructive) { Task { await store.close(run) } } label: {
                    Label(run.running ? "끝내기" : "닫기", systemImage: "xmark")
                }
                .controlSize(.small)
                .help(run.running ? "작업을 멈추고 터미널을 닫습니다" : "목록에서 닫습니다")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            TerminalHost(view: store.terminal(for: run)).id(run.id)
        }
    }
}

// ---- 합칠 작업 ----------------------------------------------------------------------

/* 합칠 작업 (새, 2026-12-28)
 * 변경 전 정책: 같은 저장소에서 작업이 돌면 새 작업은 시작하지 못했다.
 * 변경 후 정책: 겹치면 데몬이 분리 폴더에서 시작한다. 그 변경을 원래 브랜치에 넣는 '합치기'와 '버리기'를 작업 보드 위에 둔다.
 *   합치기는 데몬이 뒤에서 커밋·검증까지 하고, 멈추면 이유가 줄에 남는다. 둘 다 확인받는다.
 * 변경 이유: 합치기는 사람이 누를 때만 한다 (사용자 결정 2026-12-28).
 * 영향 범위: 작업 보드 위의 묶음 하나. 분리 폴더가 없으면 보이지 않는다. xita 웹 작업 보드와 같은 문구를 쓴다. */
struct WorktreesCard: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = RunStore.shared
    /// 비면 모든 제품
    let product: String
    @State private var merging: Worktree?
    @State private var discarding: Worktree?

    var body: some View {
        let list = store.worktrees.filter { product.isEmpty || $0.product == product }
        if !list.isEmpty {
            XCard("합칠 작업 \(list.count)") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("분리 폴더에서 한 일은 합쳐야 원래 폴더에 들어갑니다").font(.caption).foregroundStyle(.secondary)
                    ForEach(list) { w in row(w) }
                }
            }
            .confirmationDialog(
                merging.map { "'\($0.name)' 을 \($0.into) 에 합칠까요?" } ?? "",
                isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }),
                titleVisibility: .visible, presenting: merging
            ) { w in
                Button("합치기") { act(w, merge: true) }
                Button("취소", role: .cancel) {}
            } message: { _ in
                Text("커밋하지 않은 변경은 함께 커밋하고, 검증이 통과하면 올립니다.")
            }
            .confirmationDialog(
                discarding.map { "'\($0.name)' 의 분리 폴더를 버릴까요?" } ?? "",
                isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                titleVisibility: .visible, presenting: discarding
            ) { w in
                Button("버리기", role: .destructive) { act(w, merge: false) }
                Button("취소", role: .cancel) {}
            } message: { _ in
                Text("합치지 않은 변경과 커밋이 모두 사라집니다.")
            }
        }
    }

    private func row(_ w: Worktree) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(w.name).font(.callout.weight(.medium)).lineLimit(1)
                Text([w.product.map { model.item("products", $0)?.name ?? $0 }, w.stateLabel, "\(w.branch) → \(w.into)"]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let e = w.error, !e.isEmpty {
                    Text("합치지 못했습니다: \(e)").font(.caption).foregroundStyle(.red)
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true).help(e)
                }
            }
            Spacer(minLength: 8)
            if w.merging == true { ProgressView().controlSize(.small) }
            Button("합치기") { merging = w }
                .buttonStyle(.borderedProminent).controlSize(.small).disabled(w.busy || w.empty)
            Button("버리기", role: .destructive) { discarding = w }
                .controlSize(.small).disabled(w.busy)
        }
    }

    private func act(_ w: Worktree, merge: Bool) {
        Task {
            if let e = await store.act(on: w, merge: merge) { model.lastError = e }
        }
    }
}

// ---- 작업 보드 ----------------------------------------------------------------------

/* 작업 보드 (새)
 * 변경 전 정책: 진행 중인 작업은 할 일 목록(상태별 묶음)과 제품마다의 '진행 중' 카드에 흩어져 있었고,
 *   에이전트가 지금 돌고 있는지 한눈에 볼 곳이 없었다.
 * 변경 후 정책: 사이드바 '작업 보드' — 모든 제품의 할 일을 다음 · 만드는 중 · 리뷰 · 출시 직전 열로 놓고,
 *   카드마다 제품·작업 터미널 상태(실행 중/끝남, 모델)를 보인다. 터미널이 있으면 누르면 그 제품 '만드는 중'으로, 없으면 할 일 화면으로 간다.
 *   다음·만드는 중 카드에서 바로 '작업 시작'(모델·effort 고르기)을 할 수 있다.
 * 변경 이유: 작업 중인 내역을 한눈에 확인할 보드가 없다는 요청 (소유자 2026-11-02).
 * 영향 범위: 새 화면. 데이터는 workspace 할 일과 데몬 `/v1/runs`. */
struct WorkBoardView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = RunStore.shared
    @Binding var selection: AppModel.Selection?
    @AppStorage("xita.board.product") private var productFilter = ""
    /* 에이전트 기록도 볼지 — 할 일 화면 토글과 같은 열쇠 (2026-11-28, 사람 큐 규칙) */
    @AppStorage("xita.tasks.showAgent") private var showAgent = false
    @State private var starting: AppModel.Item?
    /// 우클릭 삭제를 확인받는 중인 할 일
    @State private var deleting: AppModel.Item?

    private let columns: [(String, String, SwiftUI.Color)] = [
        ("PLAN", "다음", .purple), ("BUILD", "만드는 중", .blue), ("REVIEW", "리뷰", .orange), ("SHIP_READY", "출시 직전", .green),
    ]

    private var tasks: [AppModel.Item] {
        model.items.filter { $0.type == "changes" && (productFilter.isEmpty || $0.product == productFilter) && (showAgent || !model.isAgentRecord($0)) }
    }

    var body: some View {
        let running = store.runs.filter(\.running)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("작업 보드").font(.title2.weight(.semibold))
                    Text("에이전트 실행 중 \(running.count) · 만드는 중 \(tasks.filter { $0.status == "BUILD" }.count) · 리뷰 \(tasks.filter { $0.status == "REVIEW" }.count)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $productFilter) {
                    Text("모든 제품").tag("")
                    ForEach(model.products) { p in Text(p.name).tag(p.id) }
                }
                .labelsHidden()
                .frame(width: 200)
            }
            if let e = store.error { ErrorBanner(text: e) }
            WorktreesCard(product: productFilter)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: XUI.gap) {
                    ForEach(columns, id: \.0) { status, title, color in
                        column(status: status, title: title, color: color)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .padding(XUI.pad)
        .task {
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .sheet(item: $starting) { c in
            StartWorkSheet(change: c) { choice, instruction in
                do { try model.startWork(c, choice: choice, instruction: instruction) } catch { model.lastError = AppModel.runLimitNote(error) ?? "작업을 시작하지 못했습니다 — \(error)" }
            }
        }
        .confirmationDialog(
            deleting.map { "'\($0.name)' 할 일을 삭제할까요?" } ?? "할 일을 삭제할까요?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible, presenting: deleting
        ) { c in
            Button("삭제", role: .destructive) { delete(c) }
            Button("취소", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("되돌릴 수 없습니다.")
        }
    }

    private func column(status: String, title: String, color: SwiftUI.Color) -> some View {
        let rows = tasks.filter { $0.status == status }
            .sorted { a, b in
                let ra = store.run(for: a.id)?.running == true, rb = store.run(for: b.id)?.running == true
                if ra != rb { return ra }
                return (a.updatedAt ?? .distantPast) > (b.updatedAt ?? .distantPast)
            }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title).font(.headline)
                Text("\(rows.count)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    if rows.isEmpty {
                        Text("없음").font(.callout).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.vertical, 20)
                    }
                    ForEach(rows) { c in card(c, status: status) }
                }
            }
        }
        .frame(width: 280)
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }

    private func card(_ c: AppModel.Item, status: String) -> some View {
        let run = store.run(for: c.id)
        let product = model.item("products", c.product)?.name ?? c.product
        return Button { open(c, run: run) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(c.name).font(.callout.weight(.medium)).lineLimit(3).multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(product).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    // 실행이 남긴 확인 필요 — 실패·끝나지 않음·재시도 소진 (C2)
                    if let attention = XUI.runAttention(c.fields["run_attention"]) {
                        Label(attention, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(c.fields["run_attention"] == "failed" ? SwiftUI.Color.red : SwiftUI.Color.orange)
                    }
                    if run?.split == true {
                        Text("분리 폴더").font(.caption2).foregroundStyle(.secondary)
                            .help("다른 작업이 폴더를 쓰고 있어 따로 만든 폴더에서 합니다. 끝나면 위에서 합칩니다")
                    }
                    if let run {
                        Label(run.running ? "실행 중" : run.endLabel, systemImage: run.running ? "terminal.fill" : run.failed ? "xmark.octagon" : run.interrupted ? "stop.circle" : "terminal")
                            .font(.caption2)
                            .foregroundStyle(run.running ? SwiftUI.Color.accentColor : run.failed ? SwiftUI.Color.red : .secondary)
                    }
                }
                if let run, let m = run.model, !m.isEmpty {
                    Text([m, run.effort.flatMap { $0.isEmpty ? nil : "effort \($0)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                if let m = XUI.modifiedLabel(c.updatedISO) {
                    Text(m).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                        .help(XUI.stamp(c.updatedISO).map { "마지막 수정 \($0)" } ?? "")
                }
                if run?.running != true, ["PLAN", "BUILD"].contains(status) {
                    Button { starting = c } label: { Label("작업 시작", systemImage: "play.fill").font(.caption) }
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(run?.running == true ? SwiftUI.Color.accentColor.opacity(0.6) : SwiftUI.Color.secondary.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("열기") { open(c, run: run) }
            if run?.running != true, ["PLAN", "BUILD"].contains(status) {
                Button("작업 시작…") { starting = c }
            }
            Divider()
            Button("삭제…", role: .destructive) { deleting = c }
        }
    }

    /* 작업 보드 우클릭 삭제 (새, 2026-11-19)
     * 변경 전 정책: 작업 보드 카드는 누르면 이동만 되고, 지우려면 할 일 화면으로 가야 했다.
     * 변경 후 정책: 카드 우클릭에 열기·작업 시작·삭제…를 두고, 확인을 받은 뒤 기존 delete op 로 지운다(할 일 목록과 같은 경로).
     * 변경 이유: 작업보드·보고함·메모함·문서에서 우클릭 삭제를 원함 (사용자 처리메모 4, 2026-11-19).
     * 영향 범위: 그 할 일 문서 하나. 되돌리기가 없어 확인 창을 띄운다. */
    private func delete(_ c: AppModel.Item) {
        deleting = nil
        do {
            try model.deleteChange(id: c.id)
            model.notice = AppModel.Notice(text: "'\(c.name)' 할 일을 삭제했습니다", target: nil)
        } catch {
            model.lastError = "삭제하지 못했습니다 — \(error)"
        }
    }

    private func open(_ c: AppModel.Item, run: WorkRun?) {
        guard run != nil else {
            selection = .change(c.id)
            return
        }
        store.focus[c.product] = c.id
        WorkspaceStore.shared.modes[c.product] = .work
        selection = .product(c.product)
    }
}
