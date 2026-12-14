import SwiftUI
import AppKit
import XitaCoreBridge

/* 제품 정보 시트
 * 변경 전 정책: 운영 프로필(운영 상태·플랫폼·배포처·저장소 주소·비전)은 '운영' 탭 폼, 저장소 폴더·수익 모델·
 *   스토어 트랙은 화면에서 고칠 수 없었고(옛 서버가 써 둔 값), GitHub 관측은 '되는 것' 탭에 있었다.
 * 변경 후 정책: 제품 정보는 이 시트 하나에서 고친다 — 종류(app_type, 비우면 저장소에서 추정)·패키지명·bundle id·
 *   AdMob 앱 ID·서비스 주소·저장소 폴더·묶음(portfolio)·운영 상태·수익 모델·플랫폼·배포처·비전·보관.
 *   바뀐 필드만 op 하나로 저장한다. GitHub 저장소·Linear 프로젝트 연결(비우면 자동)도 여기. Figma 관측은 없앴다.
 * 변경 이유: 종류·패키지명으로 스토어 버전·수익·크래시를 자동으로 모으기 위해 (사용자 요청), 입력은 한곳에.
 * 영향 범위: product frontmatter 필드 (새: app_type·package·bundle_id·admob_app_id·web_url). 데몬 수집이 읽는다. */
