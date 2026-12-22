import SwiftUI
import AppKit
import CoreText
import XitaCoreBridge

/* 설정 화면 — 2026-10 화면 재정비
 * 변경 전 정책: 테마 · 외부 서비스(환경변수) · 기억 · 출시 기준 템플릿 · 에이전트 실행 설정이 카드로 나열.
 *   스토어·AdMob 연결과 모델(provider) 관리는 xita 데스크탑에 없었다 (CLI `xita connect` 만).
 * 변경 후 정책: 연결(Play 서비스 계정 키·AdMob 클라이언트·AdMob 동의) · AI 모델(분석 모델, 새 대화 기본 모델,
 *   연결된 provider 목록·추가·삭제·모델 목록 새로 받기) · 화면 · 에이전트 위임 · 외부 서비스 순. 기억 카드는 뺐다(플래너 인박스, 2026-11-20).
 *   키 파일은 경로만 저장하고 내용은 데몬만 읽는다. provider 키는 데몬이 auth.toml 에만 쓴다.
 * 변경 이유: 스토어·수익 자동 수집과 AI 분석을 xita 데스크탑에서 켜고 고르기 위해 (사용자 요청).
 * 영향 범위: settings.toml [portfolio]·providers.toml·auth.toml (데몬 경유). 화면 문구.
 *
 * 변경 전 정책 (2): 외부 서비스는 환경변수(XITA_GITHUB_TOKEN 등)가 있는지만 보여 줬다 (Finder 로 연 앱은 늘 미설정). Figma 가 있었다.
 *   에이전트에게 맡기기는 '실행 명령'·'기본 전달 폴더' 칸만 있고 설명이 없었다.
 * 변경 후 정책 (2): GitHub·Linear 는 토큰을 넣어 연결(데몬이 계정을 확인한 뒤 auth.toml 에 저장)·끊기, 연결 상태와 계정을 보여 준다.
 *   GitHub 는 이 맥의 gh 로그인이 있으면 자동으로 연결된다. Figma 는 없앴다. 판매 보고서 버킷 칸을 더했다.
 *   에이전트에게 맡기기는 각 칸이 무엇이고 언제 쓰이는지 적는다.
 * 변경 이유: 외부 서비스를 실제로 연동하고, 설정의 뜻이 보이게 (사용자 요청). */
public struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var agentCmd = ""
    @State private var defaultDest = ""
    @State private var agentSaved = false

    @State private var conn = PortfolioSettings()
    @State private var present: [String: Bool] = [:]
    @State private var providers = ProviderList()
    @State private var connError: String?
    @State private var showConnect = false
    @State private var bucket = ""
    @State private var integrations: [String: IntegrationStatus] = [:]
    @State private var tokens: [String: String] = [:]
    @State private var connecting: String?
    @State private var webOn = true
    @State private var update: (channel: String, saved: Bool, installed: String?)?
    @State private var remoteWeb: URL?
    @State private var copiedRemote = false
    /// xita 웹 이름·아이콘 — 데몬에 저장된 값(옛 데몬이면 nil 이라 칸을 숨긴다)과 고르는 중인 값
    @State private var brand: WebBrand?
    @State private var brandTitle = ""
    @State private var brandKind = "default"
    @State private var brandText = "X"
    @State private var brandColor = WebIconArt.color(hex: "#0A84FF") ?? .blue
    @State private var brandFile: PickedWebIcon?
    @State private var brandSaving = false
    @State private var brandSaved = false
    @State private var brandError: String?
    @State private var sections = SectionModels()
    /// Aside 모델 직접 입력 창
    @State private var asideCustom = false
    @State private var asideCustomText = ""
    @State private var daemonVersion = "…"
    @State private var cliVersion = "…"
    @State private var webVersion = "…"
    /// 새 버전 확인·실행 — 사이드바 알림 단추와 같은 곳을 쓴다
    @ObservedObject private var updates = UpdateCenter.shared


    public init() {}

    public var body: some View {
        XPage(title: "설정", subtitle: "연결 · AI 모델 · 화면") {
            if let err = connError ?? model.lastError { ErrorBanner(text: err) }
            connectionsSection
            modelsSection
            sectionModelsSection
            XSection("화면") {
                XCard {
                    HStack(spacing: 12) {
                        Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary).frame(width: 20)
                        Text("테마").font(.callout.weight(.medium))
                        Spacer()
                        AppearancePicker().labelsHidden()
                    }
                }
            }
            updateSection
            webSection
            agentSection
            integrationsSection
        }
        .task {
            await reload()
            loadVersions()
        }
        .sheet(isPresented: $showConnect) {
            ProviderConnectSheet(presets: providers.presets ?? []) { Task { await reload() } }
        }
    }

    // ---- 연결 ----------------------------------------------------------------

    private var connectionsSection: some View {
        XSection("연결") {
            XCard {
                VStack(alignment: .leading, spacing: 14) {
                    keyRow(title: "Google Play", detail: "스토어 버전·크래시·리뷰 (서비스 계정 키 JSON)",
                           key: "play_key", value: conn.playKey)
                    Divider()
                    keyRow(title: "AdMob 클라이언트", detail: "광고 수익 (OAuth 클라이언트 JSON, Google 데스크톱 앱 유형)",
                           key: "admob_client", value: conn.admobClient)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            statusIcon(present["play_sales_bucket"] == true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Play 판매 보고서").font(.callout.weight(.medium))
                                Text("유료 앱·인앱 판매 수익. Play Console › 보고서 다운로드 › 재무 › 'Cloud Storage URI 복사'로 얻은 gs://pubsite_prod_rev_… 주소를 붙여 넣으세요. 서비스 계정에 재무 데이터 보기 권한이 필요합니다.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack {
                            TextField("gs://pubsite_prod_rev_…", text: $bucket).textFieldStyle(.roundedBorder)
                            Button("저장") { save(["play_sales_bucket": bucket]) }
                                .disabled(bucket.trimmingCharacters(in: .whitespaces) == (conn.playSalesBucket ?? ""))
                        }
                        .padding(.leading, 32)
                    }
                    Divider()
                    HStack(spacing: 12) {
                        statusIcon(present["admob_token"] == true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("AdMob 동의").font(.callout.weight(.medium))
                            Text(present["admob_token"] == true ? "연결됨 — 매일 앱별 수익을 모읍니다" : "Google 계정으로 한 번 동의하면 연결됩니다")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(present["admob_token"] == true ? "다시 연결" : "연결하기") { openAdmobAuth() }
                            .disabled(present["admob_client"] != true)
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("자동 수집").font(.callout.weight(.medium))
                            Text(XUI.ago(model.overview?.collectedAt).map { "마지막 수집 \($0) · 데몬이 주기적으로 모읍니다" } ?? "아직 모으지 않았습니다")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(model.collecting ? "모으는 중…" : "지금 수집") { model.collectNow() }
                            .disabled(model.collecting)
                    }
                }
            }
        }
    }

    private func keyRow(title: String, detail: String, key: String, value: String?) -> some View {
        HStack(spacing: 12) {
            statusIcon(present[key] == true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text((value ?? "").isEmpty ? detail : (value ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if !(value ?? "").isEmpty && present[key] != true {
                    Text("파일을 찾을 수 없습니다").font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            Button("파일 고르기…") { pickFile(for: key) }
            if !(value ?? "").isEmpty {
                Button("지우기") { save([key: ""]) }.buttonStyle(.borderless).foregroundStyle(.secondary)
            }
        }
    }

    private func statusIcon(_ ok: Bool) -> some View {
        Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(ok ? .green : .secondary)
            .frame(width: 20)
    }

    private func pickFile(for key: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.prompt = "선택"
        if panel.runModal() == .OK, let url = panel.url {
            save([key: url.path])
        }
    }

    private func save(_ changes: [String: String]) {
        do {
            try XitaBridge().savePortfolioSettings(changes)
            connError = nil
        } catch {
            connError = "설정을 저장하지 못했습니다 — \(error)"
        }
        Task { await reload() }
    }

    private func openAdmobAuth() {
        do {
            guard let url = try XitaBridge().admobAuthURL() else {
                connError = "동의 화면 주소를 받지 못했습니다"
                return
            }
            NSWorkspace.shared.open(url)
        } catch {
            connError = "AdMob 연결을 시작하지 못했습니다 — \(error)"
        }
    }

    // ---- AI 모델 ---------------------------------------------------------------

    private var modelsSection: some View {
        XSection(title: "AI 모델", count: nil) {
            Button { showConnect = true } label: { Label("모델 연결 추가", systemImage: "plus") }
                .controlSize(.small)
        } content: {
            XCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").foregroundStyle(Color.accentColor).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("분석 모델").font(.callout.weight(.medium))
                            Text("수익·기능·오류 제안을 만들 모델. 앱 이름·수익 수치·크래시·리뷰 문장이 이 모델로 갑니다.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 16)
                        modelPicker(selection: adviceSelection) { p, m in
                            save(["advice_provider": p, "advice_model": m])
                        }
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("새 대화 기본 모델").font(.callout.weight(.medium))
                            Text("xita cli·에이전트 대화가 새로 시작할 때 쓰는 모델").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 16)
                        modelPicker(selection: defaultSelection, allowDefault: false) { p, m in
                            do {
                                try XitaBridge().setDefaultModel(provider: p, model: m)
                                Task { await reload() }
                            } catch { connError = "기본 모델을 바꾸지 못했습니다 — \(error)" }
                        }
                    }
                    Divider()
                    fallbackRows
                }
            }
            if !providers.providers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(providers.providers.enumerated()), id: \.1.id) { idx, p in
                        if idx > 0 { XRowDivider(inset: XUI.pad) }
                        ProviderRow(provider: p, onChange: { Task { await reload() } }, onError: { connError = $0 })
                    }
                }
                .xCardSurface()
            }
        }
    }

    /* 모델 대체 순서 (새)
     * 변경 전 정책: 재시도까지 실패한 턴을 넘길 모델은 config.toml `[fallback] chain` 을 손으로 고쳐야 정할 수 있었다.
     * 변경 후 정책: 여기서 더하기·순서 바꾸기·빼기·끄기·설정 파일 값으로 되돌리기를 한다 (데몬 settings.toml `fallback`, `/fallback` 과 같은 값).
     * 변경 이유: 대체 순서를 사용자가 지정하게 (소유자 요청 2026-11-02).
     * 영향 범위: 턴 단위 모델 대체와 기획 위저드의 대체 순서. 옛 데몬은 목록을 주지 않아 비어 보인다. */
    private var fallbackChain: [String] { providers.fallback?.chain ?? [] }

    private var fallbackRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("모델 대체 순서").font(.callout.weight(.medium))
                    Text("재시도까지 실패한 턴을 위에서부터 차례로 이어서 돌립니다. 넘어간 모델은 그 턴에만 쓰고, 키가 없는 연결은 건너뜁니다.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                Menu {
                    ForEach(providers.providers.filter { !($0.models ?? []).isEmpty }) { p in
                        Menu(p.id) {
                            ForEach((p.models ?? []).filter { !fallbackChain.contains("\(p.id)/\($0)") }, id: \.self) { m in
                                Button(p.key == "missing" ? "\(m) (키 없음)" : m) { saveFallback(fallbackChain + ["\(p.id)/\(m)"]) }
                            }
                        }
                    }
                } label: { Label("더하기", systemImage: "plus") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if fallbackChain.isEmpty {
                Text("꺼짐 — 실패한 턴은 그대로 끝납니다").font(.caption).foregroundStyle(.secondary).padding(.leading, 32)
            } else {
                ForEach(Array(fallbackChain.enumerated()), id: \.1) { i, e in
                    HStack(spacing: 8) {
                        Text("\(i + 1). \(e)").font(.callout.monospaced()).lineLimit(1)
                        Spacer()
                        Button { moveFallback(i, by: -1) } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.borderless).disabled(i == 0).help("위로")
                        Button { moveFallback(i, by: 1) } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.borderless).disabled(i == fallbackChain.count - 1).help("아래로")
                        Button { saveFallback(fallbackChain.enumerated().filter { $0.offset != i }.map(\.element)) } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).help("빼기")
                    }
                    .padding(.leading, 32)
                }
            }
            HStack {
                Spacer()
                if !fallbackChain.isEmpty { Button("끄기") { saveFallback([]) }.controlSize(.small) }
                if providers.fallback?.custom == true {
                    Button("설정 파일 값으로") { saveFallback(nil) }.controlSize(.small)
                }
            }
        }
    }

    private func moveFallback(_ i: Int, by d: Int) {
        var chain = fallbackChain
        let j = i + d
        guard chain.indices.contains(i), chain.indices.contains(j) else { return }
        chain.swapAt(i, j)
        saveFallback(chain)
    }

    private func saveFallback(_ chain: [String]?) {
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setFallback(chain) } }.value
            if case let .failure(e) = r { connError = "모델 대체 순서를 저장하지 못했습니다 — \(e)" }
            await reload()
        }
    }

    private var adviceSelection: String {
        let p = conn.adviceProvider ?? "", m = conn.adviceModel ?? ""
        return p.isEmpty || m.isEmpty ? "" : "\(p)/\(m)"
    }

    private var defaultSelection: String {
        guard let p = providers.default?.provider, let m = providers.default?.model else { return "" }
        return "\(p)/\(m)"
    }

    /// provider 별로 묶은 모델 선택 메뉴
    private func modelPicker(selection: String, allowDefault: Bool = true, follow: String? = nil, recommended: String? = nil,
                             pick: @escaping (String, String) -> Void) -> some View {
        Menu {
            if let r = recommended, let i = r.firstIndex(of: "/") {
                Button("추천: \(r)") { pick(String(r[..<i]), String(r[r.index(after: i)...])) }
            }
            if allowDefault {
                Button(follow.map { "\($0) 따라가기" } ?? "기본 모델 따라가기") { pick("", "") }
                Divider()
            }
            ForEach(providers.providers.filter { !($0.models ?? []).isEmpty }) { p in
                Menu(p.id) {
                    ForEach(p.models ?? [], id: \.self) { m in
                        Button { pick(p.id, m) } label: {
                            if selection == "\(p.id)/\(m)" { Label(m, systemImage: "checkmark") } else { Text(m) }
                        }
                    }
                }
            }
        } label: {
            Text(selection.isEmpty ? (allowDefault ? (follow ?? "기본 모델 (\(defaultSelection))") : "선택") : selection)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // ---- 섹션별 모델 ---------------------------------------------------------------

    /* 섹션별 모델 (새)
     * 변경 전 정책: 자가 관리(할 일 정리·리뷰·코드 리뷰·경쟁 조사·새 제품)와 기획 위저드가 모두 '분석 모델' 하나를 썼다.
     * 변경 후 정책: 섹션마다 모델을 고른다 (데몬 settings.toml [portfolio.models]). 안 고르면 분석 모델을 따른다.
     *   웹 조사(경쟁 제품·새 제품)를 Aside 브라우저 에이전트에게 맡길지와 그 모델·생각 깊이도 여기서 정한다 ([portfolio.aside]).
     * 변경 이유: 코드 리뷰·검색·제안은 맞는 모델이 다르다 (소유자 요청 2026-11-03).
     * 영향 범위: 자가 관리와 기획 위저드가 쓰는 모델. 옛 데몬은 목록을 주지 않아 이 칸이 비어 보인다. */
    /* 섹션 켜기·끄기, 자동 조사 전체 (변경)
     * 변경 전 정책: 섹션별 모델만 고를 수 있었고 섹션은 모두 늘 돌았다. 자동 조사 전체를 끄려면 config.toml 을 고쳐야 했다.
     * 변경 후 정책: 카드 맨 위 '자동 조사' 스위치로 섹션 전부를 끄고(스토어 기준 출시·버전 맞추기만 계속), 섹션마다 행 오른쪽 끝
     *   스위치로 끈다. 꺼진 섹션은 흐리게 보인다. 기획 위저드는 직접 여는 것이라 스위치가 없다. 이슈 정리(GitHub·Linear) 섹션이 더해졌다.
     * 변경 이유: 소유자 요청 (2026-11-03).
     * 영향 범위: 설정 → 섹션별 모델. 데몬 settings.toml `[portfolio] auto_research`·`sections_off`. 옛 데몬은 스위치 값을 주지 않아 켬으로 보인다. */
    private var sectionModelsSection: some View {
        let auto = sections.autoResearch != false
        return XSection("섹션별 모델") {
            XCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("자동 조사").font(.callout.weight(.medium))
                            Text(auto
                                 ? "자가 관리가 아래 섹션들을 주기적으로 돌립니다. 고르지 않은 일은 분석 모델(\(sections.base ?? defaultSelection))을 따르고, 실패하면 모델 대체 순서로 넘어갑니다."
                                 : "꺼져 있습니다 — 섹션은 모두 쉬고, 스토어 기준 출시·버전 맞추기만 계속합니다.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 16)
                        Toggle("자동 조사", isOn: Binding(get: { auto }, set: { setAutoResearch($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    ForEach(sections.sections) { s in
                        Divider()
                        sectionRow(s, auto: auto)
                    }
                    Divider()
                    asideRows.opacity(auto ? 1 : 0.5)
                }
            }
        }
    }

    private func sectionRow(_ s: SectionModels.Section, auto: Bool) -> some View {
        let canToggle = s.toggle == true
        let on = s.enabled != false && (auto || !canToggle)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.label).font(.callout.weight(.medium))
                if let h = s.hint { Text(h).font(.caption).foregroundStyle(.secondary) }
                recommendLine(s)
            }
            .opacity(on ? 1 : 0.5)
            Spacer(minLength: 16)
            modelPicker(selection: s.value ?? "", follow: "분석 모델", recommended: s.recommended) { p, m in
                saveSection(s.id, p.isEmpty ? "" : "\(p)/\(m)")
            }
            .opacity(on ? 1 : 0.5)
            if let efforts = sections.efforts {
                Picker("\(s.label) 생각 깊이", selection: Binding(get: { s.effort ?? "" }, set: { saveSectionEffort(s.id, $0) })) {
                    Text("생각 깊이: 기본").tag("")
                    ForEach(efforts, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .opacity(on ? 1 : 0.5)
            }
            if canToggle {
                Toggle(s.label, isOn: Binding(get: { s.enabled != false }, set: { setSectionOn(s.id, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!auto)
            } else {
                // 스위치 자리를 비워 모델 메뉴 줄을 맞춘다
                Toggle("", isOn: .constant(true)).labelsHidden().toggleStyle(.switch).hidden()
            }
        }
    }

    private func setSectionOn(_ id: String, _ on: Bool) {
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setSectionEnabled(id, on) } }.value
            if case let .failure(e) = r { connError = "섹션을 바꾸지 못했습니다 — 데몬이 최신인지 확인하세요 (\(e))" }
            await reloadSections()
        }
    }

    private func setAutoResearch(_ on: Bool) {
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setAutoResearch(on) } }.value
            if case let .failure(e) = r { connError = "자동 조사를 바꾸지 못했습니다 — 데몬이 최신인지 확인하세요 (\(e))" }
            await reloadSections()
        }
    }

    /// 섹션 추천 한 줄 — 이미 추천 모델을 쓰고 있으면 표시만, 맞는 모델이 없으면 이유만
    @ViewBuilder
    private func recommendLine(_ s: SectionModels.Section) -> some View {
        if let r = s.recommended {
            let using = s.value == r
            Text("\(using ? "추천 모델 사용 중" : "추천: \(r)")\(s.why.map { " — \($0)" } ?? "")")
                .font(.caption).foregroundStyle(using ? Color.green : Color.accentColor)
        } else if let w = s.why, !w.isEmpty {
            Text("추천: \(w) (연결된 모델 중 맞는 것이 없음)").font(.caption).foregroundStyle(.secondary)
        }
    }

    /* Aside 행 (변경)
     * 변경 전 정책: '웹 조사는 Aside 로' 스위치가 설명 글 바로 옆에 붙어 줄마다 위치가 달랐고, Aside 모델은 글자로 적고 '저장'을 눌러야 했다.
     * 변경 후 정책: 스위치는 행 오른쪽 끝에 둔다 (다른 섹션 행의 모델 메뉴와 같은 줄). Aside 모델은 데몬이 주는 목록에서 고르고,
     *   추천(웹 조사용)이 맨 위에 있다. 목록에 없는 값이 저장돼 있으면 그대로 보인다.
     * 변경 이유: 소유자 요청 (2026-11-03).
     * 영향 범위: 설정 → 섹션별 모델의 Aside 행. 저장되는 값(`[portfolio.aside]`)은 그대로. */
    private var asideRows: some View {
        let a = sections.aside
        let installed = a?.installed == true
        let model = a?.model ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("웹 조사는 Aside 로").font(.callout.weight(.medium))
                    Text(installed
                         ? "경쟁 제품·새 제품 조사 때 Aside 브라우저 에이전트가 스토어·웹사이트·리뷰를 직접 열어 봅니다 (읽기만, 제품마다 몇 분)."
                         : "aside CLI 가 없습니다 — 설치하면 경쟁 제품·새 제품 조사를 웹까지 넓힙니다. 없으면 스토어 검색만 씁니다.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                Toggle("웹 조사는 Aside 로", isOn: Binding(get: { installed && a?.enabled != false },
                                                      set: { on in saveAside(["enabled": on]) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!installed)
            }
            if installed && a?.enabled != false {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Aside 모델").font(.callout.weight(.medium))
                        if let r = a?.recommended {
                            Text(model == r ? "추천 모델 사용 중" : "추천: \(r) — 페이지를 여러 번 오가는 긴 조사라 속도와 품질의 균형")
                                .font(.caption).foregroundStyle(model == r ? Color.green : Color.accentColor)
                        }
                    }
                    Spacer(minLength: 16)
                    Menu {
                        if let r = a?.recommended { Button("추천: \(r)") { saveAside(["model": r]) } }
                        Button("Aside 기본 모델") { saveAside(["model": ""]) }
                        Divider()
                        // 목록에 없는 값(직접 입력)이 저장돼 있으면 맨 위에 보인다
                        if !model.isEmpty && !(a?.models ?? []).contains(model) {
                            Label(model, systemImage: "checkmark")
                        }
                        ForEach(a?.models ?? [], id: \.self) { m in
                            Button { saveAside(["model": m]) } label: {
                                if model == m { Label(m, systemImage: "checkmark") } else { Text(m) }
                            }
                        }
                        Divider()
                        Button("직접 입력…") {
                            asideCustomText = (a?.models ?? []).contains(model) ? "" : model
                            asideCustom = true
                        }
                    } label: {
                        Text(model.isEmpty ? "Aside 기본 모델" : model).lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Picker("생각 깊이", selection: Binding(get: { a?.effort ?? "" }, set: { saveAside(["effort": $0]) })) {
                        Text("Aside 기본").tag("")
                        ForEach(a?.efforts ?? [], id: \.self) { Text($0).tag($0) }
                    }
                    .fixedSize()
                }
            }
        }
        /* Aside 모델 직접 입력 (새, 2026-12-09)
         * 변경 전 정책: 데몬의 고정 목록(aside/… 11개)에서만 고를 수 있어 Aside 에 연결한 다른 provider 모델은 쓸 수 없었다.
         * 변경 후 정책: 메뉴 맨 아래 '직접 입력…' 으로 provider/모델 id 를 적는다. 입력칸에 예시를 보이고,
         *   형식이 틀리면 데몬이 예시와 함께 거절해 그 문구를 보인다. 웹 설정의 같은 칸과 같다.
         * 변경 이유: Aside 에서 쓸 수 있는 모든 모델을 고를 수 있게 (사용자 2026-12-09). aside CLI 에 모델 목록 명령이 없다.
         * 영향 범위: 설정 → 섹션별 모델 → Aside 모델. 저장 값(`[portfolio.aside] model`)의 형식은 그대로. */
        .alert("Aside 모델 직접 입력", isPresented: $asideCustom) {
            TextField("openai/gpt-5.6-sol", text: $asideCustomText)
            Button("저장") { saveAside(["model": asideCustomText.trimmingCharacters(in: .whitespacesAndNewlines)]) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(a?.modelHint
                 ?? "Aside 에 연결한 provider 이름/모델 id 로 적습니다. 예: openai/gpt-5.6-sol · aside/claude-sonnet-5 (공백 없이)")
        }
    }

    private func saveSection(_ id: String, _ value: String) {
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setSectionModel(id, value) } }.value
            if case let .failure(e) = r { connError = "섹션 모델을 저장하지 못했습니다 — \(e)" }
            await reloadSections()
        }
    }

    private func saveSectionEffort(_ id: String, _ effort: String) {
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setSectionEffort(id, effort) } }.value
            if case let .failure(e) = r { connError = "생각 깊이를 저장하지 못했습니다 — \(e)" }
            await reloadSections()
        }
    }

    private func saveAside(_ changes: [String: Any]) {
        nonisolated(unsafe) let body = changes
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setAside(body) } }.value
            if case let .failure(e) = r { connError = "Aside 설정을 저장하지 못했습니다 — \(e)" }
            await reloadSections()
        }
    }

    private func reloadSections() async {
        let bridge = XitaBridge()
        if let v = await Task.detached(operation: { try? bridge.sectionModels() }).value {
            sections = v
        }
    }

    // ---- 업데이트 ---------------------------------------------------------------

    /* 베타 업데이트 받기 (새)
     * 변경 전 정책: 업데이트 채널은 `xita update --beta/--stable` 로 그때만 골랐고, 안정판을 깔면 베타를 받지 않았다.
     * 변경 후 정책: 이 스위치가 데몬 `/v1/update` 로 settings.toml `update_channel` 을 저장하고, `xita update`·새 버전 알림이 그 채널을 쓴다.
     * 변경 이유: 소유자 요청 (2026-11-03) — 베타 채널을 켜 둬야 베타도 업데이트되게.
     * 영향 범위: 설정 화면. 옛 데몬은 경로가 없어 이 칸을 숨긴다. */
    /* 구성 요소 버전 (새)
     * 변경 전 정책: 업데이트 칸에 깔린 버전 글자 하나(u.installed)만 있었다. 앱·데몬·cli·웹이 각각 어떤 버전인지 따로 볼 곳이 없었다.
     * 변경 후 정책: 업데이트 칸 아래에 네 줄로 늘 보여 준다 — 앱(번들), 데몬(/health), cli(앱 안 헬퍼 xita --version), 웹(데몬이 띄우므로 데몬과 같음).
     * 변경 이유: 각 부분의 버전을 확인하고 싶다 (소유자 2026-11-10).
     * 영향 범위: 설정 화면 표시만. 읽기는 밑단(Task.detached·프로세스)에서 해 화면이 멈추지 않는다. */
    @ViewBuilder
    private var updateSection: some View {
        if let u = update {
            XSection("업데이트") {
                XCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("베타 업데이트 받기").font(.callout.weight(.medium))
                            Text("켜면 `xita update` 가 변경마다 나오는 베타(예: 0.2.0-beta.N)까지 받습니다. 끄면 정식판만 받습니다. 지금 \(u.installed ?? "로컬 빌드")\(u.saved ? "" : " · 깔린 버전을 따르는 중").")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 16)
                        Toggle("베타 업데이트 받기", isOn: Binding(get: { u.channel == "beta" }, set: { setChannel($0 ? "beta" : "stable") }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
                XCard {
                    /* 업데이트 확인·실행 (새)
                     * 변경 전 정책: 확인·실행은 터미널에서 `xita update` 를 직접 쳐야 했다. 설정에는 채널 토글만 있었다.
                     * 변경 후 정책: 여기서 확인해 새 버전을 보여 주고, 받으면 앱을 종료하고 새 버전으로 다시 띄운다
                     *   (헬퍼 xita update 가 앱 교체·xitad 재시작·앱 재실행까지 한다).
                     * 변경 이유: 업데이트 기본 기능이 설정에 없었다 (소유자 2026-11-10).
                     * 영향 범위: 설정 화면. 확인·실행은 밑단 프로세스라 화면이 멈추지 않는다. */
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("새 버전 확인").font(.callout.weight(.medium))
                            Text(updateStatusText).font(.caption)
                                .foregroundStyle(updateStatusColor)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 16)
                        if updates.updating { ProgressView().controlSize(.small) }
                        Button(updates.checking ? "확인 중…" : "업데이트 확인") { Task { await updates.check() } }
                            .controlSize(.small)
                            .disabled(updates.checking || updates.updating)
                        if updates.updatable {
                            Button("업데이트하고 다시 시작") { updates.runUpdate() }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                                .disabled(updates.checking || updates.updating)
                        }
                    }
                }
                VStack(spacing: 0) {
                    versionRow("xita 데스크탑 (앱)", appVersion)
                    XRowDivider(inset: XUI.pad)
                    versionRow("xitad 데몬", daemonVersion)
                    XRowDivider(inset: XUI.pad)
                    versionRow("xita cli", cliVersion)
                    XRowDivider(inset: XUI.pad)
                    versionRow("xita 웹", webVersion)
                }
                .xCardSurface()
            }
        }
    }

    private var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "XitaRelease") as? String) ?? "local build"
    }

    // ---- 업데이트 확인·실행 (UpdateCenter 공용 — 사이드바 알림 단추와 같은 상태) ------------

    private var updateStatusText: String {
        if updates.checking { return "GitHub Release 의 최신 버전을 확인합니다…" }
        if updates.updating { return "내려받아 설치합니다… 끝나면 앱이 새 버전으로 다시 띄워집니다." }
        if let e = updates.lastError { return e }
        guard let s = updates.status else {
            return "확인을 누르면 깔린 버전이 최신인지 보여 줍니다. 새 버전이 있으면 여기서 받고 앱을 다시 띄웁니다."
        }
        if let e = s.error { return "확인하지 못했습니다 — \(e)" }
        var parts: [String] = []
        switch s.appUpdatable {
        case true: parts.append("새 버전 \(s.appLatest ?? "?") 사용 가능 (지금 \(appVersion))")
        case false: parts.append("앱은 최신입니다 (\(appVersion))")
        case nil: parts.append("설치 버전을 알 수 없습니다(로컬 빌드)")
        }
        if s.cliUpdatable == true { parts.append("xita cli·xitad \(s.cliLatest ?? "?")도 함께 받습니다") }
        return parts.joined(separator: " · ")
    }

    private var updateStatusColor: Color {
        if updates.lastError != nil || updates.status?.error != nil { return .red }
        if updates.updatable { return .accentColor }
        return .secondary
    }

    // 확인·실행·재실행은 UpdateCenter(공용) — 사이드바 알림 단추와 같은 상태를 쓴다.

    private func versionRow(_ name: String, _ version: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "number").foregroundStyle(.secondary).frame(width: 20)
            Text(name).font(.callout.weight(.medium))
            Spacer()
            Text(version).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, XUI.pad)
        .padding(.vertical, 10)
    }

    private func loadVersions() {
        Task { @MainActor in
            let bridge = XitaBridge()
            if let h = await Task.detached(operation: { try? bridge.daemonHealth() }).value,
               let r = h["release"] as? String, !r.isEmpty {
                daemonVersion = r
            } else {
                daemonVersion = "데몬에 연결되지 않았습니다"
            }
            let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/xita").path
            cliVersion = (await Task.detached { () -> String in
                guard FileManager.default.isExecutableFile(atPath: cli) else { return "설치 경로를 찾지 못했습니다" }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cli)
                p.arguments = ["--version"]
                p.standardOutput = Pipe()
                p.standardError = FileHandle.nullDevice
                guard let out = p.standardOutput as? Pipe else { return "알 수 없음" }
                do { try p.run() } catch { return "알 수 없음" }
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let v = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return v.isEmpty ? "알 수 없음" : v.replacingOccurrences(of: "xita ", with: "")
            }.value)
            webVersion = daemonVersion == "데몬에 연결되지 않았습니다" ? daemonVersion : "\(daemonVersion) (데몬에 포함)"
        }
    }

    private func setChannel(_ channel: String) {
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setUpdateChannel(channel) } }.value
            if case let .failure(e) = r { connError = "업데이트 채널을 바꾸지 못했습니다 — \(e)" }
            update = await Task.detached(operation: { try? bridge.updateChannel() }).value ?? nil
        }
    }

    // ---- xita 웹 ---------------------------------------------------------------

    /* xita 웹 켜기·끄기 (새)
     * 변경 전 정책: 데몬이 떠 있으면 xita 웹과 웹 터미널 API 가 늘 열려 있었고, 끌 방법이 없었다.
     * 변경 후 정책: 이 스위치로 켜고 끈다 (데몬 settings.toml `web`). 끄면 데몬이 웹 화면·사이드바 API 를 막고 열린 웹 터미널을 닫으며,
     *   툴바 '웹에서 열기'와 `xita web` 도 열지 않는다. 기본은 켬.
     * 변경 이유: 웹 터미널이 생겨 토큰이 곧 셸 권한이 되었으니, 웹을 안 쓰면 닫아 둘 수 있게 (사용자 요청).
     * 영향 범위: 브라우저로 여는 xita 웹만. xita 데스크탑·xita cli 는 그대로 쓴다. */
    private var webSection: some View {
        XSection("xita 웹") {
            XCard {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(get: { webOn }, set: { setWeb($0) })) {
                        Text("브라우저에서 xita 웹 쓰기").font(.callout.weight(.medium))
                    }
                    .toggleStyle(.switch)
                    Text("이 맥의 데몬이 띄우는 같은 관리 화면(툴바 '웹에서 열기', `xita web`)입니다. 제품 채팅의 웹 터미널로 이 맥의 셸까지 쓸 수 있으니, 쓰지 않으면 꺼 두세요. 끄면 웹 화면을 막고 열려 있던 웹 터미널도 닫습니다.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if webOn {
                        Divider()
                        HStack(spacing: 8) {
                            Image(systemName: "network").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("다른 기기에서 (Tailscale)").font(.callout.weight(.medium))
                                Text(remoteWeb.map { "\($0.scheme ?? "http")://\($0.host ?? ""):\($0.port ?? 4317)/app/" }
                                     ?? "이 맥에 Tailscale 주소가 없습니다 — Tailscale 을 켜면 1분 안에 열립니다")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                            if let u = remoteWeb {
                                Button(copiedRemote ? "복사됨" : "주소 복사") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(u.absoluteString, forType: .string)
                                    copiedRemote = true
                                }
                                .controlSize(.small)
                                .help("토큰이 붙은 주소입니다. 내 기기에서만 여세요")
                            }
                        }
                        Text("내 Tailscale 기기에서만 열리고, 토큰이 붙은 주소로 들어갑니다. 에이전트 작업 터미널(작업 보드)도 거기서 보고 일을 시킬 수 있습니다.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    webBrandRows
                }
            }
        }
    }

    /* xita 웹 이름·아이콘 (새)
     * 변경 전 정책: xita 웹 탭 이름은 'Xita' 로 고정이었고 파비콘·홈 화면 아이콘이 없었다. 앱에서 바꿀 곳도 없었다.
     * 변경 후 정책: 'xita 웹' 섹션에서 이름과 아이콘 방식(기본·이미지·글자)을 골라 데몬 `/v1/web/brand` 에 저장한다.
     *   이미지는 PNG·JPEG·SVG 1MB 까지, 글자는 1~2자(또는 이모지 하나)와 배경색. 홈 화면용 512px PNG 는 이 앱이 그려 보낸다
     *   (둥근 사각형 한 변 × 0.27 모서리, 글자색은 바탕 밝기 YIQ 160 으로 흰·검정 — 데몬·xita 웹과 같은 기준).
     *   SVG 를 NSImage 가 못 읽으면 PNG 없이 보내 데몬이 SVG 를 그대로 쓴다. 웹을 꺼 둬도 바꿀 수 있다. xita 웹 설정과 같은 값이다.
     * 변경 이유: 웹 이름·아이콘을 웹·앱 양쪽 설정에서 바꾸게 (소유자 2026-11-13).
     * 영향 범위: xita 웹(브라우저 탭·사이드바·홈 화면)만. 이 앱의 Dock 아이콘·창 제목은 바꾸지 않는다 (소유자 결정). */
    @ViewBuilder
    private var webBrandRows: some View {
        if let saved = brand {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "app.badge").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("웹 이름·아이콘").font(.callout.weight(.medium))
                        Text("브라우저 탭·즐겨찾기·홈 화면에 보이는 xita 웹의 이름과 아이콘입니다. xita 웹 설정에서 바꿔도 같은 값입니다. 이 앱의 Dock 아이콘·이름은 그대로입니다.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        brandRow("이름") {
                            TextField("Xita", text: $brandTitle).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                        }
                        brandRow("아이콘") {
                            Picker("아이콘", selection: $brandKind) {
                                Text("기본").tag("default")
                                Text("이미지").tag("image")
                                Text("글자").tag("text")
                            }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                        }
                        if brandKind == "image" {
                            brandRow("") {
                                Button("이미지 고르기…") { pickBrandImage() }
                                Text(brandFile?.name ?? (saved.icon.kind == "image" ? "지금 이미지를 그대로 씁니다" : "PNG · JPEG · SVG, 1MB 이하"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        } else if brandKind == "text" {
                            brandRow("") {
                                TextField("X", text: $brandText).textFieldStyle(.roundedBorder).frame(width: 80)
                                ColorPicker("배경색", selection: $brandColor, supportsOpacity: false).labelsHidden()
                                Text("1~2글자 또는 이모지 하나").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    brandPreview
                }
                HStack(spacing: 8) {
                    if let e = brandError {
                        Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    } else if brandSaved {
                        Text("저장됨").font(.caption).foregroundStyle(.green)
                    }
                    Spacer()
                    Button("기본으로") { resetBrand() }.disabled(brandSaving)
                    Button("저장") { saveBrand() }.disabled(brandSaving)
                }
            }
        }
    }

    private func brandRow<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.callout).frame(width: 52, alignment: .leading)
            content()
        }
    }

    /// 미리보기: 홈 화면(64pt)과 브라우저 탭(16pt)
    private var brandPreview: some View {
        VStack(spacing: 10) {
            brandIcon(64).clipShape(RoundedRectangle(cornerRadius: 64 * WebIconArt.radius))
            HStack(spacing: 6) {
                brandIcon(16).clipShape(RoundedRectangle(cornerRadius: 4))
                Text(brandTitle.trimmingCharacters(in: .whitespaces).isEmpty ? "Xita" : brandTitle)
                    .font(.caption).lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: 150, minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
        }
        .padding(12)
        .frame(width: 174)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
        .accessibilityLabel("아이콘 미리보기")
    }

    @ViewBuilder
    private func brandIcon(_ size: CGFloat) -> some View {
        let px = Int(size * 2)
        Group {
            if brandKind == "text" {
                let t = brandText.trimmingCharacters(in: .whitespacesAndNewlines)
                Image(nsImage: WebIconArt.image(WebIconArt.textRep(t.isEmpty ? "X" : t, colorHex: WebIconArt.hex(brandColor), pixels: px), points: size))
                    .resizable()
            } else if brandKind == "image", let f = brandFile {
                if let img = NSImage(data: f.data) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: f.isSVG ? .fit : .fill)
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            } else if brandKind == "image", brand?.icon.kind == "image", let url = savedIconURL {
                AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            } else {
                Image(nsImage: WebIconArt.image(WebIconArt.standardRep(pixels: px), points: size)).resizable()
            }
        }
        .frame(width: size, height: size)
        .clipped()
    }

    /// 데몬이 주는 지금 아이콘 (토큰 없이 받는 공개 주소)
    private var savedIconURL: URL? {
        var c = URLComponents(url: XitaBridge.base, resolvingAgainstBaseURL: false)
        c?.path = "/app/icon.png"
        c?.queryItems = [URLQueryItem(name: "v", value: String(brand?.icon.version ?? 0))]
        return c?.url
    }

    private func applyBrand(_ b: WebBrand) {
        brand = b
        brandTitle = b.title
        brandKind = b.icon.kind
        if let t = b.icon.text { brandText = t }
        if let c = b.icon.color.flatMap(WebIconArt.color(hex:)) { brandColor = c }
        brandFile = nil
    }

    private func pickBrandImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .svg]
        panel.message = "xita 웹 아이콘으로 쓸 이미지 (PNG · JPEG · SVG, 1MB 이하)"
        panel.prompt = "선택"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        brandError = nil
        do {
            brandFile = try PickedWebIcon(url: url)
        } catch {
            brandError = "\(error)"
        }
    }

    /// 고른 값으로 아이콘 바꿈을 만든다 (틀리면 이유를 brandError 에)
    private func brandChange() -> WebBrandIconChange? {
        switch brandKind {
        case "image":
            if let f = brandFile { return .image(mime: f.mime, data: f.data, png: WebIconArt.squarePNG(f.data, fit: f.isSVG)) }
            if brand?.icon.kind == "image" { return .keep }
            brandError = "이미지 파일을 고르세요"
            return nil
        case "text":
            let t = brandText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { brandError = "아이콘 글자를 적으세요"; return nil }
            guard t.count <= 2 else { brandError = "아이콘 글자는 1~2자(또는 이모지 하나)까지입니다"; return nil }
            let hex = WebIconArt.hex(brandColor)
            return .text(t, color: hex, png: WebIconArt.png(WebIconArt.textRep(t, colorHex: hex)))
        default:
            return brand?.icon.kind == "default" ? .keep : .standard
        }
    }

    private func saveBrand() {
        brandError = nil
        guard let change = brandChange() else { return }
        let title = brandTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        sendBrand(title: title.isEmpty ? nil : title, icon: change)
    }

    private func resetBrand() {
        let alert = NSAlert()
        alert.messageText = "웹 이름과 아이콘을 기본(Xita)으로 되돌릴까요?"
        alert.informativeText = "올린 이미지는 지워집니다."
        alert.addButton(withTitle: "되돌리기")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        brandError = nil
        sendBrand(title: nil, icon: .standard)
    }

    private func sendBrand(title: String?, icon: WebBrandIconChange) {
        brandSaving = true
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setWebBrand(title: title, icon: icon) } }.value
            brandSaving = false
            switch r {
            case let .success(b):
                applyBrand(b)
                brandSaved = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { brandSaved = false }
            case let .failure(e):
                brandError = "xita 웹 이름·아이콘을 저장하지 못했습니다 — \(WebIconArt.message(e))"
            }
        }
    }

    private func setWeb(_ on: Bool) {
        webOn = on
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.setWebEnabled(on) } }.value
            if case let .failure(e) = r {
                webOn = !on
                connError = "xita 웹 설정을 바꾸지 못했습니다 — 데몬이 최신인지 확인하세요 (\(e))"
            }
        }
    }

    // ---- 에이전트 위임 · 외부 서비스 ----------------------------------------------

    private var agentSection: some View {
        XSection("에이전트에게 맡기기") {
            XCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("할 일 화면의 '작업 시작'이나 '에이전트에게 맡기기'를 누르면, 할 일 내용(목표·범위·완료 기준·결정)을 위임 문서로 만들어 폴더에 두고 터미널 창에서 코딩 에이전트를 엽니다.")
                        .font(.callout).foregroundStyle(.secondary).lineSpacing(XUI.lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text("실행 명령").font(.callout.weight(.medium)).frame(width: 110, alignment: .leading)
                            TextField("xita", text: $agentCmd).textFieldStyle(.roundedBorder)
                        }
                        Text("터미널에서 실행할 코딩 에이전트. 비우면 xita cli 로 `xita chat \"/work <할 일>\"` 을 실행해 할 일을 진행 중으로 옮기고 세션과 잇습니다. claude·codex·opencode 같은 다른 에이전트를 적으면 위임 문서를 읽고 하라는 말과 함께 실행합니다.")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 122).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            Text("기본 전달 폴더").font(.callout.weight(.medium)).frame(width: 110, alignment: .leading)
                            TextField("~/Desktop", text: $defaultDest).textFieldStyle(.roundedBorder)
                        }
                        Text("위임 문서를 두고 에이전트를 여는 폴더. 보통은 제품의 저장소 폴더를 쓰고, 제품에 저장소가 없을 때만 이 폴더를 씁니다.")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 122).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        if agentSaved { Text("저장됨").font(.caption).foregroundStyle(.green) }
                        Button("저장") {
                            model.saveSettings(.init(agentCmd: agentCmd, defaultDest: defaultDest))
                            agentSaved = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { agentSaved = false }
                        }
                    }
                }
            }
        }
    }

    private var integrationsSection: some View {
        XSection("외부 서비스") {
            VStack(spacing: 0) {
                integrationRow("github", name: "GitHub",
                               help: "제품마다 저장소(폴더의 origin)의 열린 이슈·PR·최신 릴리스·CI 결과를 모으고, 이슈를 할 일로 가져옵니다. 이 맥의 gh 에 로그인돼 있으면 자동으로 연결됩니다. 직접 넣으려면 GitHub › Settings › Developer settings › Fine-grained token (Contents·Issues·Pull requests·Actions 읽기).")
                XRowDivider(inset: XUI.pad)
                integrationRow("linear", name: "Linear",
                               help: "제품과 이름이 같은 프로젝트(또는 제품 정보의 Linear 프로젝트)의 열린 이슈 수를 모으고, 이슈를 할 일로 가져옵니다. Linear › Settings › Security & access › Personal API keys 에서 만든 키를 넣으세요.")
            }
            .xCardSurface()
        }
    }

    private func integrationRow(_ service: String, name: String, help: String) -> some View {
        let st = integrations[service] ?? IntegrationStatus()
        let ok = st.configured && st.error == nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                statusIcon(ok)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.callout.weight(.medium))
                    Text(statusText(st)).font(.caption).foregroundStyle(st.error == nil ? Color.secondary : Color.red)
                }
                Spacer()
                if st.configured && (st.source == "file" || st.source == "keychain") {
                    Button("끊기") { disconnect(service) }.controlSize(.small)
                }
            }
            Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 32)
            /* 변경 전 정책: 토큰 칸은 연결이 안 됐거나 source 가 "file" 일 때만 보였다. 데몬이 표시용 이름을 보내 "file" 과 맞지 않아
             *   연결 뒤에는 칸도 끊기 버튼도 사라져 토큰을 바꾸거나 다시 연결할 수 없었다.
             * 변경 후 정책: 환경변수로 연결된 경우(여기서 바꿀 수 없음)만 빼고 늘 토큰 칸을 둔다. gh 로그인 위에도 저장한 토큰이 우선한다.
             *   끊기는 저장한 토큰(auth.toml·키체인)일 때 보이고, 끊은 뒤에도 남는 출처는 알려 준다.
             * 변경 이유: 연결 해제 뒤 다시 연동할 수 없다는 제보 (소유자 2026-11-02).
             * 영향 범위: 설정 › 외부 서비스 GitHub·Linear 행. */
            if st.source != "env" {
                HStack {
                    SecureField(ok ? "새 토큰으로 바꾸기" : "토큰", text: Binding(get: { tokens[service] ?? "" }, set: { tokens[service] = $0 }))
                        .textFieldStyle(.roundedBorder)
                    Button(connecting == service ? "확인 중…" : "연결") { connect(service) }
                        .disabled(connecting != nil || (tokens[service] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.leading, 32)
            }
        }
        .padding(.horizontal, XUI.pad)
        .padding(.vertical, 12)
    }

    private func statusText(_ st: IntegrationStatus) -> String {
        guard st.configured else { return "연결 안 됨" }
        if let e = st.error { return "토큰이 맞지 않습니다 — \(e)" }
        let src = ["gh": " (이 맥의 gh 로그인)", "env": " (환경변수)", "keychain": " (키체인)"][st.source ?? ""] ?? ""
        return "연결됨 · \(st.account ?? "")\(src)"
    }

    private func connect(_ service: String) {
        let t = (tokens[service] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        connecting = service
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.saveIntegration(service, token: t) } }.value
            connecting = nil
            switch r {
            case .success:
                tokens[service] = ""
                connError = nil
            case let .failure(e):
                connError = "\(service == "github" ? "GitHub" : "Linear") 를 연결하지 못했습니다 — \(e)"
            }
            await reload()
        }
    }

    private func disconnect(_ service: String) {
        do {
            let still = try XitaBridge().removeIntegration(service)
            if let s = still, let what = ["env": "환경변수", "gh": "이 맥의 gh 로그인 (터미널에서 gh auth logout)"][s] {
                connError = "저장한 토큰은 지웠지만 \(what)이 남아 있어 계속 연결됩니다"
            }
        } catch { connError = "끊지 못했습니다 — \(error)" }
        Task { await reload() }
    }

    private func reload() async {
        agentCmd = model.loadSettings().agentCmd
        defaultDest = model.loadSettings().defaultDest
        let bridge = XitaBridge()
        let s = await Task.detached { Result { try bridge.portfolioSettings() } }.value
        let p = await Task.detached { Result { try bridge.providers() } }.value
        switch s {
        case let .success(v):
            conn = v.0
            present = v.1
        case let .failure(e):
            connError = "연결 설정을 읽지 못했습니다 — 데몬이 최신인지 확인하세요 (\(e))"
        }
        if case let .success(v) = p { providers = v }
        bucket = conn.playSalesBucket ?? ""
        if let i = await Task.detached(operation: { try? bridge.integrations() }).value { integrations = i }
        if let w = await Task.detached(operation: { try? bridge.webEnabled() }).value { webOn = w }
        // 옛 데몬은 경로가 없어 nil — 이름·아이콘 칸을 숨긴다
        if let b = await Task.detached(operation: { try? bridge.webBrand() }).value { applyBrand(b) }
        update = await Task.detached(operation: { try? bridge.updateChannel() }).value ?? nil
        remoteWeb = await Task.detached(operation: { try? bridge.remoteWebURL() }).value ?? nil
        await reloadSections()
    }
}

