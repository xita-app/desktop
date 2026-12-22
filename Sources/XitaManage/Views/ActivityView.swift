import SwiftUI
import XitaCoreBridge

/* 활동 화면 (새) — 웹 '활동'(#/activity) 이식
 * 변경 전 정책: 앱에는 전 제품을 묶은 커밋 목록·타임라인·전체 동기화가 없었다. 커밋은 제품 화면의 미배포 목록,
 *   기록은 제품 화면의 자취 타임라인으로 제품별로만 볼 수 있었다.
 * 변경 후 정책: 사이드바 '활동' 화면에서 커밋(저장소마다 최근 것을 날짜로 묶어)과 타임라인(xita 기록)을 제품으로 걸러 보고,
 *   오른쪽 위 '전체 동기화'를 누르면 저장소마다 git pull --ff-only 뒤 스토어 수집을 돌린다(진행 로그를 보여 주고 끝나면 목록을 다시 읽는다).
 * 변경 이유: 2026-11-06 웹에만 이식했던 화면을 앱에도 (소유자 2026-11-16).
 * 영향 범위: 새 화면 + 사이드바 메뉴 두 줄. 데몬 API(`/v1/portfolio/changelog`·`/v1/portfolio/sync`·`/v1/events`)는 웹과 같은 것을 그대로 쓴다. */
