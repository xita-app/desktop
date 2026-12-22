import SwiftUI
import AppKit
import XitaCoreBridge

/* 기획 위저드 (새, 2026-11-13)
 * 변경 전 정책: 기획 위저드는 xita 웹(#/plan)에만 있었다 — 앱 사이드바에는 메뉴가 없었다.
 * 변경 후 정책: 앱에도 '기획' 메뉴를 단다. 목록(새 기획·진행 상태)과 위저드(단계별 대화·기획서 미리보기·확정/중단)를
 *   웹과 같은 데몬 API(`/v1/plans`)로 쓴다. 확정하면 제품·마일스톤·할 일이 생기는 것도 같다.
 * 변경 이유: 사이드바에 기획 메뉴가 웹에는 있는데 앱에는 없다 (소유자 2026-11-13).
 * 영향 범위: 앱 사이드바·기획 화면 추가만. 데몬 API·웹 기획은 그대로. */

/// 기획 목록 — 새 기획(아이디어 한 줄) + 진행 중/끝난 기획 목록
struct PlanningListView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @State private var idea = ""
    @State private var starting = false
    @State private var rows: [[String: Any]] = []
    /// 목록을 못 읽었을 때의 까닭 (있으면 '다시 읽기'를 보인다)
    @State private var loadError: String?
    /// 시작 때 고를 모델·추론 (작업 시작 창과 같은 패턴). 비면 데몬 자동 선택.
    @State private var providers = ProviderList()
    @State private var modelSel = ""
    @State private var effort = ""
    /* 가이드·에셋·작업 폴더 (새, 2026-12-21)
     * 변경 전 정책: 새 기획은 아이디어·모델·추론으로만 시작했다 — 가이드를 쓰려면 매번 첨부해야 했고 작업 폴더를 정하는 칸이 없었다.
     * 변경 후 정책: 문서 화면에서 올려 둔 가이드·에셋을 메뉴에서 고르고 작업 폴더를 적는다(직접 쓰기 또는 폴더 고르기).
     *   가이드는 그 기획의 모든 단계 AI 호출에, 에셋 그림도 매 단계에 실려 간다. 확정하면 작업 폴더가 제품의 저장소 폴더로 등록된다.
     * 변경 이유: 반복되는 지침을 매번 첨부하지 않게 (소유자 2026-12-21).
     * 영향 범위: 새 기획 카드와 `start()`. 데몬 API 는 웹과 같다. */
    @State private var guides: [LibraryEntry] = []
    @State private var assets: [LibraryEntry] = []
    @State private var pickedGuides: Set<String> = []
    @State private var pickedAssets: Set<String> = []
    @State private var workdir = ""

    static let efforts = ["none", "low", "medium", "high", "xhigh", "max", "ultra"]

    private var defaultModel: String {
        guard let p = providers.default?.provider, !p.isEmpty else { return "설정 없음" }
        return "\(p)/\(providers.default?.model ?? "")"
    }

    var body: some View {
        XPage(title: "기획", subtitle: "아이디어 한 줄로 시작해 단계별로 기획을 완성합니다. 확정하면 제품·마일스톤·할 일이 만들어집니다.") {
            XCard("새 기획") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("예: 버스 도착 시간을 위젯으로 알려 주는 앱", text: $idea, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Text("모델").foregroundStyle(.secondary)
                            Menu {
                                Button("기본 모델 (\(defaultModel))") { modelSel = "" }
                                Divider()
                                ForEach(providers.providers.filter { !($0.models ?? []).isEmpty }) { p in
                                    Menu(p.key == "missing" ? "\(p.id) (키 없음)" : p.id) {
                                        ForEach(p.models ?? [], id: \.self) { m in
                                            Button { modelSel = "\(p.id)/\(m)" } label: {
                                                if modelSel == "\(p.id)/\(m)" { Label(m, systemImage: "checkmark") } else { Text(m) }
                                            }
                                        }
                                    }
                                }
                            } label: { Text(modelSel.isEmpty ? "기본 모델 (\(defaultModel))" : modelSel).lineLimit(1) }
                            .fixedSize()
                        }
                        GridRow {
                            Text("추론").foregroundStyle(.secondary)
                            Picker("", selection: $effort) {
                                Text("기본").tag("")
                                ForEach(Self.efforts, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        GridRow {
                            Text("가이드").foregroundStyle(.secondary)
                            libraryMenu(items: guides, picked: $pickedGuides)
                        }
                        GridRow {
                            Text("에셋").foregroundStyle(.secondary)
                            libraryMenu(items: assets, picked: $pickedAssets)
                        }
                        GridRow(alignment: .firstTextBaseline) {
                            Text("작업 폴더").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    TextField("~/workspace/my-app (선택)", text: $workdir)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(minWidth: 260)
                                        .onSubmit { start() }
                                    Button("고르기…") { pickFolder() }.controlSize(.small)
                                }
                                Text("확정하면 이 폴더를 만들고(없을 때) 제품의 저장소 폴더로 등록합니다. 비워 두면 제품만 만듭니다.")
                                    .font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    HStack {
                        if starting { ProgressView().controlSize(.small) }
                        Spacer()
                        Button(starting ? "AI가 첫 질문을 준비 중…" : "기획 시작") { start() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || starting)
                    }
                }
            }
            if let loadError {
                HStack {
                    Text(loadError).font(.callout).foregroundStyle(.orange)
                    Spacer()
                    Button("다시 읽기") { Task { await load() } }.controlSize(.small)
                }
                .padding(XUI.pad)
                .xCardSurface()
            } else if rows.isEmpty {
                XEmpty("아직 기획이 없습니다", icon: "lightbulb")
                    .padding(XUI.pad)
                    .xCardSurface()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, p in
                        if i > 0 { XRowDivider() }
                        Button {
                            selection = .plan(p["id"] as? String ?? "")
                        } label: {
                            HStack(spacing: 10) {
                                Text(p["name"] as? String ?? "")
                                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                if let s = p["status"] as? String { XUI.statusChip(s) }
                                Text("\((p["stage"] as? Int ?? 0) + 1)/\(p["stages"] as? Int ?? 0) \(p["stage_title"] as? String ?? "")")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(XUI.modified(p["updated_at"] as? String) ?? "")
                                    .font(.caption2).foregroundStyle(.tertiary)
                                    .help(XUI.stamp(p["updated_at"] as? String).map { "마지막 수정 \($0)" } ?? "")
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, XUI.pad).padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .xCardSurface()
            }
        }
        .task { await load(); await loadProviders(); await loadLibrary() }
    }

    /* 보관소에서 여러 개 고르는 메뉴 (2026-12-21) — 누른 것에 체크, 제목에 고른 개수. 올린 것이 없으면 안내 문구만 보인다 */
    private func libraryMenu(items: [LibraryEntry], picked: Binding<Set<String>>) -> some View {
        Menu {
            if items.isEmpty {
                Text("올린 것이 없습니다 — 문서 화면에서 올려 주세요")
            }
            ForEach(items) { item in
                let on = picked.wrappedValue.contains(item.id)
                Button {
                    if on { picked.wrappedValue.remove(item.id) } else { picked.wrappedValue.insert(item.id) }
                } label: {
                    if on { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                }
            }
        } label: {
            Text(picked.wrappedValue.isEmpty ? "없음" : "\(picked.wrappedValue.count)개").lineLimit(1)
        }
        .fixedSize()
        .help("기획 내내 함께 쓸 것 — 문서 화면에서 올려 둔 목록")
        .disabled(items.isEmpty)
    }

    /// 작업 폴더 고르기 — 폴더만 고를 수 있는 열기 창
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "고르기"
        if panel.runModal() == .OK, let url = panel.url { workdir = url.path }
    }

    private func loadLibrary() async {
        let bridge = XitaBridge()
        let r = await Task.detached { Result { (try bridge.portfolioGuides(), try bridge.portfolioAssets()) } }.value
        if case let .success(lists) = r {
            guides = lists.0
            assets = lists.1
        }
    }

    private func load() async {
        let r = await Task.detached { Result { try XitaBridge().planList() } }.value
        switch r {
        case .success(let list):
            rows = list
            loadError = nil
        case .failure(let e):
            loadError = "기획 목록을 읽지 못했습니다 — \(e.localizedDescription)"
        }
    }

    private func start() {
        starting = true
        let text = idea
        let parts = modelSel.split(separator: "/", maxSplits: 1).map(String.init)
        let prov = parts.first ?? ""
        let mod = parts.count > 1 ? parts[1] : ""
        let eff = effort
        let g = pickedGuides.sorted()
        let a = pickedAssets.sorted()
        let dir = workdir.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { starting = false }
            do {
                let id = try await Task.detached { () throws -> String in
                    try XitaBridge().startPlan(idea: text, provider: prov, model: mod, effort: eff, guides: g, assets: a, workdir: dir)
                }.value
                idea = ""
                workdir = ""
                pickedGuides = []
                pickedAssets = []
                selection = .plan(id)
            } catch { model.lastError = "기획을 시작하지 못했습니다 — \(error.localizedDescription)" }
        }
    }

    private func loadProviders() async {
        if case let .success(p) = await Task.detached(operation: { Result { try XitaBridge().providers() } }).value {
            providers = p
        }
    }
}