/// 연결된 provider 한 줄 — 모델 수·키 상태, 모델 목록 새로 받기, 연결 끊기
struct ProviderRow: View {
    let provider: ProviderList.Provider
    let onChange: () -> Void
    let onError: (String) -> Void
    @State private var busy = false
    @State private var confirm = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: provider.key == "missing" ? "key.slash" : "cpu")
                .foregroundStyle(provider.key == "missing" ? .orange : .secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.id).font(.callout.weight(.medium))
                Text([provider.api, "모델 \((provider.models ?? []).count)개", provider.key == "missing" ? "키 없음" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(provider.key == "missing" ? .orange : .secondary)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            Button("모델 새로 받기") { refresh() }.controlSize(.small).disabled(busy)
            if provider.editable == true {
                Button("끊기", role: .destructive) { confirm = true }.controlSize(.small)
            }
        }
        .padding(.horizontal, XUI.pad)
        .padding(.vertical, 10)
        .confirmationDialog("\(provider.id) 연결을 끊을까요?", isPresented: $confirm) {
            Button("끊기", role: .destructive) {
                do { try XitaBridge().disconnectProvider(provider.id); onChange() }
                catch { onError("연결을 끊지 못했습니다 — \(error)") }
            }
        } message: {
            Text("저장한 키도 지웁니다.")
        }
    }

    private func refresh() {
        busy = true
        let id = provider.id
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.refreshModels(id) } }.value
            busy = false
            if case let .failure(e) = r { onError("모델 목록을 받지 못했습니다 — \(e)") }
            onChange()
        }
    }
}

