import SwiftUI
import AppKit
import XitaCoreBridge

/* 제품 개요의 GitHub · Linear 카드
 * 변경 전 정책: 외부 서비스는 정보 시트에서 저장소 이름을 적고 '관측'을 눌러 참조 문서를 만드는 것뿐이었다 (환경변수 토큰).
 * 변경 후 정책: 데몬이 모은 저장소 요약(열린 이슈·PR·최신 릴리스·CI)과 Linear 프로젝트 이슈 수를 보여 주고,
 *   '이슈 가져오기'로 열린 이슈를 골라 이 제품의 아이디어 할 일로 만든다 (`source_url` 에 이슈 주소, 이미 가져온 것은 막는다).
 * 추가 (2026-11-20): 이슈를 골라 바로 작업을 시작한다 — 가져온 이슈면 그 할 일을, 아니면 만들어서 시작한다.
 *   시작 창에서 모델·effort 와 함께 추가 지침을 적을 수 있다. GitHub 카드의 'PR·Actions' 는 열린 PR(검사 상태 포함)과
 *   Actions 실행 목록을 요청 때 바로 읽어 보여 준다.
 * 변경 이유: 외부 이슈를 xita 작업으로 이어 바로 시작하고, PR·CI 상황을 제품 화면에서 확인하기 위해 (소유자 요청).
 * 영향 범위: 할 일 생성(기존 op) + `source_url` 필드 + 작업 시작(`/v1/runs` 추가 지침) + GitHub 상세 읽기. */
struct ExternalCards: View {
    @EnvironmentObject private var model: AppModel
    let product: AppModel.Item

    private enum Sheet: Identifiable {
        case issues(String)
        case start(AppModel.Item)
        case github

        var id: String {
            switch self {
            case .issues(let s): return "issues-\(s)"
            case .start(let c): return "start-\(c.id)"
            case .github: return "github"
            }
        }
    }

    @State private var sheet: Sheet?