struct ActivityView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(ActivityTab.storageKey) private var tabRaw = ActivityTab.commits.rawValue
    /// 제품 필터 ("" = 모든 제품) — 화면을 떠났다 와도 유지
    @AppStorage("xita.activity.product") private var productFilter = ""
    @State private var entries: [ChangelogEntry] = []
    @State private var events: [ActivityEvent] = []
    @State private var syncJob: DeployJob?
    @State private var loading = false
    @State private var error: String?

    private var tab: ActivityTab { ActivityTab(rawValue: tabRaw) ?? .commits }
    private var filtering: String? { productFilter.isEmpty ? nil : productFilter }

    var body: some View {
        XPage(title: "활동", subtitle: "저장소 커밋과 xita 기록을 한 곳에서 봅니다.") {
            /* 전체 동기화 — 저장소마다 git pull --ff-only 뒤 스토어 수집 (웹과 같은 버튼)
             * 로컬 커밋·충돌이 있는 저장소는 그것만 실패하고 나머지는 계속 간다. */
            Button { startSync() } label: {
                if syncJob?.running == true {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("동기화 중…") }
                } else {
                    Label("전체 동기화", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(syncJob?.running == true)
            .help("제품 저장소를 저장소마다 git pull --ff-only 한 뒤 스토어 정보를 모읍니다")
        } content: {
            if let error { ErrorBanner(text: error) }
            HStack(spacing: 10) {
                Picker("", selection: $tabRaw) {
                    ForEach(ActivityTab.allCases) { t in Text(t.label).tag(t.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
                Spacer(minLength: 12)
                Picker("제품", selection: $productFilter) {
                    Text("모든 제품").tag("")
                    ForEach(model.portfolioCards.filter { !$0.archived }) { p in
                        Text(p.name).tag(p.id)
                    }
                }
                .frame(maxWidth: 240)
            }
            if let job = syncJob { syncBox(job) }
            switch tab {
            case .commits: commitsTab
            case .timeline: timelineTab
            }
        }
        .task(id: "\(tabRaw)|\(productFilter)") { await load() }
        // 동기화가 돌고 있으면 2초마다 작업표를 따라가다가, 끝나면 커밋 목록을 다시 읽는다
        .task(id: syncJob?.id ?? "none") { await followSync() }
    }

    // ---- 커밋 탭 ------------------------------------------------------------

    /* 커밋 날짜별 프로젝트 묶기 (변경)
     * 변경 전 정책: 날짜별로 묶은 뒤 그 안의 커밋을 프로젝트 구분 없이 시각 역순으로 한 줄씩 나열했다.
     * 변경 후 정책: 모든 제품 보기에서는 날짜 안에서 프로젝트별로 한 번 더 묶어 프로젝트 이름·건수 아래에 해당 커밋을 표시한다.
     *   특정 제품 필터를 고른 경우에는 기존처럼 날짜 아래 바로 커밋을 나열한다.
     * 변경 이유: 여러 프로젝트 커밋이 섞인 날짜별 활동에서 프로젝트별 변경 흐름을 한눈에 파악하기 쉽게 개선.
     * 영향 범위: 활동 화면 커밋 탭(`commitsTab`)과 `ActivityLogic.groupedByProject`. */
    @ViewBuilder private var commitsTab: some View {
        if entries.isEmpty {
            emptyBox(loading ? "읽는 중…" : "커밋이 없습니다.")
        } else if productFilter.isEmpty {
            ForEach(ActivityLogic.groupedByProject(entries), id: \.date) { day in
                XSection(day.date, count: day.count) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(day.projects, id: \.key) { group in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if model.item("products", group.product) != nil {
                                        Button(group.app) { DeskNav.go(.product(group.product)) }
                                            .buttonStyle(.link)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                    } else {
                                        Text(group.app)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Text("\(group.rows.count)건")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.bottom, 4)
                                Divider()
                                ForEach(group.rows, id: \.rowId) { c in
                                    commitRow(c)
                                    if c.rowId != group.rows.last?.rowId { Divider() }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            ForEach(ActivityLogic.grouped(entries), id: \.date) { day in
                XSection(day.date, count: day.rows.count) {
                    VStack(spacing: 0) {
                        ForEach(day.rows, id: \.rowId) { c in
                            commitRow(c)
                            if c.rowId != day.rows.last?.rowId { Divider() }
                        }
                    }
                }
            }
        }
    }

    // 해시·제목·시간은 글자 크기가 달라 기준선이 아니라 세로 중심으로 맞춘다 (기준선으로 두면 작은 글자의 중심이 내려간다)
    private func commitRow(_ c: ChangelogEntry) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(c.hash).font(.caption.monospaced()).foregroundStyle(.secondary)
            Text(c.title).font(.callout).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Text(String(c.when.dropFirst(11))).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 5)
    }

    // ---- 타임라인 탭 ---------------------------------------------------------

    @ViewBuilder private var timelineTab: some View {
        if events.isEmpty {
            emptyBox(loading ? "읽는 중…" : "아직 기록이 없습니다.")
        } else {
            XSection("기록", count: events.count) {
                VStack(spacing: 0) {
                    ForEach(events) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title.isEmpty ? ActivityLogic.label(e.type) : e.title)
                                    .font(.callout).lineLimit(2)
                                HStack(spacing: 4) {
                                    Text(ActivityLogic.label(e.type))
                                    if productFilter.isEmpty, let p = productName(e.product) {
                                        Text("· \(p)")
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(XUI.ago(e.ts) ?? String(e.ts.prefix(10)))
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 5)
                        if e.id != events.last?.id { Divider() }
                    }
                }
            }
        }
    }

    // ---- 동기화 ---------------------------------------------------------------

    /// 마지막(또는 진행 중) 전체 동기화 작업 — 로그를 그대로 보여 준다 (웹 jobBox 와 같은 것)
    private func syncBox(_ job: DeployJob) -> some View {
        XSection("전체 동기화") {
            HStack(spacing: 5) {
                if job.running { ProgressView().controlSize(.mini) }
                Text(job.status == "done" ? "완료" : job.status == "failed" ? "실패" : "진행 중")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(job.status == "failed" ? XUI.caution : job.running ? Color.accentColor : .secondary)
                Spacer()
            }
            ScrollView {
                Text(job.log.isEmpty ? "시작하는 중…" : job.log.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .padding(10)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func startSync() {
        let bridge = XitaBridge()
        Task {
            let r = await Task.detached { Result { try bridge.startPortfolioSync() } }.value
            switch r {
            case let .success(id):
                error = nil
                // 낙관적으로 진행 중 표시 — 실제 로그는 작업표 폴링이 채운다
                syncJob = DeployJob(id: id, product: "portfolio-sync", track: "sync", status: "running", log: [])
            case let .failure(e):
                error = Self.message(e)
            }
        }
    }

    private func followSync() async {
        guard let job = syncJob, job.running else { return }
        let bridge = XitaBridge()
        let id = job.id
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { break }
            guard let j = await Task.detached { bridge.deployJob(id: id) }.value else { break }
            syncJob = j
            if !j.running {
                await load() // 새로 당긴 커밋을 보여 준다 (웹과 같다)
                break
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let bridge = XitaBridge()
        let product = filtering
        if tab == .commits {
            let r = await Task.detached { Result { try bridge.portfolioChangelog(product: product) } }.value
            switch r {
            case let .success((list, job)):
                entries = list
                // 내가 폴링 중인 작업이 있으면 그것을 유지, 아니면 마지막 작업을 보여 준다
                if let job, syncJob?.running != true { syncJob = job }
                error = nil
            case let .failure(e):
                error = "변경내역을 읽지 못했습니다 — \(Self.message(e))"
            }
        } else {
            let rows = await Task.detached { bridge.events(limit: 100, product: product) }.value
            events = rows.enumerated().map { idx, obj in
                ActivityEvent(
                    idx: idx,
                    ts: obj["ts"] as? String ?? "",
                    type: obj["event_type"] as? String ?? obj["eventType"] as? String ?? "",
                    title: obj["title"] as? String ?? "",
                    product: obj["product"] as? String ?? ""
                )
            }
            error = nil
        }
    }

    private func emptyBox(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 28)
    }

    /// 제품 id → 이름 (모든 제품으로 볼 때 커밋·기록에 붙인다)
    private func productName(_ id: String) -> String? {
        guard !id.isEmpty else { return nil }
        return model.portfolioCards.first { $0.id == id }?.name
    }

    static func message(_ e: Error) -> String {
        if let b = e as? XitaBridgeError {
            switch b {
            case let .rust(_, m): return m
            case let .daemon(m): return m
            case .invalidResponse: return "데몬 응답을 읽지 못했습니다"
            }
        }
        return e.localizedDescription
    }
}

enum ActivityTab: String, CaseIterable, Identifiable {
    case commits, timeline
    static let storageKey = "xita.activity.tab"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .commits: return "커밋"
        case .timeline: return "타임라인"
        }
    }
}

/// 타임라인 한 줄 (`.xita/events.jsonl`)
struct ActivityEvent: Identifiable, Hashable {
    let idx: Int
    let ts: String
    let type: String
    let title: String
    let product: String
    var id: String { "\(idx)-\(ts)-\(type)" }
}

/// 이 화면의 순수 계산 — 테스트로 확인한다
enum ActivityLogic {
    /// 이벤트 종류 → 사람 말 라벨 (웹 EVENT_LABEL 과 같은 것)
    static let labels: [String: String] = [
        "CHANGE_CREATED": "할 일 생성", "CHANGE_APPROVED": "할 일 승인", "CHANGE_SHIPPED": "할 일 출시",
        "RELEASED": "출시", "MAJOR_DECISION": "결정", "INSIGHT_CREATED": "인사이트",
        "PROPOSAL_CREATED": "제안", "SHIP_BLOCKER": "출시 차단", "APP_LOG": "앱 기록", "STATUS_CHANGED": "상태 변경",
        "PORTFOLIO_SYNCED": "전체 동기화",
    ]

    static func label(_ type: String) -> String { labels[type] ?? type }

    /// 커밋을 날짜별로 묶어 최근 날짜 먼저 (같은 날짜 안은 데몬이 준 시각 역순 그대로)
    static func grouped(_ entries: [ChangelogEntry]) -> [(date: String, rows: [ChangelogEntry])] {
        let dict = Dictionary(grouping: entries, by: \.date)
        return dict.keys.sorted(by: >).map { (date: $0, rows: dict[$0] ?? []) }
    }

    struct ProjectGroup: Equatable {
        let key: String
        let product: String
        let app: String
        let rows: [ChangelogEntry]
    }

    struct DayGroup: Equatable {
        let date: String
        let count: Int
        let projects: [ProjectGroup]
    }

    /// 커밋을 날짜별로 묶고, 같은 날짜 안에서 프로젝트별로 한 번 더 묶는다 (가장 최근 커밋이 있는 프로젝트 먼저)
    static func groupedByProject(_ entries: [ChangelogEntry]) -> [DayGroup] {
        grouped(entries).map { day in
            var order: [String] = []
            var byKey: [String: (product: String, app: String, rows: [ChangelogEntry])] = [:]
            for c in day.rows {
                let key = c.product.isEmpty ? c.app : c.product
                if byKey[key] == nil {
                    order.append(key)
                    byKey[key] = (product: c.product, app: c.app.isEmpty ? c.product : c.app, rows: [c])
                } else {
                    byKey[key]?.rows.append(c)
                }
            }
            let projects = order.compactMap { k -> ProjectGroup? in
                guard let g = byKey[k] else { return nil }
                return ProjectGroup(key: k, product: g.product, app: g.app, rows: g.rows)
            }
            return DayGroup(date: day.date, count: day.rows.count, projects: projects)
        }
    }
}