/// 모델 연결 추가 — 프리셋 고르고 이름·주소·키
struct ProviderConnectSheet: View {
    let presets: [ProviderList.Preset]
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var presetId = ""
    @State private var name = ""
    @State private var baseURL = ""
    @State private var api = "openai-chat"
    @State private var key = ""
    @State private var busy = false
    @State private var error: String?

    private var preset: ProviderList.Preset? { presets.first { $0.id == presetId } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("모델 연결 추가").font(.title3.weight(.semibold))
                .padding(.horizontal, 24).padding(.top, 20)
            Form {
                Picker("서비스", selection: $presetId) {
                    Text("고르세요").tag("")
                    ForEach(presets) { p in Text(p.label ?? p.id).tag(p.id) }
                }
                .onChange(of: presetId) { _, _ in
                    name = presetId
                    baseURL = preset?.baseUrl ?? ""
                    api = (preset?.api ?? "").isEmpty ? "openai-chat" : (preset?.api ?? "openai-chat")
                }
                TextField("이름", text: $name, prompt: Text("다른 연결과 겹치지 않는 이름"))
                if (preset?.baseUrl ?? "").isEmpty && !presetId.isEmpty {
                    TextField("주소", text: $baseURL, prompt: Text("https://…/v1"))
                    Picker("형식", selection: $api) {
                        Text("OpenAI Chat").tag("openai-chat")
                        Text("OpenAI Responses").tag("openai-responses")
                        Text("Anthropic Messages").tag("anthropic-messages")
                    }
                }
                if preset?.key != "none" {
                    SecureField(preset?.key == "optional" ? "API 키 (없으면 비워 두기)" : "API 키", text: $key)
                }
            }
            .formStyle(.grouped)
            HStack {
                if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "연결 중…" : "연결") { connect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || presetId.isEmpty || name.isEmpty || (preset?.key == "required" && key.isEmpty))
            }
            .padding(.horizontal, 24).padding(.bottom, 20)
        }
        .frame(width: 480)
    }

    private func connect() {
        busy = true
        error = nil
        let (p, n, a, u, k) = (presetId, name, api, baseURL, key)
        Task {
            let bridge = XitaBridge()
            let r = await Task.detached { Result { try bridge.connectProvider(preset: p, id: n, api: a, baseURL: u, key: k) } }.value
            busy = false
            switch r {
            case .success:
                done()
                dismiss()
            case let .failure(e):
                error = "연결하지 못했습니다 — \(e)"
            }
        }
    }
}