/* 기획 하나 — 단계별 대화로 기획서를 완성하고 확정한다
 * (보완, 2026-11-13 오늘 작업 검토 — 웹과 같게)
 * 변경 전 정책: 확정·중단을 묻지 않고 바로 보냈고, 확정 뒤 제품 목록을 다시 읽지 않았다. 읽기 실패는 삼켜 끝없이 읽는 중으로
 *   남았고, 보내기는 데몬에 보내기 전에 입력을 비워 실패하면 쓴 글을 잃었다. 응답 중에도 보기 답안 단추가 눌렸다.
 * 변경 후 정책: 확정·중단은 확인을 받는다(웹과 같은 문구). 확정하면 제품 목록을 다시 읽고 '만든 제품 보기'로 갈 수 있다.
 *   읽기 실패는 까닭과 '다시 읽기'를 보인다. 입력은 보낸 게 받아들여진 뒤에 비운다. 응답 중·확정 뒤에는 보기 단추를 막는다.
 * 변경 이유: 웹 기획 화면과 동작을 맞추고 실수·유실을 막는다 (소유자 2026-11-13 검토 요청).
 * 영향 범위: 앱 기획 화면만. 데몬 API·웹은 그대로. */
struct PlanningDetailView: View {
    @EnvironmentObject private var model: AppModel
    let id: String
    @Binding var selection: AppModel.Selection?
    @State private var v: [String: Any]?
    @State private var message = ""
    @State private var busy = false
    /// 기획을 못 읽었을 때의 까닭
    @State private var loadError: String?
    /// 확인을 기다리는 명령 (확정·중단)
    @State private var asking: Ask?
    /// 진행 중 모델·추론 변경 피커용 provider 목록 (2026-11-27)
    @State private var providers = ProviderList()
    /// 확정 때 제품이 들어갈 그룹(포트폴리오) 선택 (2026-11-27) — 빈 값 = 기타
    @State private var confirmPortfolio = ""
    @State private var newPortfolioName = ""
    @State private var showingNewPortfolio = false
    /* 작업 폴더·가이드·에셋 (새, 2026-12-21)
     * 변경 전 정책: 기획 상세에는 작업 폴더를 정하거나 고른 가이드를 볼 자리가 없었다.
     * 변경 후 정책: 작성 중에는 제목 오른쪽 동작 줄에 작업 폴더 칸이 있다 — Enter 로 저장하고(`/setup`) 확정에도 그 값이 들어간다.
     *   고른 가이드·에셋 이름을 제목 아래 보인다. 확정 뒤 작업 폴더가 있으면 '채팅 시작'으로 그 폴더의 제품 채팅을 바로 연다.
     * 변경 이유: 확정한 뒤 그 작업 폴더에서 바로 채팅을 시작하게 (소유자 2026-12-21).
     * 영향 범위: 기획 상세 화면의 동작 줄·확정 요청 본문만. */
    @State private var workdir = ""
    /// 칸에 쓴 값이 아직 저장 전이다 — 다시 읽을 때 덮어쓰지 않는다
    @State private var workdirDirty = false
    @State private var libGuides: [LibraryEntry] = []
    @State private var libAssets: [LibraryEntry] = []