    var body: some View {
        let m = model.metrics(product.id)
        if m?.github != nil || m?.linear != nil {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: XUI.gap, alignment: .top)], alignment: .leading, spacing: XUI.gap) {
                if let g = m?.github { githubCard(g) }
                if let l = m?.linear { linearCard(l) }
            }
            .sheet(item: $sheet) { s in
                switch s {
                case .issues(let service):
                    ImportIssuesSheet(product: product, service: service) { sheet = .start($0) }
                case .start(let c):
                    StartWorkSheet(change: c) { choice, instruction in
                        do {
                            try model.startWork(c, choice: choice, instruction: instruction)
                        } catch {
                            model.lastError = AppModel.runLimitNote(error) ?? "작업을 시작하지 못했습니다 — \(error)"
                        }
                    }
                case .github:
                    GitHubStatusSheet(product: product)
                }
            }
        }
    }

    private func githubCard(_ g: ProductMetrics.GitHub) -> some View {
        XCard("GitHub", trailing: AnyView(
            HStack(spacing: 8) {
                if let u = g.url, let url = URL(string: u) {
                    Button("열기") { NSWorkspace.shared.open(url) }.buttonStyle(.link)
                }
                Button("PR·Actions") { sheet = .github }.controlSize(.small)
                Button("이슈 가져오기") { sheet = .issues("github") }.controlSize(.small).disabled(g.error != nil)
            }
        )) {
            VStack(alignment: .leading, spacing: 10) {
                Text(g.repo ?? "").font(.callout.monospaced()).foregroundStyle(.secondary)
                if let e = g.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                } else {
                    HStack(spacing: 24) {
                        stat("열린 이슈", "\(g.openIssues ?? 0)")
                        stat("열린 PR", "\(g.openPrs ?? 0)")
                        stat("최신 릴리스", g.release?.tag ?? "—")
                    }
                    if let ci = g.ci {
                        let ok = ci.conclusion == "success"
                        let running = ci.status != "completed"
                        Label("\(ci.name ?? "CI") · \(running ? "도는 중" : ok ? "통과" : ci.conclusion == "failure" ? "실패" : (ci.conclusion ?? "-"))\(ci.date.map { " · \($0)" } ?? "")",
                              systemImage: running ? "clock" : ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .font(.callout)
                            .foregroundStyle(running ? Color.secondary : ok ? Color.green : Color.red)
                    }
                }
            }
        }
    }

    private func linearCard(_ l: ProductMetrics.Linear) -> some View {
        XCard("Linear", trailing: AnyView(
            Button("이슈 가져오기") { sheet = .issues("linear") }.controlSize(.small).disabled(l.error != nil)
        )) {
            VStack(alignment: .leading, spacing: 10) {
                Text(l.project ?? "").font(.callout).foregroundStyle(.secondary)
                if let e = l.error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                } else {
                    HStack(spacing: 24) {
                        stat("열린 이슈", "\(l.open ?? 0)")
                        stat("진행 중", "\(l.inProgress ?? 0)")
                    }
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }
}

/// 열린 이슈를 골라 할 일(아이디어)로 가져오거나, 골라 바로 작업을 시작한다
struct ImportIssuesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let product: AppModel.Item
    let service: String
    /// 이슈에서 '시작'을 누르면 그 할 일로 시작 창을 연다
    let onStart: (AppModel.Item) -> Void
    @State private var target = ""
    @State private var issues: [ExternalIssue] = []
    @State private var picked = Set<String>()
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(service == "github" ? "GitHub" : "Linear") 이슈").font(.title3.weight(.semibold))
            Text(target.isEmpty ? " " : "\(target) · 고른 이슈를 '\(product.name)'의 아이디어 할 일로 만들거나, '시작'으로 바로 작업에 들어갑니다")
                .font(.callout).foregroundStyle(.secondary)
            if let error { ErrorBanner(text: error) }
            if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if issues.isEmpty && error == nil {
                XEmpty("열린 이슈가 없습니다", icon: "checkmark.circle")
            } else {
                List(issues) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { picked.contains(i.id) },
                            set: { on in if on { picked.insert(i.id) } else { picked.remove(i.id) } }
                        ))
                        .labelsHidden().toggleStyle(.checkbox).disabled(i.imported == true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(i.key ?? "") \(i.title ?? "")").lineLimit(2)
                            Text([i.state, i.createdAt, (i.labels ?? []).joined(separator: ", ")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if i.imported == true { XPill("가져옴", color: .green) }
                        Button(i.imported == true ? "이어서 시작" : "가져와서 시작") { startIssue(i) }
                            .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
                /* 목록 높이는 남는 칸에 맞춘다 (변경, 2026-11-30)
                 * 변경 전 정책: 시트가 480pt 고정인데 목록에 minHeight 260 을 박아 두었다. 오류 띠(ErrorBanner)나
                 *   저장소 안내가 길어지면 합계가 480 을 넘어 단추 행이 시트 밖으로 밀렸다.
                 * 변경 후 정책: 목록은 남는 높이를 쓰되 120pt까지 줄 수 있다 — 안내·오류가 커져도 단추가 시트 안에 남는다.
                 * 변경 이유: 모달(시트) 요소가 경계 밖으로 삐져나오는 문제를 다른 곳에서도 함께 고친다 (소유자 2026-11-30).
                 * 영향 범위: 이슈 가져오기 시트의 세로 배치만. 목록 내용·가져오기 동작은 그대로. */
                .frame(minHeight: 120, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("\(picked.count)개 가져오기") { importPicked() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 620, height: 480)
        .task { await load() }
    }

    private func load() async {
        let (s, p) = (service, product.id)
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.externalIssues(s, product: p) } }.value
        loading = false
        switch r {
        case let .success(v):
            target = v.target
            issues = v.issues
        case let .failure(e):
            error = "이슈를 읽지 못했습니다 — \(e)"
        }
    }

    /// 이슈 하나를 작업으로 시작한다. 이미 가져온 것이면 그 할 일로, 아니면 만들어서 시작 창을 연다
    private func startIssue(_ i: ExternalIssue) {
        if i.imported == true {
            if let cid = i.change, let existing = model.item("changes", cid) {
                onStart(existing)
            } else {
                error = "이미 가져온 이슈인데 할 일을 찾지 못했습니다 — 할 일 화면에서 직접 시작하세요"
            }
            return
        }
        let title = (i.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        do {
            let made = try makeChange(i, title: title)
            if let made, let item = model.item("changes", made) {
                onStart(item)
            } else {
                error = "할 일을 찾지 못했습니다"
            }
        } catch {
            self.error = "작업을 만들지 못했습니다 — \(error)"
        }
    }

    /// 이슈를 할 일(아이디어)로 만든다. 만든 할 일 id
    private func makeChange(_ i: ExternalIssue, title: String) throws -> String? {
        let why = [[i.key, i.url].compactMap { $0 }.joined(separator: " "), String((i.body ?? "").prefix(300))]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let id = try model.createChange(productId: product.id, title: title, intent: why)
        if let u = i.url { try model.updateChange(id: id, fields: [AppModel.KV("source_url", u)]) }
        return id
    }

    private func importPicked() {
        var made = 0
        for i in issues where picked.contains(i.id) {
            let title = (i.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            do {
                if try makeChange(i, title: title) != nil { made += 1 }
            } catch {
                self.error = "가져오지 못했습니다 — \(error)"
                return
            }
        }
        model.notice = AppModel.Notice(text: "이슈 \(made)개를 '\(product.name)'의 아이디어로 가져왔습니다", target: .tasks)
        dismiss()
    }
}

/// GitHub 저장소의 열린 PR · Actions 실행 (요청 때 바로 읽는다)
struct GitHubStatusSheet: View {
    @Environment(\.dismiss) private var dismiss
    let product: AppModel.Item
    @State private var status: GitHubStatus?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("GitHub · PR · Actions").font(.title3.weight(.semibold))
                    Text(status?.target ?? product.name).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Button("다시 읽기") { Task { await load() } }.controlSize(.small)
            }
            if let error { ErrorBanner(text: error) }
            if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 140)
            } else if status != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        section("열린 PR · \(status?.prs?.count ?? 0)") {
                            if (status?.prs ?? []).isEmpty {
                                Text("열린 PR 이 없습니다").font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(status?.prs ?? []) { p in prRow(p) }
                        }
                        section("Actions 실행") {
                            if (status?.runs ?? []).isEmpty {
                                Text("Actions 실행 기록이 없습니다").font(.callout).foregroundStyle(.secondary)
                            }
                            ForEach(status?.runs ?? []) { r in runRow(r) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            HStack { Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(24)
        .frame(width: 640, height: 560)
        .task { await load() }
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 8) { rows() }
        }
    }

    private func load() async {
        let p = product.id
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.githubStatus(product: p) } }.value
        loading = false
        switch r {
        case let .success(v):
            error = nil
            status = v
        case let .failure(e):
            error = "상황을 읽지 못했습니다 — \(e)"
        }
    }

    private func prRow(_ p: GitHubStatus.Pull) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            checksBadge(p.checks)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if p.draft == true { XPill("초안", color: .secondary) }
                    Text("\(p.key ?? "") \(p.title ?? "")").lineLimit(1)
                    if let u = p.url, let url = URL(string: u) {
                        Button("열기") { NSWorkspace.shared.open(url) }.buttonStyle(.link).font(.caption)
                    }
                }
                Text([p.branch, p.author, p.updatedAt].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func runRow(_ r: GitHubStatus.Run) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            runBadge(r)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(r.name ?? "").lineLimit(1)
                    if let u = r.url, let url = URL(string: u) {
                        Button("열기") { NSWorkspace.shared.open(url) }.buttonStyle(.link).font(.caption)
                    }
                }
                Text([r.branch, r.sha, r.actor, r.date].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    /// PR head 커밋의 검사 상태 (검사가 없거나 읽지 못했으면 점선)
    private func checksBadge(_ c: GitHubStatus.Pull.Checks?) -> some View {
        let (icon, color, label): (String, Color, String) = {
            switch c?.state {
            case "success": return ("checkmark.circle.fill", .green, "통과")
            case "failure", "error": return ("xmark.octagon.fill", .red, "실패")
            case "pending": return ("clock", .orange, "검사 중")
            default: return ("circle.dashed", .secondary, "검사 없음")
            }
        }()
        return Label(label, systemImage: icon).font(.callout).foregroundStyle(color)
    }

    private func runBadge(_ r: GitHubStatus.Run) -> some View {
        let running = r.status != "completed" && r.status != nil
        let (icon, color, label): (String, Color, String) = {
            if running { return ("clock", .orange, "도는 중") }
            switch r.conclusion {
            case "success": return ("checkmark.circle.fill", .green, "통과")
            case "failure": return ("xmark.octagon.fill", .red, "실패")
            default: return ("minus.circle", .secondary, r.conclusion ?? "-")
            }
        }()
        return Label(label, systemImage: icon).font(.callout).foregroundStyle(color)
    }
}