// MARK: - xita 웹 아이콘

/// 고른 아이콘 이미지 파일 (PNG·JPEG·SVG, 1MB 까지 — 데몬과 같은 상한)
struct PickedWebIcon: Equatable {
    static let maxBytes = 1024 * 1024
    let name: String
    let mime: String
    let data: Data
    var isSVG: Bool { mime == "image/svg+xml" }

    struct Rejected: Error, CustomStringConvertible {
        let description: String
    }

    init(url: URL) throws {
        let mimes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "svg": "image/svg+xml"]
        guard let mime = mimes[url.pathExtension.lowercased()] else { throw Rejected(description: "PNG · JPEG · SVG 파일만 쓸 수 있습니다") }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maxBytes else { throw Rejected(description: "1MB 이하 파일을 고르세요 (지금 \(data.count / 1024)KB)") }
        self.init(name: url.lastPathComponent, mime: mime, data: data)
    }

    init(name: String, mime: String, data: Data) {
        self.name = name
        self.mime = mime
        self.data = data
    }
}

/// xita 웹 아이콘 그리기 — 데몬 SVG·xita 웹 canvas 와 같은 모양:
/// 둥근 사각형(한 변 × 0.27 모서리), 글자는 가운데(한 글자 300/512, 두 글자 220/512 크기), 글자색은 바탕 밝기 YIQ 160 으로 흰·검정
enum WebIconArt {
    static let radius: CGFloat = 0.27