    /* 기존 포트폴리오 그룹 이름 (보관됨 제외) */
    private var portfolioNames: [String] {
        PortfolioLogic.groups(model.portfolioCards).map(\.name)
            .filter { $0 != PortfolioLogic.archivedGroup && $0 != PortfolioLogic.otherGroup }
    }

    enum Ask: String, Identifiable {
        case confirm, abandon
        var id: String { rawValue }
    }

    private var plan: [String: Any] { v?["plan"] as? [String: Any] ?? [:] }
    private var stages: [[String: Any]] { v?["stages"] as? [[String: Any]] ?? [] }
    private var drafting: Bool { plan["status"] as? String == "drafting" }
    private var stageIndex: Int { plan["stage"] as? Int ?? 0 }
    private var problems: [String] { v?["problems"] as? [String] ?? [] }
    private var gaps: [String] { v?["gaps"] as? [String] ?? [] }

    private var workdirSaved: String { plan["workdir"] as? String ?? "" }

    /// 고른 가이드·에셋 이름 — "가이드: … · 에셋: …". 고른 것이 없으면 빈 문자열
    private var libraryLine: String {
        let names = { (ids: [String], items: [LibraryEntry]) in
            ids.map { id in items.first { $0.id == id }?.name ?? id }
        }
        let g = names(plan["guides"] as? [String] ?? [], libGuides)
        let a = names(plan["assets"] as? [String] ?? [], libAssets)
        return [g.isEmpty ? "" : "가이드: \(g.joined(separator: ", "))", a.isEmpty ? "" : "에셋: \(a.joined(separator: ", "))"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /* 현재 진행 모델 (새, 2026-11-27) — 고른 모델이 있으면 그것, 없으면 마지막 답의 실제 모델. 웹과 같은 규칙. */
    private var curModel: String {
        if let prov = plan["provider"] as? String, !prov.isEmpty {
            if let m = plan["model"] as? String, !m.isEmpty { return "\(prov)/\(m)" }
            return prov
        }
        let msgs = plan["messages"] as? [[String: Any]] ?? []
        if let src = msgs.last(where: { ($0["role"] as? String) == "assistant" && ($0["source"] as? String ?? "") != "rule" })?["source"] as? String, !src.isEmpty {
            return src
        }
        return "자동 선택"
    }
    private var curEffort: String { plan["effort"] as? String ?? "" }

    private var stageMessages: [[String: Any]] {
        let key = stages.indices.contains(stageIndex) ? stages[stageIndex]["key"] as? String ?? "" : ""
        return (plan["messages"] as? [[String: Any]] ?? []).filter { ($0["stage"] as? String ?? "") == key }
    }

    var body: some View {
        /* 기획 화면 배치 (변경, 2026-11-16) — 카드·입력창 디테일 정리
         * 변경 전 정책: '만든 제품 보기' 링크가 단계 탭 위에 홀로 떴고, '확정' 단추는 기획서 카드 본문 안,
         *   '중단'은 카드 맨밑에 홀로 있었다. 대화 목록은 높이 제한이 없어 길어지면 페이지째 밀려 입력창이 화면 밖으로 갔다.
         * 변경 후 정책: 만든 제품 보기·중단은 페이지 제목 오른쪽 동작 줄로, 확정은 기획서 제목 줄 오른쪽으로 옮긴다(웹과 같은 배치).
         *   대화 목록은 높이를 420 으로 묶어 기획서(480) 카드와 균형을 맞춘다.
         * 변경 이유: 기획 메뉴의 카드·입력창 패딩·배치가 어색하다 (소유자 2026-11-16).
         * 영향 범위: 앱 기획 화면 배치만. 단추 동작·데몬 API 는 그대로. */
        XPage(title: v?["name"] as? String ?? "기획", subtitle: XUI.termStatus(plan["status"] as? String ?? ""),
              actions: {
            if let product = plan["product"] as? String, !product.isEmpty {
                Button("만든 제품 보기") { selection = .product(product) }
                    .buttonStyle(.link)
                // 작업 폴더가 등록된 제품은 그 폴더의 채팅으로 곧장 간다 (사이드바 활동 세션과 같은 진입)
                if !workdirSaved.isEmpty {
                    Button("채팅 시작") { openChat(product) }
                        .buttonStyle(.link)
                }
            }
            if drafting {
                /* 진행 중 모델·추론 표시 + 변경 (새, 2026-11-27) — 다음 답부터 적용. 웹과 동일. */
                Menu {
                    Button("자동 선택") { setModel(prov: "", mod: "") }
                    Divider()
                    ForEach(providers.providers.filter { !($0.models ?? []).isEmpty }) { p in
                        Menu(p.key == "missing" ? "\(p.id) (키 없음)" : p.id) {
                            ForEach(p.models ?? [], id: \.self) { m in
                                Button { setModel(prov: p.id, mod: m) } label: {
                                    if curModel == "\(p.id)/\(m)" { Label(m, systemImage: "checkmark") } else { Text(m) }
                                }
                            }
                        }
                    }
                } label: { Text("모델 \(curModel)").lineLimit(1) }
                .fixedSize()
                Menu {
                    Button("기본") { setEffort("") }
                    ForEach(["none", "low", "medium", "high", "xhigh", "max", "ultra"], id: \.self) { e in
                        Button { setEffort(e) } label: {
                            if curEffort == e { Label(e, systemImage: "checkmark") } else { Text(e) }
                        }
                    }
                } label: { Text(curEffort.isEmpty ? "추론 기본" : "추론 \(curEffort)") }
                .fixedSize()
                /* 확정 때 제품이 들어갈 그룹 선택 (새, 2026-11-27) — 기본 기타, 기존 그룹·새 그룹 */
                Menu {
                    Button { confirmPortfolio = "" } label: {
                        if confirmPortfolio.isEmpty { Label("기타", systemImage: "checkmark") } else { Text("기타") }
                    }
                    ForEach(portfolioNames, id: \.self) { g in
                        Button { confirmPortfolio = g } label: {
                            if confirmPortfolio == g { Label(g, systemImage: "checkmark") } else { Text(g) }
                        }
                    }
                    Divider()
                    Button("새 그룹…") { newPortfolioName = ""; showingNewPortfolio = true }
                } label: { Text(confirmPortfolio.isEmpty ? "그룹: 기타" : "그룹: \(confirmPortfolio)") }
                .fixedSize()
                /* 작업 폴더 칸 (2026-12-21) — Enter 로 저장하고(`/setup`), 빈 값이면 없음. 확정에도 이 값이 들어간다 */
                TextField("작업 폴더: ~/workspace/my-app", text: $workdir)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .frame(width: 260)
                    .onSubmit(saveWorkdir)
                    .onChange(of: workdir) { _, _ in workdirDirty = workdir != workdirSaved }
                    .help("확정하면 이 폴더를 만들고(없을 때) 제품의 저장소 폴더로 등록합니다")
                Button("중단", role: .destructive) { asking = .abandon }
                    .controlSize(.small)
            } else {
                Text("모델 \(curModel)").font(.callout).foregroundStyle(.secondary)
                if !workdirSaved.isEmpty {
                    Text(workdirSaved).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 280)
                        .help(workdirSaved)
                }
            }
        }) {
            if !libraryLine.isEmpty {
                Text(libraryLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if v == nil {
                if let loadError {
                    HStack {
                        Text(loadError).font(.callout).foregroundStyle(.orange)
                        Spacer()
                        Button("다시 읽기") { Task { await load() } }.controlSize(.small)
                    }
                    .padding(XUI.pad)
                    .xCardSurface()
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            } else {
                stageTabs
                HStack(alignment: .top, spacing: XUI.gap) {
                    chatCard
                    docCard
                }
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // 다른 기획으로 바뀌면 처음부터 다시 읽는다
        .task(id: id) {
            v = nil
            loadError = nil
            workdirDirty = false
            await load()
            // 고른 가이드·에셋이 있을 때만 이름을 읽는다
            let hasPicks = !(plan["guides"] as? [String] ?? []).isEmpty || !(plan["assets"] as? [String] ?? []).isEmpty
            if case let .success(p) = await Task.detached(operation: { Result { try XitaBridge().providers() } }).value {
                providers = p
            }
            if hasPicks {
                let r = await Task.detached { Result { (try XitaBridge().portfolioGuides(), try XitaBridge().portfolioAssets()) } }.value
                if case let .success(lists) = r {
                    libGuides = lists.0
                    libAssets = lists.1
                }
            }
        }
        .confirmationDialog(
            asking == .confirm ? "이 기획을 확정할까요?" : "이 기획을 중단할까요?",
            isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
            presenting: asking
        ) { a in
            Button(a == .confirm ? "확정" : "중단", role: a == .abandon ? .destructive : nil) {
                // 확정할 때 칸에 남아 있는 작업 폴더도 함께 보낸다 (저장하지 않고 바로 확정해도 빠지지 않게)
                call(a.rawValue, a == .confirm ? ["portfolio": confirmPortfolio, "workdir": workdir] : [:]) {
                    // 확정하면 새 제품이 생긴다 — 사이드바·현황·목록(pull)이 바로 보이게 다시 읽는다
                    if a == .confirm {
                        model.loadPortfolio()
                        Task { await model.reloadItems() }
                    }
                }
            }
            Button("취소", role: .cancel) {}
        } message: { a in
            Text(a == .confirm ? "확정하면 제품·기획서·마일스톤·할 일을 만듭니다." : "파일은 남습니다.")
        }
        .alert("새 그룹", isPresented: $showingNewPortfolio) {
            TextField("그룹 이름", text: $newPortfolioName)
            Button("추가") {
                let g = newPortfolioName.trimmingCharacters(in: .whitespaces)
                if !g.isEmpty { confirmPortfolio = g }
            }
            Button("취소", role: .cancel) {}
        } message: { Text("확정한 제품을 넣을 새 그룹 이름") }
    }

    private var stageTabs: some View {
        HStack(spacing: 6) {
            ForEach(Array(stages.enumerated()), id: \.offset) { i, s in
                let ready = (plan["ready"] as? [String: Bool])?[s["key"] as? String ?? ""] == true
                Button {
                    call("stage", ["to": s["key"] ?? ""])
                } label: {
                    Text("\(i + 1). \(s["title"] as? String ?? "")\(ready ? " ✓" : "")")
                        .font(.callout.weight(i == stageIndex ? .semibold : .regular))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(i == stageIndex ? Color.accentColor.opacity(0.14) : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!drafting || busy || i == stageIndex)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chatCard: some View {
        XCard {
            VStack(alignment: .leading, spacing: 10) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if stageMessages.isEmpty {
                                Text("아직 대화가 없습니다.").font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(Array(stageMessages.enumerated()), id: \.offset) { _, m in
                                let mine = m["role"] as? String == "user"
                                Text(m["content"] as? String ?? "")
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(mine ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05)))
                                // 보기 답안 단추 — 누르면 그 답을 보낸다
                                ForEach((m["options"] as? [String] ?? []).indices, id: \.self) { oi in
                                    let opt = (m["options"] as? [String] ?? [])[oi]
                                    Button {
                                        message = opt
                                        send()
                                    } label: {
                                        Text(opt).font(.callout).lineLimit(1)
                                            .padding(.horizontal, 10).padding(.vertical, 5)
                                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                                    }
                                    .buttonStyle(.plain)
                                    // 응답 중·확정 뒤에는 막는다 (겹쳐 보내기 방지)
                                    .disabled(!drafting || busy)
                                }
                            }
                            // 처리 중 '생각 중' 표시 — 답이 올 자리에 명확히 보인다 (기획 UI 개선 2026-11-27)
                            if busy {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("AI가 답변을 준비 중…").font(.callout).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                    }
                    // 대화가 길어져도 입력창이 화면을 벗어나지 않게 (기획서 카드 480 과 균형)
                    .frame(maxHeight: 420)
                    .onChange(of: stageMessages.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                    .onChange(of: busy) { _, b in if b { proxy.scrollTo("end", anchor: .bottom) } }
                }
                if drafting {
                    /* 여러 줄 입력 (변경, 2026-11-27)
                     * 변경 전 정책: 답하기 칸이 onSubmit 때문에 Return 을 누르면 전송돼, 한 줄 입력처럼 동작했다.
                     * 변경 후 정책: Return 은 줄바꿈(여러 줄 입력), 전송은 보내기 버튼 또는 ⌘Return. 웹 textarea 와 같은 동작.
                     * 변경 이유: 기획 답을 여러 줄로 쓸 수 있게 (소유자 2026-11-27). 웹과 일관성.
                     * 영향 범위: 기획 상세 답하기 칸만. */
                    TextField("답하기", text: $message, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...6)
                    HStack {
                        Button("이전 단계") { call("stage", ["to": "prev"]) }
                            .controlSize(.small).disabled(stageIndex == 0 || busy)
                        Button("다음 단계") { call("stage", ["to": "next"]) }
                            .controlSize(.small).disabled(stageIndex >= stages.count - 1 || busy)
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("보내기", action: send)
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                    }
                    Text("Return 줄바꿈 · ⌘Return 보내기").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var docCard: some View {
        XCard("기획서", trailing: drafting ? AnyView(
            Button("확정") { asking = .confirm }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .disabled(!problems.isEmpty || busy)
        ) : nil) {
            VStack(alignment: .leading, spacing: 8) {
                if drafting {
                    if !problems.isEmpty {
                        Text("확정하려면: " + problems.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if !gaps.isEmpty {
                        Text("비어 있는 단계: " + gaps.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ScrollView {
                    Text(v?["markdown"] as? String ?? "")
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 480)
            }
        }
    }

    /* 진행 중 모델·추론 변경 (새, 2026-11-27) — /model 로 보내고 다시 읽는다. 다음 답부터 적용. */
    private func setModel(prov: String, mod: String) {
        changeModel(prov: prov, mod: mod, eff: curEffort)
    }

    /// 작업 폴더 저장 (2026-12-21) — `/setup` 으로 보내고 다시 읽는다. 실패하면 알리고 전 값으로 되돌린다
    private func saveWorkdir() {
        let target = id
        let value = workdir.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let r = await Task.detached { Result { try XitaBridge().planSetup(target, workdir: value) } }.value
            switch r {
            case .success:
                workdirDirty = false
                await load()
            case .failure(let e):
                model.lastError = "작업 폴더를 저장하지 못했습니다 — \(e.localizedDescription)"
                workdir = workdirSaved
                workdirDirty = false
            }
        }
    }

    /// 제품 채팅을 작업 폴더에서 연다 — 사이드바 활동 세션 클릭과 같은 진입
    private func openChat(_ product: String) {
        let root = workdirSaved.isEmpty ? nil : (workdirSaved as NSString).expandingTildeInPath
        _ = WorkspaceStore.shared.chat(product: product, root: root)
        WorkspaceStore.shared.modes[product] = .chat
        selection = .product(product)
    }
    private func setEffort(_ eff: String) {
        changeModel(prov: plan["provider"] as? String ?? "", mod: plan["model"] as? String ?? "", eff: eff)
    }
    private func changeModel(prov: String, mod: String, eff: String) {
        let target = id
        Task {
            let r = await Task.detached { Result { try XitaBridge().planCommand(target, "model", ["provider": prov, "model": mod, "effort": eff]) } }.value
            if case .failure(let e) = r { model.lastError = "모델을 바꾸지 못했습니다 — \(e.localizedDescription)" }
            await load()
        }
    }

    private func load() async {
        let target = id
        let r = await Task.detached { Result { try XitaBridge().planGet(target) } }.value
        switch r {
        case .success(let x):
            v = x
            loadError = nil
            // 칸에 쓴 값이 저장 전이면 덮어쓰지 않는다
            if !workdirDirty {
                workdir = (x["plan"] as? [String: Any])?["workdir"] as? String ?? ""
            }
        case .failure(let e):
            // 처음 읽기에 실패하면 화면에 까닭과 다시 읽기를, 이미 보이는 중이면 오류 알림만
            if v == nil {
                loadError = "기획을 읽지 못했습니다 — \(e.localizedDescription)"
            } else {
                model.lastError = "기획을 다시 읽지 못했습니다 — \(e.localizedDescription)"
            }
        }
    }

    /// 데몬에 기획 명령 하나를 보내고 화면을 다시 읽는다 (turn·stage·confirm·abandon). 받아들여지면 onSuccess 를 부른다
    private func call(_ path: String, _ body: [String: Any], onSuccess: (() -> Void)? = nil) {
        busy = true
        Task {
            defer { busy = false }
            let r = await Task.detached { Result { try XitaBridge().planCommand(id, path, body) } }.value
            switch r {
            case .success:
                onSuccess?()
                await load()
            case .failure(let e):
                model.lastError = "기획을 진행하지 못했습니다 — \(e.localizedDescription)"
            }
        }
    }

    private func send() {
        let text = message
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // 보낸 게 받아들여진 뒤에 비운다 — 실패하면 쓴 글이 그대로 남는다 (그사이 새로 쓴 글은 지우지 않는다)
        call("turn", ["message": text]) {
            if message == text { message = "" }
        }
    }
}