struct ProductInfoSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let product: AppModel.Item

    @State private var fields: [String: String] = [:]
    @State private var original: [String: String] = [:]

    private static let keys = [
        "name", "app_type", "package", "bundle_id", "admob_app_id", "web_url", "repo_path", "portfolio",
        "production_status", "monetization", "platforms", "deployments", "vision", "archived", "github_repo", "linear_project",
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("제품 정보").font(.title3.weight(.semibold))
                Spacer()
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 8)
            Form {
                Section("기본") {
                    TextField("이름", text: binding("name"))
                    Picker("종류", selection: binding("app_type")) {
                        Text(detectedLabel).tag("")
                        ForEach(XUI.appTypes, id: \.self) { t in
                            Label(XUI.appTypeLabel(t), systemImage: XUI.appTypeIcon(t)).tag(t)
                        }
                    }
                    Picker("운영 상태", selection: binding("production_status")) {
                        Text("정하지 않음").tag("")
                        ForEach(["DEVELOPMENT", "BETA", "PRODUCTION", "MAINTENANCE", "RETIRED"], id: \.self) { s in
                            Text(XUI.termStatus(s)).tag(s)
                        }
                    }
                    TextField("수익 모델", text: binding("monetization"), prompt: Text("예: 무료+광고, 유료 ₩13,000, 구독"))
                    /* 묶음: 직접 적거나 지금 있는 묶음 중에서 고른다 (사용자 요청) */
                    HStack {
                        TextField("묶음", text: binding("portfolio"), prompt: Text("사이드바에서 묶어 보일 이름 (선택)"))
                        Menu {
                            ForEach(groups, id: \.self) { g in
                                Button(g) { fields["portfolio"] = g }
                            }
                            if !groups.isEmpty { Divider() }
                            Button("묶음 없음") { fields["portfolio"] = "" }
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("지금 있는 묶음에서 고르기")
                    }
                }
                Section {
                    TextField("패키지명", text: binding("package"), prompt: Text(placeholder("package", "com.example.app")))
                    TextField("Bundle ID", text: binding("bundle_id"), prompt: Text("App Store 앱이면 com.example.app"))
                    TextField("AdMob 앱 ID", text: binding("admob_app_id"), prompt: Text(placeholder("admob_app_id", "ca-app-pub-…~…")))
                    TextField("서비스 주소", text: binding("web_url"), prompt: Text("https://…"))
                } header: {
                    Text("스토어·수익 연결")
                } footer: {
                    Text("비워 두면 저장소에서 찾은 값을 씁니다. 패키지명으로 Play 버전·크래시·리뷰를, Bundle ID 로 App Store 버전을, AdMob 앱 ID 로 수익을 모읍니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    HStack {
                        TextField("폴더", text: binding("repo_path"), prompt: Text("~/workspace/my-app"))
                        Button("고르기…", action: pickFolder)
                    }
                    if let cs = model.metrics(product.id)?.components, cs.count > 1 {
                        ForEach(cs) { c in
                            LabeledContent {
                                Text(c.package ?? c.bundleId ?? "").font(.caption).foregroundStyle(.secondary)
                            } label: {
                                Label("\(c.name) · \(XUI.appTypeLabel(c.appType))", systemImage: XUI.appTypeIcon(c.appType))
                            }
                        }
                    }
                } header: {
                    Text("저장소")
                } footer: {
                    Text("앱·웹·CLI 가 한 저장소(모노레포)나 한 폴더 아래 여러 저장소에 있으면, 맨 위 폴더를 고르세요. 앱 단위를 찾아 각각 버전·스토어·미배포를 봅니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("운영") {
                    TextField("플랫폼", text: binding("platforms"), prompt: Text("iOS · Android · 웹"))
                    TextField("배포처", text: binding("deployments"), prompt: Text("예: Play 스토어; 홈페이지; Homebrew"), axis: .vertical)
                        .lineLimit(1...4)
                    TextField("비전", text: binding("vision"), prompt: Text("이 제품이 왜 있는가"), axis: .vertical)
                        .lineLimit(1...4)
                    Toggle("보관 (목록에서 내림)", isOn: Binding(
                        get: { PortfolioCard.parseBool(fields["archived"]) },
                        set: { fields["archived"] = $0 ? "true" : "false" }
                    ))
                }
                Section {
                    TextField("GitHub 저장소", text: binding("github_repo"),
                              prompt: Text(model.metrics(product.id)?.githubRepo.map { "찾음: \($0)" } ?? "owner/repo"))
                    TextField("Linear 프로젝트", text: binding("linear_project"),
                              prompt: Text(model.metrics(product.id)?.linear?.project.map { "찾음: \($0)" } ?? "프로젝트 이름·id·주소"))
                } header: {
                    Text("외부 서비스")
                } footer: {
                    Text("비워 두면 GitHub 는 저장소 폴더의 origin, Linear 는 이름이 같은 프로젝트를 씁니다. Linear 는 프로젝트 주소를 그대로 붙여 넣어도 됩니다. 연결은 설정 › 외부 서비스에서 합니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                if let err = model.lastError { Text(err).font(.caption).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("취소") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("저장") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(changed.isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        /* 시트 높이는 창을 넘지 않게 (변경, 2026-12-01)
         * 변경 전 정책: 높이를 680으로 박아 두었다. 앱 관리 화면의 최소 창 높이가 640이라, 창을 최소로 줄이면
         *   시트가 부모 창 아래로 40px 삐져나갔다(실측). 창이 화면 아래쪽에 있으면 시트 끝이 화면 밖으로 나간다.
         * 변경 후 정책: 680은 이상적인 높이로 두고 상한으로만 쓴다 — 창이 작으면 제안된 높이에 맞춰 줄어든다.
         *   안의 Form 이 이미 스크롤하므로 내용이 잘리지 않는다.
         * 변경 이유: 앱 모달(시트)이 경계 밖으로 나가는 문제 전수 확인 (소유자 2026-12-01).
         * 영향 범위: 제품 정보 시트의 높이만. 폭·내용·저장 동작은 그대로. */
        .frame(minWidth: 560, idealWidth: 560, maxWidth: 560, minHeight: 360, idealHeight: 680, maxHeight: 680)
        .onAppear(perform: load)
    }

    /// 지금 있는 묶음 이름들
    private var groups: [String] {
        Array(Set(model.portfolioCards.map(\.portfolio).filter { !$0.isEmpty })).sorted()
    }

    private var detectedLabel: String {
        if let m = model.metrics(product.id), m.appTypeSource == "detected", let t = m.appType {
            return "자동 (\(XUI.appTypeLabel(t)))"
        }
        return "자동"
    }

    /// 비운 칸에 저장소에서 찾은 값을 회색으로 보여 준다
    private func placeholder(_ key: String, _ fallback: String) -> String {
        let m = model.metrics(product.id)
        switch key {
        case "package": return m?.package.map { "찾음: \($0)" } ?? fallback
        case "admob_app_id": return m?.admobAppId.map { "찾음: \($0)" } ?? fallback
        default: return fallback
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { fields[key] ?? "" }, set: { fields[key] = $0 })
    }

    private var changed: [AppModel.KV] {
        Self.keys.compactMap { k in
            let now = (fields[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let was = original[k] ?? ""
            return now == was ? nil : AppModel.KV(k, k == "deployments" ? now.replacingOccurrences(of: "\n", with: ";") : now)
        }
    }

    private func load() {
        let p = model.profile(product.id)
        var f: [String: String] = [:]
        for k in Self.keys {
            let v = PortfolioCard.clean(p[k])
            f[k] = k == "deployments" ? v.split(separator: ";").joined(separator: "\n") : v
        }
        if (f["name"] ?? "").isEmpty { f["name"] = product.name }
        fields = f
        original = f.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        original["deployments"] = PortfolioCard.clean(p["deployments"])
    }

    private func save() {
        let kv = changed
        guard !kv.isEmpty else { return dismiss() }
        do {
            try model.updateProduct(id: product.id, fields: kv)
            guard model.lastError == nil else { return }
            model.loadPortfolio()
            dismiss()
        } catch {
            model.lastError = "저장하지 못했습니다 — \(error)"
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        if panel.runModal() == .OK, let url = panel.url {
            fields["repo_path"] = url.path
        }
    }
}