    static func rgb(_ hex: String) -> (Int, Int, Int)? {
        guard hex.count == 7, hex.hasPrefix("#"), hex.dropFirst().allSatisfy(\.isHexDigit),
              let n = Int(hex.dropFirst(), radix: 16) else { return nil }
        return ((n >> 16) & 255, (n >> 8) & 255, n & 255)
    }

    static func color(hex: String) -> Color? {
        rgb(hex).map { Color(.sRGB, red: Double($0.0) / 255, green: Double($0.1) / 255, blue: Double($0.2) / 255) }
    }

    static func hex(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 10 / 255, green: 132 / 255, blue: 1, alpha: 1)
        let v = [c.redComponent, c.greenComponent, c.blueComponent].map { min(255, max(0, Int(($0 * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", v[0], v[1], v[2])
    }

    /// 밝은 바탕이면 검은 글자 (데몬 `ink`·xita 웹 `brandInk` 와 같은 기준)
    static func darkInk(_ hex: String) -> Bool {
        guard let (r, g, b) = rgb(hex) else { return false }
        return r * 299 + g * 587 + b * 114 >= 160_000
    }

    private static func srgb(_ hex: String) -> NSColor {
        let (r, g, b) = rgb(hex) ?? (10, 132, 255)
        return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    /// 투명 바탕의 sRGB 비트맵에 그린다 (좌표는 픽셀, 원점은 왼쪽 아래). sRGB 라 `#RRGGBB` 가 웹과 같은 값으로 남는다
    static func canvas(width: Int, height: Int, _ draw: (CGRect) -> Void) -> NSBitmapImageRep? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB), let cg = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        cg.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
        draw(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return cg.makeImage().map { NSBitmapImageRep(cgImage: $0) }
    }

    static func bitmap(_ px: Int, _ draw: (CGRect) -> Void) -> NSBitmapImageRep? {
        canvas(width: px, height: px, draw)
    }

    private static func rounded(_ r: CGRect) -> NSBezierPath {
        NSBezierPath(roundedRect: r, xRadius: r.width * radius, yRadius: r.width * radius)
    }

    /// 가운데에 글자 (글리프 모양 기준으로 가운데, 모양이 없는 이모지는 글자 줄 높이 기준)
    private static func center(_ text: String, in r: CGRect, size: CGFloat, ink: NSColor) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let font = NSFont.systemFont(ofSize: size, weight: .bold)
        let attr = NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.cgColor,
        ])
        let line = CTLineCreateWithAttributedString(attr)
        var b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        if b.isEmpty || b.width < 1 { b = CTLineGetBoundsWithOptions(line, []) }
        ctx.textPosition = CGPoint(x: r.midX - b.midX, y: r.midY - b.midY)
        CTLineDraw(line, ctx)
    }

    static func textRep(_ text: String, colorHex: String, pixels: Int = 512) -> NSBitmapImageRep? {
        bitmap(pixels) { r in
            srgb(colorHex).setFill()
            rounded(r).fill()
            let scale: CGFloat = text.count >= 2 ? 220 : 300
            center(text, in: r, size: r.width * scale / 512, ink: darkInk(colorHex) ? srgb("#111111") : .white)
        }
    }

    /// 내장 기본 아이콘 (데몬 DEFAULT_SVG·사이드바 브랜드 마크와 같은 모양)
    static func standardRep(pixels: Int = 512) -> NSBitmapImageRep? {
        bitmap(pixels) { r in
            NSGradient(starting: srgb("#5E5CE6"), ending: srgb("#0A84FF"))?.draw(in: rounded(r), angle: -45)
            center("X", in: r, size: r.width * 0.5, ink: .white)
        }
    }

    /// 고른 이미지 → 512px 정사각형 PNG. 사진은 가운데를 잘라 채우고(`fit` 이 아니면), SVG 는 비율을 지켜 안에 넣는다.
    /// NSImage 가 못 읽는 SVG 면 nil — 그러면 PNG 없이 보내 데몬이 SVG 를 그대로 쓴다
    static func squarePNG(_ data: Data, fit: Bool) -> Data? {
        guard let img = NSImage(data: data), img.size.width > 0, img.size.height > 0 else { return nil }
        let (w, h) = (img.size.width, img.size.height)
        return png(bitmap(512) { r in
            if fit {
                let s = r.width / max(w, h)
                img.draw(in: CGRect(x: (r.width - w * s) / 2, y: (r.height - h * s) / 2, width: w * s, height: h * s))
            } else {
                let s = min(w, h)
                img.draw(in: r, from: CGRect(x: (w - s) / 2, y: (h - s) / 2, width: s, height: s), operation: .copy, fraction: 1)
            }
        })
    }

    static func png(_ rep: NSBitmapImageRep?) -> Data? {
        rep?.representation(using: .png, properties: [:])
    }

    static func image(_ rep: NSBitmapImageRep?, points: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: points, height: points))
        if let rep { img.addRepresentation(rep) }
        return img
    }

    /// 데몬 오류(`HTTP 400 {"error":"…"}`)에서 사람이 읽을 문장만
    static func message(_ e: Error) -> String {
        let raw = "\(e)"
        if let i = raw.firstIndex(of: "{"),
           let obj = try? JSONSerialization.jsonObject(with: Data(raw[i...].utf8)) as? [String: Any],
           let msg = obj["error"] as? String {
            return msg
        }
        return raw
    }
}
