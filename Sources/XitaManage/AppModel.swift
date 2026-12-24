import Foundation
import AppKit
import XitaCoreBridge

/// macOS Human Control Plane ViewModel (v0.5 §4).
/// UI 는 canonical 파일을 직접 수정하지 않는다 — 모든 변경은 Rust Operation
/// Engine(멀티필드 op)으로, 표시는 pull projection.
@MainActor
public final class AppModel: ObservableObject {
    public struct Item: Identifiable, Equatable, Hashable {
        public let id: String
        public let type: String // 12 types: products/changes/... /capabilities/readiness/proposals/reviews/references/dispatches
        public let revision: UInt64
        public let name: String
        public let status: String
        public let product: String
        public let kind: String
        public let updatedAt: Date?
        /* 문서 필드 캐시 (새)
         * 변경 전 정책: 필드가 없어 docFields 가 문서마다 getDoc(동기 브릿지)를 불렀다. 사이드바 배지(needsYouCount)가
         *   화면을 그릴 때마다 그걸 변경 건수만큼 메인 스레드에서 돌려, 제품을 고를 때마다 창이 멈췄다.
         * 변경 후 정책: /v1/ws/pull 이 fields 를 함께 주므로 목록에서 바로 캐시한다. docFields 는 메모리 조회다.
         * 변경 이유: 사이드바 제품 전환이 느리다 (소유자 2026-11-10).
         * 영향 범위: 필드 읽기 경로 전부. 옛 데몬(fields 를 안 주는)이면 빈 값으로 간다 — getDoc 폴백은 두지 않는다. */
        public var fields: [String: String] = [:]

        /// 최근 수정 시각 원문(ISO). 표시 헬퍼 `XUI.modified` 가 쓴다 (필드 없는 옛 데몬이면 nil)
        public var updatedISO: String? { fields["updated_at"] }

        /// §99: 30일 이상 미변경 항목은 stale 제안 대상 (자동 삭제 없음)
        public var isStale: Bool {
            guard let updatedAt else { return false }
            return Date().timeIntervalSince(updatedAt) > 30 * 86400
        }
    }

    public enum Selection: Hashable {
        case home
        case tasks
        case board
        case advice
        case revenue
        case inbox
        case docs
        case doc(String)
        /// 기획 위저드 (웹의 '기획' 메뉴와 같은 것). 값은 기획 id
        case plan(String)
        case product(String)
        case change(String)
        case workbench(String)
        case agents
        /// 활동 — 전 제품 커밋·타임라인·전체 동기화 (웹 #/activity)
        case activity
        /// 전체 검색 — 제목·본문 (웹 #/search)
        case search
        /// AI 사용량 — 연결된 모델 제공자의 5시간·주간 사용량과 소진 예상
        case usage
        case settings
    }

    /// 검색 화면에 미리 채워 둘 검색어 (⌘K 팔레트 등에서 넘겨 준다). 검색 화면이 가져가면 지운다
    @Published public var pendingSearchQuery: String?

    // ---- 포트폴리오 현황 (데몬이 모은 스토어·수익·바이탈·미배포) -----------------

    /// 마지막으로 받은 현황. 데몬이 아직 포트폴리오를 모르면 nil
    @Published public private(set) var overview: PortfolioOverview?
    @Published public private(set) var adviceReport: AdviceReport?
    /// 보고함 (`/v1/desk`). 아직 못 읽었으면 nil
    @Published public internal(set) var desk: DeskOverview?
    /// 보고함을 읽지 못한 이유 (화면 위 띠)
    @Published public var deskError: String?
    /// 보고함 읽기가 겹치지 않게
    var deskLoading = false
    /// 지금 정리(자동 정리 한 바퀴)가 도는 중 — 보고함·홈이 같은 상태를 본다
    @Published public internal(set) var autopilotRunning = false
    /// 자동 정리 설정·마지막 시각 (보고함의 자동 정리 줄)
    @Published public internal(set) var autopilotLog = AutopilotLog()
    /// 지금 스토어·수익을 모으는 중 / AI 가 분석 중인 제품("" = 전체)
    @Published public private(set) var collecting = false
    @Published public private(set) var analyzing: String?
    /// 잠깐 띄우는 알림 (예: 제안을 할 일로 만들었다 + 그 할 일로 가기)
    public struct Notice: Equatable {
        public let text: String
        public let target: Selection?
        public let at = Date()
    }

    @Published public var notice: Notice?
    /// 현황 읽기가 겹치지 않게 (30초 주기 + 앱 활성화)
    private var overviewLoading = false
    @Published public private(set) var items: [Item] = []
    @Published public private(set) var workspaceRevision: UInt64 = 0
    public struct ConflictInfo: Identifiable, Hashable {
        public var id: String { opId }
        public let opId: String
        public let targetId: String
        public let baseRevision: Int
        public let canonicalRevision: Int
        public let kind: String
    }

    @Published public private(set) var conflicts: [ConflictInfo] = []
    /// 포트폴리오 카드 캐시 — refresh() 마다 1회 계산(뷰가 프레임마다 getDoc FFI 를 부르지 않도록)
    @Published private(set) var portfolioCards: [PortfolioCard] = []
    @Published public var lastError: String?
    /// 포트폴리오 수집·분석 실패 (lastError 와 따로 — 문서 작업 오류를 덮지 않게)
    @Published public var portfolioError: String?

    /// 데몬이 쓰는 workspace 경로 (표시용. 읽고 쓰기는 모두 데몬을 거친다)
    @Published public private(set) var workspaceDir: String
    private let bridge = XitaBridge()

    // ---- §67 Settings (agent cmd / 기본 dispatch 경로) ------------------------
    public struct AppSettings: Codable, Equatable {
        public var agentCmd: String
        public var defaultDest: String
        public init(agentCmd: String = "", defaultDest: String = "~/Desktop") {
            self.agentCmd = agentCmd
            self.defaultDest = defaultDest
        }
    }

    /* 변경 전 정책: `.xita/settings.json` 을 앱이 직접 읽고 썼다.
     * 변경 후 정책: 같은 파일을 xitad(`/v1/ws/settings`)로 읽고 쓴다.
     * 변경 이유: xita 데스크탑은 데몬 HTTP 로만 workspace 에 붙는다 (Rust 링크·직접 파일 접근 제거).
     * 영향 범위: 에이전트 명령·기본 전달 경로 설정. 파일 형식은 같다. */
    public func loadSettings() -> AppSettings {
        guard let data = try? JSONSerialization.data(withJSONObject: bridge.settings()),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    public func saveSettings(_ s: AppSettings) {
        guard let data = try? JSONEncoder().encode(s),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        do {
            try bridge.saveSettings(obj)
        } catch {
            lastError = "설정을 저장하지 못했습니다 — \(error)"
        }
    }

    /// env(XITA_AGENT_CMD) 우선, 없으면 settings.agent_cmd (§16 launch opt-in 유지)
    /// env(XITA_AGENT_CMD) → 설정 → 기본 `xita` (xita cli)
    public func effectiveAgentCmd() -> String? {
        if let e = ProcessInfo.processInfo.environment["XITA_AGENT_CMD"], !e.isEmpty { return e }
        let c = loadSettings().agentCmd.trimmingCharacters(in: .whitespaces)
        return c.isEmpty ? "xita" : c
    }
    private static var opSeq = 0

    public init(workspaceDir: String) {
        self.workspaceDir = workspaceDir
    }

    // ---- helpers ----------------------------------------------------------

    private static func nextOp() -> String {
        opSeq += 1
        return "macos-op-\(Int(Date().timeIntervalSince1970))-\(opSeq)"
    }

    public struct KV {
        public let key: String
        public let value: String
        public init(_ k: String, _ v: String) {
            key = k
            value = v
        }
    }

    @discardableResult
    func applyMulti(
        target: String, targetId: String, baseRevision: UInt64,
        kind: String, fields: [KV]
    ) throws -> [String: Any] {
        let out = try bridge.applyOperationMulti(
            path: workspaceDir, opId: Self.nextOp(), deviceId: "xita-macos",
            target: target, targetId: targetId, baseRevision: baseRevision, kind: kind,
            fields: fields.map { XitaBridge.Field($0.key, $0.value) }
        )
        if let status = out["status"] as? String, status == "REJECTED" {
            lastError = "거부됨: \(out["message"] as? String ?? "")"
        } else if let status = out["status"] as? String, status == "CONFLICT" {
            lastError = "\(targetId) 의 수정이 정본과 어긋났습니다 — 기록했고 '내가 결정할 일'에 올렸습니다"
        } else {
            lastError = nil
        }
        try refresh()
        return out
    }

    func item(_ type: String, _ id: String) -> Item? {
        items.first { $0.type == type && $0.id == id }
    }

    // ---- lifecycle --------------------------------------------------------

    /// 데몬에 workspace 경로를 묻는다 (폴더는 데몬이 만든다)
    public func ensureWorkspace() throws {
        let out = try bridge.openWorkspace()
        if let root = out["root"] as? String { workspaceDir = root }
        // 화면 메뉴가 쓸 전이표를 미리 데운다 (처리메모 7 — body 안 동기 HTTP 로 멈추던 것)
        warmTransitions()
    }

    public func refresh() throws {
        let out = try bridge.pull(path: workspaceDir, cursor: 0)
        let raw = (try? bridge.conflicts(path: workspaceDir)) ?? []
        apply(pulled: out, rawConflicts: raw)
    }

    /* 밑단 다시 읽기 (새)
     * 변경 전 정책: refresh() 를 메인 스레드에서 불러 pull·conflicts HTTP 를 동기로 기다렸다. 30초 새로 고침·턴 종료마다
     *   창이 잠깐씩 멈췄고, 제품을 고를 때와 겹치면 전환이 느리게 느껴졌다.
     * 변경 후 정책: HTTP 두 번은 밑단(Task.detached)에서 읽고 메인은 결과 반영만 한다. 읽는 도중 또 요청이 오면 하나만 돈다.
     * 변경 이유: 사이드바 제품 전환이 아직 살짝 멈춘다 (소유자 2026-11-10).
     * 영향 범위: 주기적 새로 고침(XitaApp 타이머)·제품 채팅 턴 종료(ProductWorkspace)가 이 경로로 바뀐다.
     *   화면 조작 직후 바로 최신 값을 읽어야 하는 저장 흐름은 기존 동기 refresh() 를 그대로 쓴다. */
    public func refreshInBackground() {
        guard !refreshing else { return }
        refreshing = true
        let bridge = self.bridge
        let dir = workspaceDir
        Task.detached {
            let pulled = Result { try bridge.pull(path: dir, cursor: 0) }
            let conf = Result { try bridge.conflicts(path: dir) }
            await MainActor.run {
                self.refreshing = false
                if case let .success(out) = pulled {
                    self.apply(pulled: out, rawConflicts: (try? conf.get()) ?? [])
                }
            }
        }
    }

    @Published public private(set) var refreshing = false

    private func apply(pulled out: [String: Any], rawConflicts raw: [[String: Any]]) {
        workspaceRevision = (out["workspace_revision"] as? NSNumber)?.uint64Value ?? 0
        let changes = out["changes"] as? [[String: Any]] ?? []
        items = changes.map { c in
            Item(
                id: c["id"] as? String ?? "-",
                type: c["type"] as? String ?? "-",
                revision: (c["revision"] as? NSNumber)?.uint64Value ?? 0,
                name: Self.displayName(c["name"] as? String, id: c["id"] as? String ?? "-"),
                status: c["status"] as? String ?? "-",
                product: c["product"] as? String ?? "",
                kind: c["kind"] as? String ?? "",
                updatedAt: (c["updated_at"] as? String).flatMap { Self.parseDateLoose($0) },
                fields: c["fields"] as? [String: String] ?? [:]
            )
        }
        .sorted { ($0.type, $0.name) < ($1.type, $1.name) }
        reviewedChangeIds = Self.reviewedChanges(items)
        conflicts = Dictionary(grouping: raw) { $0["target_id"] as? String ?? "?" }.map { ($0.value.first ?? [:]) }.map { c in
            ConflictInfo(
                opId: c["op_id"] as? String ?? "?",
                targetId: c["target_id"] as? String ?? "?",
                baseRevision: (c["base_revision"] as? NSNumber)?.intValue ?? 0,
                canonicalRevision: (c["canonical_revision"] as? NSNumber)?.intValue ?? 0,
                kind: c["kind"] as? String ?? "update"
            )
        }
        portfolioCards = buildPortfolioCards()
    }

    /* 포트폴리오 카드 투영 (planner 흡수 — docs/PORTFOLIO.md)
     * 변경 전 정책: 제품은 name/status 만 표시, portfolio/codename/repo_path/store_tracks 등 확장 필드 미사용
     * 변경 후 정책: refresh 때 제품마다 getDoc 1회로 확장 필드를 읽어 PortfolioCard 로 캐시.
     *   진행 중 할 일 = IDEA/PLAN/BUILD/REVIEW/SHIP_READY (서버 domain.productState activeChanges 와 동일 정의).
     *   repo_path 는 실제 폴더 존재 여부도 함께 기록.
     * 변경 이유: 여러 앱 저장소를 한 화면(Home 프로젝트 그리드·사이드바 그룹)에서 보기 위함
     * 영향 범위: 읽기 전용 캐시. 정본 파일·스키마 무변경, refresh 1회당 제품 수만큼 getDoc 추가 */
    private func buildPortfolioCards() -> [PortfolioCard] {
        let active: Set<String> = ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY"]
        return products.map { p in
            let f = docFields(type: "product", id: p.id)
            let rp = PortfolioCard.clean(f["repo_path"])
            var isDir: ObjCBool = false
            let exists = !rp.isEmpty && FileManager.default.fileExists(atPath: (rp as NSString).expandingTildeInPath, isDirectory: &isDir) && isDir.boolValue
            return PortfolioCard(
                id: p.id, name: p.name, fields: f,
                activeChanges: changes(for: p.id).filter { active.contains($0.status) }.count,
                repoExists: exists
            )
        }
    }

    func portfolioCard(_ productId: String) -> PortfolioCard? {
        portfolioCards.first { $0.id == productId }
    }

    /// 첫 실행 부트스트랩
    public func bootstrapDemo() throws {
        try ensureWorkspace()
        if !items.isEmpty { return }
        try? refresh()
        guard items.isEmpty else { return }
        try createProduct(name: "Novel", version: "v1.4.2", description: nil)
        try createChange(productId: "novel", title: "AI Recommendation", intent: "취향 기반 추천 도입", goal: "추천 API/UI 출시")
    }

    // ---- §18/§57/§64: 로컬 Ask & 요약 (Mac은 서버 없이 코어 파일로 답변) ------------
    public struct AskResult {
        public let intent: String
        public let answer: String
        public let sources: [(kind: String, id: String, title: String)]
    }

    public func askLocal(_ question: String) -> AskResult {
        let q = question.lowercased()
        let intent: String
        if q.range(of: "왜|이유|채택|결정", options: .regularExpression) != nil { intent = "decision" }
        else if q.range(of: "막혀|차단|블로커|blocker", options: .regularExpression) != nil { intent = "blockers" }
        else if q.range(of: "버전|version|운영|배포|서비스", options: .regularExpression) != nil { intent = "version" }
        else if q.range(of: "문서|artifact|스펙", options: .regularExpression) != nil { intent = "artifacts" }
        else if q.range(of: "최근|달라|요약", options: .regularExpression) != nil { intent = "timeline" }
        else { intent = "changes" }

        let stop: Set<String> = ["왜", "뭐지", "뭔지", "지금", "현재", "최근", "있는", "있지", "하는", "하고", "관련", "전부", "보여줘", "알려줘", "어디", "버전", "제품", "문서", "결정", "변경", "운영", "서비스", "차단", "이유", "채택", "스펙", "요약", "달라", " artifact", "what", "why", "show", "the"]
        let kws = question.lowercased()
            .components(separatedBy: CharacterSet(charactersIn: " ?.,!\n"))
            .filter { $0.count > 1 && !stop.contains($0) }

        func matchDoc(_ id: String, _ meta: [String: String], _ body: String) -> Bool {
            if kws.isEmpty { return true }
            let hay = (id + " " + meta.values.joined(separator: " ") + " " + body).lowercased()
            return kws.contains { hay.contains($0) }
        }

        var sources: [(String, String, String)] = []
        var answer = ""
        switch intent {
        case "decision":
            let all = items.filter { $0.type == "decisions" }.map { ($0, docFields(type: "decision", id: $0.id)) }
            let hits = all.filter { matchDoc($0.0.id, $0.1, "") }
            let shown = hits.isEmpty ? all.filter { $0.1["status"] == "ACTIVE" } : hits
            answer = shown.prefix(3).map { d in
                "\(d.1["title"] ?? d.0.name): \(d.1["decision"] ?? "")\(d.1["reason"].map { $0.isEmpty ? "" : " — 이유: \($0)" } ?? "")"
            }.joined(separator: "\n")
            sources = shown.prefix(5).map { ("decision", $0.0.id, $0.1["title"] ?? $0.0.name) }
            if answer.isEmpty { answer = "기록된 결정 없음" }
        case "version":
            let ps = items.filter { $0.type == "products" }.map { ($0, docFields(type: "product", id: $0.id)) }
            let hits = ps.filter { matchDoc($0.0.id, $0.1, "") }
            let shown = hits.isEmpty ? ps : hits
            answer = shown.map { "\($0.1["name"] ?? $0.0.name): \($0.1["production_status"] ?? $0.0.status) · \($0.1["version"] ?? "-")" }.joined(separator: "\n")
            sources = shown.map { ("product", $0.0.id, $0.1["name"] ?? $0.0.name) }
        case "timeline":
            answer = summaryText()
        case "blockers":
            var lines: [String] = []
            for p in items where p.type == "products" {
                for b in readinessSummary(productId: p.id)?.blockers ?? [] {
                    lines.append("\(p.name): \(b)")
                }
            }
            answer = lines.isEmpty ? "현재 차단 없음" : lines.joined(separator: "\n")
        default:
            let cs = items.filter { $0.type == "changes" }.map { ($0, docFields(type: "change", id: $0.id)) }
            let hits = cs.filter { matchDoc($0.0.id, $0.1, "") }
            answer = hits.isEmpty ? "관련 Change 없음" : hits.prefix(6).map { "\($0.1["name"] ?? $0.0.name) — \($0.0.status)" }.joined(separator: "\n")
            sources = hits.prefix(6).map { ("change", $0.0.id, $0.1["name"] ?? $0.0.name) }
        }
        return AskResult(intent: intent, answer: answer, sources: sources)
    }

    public func summaryText(days: Int = 90) -> String {
        let evs = eventLog(limit: 500)
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let recent = evs.filter { (ev, _, _, _) in
            guard let d = ISO8601DateFormatter().date(from: ev) else { return true }
            return d >= cutoff
        }
        func n(_ t: String) -> Int { recent.filter { $0.1 == t }.count }
        return "최근 \(days)일 — 완료한 할 일 \(n("CHANGE_APPROVED") + n("CHANGE_SHIPPED"))건 · 출시 \(n("RELEASED"))건 · 새 결정 \(n("MAJOR_DECISION"))건 · 제안 \(n("PROPOSAL_CREATED"))건 · 차단 \(n("SHIP_BLOCKER"))건 · 이벤트 \(recent.count)건"
    }

    // ---- Milestones (Linear-style: weighted progress·focus·overdue) -------------
    public struct MilestoneInfo: Identifiable, Equatable {
        public var id: String { milestoneId }
        public let milestoneId: String
        public let name: String
        public let status: String
        public let targetDate: String?
        /// 마일스톤의 정체 — '무엇을 끝내면 여길 지나는가' 한 줄. 숫자만 보이는 불만 직시(2026-08-30)
        public let desc: String
        public var changes: [Item]
        public var progress: Int
        public var isOverdue: Bool
        public var isFocus: Bool

        public static func == (lhs: MilestoneInfo, rhs: MilestoneInfo) -> Bool { lhs.milestoneId == rhs.milestoneId }
    }

    /// 이름 없는 문서 대응: frontmatter name 없으면 id를 사람이 읽는 표기로 변환
    /// ("ai-recommendation"→"AI Recommendation"). id 원문 노출 금지(2026-08-30 오너 감사)
    static func displayName(_ raw: String?, id: String) -> String {
        if let r = raw, !r.isEmpty, r != id { return r }
        if id.contains("-m-"), let tail = id.split(separator: "-").last { return "마일스톤 \(tail)" }
        let words = id.split(whereSeparator: { "-_".contains($0) }).map { part -> String in
            guard !part.isEmpty else { return "" }
            let cap = part.prefix(1).uppercased() + part.dropFirst()
            return ["Ai": "AI", "Api": "API", "Mcp": "MCP", "Sso": "SSO", "Prd": "PRD"][cap] ?? cap
        }
        return words.joined(separator: " ")
    }

    /// ISO8601 full(소수 초 포함) / date-only(2026-10-01) 모두 허용
    nonisolated static func parseDateLoose(_ raw: String) -> Date? {
        let full = ISO8601DateFormatter()
        if let d = full.date(from: raw) { return d }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: raw) { return d }
        let dayOnly = ISO8601DateFormatter()
        dayOnly.formatOptions = [.withFullDate]
        return dayOnly.date(from: String(raw.prefix(10)))
    }

    static let changeWeight: [String: Double] = ["SHIPPED": 1, "SHIP_READY": 0.75, "REVIEW": 0.75, "BUILD": 0.5, "PLAN": 0.3, "PAUSED": 0.2, "IDEA": 0.1]

    public func milestones(for productId: String) -> [MilestoneInfo] {
        let ms = items.filter { $0.type == "milestones" && $0.product == productId }
            .sorted { ($0.kind.isEmpty ? "9999" : dateOf($0.id)) < ($1.kind.isEmpty ? "9999" : dateOf($1.id)) }
        let changes = items.filter { $0.type == "changes" }
        var infos: [MilestoneInfo] = []
        for m in ms {
            let d = docFields(type: "milestone", id: m.id)
            let linked = changes.filter { docFields(type: "change", id: $0.id)["milestone_id"] == m.id }
            let weights = linked.compactMap { Self.changeWeight[$0.status] }
            let progress = weights.isEmpty ? 0 : Int((weights.reduce(0, +)/Double(weights.count)*100).rounded())
            let target = d["target_date"]
            let overdue = (target.flatMap { Self.parseDateLoose(String($0)) }.map { $0 < Date() }) ?? false
            infos.append(MilestoneInfo(milestoneId: m.id, name: m.name, status: m.status, targetDate: target,
                                       desc: d["description"] ?? "",
                                       changes: linked, progress: progress,
                                       isOverdue: overdue && m.status != "done",
                                       isFocus: false))
        }
        if let focusIdx = infos.firstIndex(where: { $0.status != "done" && $0.progress < 100 }) {
            infos[focusIdx].isFocus = true
        }
        return infos
    }

    private func dateOf(_ milestoneId: String) -> String {
        docFields(type: "milestone", id: milestoneId)["target_date"] ?? "9999"
    }

    public func createMilestone(productId: String, name: String, targetDate: String?, desc: String? = nil) throws {
        var fields: [KV] = [KV("product", productId), KV("name", name), KV("status", "planned")]
        if let targetDate { fields.append(KV("target_date", targetDate)) }
        if let desc, !desc.isEmpty { fields.append(KV("description", desc)) }
        _ = try applyMulti(target: "milestone", targetId: "\(productId)-m-\(slug(name))", baseRevision: 0, kind: "create", fields: fields)
    }

    public func setMilestone(changeId: String, milestoneId: String?) throws {
        guard let c = item("changes", changeId) else { return }
        if let milestoneId {
            _ = try applyMulti(target: "change", targetId: changeId, baseRevision: c.revision, kind: "update_field", fields: [KV("milestone_id", milestoneId)])
        } else {
            _ = try applyMulti(target: "change", targetId: changeId, baseRevision: c.revision, kind: "update_field", fields: [KV("milestone_id", "")])
        }
    }

    public func setMilestoneStatus(id: String, status: String) throws {
        guard let m = item("milestones", id) else { return }
        _ = try applyMulti(target: "milestone", targetId: id, baseRevision: m.revision, kind: "update_field", fields: [KV("status", status)])
    }

    public func unassignedChanges(_ productId: String) -> [Item] {
        items.filter { $0.type == "changes" && $0.product == productId && docFields(type: "change", id: $0.id)["milestone_id"].map { $0.isEmpty } ?? true }
    }

    // ---- Operations profile / Releases / Roadmap / Health ----------------------

    public enum ProductionStatus: String, CaseIterable { case idea = "IDEA", plan = "PLAN", beta = "BETA", production = "PRODUCTION", deprecated = "DEPRECATED" }

    /// 프로필 메타 갱신 (production_status/platforms/deployments/repo/vision/version...)
    public func updateProfile(id: String, fields: [KV]) throws {
        try updateProduct(id: id, fields: fields)
    }

    public func profile(_ productId: String) -> [String: String] {
        doc(type: "product", id: productId)?.fields ?? [:]
    }

    public func releases(for productId: String) -> [Item] {
        items
            .filter { $0.type == "releases" && $0.product == productId }
            .sorted { $0.revision > $1.revision }
    }

    public func nextRelease(_ productId: String) -> Item? {
        releases(for: productId).first { !["RELEASED", "ROLLED_BACK"].contains($0.status) }
    }

    public func createRelease(productId: String, name: String, notes: String = "") throws {
        _ = try applyMulti(
            target: "release", targetId: "\(productId)-\(slug(name))", baseRevision: 0, kind: "create",
            fields: [
                KV("product", productId), KV("name", name), KV("version_label", name),
                KV("status", "PLANNED"), KV("notes", notes),
            ]
        )
    }

    public func releaseChangeIds(_ releaseId: String) -> [String] {
        let raw = doc(type: "release", id: releaseId)?.fields["change_ids"] ?? ""
        return raw.split(separator: ";").map(String.init).filter { !$0.isEmpty && $0 != "null" }
    }

    public func addChangeToRelease(releaseId: String, changeId: String) throws {
        guard let r = item("releases", releaseId) else { return }
        var list = releaseChangeIds(releaseId)
        if !list.contains(changeId) { list.append(changeId) }
        _ = try applyMulti(target: "release", targetId: releaseId, baseRevision: r.revision, kind: "update_field", fields: [KV("change_ids", list.joined(separator: ";"))])
    }

    /* RELEASED 시점 stamp — 출시 기록 changelog 월-그룹의 날짜원 (날짜는 출시 표면 전용)
     * target_date(계획 시점 표기)와 분리: 실제 RELEASED된 순간만 released_at 에 기록 */
    public func setReleaseStatus(id: String, status: String) throws {
        guard let r = item("releases", id) else { return }
        var fields: [KV] = [KV("status", status)]
        if status == "RELEASED", (docFields(type: "release", id: id)["released_at"] ?? "").isEmpty {
            fields.append(KV("released_at", ISO8601DateFormatter().string(from: Date())))
        }
        _ = try applyMulti(target: "release", targetId: id, baseRevision: r.revision, kind: "update_field", fields: fields)
        // RELEASED → 제품 version/current_release 동기 (§9)
        if status == "RELEASED" {
            let label = doc(type: "release", id: id)?.fields["version_label"] ?? r.name
            if let p = item("products", r.product) {
                _ = try applyMulti(target: "product", targetId: r.product, baseRevision: p.revision, kind: "update_field", fields: [KV("version", label), KV("current_release_id", id)])
            }
        }
    }

    public struct ReleaseReadiness: Equatable {
        public var shipped = 0
        public var total = 0
        public var blockers: [String] = []
        public var ready: Bool { total > 0 && shipped == total && blockers.isEmpty }
    }

    public func releaseReadiness(_ releaseId: String, productId: String) -> ReleaseReadiness {
        let ids = releaseChangeIds(releaseId)
        let shipped = ids.filter { item("changes", $0)?.status == "SHIPPED" }.count
        let sum = readinessSummary(productId: productId)
        return ReleaseReadiness(shipped: shipped, total: ids.count, blockers: sum?.blockers ?? [])
    }

    /// §97/98 Product Health (Swift aggregate — server ops.productHealth 와 동일 정의)
    public struct ProductHealth: Equatable {
        public var productionStatus = "-"
        public var version = "-"
        public var development = "-"
        public var operations = "-"
        public var distribution = "-"
        public var contextDrift = 0
        public var pendingProposals = 0
        public var launchReadiness = 0
        public var nextRelease: String?
    }

    public func health(_ productId: String) -> ProductHealth {
        var h = ProductHealth()
        let f = profile(productId)
        h.productionStatus = f["production_status"] ?? f["status"] ?? "-"
        h.version = f["version"] ?? "-"
        let mine = items.filter { $0.type == "changes" && $0.product == productId }
        h.development = mine.contains(where: { ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY"].contains($0.status) }) ? "healthy" : "warning"
        h.operations = !(f["deployments"] ?? "").isEmpty ? "healthy" : "warning"
        let rels = releases(for: productId)
        h.distribution = rels.contains(where: { ["RELEASED", "SUBMITTED"].contains($0.status) }) ? "healthy" : (h.productionStatus == "PRODUCTION" ? "warning" : "pending")
        h.launchReadiness = readinessSummary(productId: productId)?.overall ?? 0
        var drift = 0
        for a in items where a.type == "artifacts" && a.product == productId {
            let d = docFields(type: "artifact", id: a.id)
            let cur = Int(d["current_revision"] ?? "") ?? 0
            let disp = Int(d["last_dispatched_revision"] ?? "") ?? 0
            if disp > 0, cur > disp { drift += 1 }
        }
        h.contextDrift = drift
        h.pendingProposals = pendingProposals.filter { $0.product == productId }.count
        h.nextRelease = nextRelease(productId)?.name
        return h
    }

    /// roadmap: FUTURE 축 — scorecard 파생 점수 우선, 없으면 priority (TS ops.roadmap과 동일 규칙)
    /// Aha 공식 (P+N+S−E)×C/10. Float 미저장(파생)이라 frontmatter 제약을 피한다.
    public func valueScore(_ changeId: String) -> Double? {
        let f = docFields(type: "change", id: changeId)
        guard let pop = Double(f["s_pop"] ?? ""), let need = Double(f["s_need"] ?? ""),
              let strat = Double(f["s_strat"] ?? ""), let effort = Double(f["s_effort"] ?? ""),
              let conf = Double(f["s_conf"] ?? ""), pop > 0, need > 0, strat > 0, conf > 0
        else { return nil }
        return ((pop + need + strat - effort) * conf / 10 * 10).rounded() / 10
    }

    public func staleDays(_ type: String, _ id: String) -> Int? {
        let raw = docFields(type: type, id: id)["updated_at"] ?? ""
        guard let t = Self.parseDateLoose(raw) else { return nil }
        return Int(Date().timeIntervalSince(t) / 86400)
    }

    public func roadmap(_ productId: String) -> [Item] {
        let rank: [String: Int] = ["critical": 0, "high": 1, "normal": 2, "low": 3]
        let future = items.filter { $0.type == "changes" && $0.product == productId && ["IDEA", "PLAN"].contains($0.status) }
        return future.sorted { a, b in
            let sa = valueScore(a.id), sb = valueScore(b.id)
            if let sa, let sb { return sa > sb }
            if sa != nil { return true }
            if sb != nil { return false }
            let pa = rank[docFields(type: "change", id: a.id)["priority"] ?? "normal"] ?? 2
            let pb = rank[docFields(type: "change", id: b.id)["priority"] ?? "normal"] ?? 2
            return pa < pb
        }
    }

    public func docFields(type: String, id: String) -> [String: String] {
        // 목록(pull)에 실려 온 필드 캐시에서 읽는다 — 문서마다 getDoc 를 동기로 부르면 화면이 멈췄다.
        // getDoc 은 단수 target(decision)을 받고 목록 type 은 복수(decisions)라 둘 다 찾아 본다(readiness 는 둘 같다).
        item(type, id)?.fields ?? item(type + "s", id)?.fields ?? [:]
    }

    public func setPriority(changeId: String, priority: String) throws {
        guard let c = item("changes", changeId) else { return }
        _ = try applyMulti(target: "change", targetId: changeId, baseRevision: c.revision, kind: "update_field", fields: [KV("priority", priority)])
    }

    // ---- Products ----------------------------------------------------------

    public var products: [Item] { items.filter { $0.type == "products" } }
    public var workbenchItems: [Item] { items.filter { $0.type == "workbench" } }
    /* 에이전트 자기 기록 판정 (새, 2026-11-28) — origin=agent 이면 에이전트 기록, 출처 없는 옛 항목은 owner 로 본다.
     * 사람 큐(할 일·보드·숫자)는 이 기록을 기본 숨긴다. 웹 app.js ownerTask 와 같은 규칙.
     * 변경 이유: 에이전트 작업이 사람 검토 큐에 쌓이는 것은 무의미 — 앱에는 사람이 직접 진행할 것만 (소유자 2026-11-28). */
    /* (변경, 2026-12-09) 에이전트가 마친 일도 에이전트 기록으로 본다
     * 변경 전 정책: origin=agent 만 에이전트 기록이었다. 소유자 할 일은 에이전트가 마쳐도(작업 결과 문서가 있어도) 리뷰·출시 직전으로 남았다.
     * 변경 후 정책: 작업 결과(review) 문서가 있는 REVIEW·SHIP_READY 할 일도 origin 과 상관없이 에이전트 기록으로 보고 기본 숨긴다.
     *   자동정리·자가 관리가 규칙으로 SHIPPED 로 닫으므로 닫히기 전의 짧은 틈만 해당한다. 웹 ownerTask·데몬 totals 와 같은 규칙.
     * 변경 이유: 에이전트가 마친 할 일은 규칙으로 닫는다 (사용자 결정 2026-12-09).
     * 영향 범위: isAgentRecord 를 쓰는 할 일·보드·작업 탭·홈·사이드바 숫자. review 문서는 pull 이 이미 주는 것(reviewedChangeIds). */
    public func isAgentRecord(_ item: Item) -> Bool {
        item.fields["origin"] == "agent"
            || (item.type == "changes" && ["REVIEW", "SHIP_READY"].contains(item.status) && reviewedChangeIds.contains(item.id))
    }

    /// 작업 결과(review) 문서가 가리키는 할 일 id — 필드 change, 없으면 id `{할 일}-r{n}`. 목록을 받을 때 한 번 만든다
    private(set) var reviewedChangeIds: Set<String> = []

    static func reviewedChanges(_ items: [Item]) -> Set<String> {
        var ids = Set<String>()
        for r in items where r.type == "reviews" {
            if let c = r.fields["change"], !c.isEmpty {
                ids.insert(c)
            } else if let range = r.id.range(of: #"-r\d+$"#, options: .regularExpression), range.lowerBound > r.id.startIndex {
                ids.insert(String(r.id[..<range.lowerBound]))
            }
        }
        return ids
    }

    /* Needs You 집계 — 서버 needsYou()와 같은 4원천:
     * REVIEW/SHIP_READY change + sync conflict + dispatch 대기열(AWAITING_INPUT/RESULT_READY/FAILED)
     * + WHY 누락(BUILD+인데 intent/goal 없음, community wave2 P6)
     * 에이전트 자기 기록(origin=agent)은 상태·WHY 숫자에서 뺀다 (소유자 2026-11-28, 데몬 totals 와 같은 규칙). */
    public var needsYouCount: Int {
        let stage = items.filter { $0.type == "changes" && ["REVIEW", "SHIP_READY"].contains($0.status) && !isAgentRecord($0) }.count
        let waiting = items.filter {
            $0.type == "dispatches" && ["AWAITING_INPUT", "RESULT_READY", "FAILED"].contains($0.status.uppercased())
        }.count
        let whyMissing = items.filter {
            $0.type == "changes" && ["BUILD", "REVIEW", "SHIP_READY"].contains($0.status) && !isAgentRecord($0)
                && (docFields(type: "change", id: $0.id)["intent"] ?? "").isEmpty
                && (docFields(type: "change", id: $0.id)["goal"] ?? "").isEmpty
        }.count
        return stage + conflicts.count + waiting + whyMissing + pendingApprovals.count
    }

    /// Home Needs You 리스트용 — dispatch 대기 행만 별도 노출
    public var waitingDispatches: [Item] {
        items.filter {
            $0.type == "dispatches" && ["AWAITING_INPUT", "RESULT_READY", "FAILED"].contains($0.status.uppercased())
        }
    }

    public func changes(for productId: String) -> [Item] {
        items.filter { $0.type == "changes" && $0.product == productId }
    }

    public func createProduct(name: String, version: String? = nil, description: String? = nil, productType: String? = nil) throws {
        var fields: [KV] = [KV("name", name), KV("status", "production")]
        if let version { fields.append(KV("version", version)) }
        if let description, !description.isEmpty { fields.append(KV("description", description)) }
        if let productType { fields.append(KV("product_type", productType)) }
        _ = try applyMulti(target: "product", targetId: slug(name), baseRevision: 0, kind: "create", fields: fields)
        // §67 Product Templates — 생성 시 DoS 템플릿 자동 적용
        if let productType, !productType.isEmpty {
            try applyShipTemplate(productId: slug(name), type: productType)
        }
    }

    public func updateProduct(id: String, fields: [KV]) throws {
        guard let current = item("products", id) else { return }
        _ = try applyMulti(target: "product", targetId: id, baseRevision: current.revision, kind: "update_field", fields: fields)
    }

    public func deleteProduct(id: String) throws {
        _ = try applyMulti(target: "product", targetId: id, baseRevision: 0, kind: "delete", fields: [])
    }

    /// 완전 삭제 때 프로젝트 폴더를 어떻게 하나
    public enum RepoRemoval: Equatable {
        /// 연결된 저장소 경로가 없다
        case none
        /// 경로는 있는데 폴더가 없다
        case missing(String)
        /// 지우면 안 되는 폴더 (홈·루트·workspace, 다른 제품 저장소와 겹치는 폴더 등)
        case refused(String, reason: String)
        /// 휴지통으로 옮길 수 있다
        case trash(String)
    }

    /* 제품 완전 삭제
     * 변경 전 정책: 제품 삭제는 product 문서만 지웠다. 할 일·기록 문서와 프로젝트 폴더는 그대로 남았다.
     * 변경 후 정책: '완전 삭제'를 고르면 ① 프로젝트 폴더(repo_path)를 휴지통으로 옮기고 ② 그 제품의 문서
     *   (할 일·마일스톤·출시·결정·관찰·기능·출시 준비·문서·참조·위임, 그 할 일의 제안·리뷰)를 지운 뒤 ③ 제품을 지운다.
     *   폴더는 영구 삭제하지 않고 휴지통으로 옮긴다(되살릴 수 있게). 홈·루트·workspace·너무 얕은 경로·다른 제품의
     *   저장소와 겹치는 폴더는 옮기지 않는다. 폴더를 못 옮기면 문서도 지우지 않고 멈춘다.
     * 변경 이유: 접은 제품을 폴더째 정리하고 싶다 (사용자 요청).
     * 영향 범위: 완전 삭제를 고른 경우만. 일반 삭제는 그대로. */
    public func repoRemoval(for productId: String) -> RepoRemoval {
        let raw = PortfolioCard.clean(profile(productId)["repo_path"])
        guard !raw.isEmpty else { return .none }
        let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return .missing(path) }
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let ws = workspaceDir.isEmpty ? "" : URL(fileURLWithPath: workspaceDir).standardizedFileURL.path
        let inside = { (child: String, parent: String) in child == parent || child.hasPrefix(parent + "/") }
        if path == "/" || inside(home, path) || URL(fileURLWithPath: path).pathComponents.count < 4 {
            return .refused(path, reason: "홈 폴더나 너무 위쪽 폴더라 지우지 않습니다")
        }
        if !ws.isEmpty, inside(ws, path) || inside(path, ws) {
            return .refused(path, reason: "XITA 기록 폴더와 겹쳐 지우지 않습니다")
        }
        for other in products where other.id != productId {
            let o = PortfolioCard.clean(profile(other.id)["repo_path"])
            guard !o.isEmpty else { continue }
            let op = URL(fileURLWithPath: (o as NSString).expandingTildeInPath).standardizedFileURL.path
            if inside(op, path) || inside(path, op) {
                return .refused(path, reason: "'\(other.name)' 제품의 저장소와 겹쳐 지우지 않습니다")
            }
        }
        return .trash(path)
    }

    /// 완전 삭제. 휴지통으로 옮긴 폴더 경로를 돌려준다 (옮긴 것이 없으면 nil)
    @discardableResult
    public func deleteProductCompletely(id: String) throws -> String? {
        var trashed: String?
        if case let .trash(path) = repoRemoval(for: id) {
            var out: NSURL?
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
            trashed = path
        }
        let mine = items.filter { $0.type != "products" && $0.product == id }
        let changeIds = mine.filter { $0.type == "changes" }.map(\.id)
        let byChange = items.filter { it in
            ["proposals", "reviews"].contains(it.type) && changeIds.contains { it.id.hasPrefix("\($0)-") }
        }
        var seen = Set<String>()
        for it in mine + byChange where seen.insert("\(it.type)/\(it.id)").inserted {
            _ = try applyMulti(target: Self.singular(it.type), targetId: it.id, baseRevision: 0, kind: "delete", fields: [])
        }
        try deleteProduct(id: id)
        return trashed
    }

    /// pull 의 복수형 type → op target (capabilities → capability, readiness 그대로)
    static func singular(_ type: String) -> String {
        if type == "readiness" { return type }
        if type.hasSuffix("ies") { return String(type.dropLast(3)) + "y" }
        if type.hasSuffix("s") { return String(type.dropLast()) }
        return type
    }

    // ---- Changes ------------------------------------------------------------

    /// change id = 제품 독립 slug → 서로 다른 제품의 같은 제목이 같은 id 로 충돌하는 결함 수정.
    /// 서버 도메인(domain.ts createChange)과 동일한 unique-suffix 규칙(-2, -3…)을 쓴다.
    func uniqueChangeId(productId: String, title: String) -> String {
        let base = slug(title)
        var candidate = base
        var n = 2
        while item("changes", candidate) != nil || doc(type: "change", id: candidate) != nil {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }

    /// 생성된 change id 를 돌려준다(퀵애드의 즉시 마일스톤 상속용).
    @discardableResult
    public func createChange(productId: String, title: String, intent: String? = nil, goal: String? = nil) throws -> String {
        var fields: [KV] = [KV("product", productId), KV("status", "IDEA"), KV("name", title)]
        if let intent, !intent.isEmpty { fields.append(KV("intent", intent)) }
        if let goal, !goal.isEmpty { fields.append(KV("goal", goal)) }
        let id = uniqueChangeId(productId: productId, title: title)
        _ = try applyMulti(target: "change", targetId: id, baseRevision: 0, kind: "create", fields: fields)
        return id
    }

    public func updateChange(id: String, fields: [KV]) throws {
        guard let current = item("changes", id) else { return }
        _ = try applyMulti(target: "change", targetId: id, baseRevision: current.revision, kind: "update_field", fields: fields)
    }

    public func setStage(itemId: String, targetType: String, status: String) throws {
        guard let current = item(targetType, itemId) else { return }
        _ = try applyMulti(target: targetType, targetId: itemId, baseRevision: current.revision, kind: "update_status", fields: [KV("status", status)])
    }

    public func deleteChange(id: String) throws {
        _ = try applyMulti(target: "change", targetId: id, baseRevision: 0, kind: "delete", fields: [])
    }

    // ---- Scorecard 채점 (research wave2 · Aha 공식) ----------------------------

    /// s_pop/s_need/s_strat/s_effort/s_conf 0-10 정수만 저장 — 파생 점수는 valueScore가 계산
    public func scoreChange(changeId: String, pop: Int, need: Int, strat: Int, effort: Int, conf: Int) throws {
        let c = Int(clamping: pop), n = Int(clamping: need), s = Int(clamping: strat)
        let e = Int(clamping: effort), k = Int(clamping: conf)
        _ = try applyMulti(target: "change", targetId: changeId, baseRevision: item("changes", changeId)?.revision ?? 0, kind: "update_field", fields: [
            KV("s_pop", String(c)), KV("s_need", String(n)), KV("s_strat", String(s)),
            KV("s_effort", String(e)), KV("s_conf", String(k)),
        ])
    }

    // ---- Insight (14번째 타입 — 관찰/가설/기회 1급 객체) -------------------------

    public var insightItems: [Item] { items.filter { $0.type == "insights" } }

    public func insights(for productId: String) -> [Item] {
        insightItems.filter { $0.product == productId }
    }

    /// kind: OBSERVATION|INTERVIEW|FOCUS_GROUP|SECONDARY|DERIVED|RETRO|OPPORTUNITY|ASSUMPTION
    /// (Leantime Insights 5분류 + Torres OST — insight가 트리 노드도 겸함, parent 필드로 엣지)
    public func addInsight(productId: String, title: String, kind: String, content: String, changeId: String? = nil, parent: String? = nil) throws {
        var fields: [KV] = [
            KV("product", productId), KV("name", title), KV("kind", kind.uppercased()),
            KV("status", "OPEN"), KV("source", "macos"),
        ]
        if let changeId, !changeId.isEmpty { fields.append(KV("change", changeId)) }
        if let parent, !parent.isEmpty { fields.append(KV("parent", parent)) }
        let id = "\(productId)-i-\(slug(title))"
        fields.append(KV("#body", "# \(title)\n\n\(content)\n"))
        _ = try applyMulti(target: "insight", targetId: id, baseRevision: 0, kind: "create", fields: fields)
    }

    public func cycleInsightStatus(id: String) throws {
        let cur = docFields(type: "insight", id: id)["status"] ?? "OPEN"
        let next = ["OPEN": "VALIDATED", "VALIDATED": "OUTDATED", "OUTDATED": "OPEN"][cur] ?? "OPEN"
        _ = try applyMulti(target: "insight", targetId: id, baseRevision: item("insights", id)?.revision ?? 0, kind: "update_field", fields: [KV("status", next)])
    }

    // ---- Dispatch 런 루프 (실행 상태 · 확인 필요 신호) ----------------------------

    public var dispatchItems: [Item] { items.filter { $0.type == "dispatches" } }

    public func setDispatchStatus(id: String, status: String) throws {
        guard let d = item("dispatches", id) else { return }
        _ = try applyMulti(target: "dispatch", targetId: id, baseRevision: d.revision, kind: "update_field", fields: [KV("status", status.uppercased())])
    }

    /* 상태 전이표 캐시 (새, 2026-11-19)
     * 변경 전 정책: 전이표를 물 때마다 데몬에 GET /v1/ws/transitions 를 동기 호출했다. 할 일 목록·보드 카드의
     *   메뉴가 화면을 그릴 때마다 이걸 불러, 데몬이 늦으면 메인 스레드가 최대 15초 멈췄다(간헐 프리징).
     * 변경 후 정책: 상태별 전이표는 한 번 받아 기억한다(데몬의 정적 규칙표라 바뀌지 않는다). 시작 때 백그라운드로 미리 데운다.
     * 변경 이유: 에이전트 작업 실행 중 가끔 앱이 멈춘다 (사용자 처리메모 7, 2026-11-19).
     * 영향 범위: 전이표 읽기 경로만. 빈 응답(옛 데몬·오류)은 캐시하지 않아 다음에 다시 시도한다. */
    private var transitionsCache: [String: [String]] = [:]

    public func validTransitions(from status: String) -> [String] {
        if let hit = transitionsCache[status] { return hit }
        let list = bridge.validTransitions(from: status)
        if !list.isEmpty { transitionsCache[status] = list }
        return list
    }

    /// 전이표를 미리 데운다 — 화면을 그릴 때 동기 호출이 메인 스레드를 막지 않게 (HTTP 는 밑단에서)
    public func warmTransitions() {
        let bridge = self.bridge
        let known = transitionsCache
        Task.detached {
            var warm: [String: [String]] = [:]
            for s in ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY", "SHIPPED", "PAUSED", "CANCELLED"] where known[s] == nil {
                let list = bridge.validTransitions(from: s)
                if !list.isEmpty { warm[s] = list }
            }
            guard !warm.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (k, v) in warm where self.transitionsCache[k] == nil { self.transitionsCache[k] = v }
            }
        }
    }

    // ---- Workbench / promote -------------------------------------------------

    public func capture(title: String, content: String) throws {
        var fields: [KV] = [KV("status", "captured"), KV("name", title)]
        if !content.isEmpty { fields.append(KV("#body", content)) }
        _ = try applyMulti(target: "workbench", targetId: slug(title), baseRevision: 0, kind: "create", fields: fields)
    }

    /// Workbench → 새 Product 승격 (Human Trigger, v0.3 §27)
    public func promoteWorkbench(id: String, toNewProductNamed name: String) throws {
        try createProduct(name: name, description: "promoted from workbench: \(id)")
        try markWorkbenchPromoted(id: id)
    }

    public func promoteWorkbench(id: String, toProductChange productId: String, title: String) throws {
        try createChange(productId: productId, title: title)
        try markWorkbenchPromoted(id: id)
    }

    private func markWorkbenchPromoted(id: String) throws {
        guard let w = item("workbench", id) else { return }
        _ = try applyMulti(target: "workbench", targetId: id, baseRevision: w.revision, kind: "update_field", fields: [KV("status", "promoted")])
    }

    public func deleteWorkbench(id: String) throws {
        _ = try applyMulti(target: "workbench", targetId: id, baseRevision: 0, kind: "delete", fields: [])
    }

    /* 포트폴리오 문서 삭제 (새, 2026-11-19)
     * 변경 전 정책: 문서 화면은 읽기만 가능해 문서를 지우려면 에이전트에게 말해야 했다.
     * 변경 후 정책: 문서 화면 우클릭 '삭제…'가 이 함수로 기존 delete op 를 보낸다(할 일·메모 삭제와 같은 경로).
     * 변경 이유: 작업보드·보고함·메모함·문서에서 우클릭 삭제를 원함 (사용자 처리메모 4, 2026-11-19).
     * 영향 범위: 그 문서(artifact) 하나. 목록 다시 읽기는 화면이 맡는다. */
    public func deleteArtifact(id: String) throws {
        _ = try applyMulti(target: "artifact", targetId: id, baseRevision: 0, kind: "delete", fields: [])
    }

    /// §99 stale 항목 액션: 아카이브 / 유지(mature) — Agent 자동삭제 없음, Human Trigger
    public func archiveWorkbench(id: String) throws {
        guard let w = item("workbench", id) else { return }
        _ = try applyMulti(target: "workbench", targetId: id, baseRevision: w.revision, kind: "update_field", fields: [KV("status", "archived")])
    }

    public func keepWorkbench(id: String) throws {
        guard let w = item("workbench", id) else { return }
        _ = try applyMulti(target: "workbench", targetId: id, baseRevision: w.revision, kind: "update_field", fields: [KV("status", "mature")])
    }

    // ---- docs / body / handoff / conflicts ----------------------------------

    public func doc(type: String, id: String) -> XitaBridge.DocDetail? {
        try? bridge.getDoc(path: workspaceDir, target: type, id: id)
    }

    public func saveBody(type: String, id: String, body: String) throws {
        _ = try bridge.setBody(path: workspaceDir, target: type, id: id, body: body)
        try refresh()
    }

    public func handoff(product: String, change: String) throws -> String {
        try bridge.buildHandoff(path: workspaceDir, product: product, change: change)
    }

    public func availableAgents() -> [String] {
        (try? bridge.detectAgents()) ?? []
    }

    // ---- Capabilities / Proposals / Reviews (pull 기반 필터) ----------------

    /// "되는 것" 4레인(되는중/준비/실험/중단)이 실제로 채워지려면 전체를 돌려준다 —
    /// active 만 반환하던 결함은 준비/실험/중단 레인이 영원히 비는 버그였고,
    /// 탭 사이클로 상태를 바꾸면 항목이 화면에서 사라졌다(2026-09 감사).
    public func capabilities(for productId: String) -> [Item] {
        items.filter { $0.type == "capabilities" && $0.product == productId }
    }

    public func addCapability(productId: String, name: String) throws {
        _ = try applyMulti(
            target: "capability", targetId: "\(productId)-\(slug(name))", baseRevision: 0, kind: "create",
            fields: [KV("product", productId), KV("name", name), KV("status", "active")]
        )
    }

    /// 기능 상태 사이클 — 화면에서 한 탭으로 순환: 되는중(active)→준비(planned)→실험(experiment)→중단(deprecated)→되는중
    /// (서버 §51 approve 시 SHIPPED로 찍는 값도 active로 읽어 동일 레인에 묶음)
    public func cycleCapability(productId: String, name: String) throws {
        let id = "\(productId)-\(slug(name))"
        guard let c = item("capabilities", id) else { return }
        let order = ["active", "shipped", "planned", "experiment", "deprecated"]
        let cur = c.status.lowercased()
        let next = order[(order.firstIndex(of: cur) ?? -1) + 1 < order.count ? (order.firstIndex(of: cur) ?? -1) + 1 : 0]
        _ = try applyMulti(target: "capability", targetId: id, baseRevision: c.revision, kind: "update_field", fields: [KV("status", next)])
    }

    public var pendingProposals: [Item] { items.filter { $0.type == "proposals" && $0.status == "pending" } }

    /// 기각은 이력으로 남는다 ("왜 안 했나"의 원천 — UX_PATTERN_LIBRARY Rejected Stays Visible)
    public var rejectedProposals: [Item] {
        items.filter { $0.type == "proposals" && $0.status == "rejected" }
            .sorted { $0.revision > $1.revision }
    }

    public func proposals(for changeId: String) -> [Item] {
        items.filter { $0.type == "proposals" && $0.id.hasPrefix("\(changeId)-") }
    }

    /// 에이전트 승인 요청 (정책표: 출시·출시 완료·배포). 승인하면 데몬이 실행한다
    public var pendingApprovals: [Item] { pendingProposals.filter { $0.kind == "ACTION" } }

    /* 변경 전 정책: 제안의 승인·수정 지시·거절은 proposal 문서의 status 만 바꿨다.
     * 변경 후 정책: 에이전트 승인 요청(kind ACTION)은 데몬 `/v1/approvals/{id}` 로 답한다 — 승인하면 바로 실행(출시·출시 완료·배포 시작),
     *   수정 지시는 메모를 남긴 거절이다. 결과가 실패면 오류로 알린다. 다른 제안은 전과 같다.
     * 변경 이유: 결정 #5 정책표 (소유자 확정 2026-11-02) — 승인 뒤 실행.
     * 영향 범위: kind ACTION proposal 의 버튼. 실행 결과는 요청 문서(status·result)와 해당 할 일·출시·배포에 남는다. */
    public func resolveProposal(id: String, status: String) throws {
        guard let p = item("proposals", id) else { return }
        if p.kind == "ACTION" {
            let out = try bridge.decideApproval(id: id, approve: status == "approved",
                                                note: status == "modified" ? "수정 지시" : nil)
            let a = out["approval"] as? [String: Any]
            if (a?["status"] as? String) == "failed" {
                lastError = "실행하지 못했습니다 — \(a?["result"] as? String ?? "")"
            } else {
                lastError = nil
            }
            try refresh()
            return
        }
        _ = try applyMulti(target: "proposal", targetId: id, baseRevision: p.revision, kind: "update_field", fields: [KV("status", status)])
    }

    public func reviews(for changeId: String) -> [Item] {
        items.filter { $0.type == "reviews" && $0.id.hasPrefix("\(changeId)-") }
    }

    // ---- Readiness ----------------------------------------------------------

    public func readinessSummary(productId: String) -> XitaBridge.ReadinessSummary? {
        try? bridge.readiness(path: workspaceDir, product: productId)
    }

    @discardableResult
    public func applyShipTemplate(productId: String, type: String = "MOBILE_SAAS") throws -> Int {
        defer { try? refresh() }
        return try bridge.applyShipTemplate(path: workspaceDir, product: productId, productType: type)
    }

    public func cycleReadinessItem(productId: String, kind: String, item: String) throws {
        guard let doc = doc(type: "readiness", id: "\(productId)-\(kind.lowercased())") else { return }
        // items 는 Rust getDoc 에서 "a|S|p|, b|S|p|" 로 join 되어 옴 → 앞두기 파이프 파싱
        let raw = doc.fields["items"] ?? ""
        let entries = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("|") }
        for line in entries {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, parts[0] == item else { continue }
            let (status, progress) = next(stage: parts[1], progress: Int(parts[2]) ?? 0)
            _ = try bridge.patchReadiness(path: workspaceDir, product: productId, kind: kind, item: item, status: status, progress: UInt64(progress))
            try refresh()
            return
        }
    }

    private func next(stage: String, progress: Int) -> (String, Int) {
        switch stage {
        case "PENDING": return ("IN_PROGRESS", max(progress, 30))
        case "IN_PROGRESS": return ("DONE", 100)
        default: return ("PENDING", 0)
        }
    }

    // ---- Build This / Dispatch (platform-local, v0.5 §15) --------------------

    /// handoff 를 destination 에 배치 (+option branch / agent start). Send Files vs Send&Start 분리(§40).
    @discardableResult
    public func dispatchChange(change: Item, destPath: String, instruction: String, branch: String?, startAgent: Bool,
                               choice: RunChoice = RunChoice()) throws -> String {
        let md = try bridge.buildHandoff(path: workspaceDir, product: change.product, change: change.id)
        let base = (destPath as NSString).expandingTildeInPath
        let dir = URL(fileURLWithPath: base).appendingPathComponent(".xita")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var body = md
        if !instruction.isEmpty {
            body += "\n\n## Instruction\n\n\(instruction)\n"
        }
        let file = dir.appendingPathComponent("\(change.id)-handoff.md")
        try body.write(to: file, atomically: true, encoding: .utf8)
        if let branch, !branch.isEmpty {
            run("/usr/bin/git", ["-C", base, "checkout", "-b", branch])
        }
        if startAgent {
            try startAgentRun(change: change, dir: base, instruction: instruction, choice: choice)
        }
        // §67 Agents > Dispatches — 이력 dispatch doc 으로 기록
        try applyMulti(
            target: "dispatch", targetId: "d-\(change.id)-\(String(Int(Date().timeIntervalSince1970), radix: 36))",
            baseRevision: 0, kind: "create",
            fields: [
                KV("product", change.product), KV("change", change.id),
                KV("name", "dispatch \(change.id)"), KV("mode", startAgent ? "send_and_start" : "send_files"),
                KV("destination_path", base), KV("branch", branch ?? ""),
                KV("handoff_file", file.path), KV("status", "DISPATCHED"),
            ]
        )
        return file.path
    }

    /* 에이전트 시작
     * 변경 전 정책: '보내고 에이전트 시작'은 실행 명령을 화면 없는 백그라운드 프로세스로 띄웠다 (대화형 에이전트는 사실상 돌지 않았다).
     *   보낼 폴더 기본값은 ~/Desktop 이었다.
     * 변경 후 정책: 보낼 폴더의 터미널 창에서 시작한다. 실행 명령이 xita 면 `xita chat "/work <할 일 id>"`(할 일을 만드는 중으로 옮기고
     *   이 세션과 잇는다), 다른 에이전트(claude·codex·opencode…)면 `<명령> "<위임 문서를 읽고 하라는 말>"`. 실행 명령 기본값은 xita.
     *   보낼 폴더 기본값은 제품 저장소(repo_path), 없을 때만 설정의 기본 전달 폴더.
     * 변경 이유: 할 일을 앱에서 바로 진행시키기 위해 (사용자 요청).
     * 영향 범위: 할 일 화면 '에이전트에게 맡기기', 할 일 목록 '작업 시작'. */
    static func agentLine(cmd: String, changeId: String, instruction: String, choice: RunChoice = RunChoice()) -> String {
        let quote = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let first = cmd.split(separator: " ").first.map(String.init) ?? cmd
        if (first as NSString).lastPathComponent == "xita" {
            var flags = ""
            if !choice.provider.isEmpty { flags += " -p \(quote(choice.provider))" }
            if !choice.model.isEmpty { flags += " -m \(quote(choice.model))" }
            if !choice.effort.isEmpty { flags += " -e \(quote(choice.effort))" }
            let note = instruction.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            let prompt = note.isEmpty ? "/work \(changeId)" : "/work \(changeId) \(note)"
            return "\(cmd) chat\(flags) \(quote(prompt))"
        }
        var prompt = "Read .xita/\(changeId)-handoff.md and do the work it describes. Check the acceptance criteria before you finish."
        if !instruction.isEmpty { prompt += " " + instruction }
        return "\(cmd) \(quote(prompt))"
    }

    /// 작업 시작 때 고른 모델·effort (비면 기본 모델·기본 effort)
    public struct RunChoice: Equatable, Sendable {
        public var provider = ""
        public var model = ""
        public var effort = ""
        public init(provider: String = "", model: String = "", effort: String = "") {
            self.provider = provider
            self.model = model
            self.effort = effort
        }
    }

    /* 작업 실행 위치
     * 변경 전 정책: '작업 시작'·'보내고 에이전트 시작'은 Terminal.app 창을 따로 열어 실행 명령을 돌렸다.
     * 변경 후 정책: 데몬(`/v1/runs`)이 PTY 에서 띄우고, 앱은 제품 화면 '만드는 중'으로 가서 그 터미널을 안에 붙여 보여 준다.
     *   실행 명령이 그냥 xita 면 데몬이 `xita chat -p -m -e "/work <id>"` 를 만들고, 다른 명령(xita 옵션 포함·claude 등)은 명령 줄 그대로 보낸다.
     *   고른 모델·effort 는 xita 일 때만 쓴다.
     * 변경 이유: 사용자 포커스가 xita 를 벗어나지 않게, 작업 시작 때 모델·effort 를 고르게 (소유자 요청 2026-11-02).
     * 영향 범위: 할 일 목록 '작업 시작', 할 일 화면 '보내고 에이전트 시작'. 데몬이 없으면 시작하지 못한다고 알린다. */
    @discardableResult
    func startAgentRun(change: Item, dir: String, instruction: String, choice: RunChoice) throws -> WorkRun {
        let cmd = effectiveAgentCmd() ?? "xita"
        let line = cmd == "xita" ? "" : Self.agentLine(cmd: cmd, changeId: change.id, instruction: instruction, choice: choice)
        let run = try bridge.startRun(change: change.id, product: change.product, cwd: dir, provider: choice.provider,
                                      model: choice.model, effort: choice.effort, command: line,
                                      instruction: line.isEmpty ? instruction : "")
        RunStore.shared.show(run, product: change.product)
        return run
    }

    /// 할 일을 보낼 폴더: 제품 저장소, 없으면 설정의 기본 전달 폴더
    public func defaultDestination(for change: Item) -> String {
        let repo = PortfolioCard.clean(profile(change.product)["repo_path"])
        if !repo.isEmpty, FileManager.default.fileExists(atPath: (repo as NSString).expandingTildeInPath) { return repo }
        return loadSettings().defaultDest
    }

    /// 할 일을 에이전트에게 맡겨 바로 시작한다 (위임 문서를 저장소에 두고 데몬이 띄운 터미널에서 에이전트를 연다)
    @discardableResult
    public func startWork(_ change: Item, choice: RunChoice = RunChoice(), instruction: String = "") throws -> String {
        try dispatchChange(change: change, destPath: defaultDestination(for: change), instruction: instruction, branch: nil,
                           startAgent: true, choice: choice)
    }

    /* 작업 실행 제한 안내 (새, 2026-11-19, C6)
     * 변경 전 정책: 데몬이 영어로 준 제한 안내를 화면마다 제각각 붙여 보였다("작업을 시작하지 못했습니다 — HTTP 409: …").
     * 변경 후 정책: 같은 폴더 중복(409)과 전체 상한(429)을 웹과 같은 한국어로 바꾸고 다음 행동을 알려 준다.
     *   그 밖 오류는 nil 을 돌려주어 화면이 지금처럼 자기 문구를 쓰게 한다.
     * 변경 이유: 왜 막혔는지와 무엇을 하면 되는지 알아야 한다 (분석 C6, 소유자 지시 2026-11-19).
     * 영향 범위: 화면 오류 문구만. 데몬 응답·로그는 그대로다. */
    public static func runLimitNote(_ error: Error) -> String? {
        // 데몬 오류는 "HTTP 409: <문장>" 모양으로 온다 (Daemon.Failure.errorDescription)
        let msg = error.localizedDescription
        if let r = msg.range(of: #"another work session is already running in this folder \(([^)]+)\)"#,
                             options: .regularExpression) {
            let id = msg[r]
                .replacingOccurrences(of: "another work session is already running in this folder (", with: "")
                .replacingOccurrences(of: ")", with: "")
            return "이 폴더에서는 이미 다른 작업이 돌고 있습니다 (\(id)) — 그 작업이 끝나면 다시 시작하세요"
        }
        if msg.contains("too many running work sessions") {
            return "동시에 돌릴 수 있는 작업 수를 넘었습니다 — 하나를 끝내고 다시 시작하세요"
        }
        return nil
    }

    /// §45/§67 Context Drift — dispatch 된 artifact 의 revision vs current
    public struct DriftRow: Identifiable, Equatable {
        public var id: String { artifactId }
        public let artifactId: String
        public let name: String
        public let dispatchedRevision: Int
        public let currentRevision: Int
        public var severity: String {
            let delta = currentRevision - dispatchedRevision
            return delta > 2 ? "HIGH" : delta > 0 ? "MEDIUM" : "NONE"
        }
    }

    public func drifts() -> [DriftRow] {
        var rows: [DriftRow] = []
        for a in items where a.type == "artifacts" {
            let d = docFields(type: "artifact", id: a.id)
            let cur = Int(d["current_revision"] ?? "") ?? 0
            let disp = Int(d["last_dispatched_revision"] ?? "") ?? 0
            if disp > 0, cur > disp {
                rows.append(DriftRow(artifactId: a.id, name: a.name, dispatchedRevision: disp, currentRevision: cur))
            }
        }
        return rows.sorted { $0.currentRevision - $0.dispatchedRevision > $1.currentRevision - $1.dispatchedRevision }
    }

    /// .xita/handoffs — write_handoff/dispatch 산출물 파일 목록 (platform layer 파일 접근)
    public func handoffFiles() -> [String] {
        bridge.handoffFiles()
    }

    /// Mac 워크스페이스 events.jsonl (server ops가 쓴 것 동일 포맷)
    public func eventLog(limit: Int = 40) -> [(ts: String, type: String, title: String, product: String)] {
        /* events.jsonl 키 혼재 대응(TS=eventType / Rust=event_type) — 읽기측 양쪽 수용.
         * 데몬이 최근 것부터 준다 (옛 앱은 파일을 직접 읽어 뒤집었다) */
        bridge.events(limit: limit).map { obj in
            (
                String(obj["ts"] as? String ?? ""),
                String(obj["event_type"] as? String ?? obj["eventType"] as? String ?? ""),
                String(obj["title"] as? String ?? ""),
                String(obj["product"] as? String ?? "")
            )
        }
    }

    // ---- Decisions (§17/§76) -----------------------------------------------------
    public func decisions(for productId: String) -> [Item] {
        items.filter { $0.type == "decisions" && $0.product == productId }
    }

    public func addDecision(productId: String, title: String, decision: String, reason: String) throws {
        _ = try applyMulti(
            target: "decision", targetId: "\(productId)-d-\(slug(title))", baseRevision: 0, kind: "create",
            fields: [
                KV("product", productId), KV("title", title), KV("name", title),
                KV("decision", decision), KV("reason", reason), KV("status", "ACTIVE"),
                KV("decided_at", ISO8601DateFormatter().string(from: Date())),
            ]
        )
    }

    public func supersedeDecision(oldId: String, newId: String) throws {
        guard let oldD = item("decisions", oldId) else { return }
        _ = try applyMulti(target: "decision", targetId: oldId, baseRevision: oldD.revision, kind: "update_field", fields: [KV("status", "SUPERSEDED"), KV("superseded_by", newId)])
        if let n = item("decisions", newId) {
            _ = try applyMulti(target: "decision", targetId: newId, baseRevision: n.revision, kind: "update_field", fields: [KV("supersedes", oldId)])
        }
    }

    private func run(_ launchPath: String, _ args: [String], cwd: String? = nil) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: launchPath)
        task.arguments = args
        if let cwd { task.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        try? task.run()
    }

    /// change 에 capability 선언을 덧붙인다 (canonical: "id|ACTION" semicolon string — server/Rust 양쪽 파싱)
    public func attachCapability(changeId: String, capabilityId: String, action: String) throws {
        guard let c = item("changes", changeId) else { return }
        let existing = doc(type: "change", id: changeId)?.fields["capability_changes"] ?? ""
        let piece = "\(capabilityId)|\(action)"
        let next: String
        if existing.isEmpty { next = piece }
        else if existing.contains(piece) { next = existing }
        else { next = "\(existing);\(piece)" }
        _ = try applyMulti(target: "change", targetId: changeId, baseRevision: c.revision, kind: "update_field", fields: [KV("capability_changes", next)])
    }

    /// §51 승인 — Rust core 가 capability 적용→review 승인→SHIPPED→event
    public func approveChange(id: String) throws {
        _ = try bridge.approveChange(path: workspaceDir, changeId: id)
        lastError = nil
        try refresh()
    }

    public func requestChangesOn(id: String) throws {
        guard let c = item("changes", id) else { return }
        _ = try applyMulti(target: "change", targetId: id, baseRevision: c.revision, kind: "update_field", fields: [KV("status", "BUILD"), KV("review_note", "changes requested \(ISO8601DateFormatter().string(from: Date()))")])
    }

    public func gitInfo(dir: String) -> XitaBridge.GitInfo? {
        let expanded = (dir as NSString).expandingTildeInPath
        return try? bridge.gitInspect(dir: expanded)
    }

    /// conflict 처리: canonical 유지(기록 삭제) 또는 내 변경 강행 적용(force update_field — guard 우회)
    public func resolveConflictKeepCanonical(targetId: String) throws {
        _ = try applyMulti(target: "change", targetId: targetId, baseRevision: 0, kind: "resolve_conflict", fields: [KV("note", "keep canonical")])
    }

    public func resolveConflictApplyMine(conflict: ConflictInfo, status: String) throws {
        _ = try applyMulti(target: "change", targetId: conflict.targetId, baseRevision: UInt64(conflict.canonicalRevision), kind: "update_field", fields: [KV("status", status)])
        _ = try applyMulti(target: "change", targetId: conflict.targetId, baseRevision: 0, kind: "resolve_conflict", fields: [KV("note", "applied mine")])
    }
}

/* 포트폴리오 현황 읽기·수집·분석
 * 변경 전 정책: 제품 카드는 product 문서 필드(store_tracks 등 옛 서버가 써 둔 값)만 보여 줬다. 스토어 버전·수익·
 *   크래시는 꺼진 xita 웹(TS 서버)에서만 볼 수 있었다.
 * 변경 후 정책: 데몬 `/v1/portfolio` 가 모은 현황(로컬·스토어 버전, 미배포 커밋, 수익, 바이탈, 리뷰, 작업 수)과
 *   `/v1/portfolio/advice` 조언을 백그라운드에서 받아 화면에 쓴다. 수집·AI 분석은 사람이 누를 때(+ 데몬 주기 수집)만.
 * 변경 이유: 앱 현황·미배포·수익·오류를 xita 데스크탑에서 자동으로 관리하고 AI 제안을 받기 위해 (사용자 요청).
 * 영향 범위: 홈·제품·수익·제안 화면. workspace 문서는 바꾸지 않는다 (제안 → 할 일 만들기만 기존 op). */
public extension AppModel {
    /* 현황·조언·보고함을 다시 받는다 (외부 호출 없음, 메인 스레드를 막지 않는다)
     * 변경 전 정책: 현황과 옛 조언 목록만 받았다.
     * 변경 후 정책: 보고함(`/v1/desk`)도 같이 다시 읽는다 (30초 주기·앱 활성화·제품 채팅 턴 끝).
     * 변경 이유: 보고함 숫자·카드가 사이드바·홈·메뉴바에서 늘 최신이게 (소유자 2026-11-13).
     * 영향 범위: loadPortfolio 를 부르는 모든 곳. 보고함 읽기는 겹치지 않게 하나만 돈다. */
    func loadPortfolio() {
        loadDesk()
        guard !overviewLoading else { return }
        overviewLoading = true
        let bridge = XitaBridge()
        Task.detached {
            let o = Result { try bridge.portfolio() }
            let a = Result { try bridge.advice() }
            await MainActor.run {
                self.overviewLoading = false
                switch o {
                case let .success(v): self.overview = v
                case let .failure(e): self.portfolioError = "현황을 읽지 못했습니다 — \(e)"
                }
                if case let .success(v) = a { self.adviceReport = v }
                if case .success = o { self.portfolioError = nil }
            }
        }
    }

    /// 지금 스토어·수익·바이탈을 모은다
    func collectNow() {
        guard !collecting else { return }
        collecting = true
        let bridge = XitaBridge()
        Task.detached {
            let o = Result { try bridge.refreshPortfolio() }
            let a = Result { try bridge.advice() }
            await MainActor.run {
                self.collecting = false
                switch o {
                case let .success(v):
                    self.overview = v
                    self.portfolioError = nil
                case let .failure(e): self.portfolioError = "수집하지 못했습니다 — \(e)"
                }
                if case let .success(v) = a { self.adviceReport = v }
                // 수집 끝에 자가 관리가 기록을 남길 수 있다 → 보고함도 다시 (소유자 2026-11-13)
                self.loadDesk()
            }
        }
    }

    /// AI 분석. product 가 nil 이면 포트폴리오 전체
    func analyze(product: String?, provider: String? = nil, model: String? = nil) {
        guard analyzing == nil else { return }
        analyzing = product ?? ""
        let bridge = XitaBridge()
        Task.detached {
            let r = Result { try bridge.analyze(product: product, provider: provider, model: model) }
            await MainActor.run {
                self.analyzing = nil
                switch r {
                case let .success(v):
                    self.adviceReport = v
                    if let errs = v?.errors, !errs.isEmpty {
                        self.portfolioError = "AI 분석이 일부 실패해 규칙으로 채웠습니다 — \(errs.joined(separator: " · "))"
                    } else {
                        self.portfolioError = nil
                    }
                case let .failure(e): self.portfolioError = "분석하지 못했습니다 — \(e)"
                }
                // 새 분석의 제안은 보고함 '결정할 것'으로 들어간다 (소유자 2026-11-13)
                self.loadDesk()
            }
        }
    }

    // 옛 제안 숨기기·할 일로 만들기·제안 목록(dismissAdvice·adoptAdvice·advice(for:))은 보고함 동작(`deskAct`)으로 바뀌어 지웠다
    // (소유자 2026-11-13). 할 일로 만들기·숨기기는 서버 보고함이 하고, 그 이유·결과가 다음 분석에 반영된다.

    func metrics(_ productId: String) -> ProductMetrics? {
        overview?.product(productId)
    }
}

/* 보고함 읽기·동작 (새)
 * 변경 전 정책: 제안은 옛 조언 목록(adviceReport)으로만 보였고 할 일로 만들기·숨기기만 있었다. 자동 정리 기록은 홈 카드가
 *   따로 읽어 되돌리기만 됐고, 확인해서 닫을 곳이 없었다.
 * 변경 후 정책: 데몬 `/v1/desk` 를 밑단에서 읽어 `desk` 에 둔다. 제안 동작(deskAct)·기록 확인(deskAck)·되돌리기(deskUndo)는
 *   데몬에 보내고 끝나면 보고함을 다시 읽는다. 할 일·메모를 만든 동작은 목록(pull)도 다시 읽어 그 할 일로 바로 갈 수 있게 한다.
 *   실패는 던져서 부른 카드가 카드 안에 빨간 글로 보인다. '지금 정리'(자동 정리 한 바퀴)는 홈 카드에서 여기로 옮겨
 *   보고함·홈이 같은 진행 상태를 본다.
 * 변경 이유: 보고함 화면 — 소유자는 결정만, AI 는 처리·보고 (소유자 2026-11-13, 웹과 같은 동작).
 * 영향 범위: 보고함·홈 요약·제품 '이 제품 제안'·채팅 제안 막대·메뉴바 개수. workspace 문서는 데몬이 바꾼다. */
public extension AppModel {
    /// 데몬 실패를 사람 말 한 줄로 (코드 대신 데몬 문구)
    nonisolated static func deskMessage(_ e: Error) -> String {
        if let b = e as? XitaBridgeError {
            switch b {
            case let .rust(_, message): return message.isEmpty ? "\(b)" : message
            case let .daemon(message): return message
            case .invalidResponse: return "데몬 응답을 읽지 못했습니다"
            }
        }
        return e.localizedDescription
    }

    /// 보고함을 밑단에서 다시 읽는다 (겹치면 하나만)
    func loadDesk() {
        guard !deskLoading else { return }
        deskLoading = true
        Task { await reloadDesk() }
    }

    /// 보고함을 다시 읽고 끝날 때까지 기다린다
    func reloadDesk() async {
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.desk() } }.value
        deskLoading = false
        switch r {
        case let .success(d):
            // 주기 읽기에서 바뀐 것이 없으면 알리지 않는다 — 같은 내용으로 화면 전체를 다시 그리지 않게
            if desk != d { desk = d }
            if deskError != nil { deskError = nil }
        case let .failure(e):
            deskError = "보고함을 읽지 못했습니다 — \(Self.deskMessage(e))"
        }
    }

    /// 할 일 목록(pull)을 다시 읽고 끝날 때까지 기다린다 (만든 할 일로 바로 가게)
    func reloadItems() async {
        let bridge = XitaBridge()
        let dir = workspaceDir
        // refreshInBackground 와 같은 모양: HTTP 는 밑단, 반영은 메인
        await Task.detached {
            let pulled = Result { try bridge.pull(path: dir, cursor: 0) }
            let conf = Result { try bridge.conflicts(path: dir) }
            await MainActor.run {
                if case let .success(out) = pulled {
                    self.apply(pulled: out, rawConflicts: (try? conf.get()) ?? [])
                }
            }
        }.value
    }

    /// 제안 하나에 결정을 보낸다 (action: discuss·process·cancel·todo·later·delete·done·reopen). 끝나면 보고함을 다시 읽는다
    @discardableResult
    func deskAct(_ id: String, _ action: String, reason: String? = nil, note: String? = nil, until: String? = nil, message: String? = nil, ship: Bool = false) async throws -> DeskActResult {
        let bridge = XitaBridge()
        let r = await Task.detached {
            Result { try bridge.deskAct(id, action: action, reason: reason, note: note, until: until, message: message, ship: ship) }
        }.value
        await reloadDesk()
        if case let .success(out) = r, action == "todo", out.change != nil {
            await reloadItems()
        }
        return try r.get()
    }

    /// 자동 정리 기록 확인 (all 이면 보이는 기록·처리 보고 모두)
    func deskAck(keys: [String], all: Bool = false) async throws {
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try (all ? bridge.deskAckAll() : bridge.deskAck(keys: keys)) } }.value
        switch r {
        case let .success(d):
            desk = d
            deskError = nil
        case let .failure(e):
            await reloadDesk()
            throw e
        }
    }

    /// 여러 제안을 한 번에 승인 (같은 제품이면 처리·배포·보고도 한 번)
    func deskApprove(ids: [String], later: [String] = [], drop: [String] = [], ship: Bool = true) async throws {
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.deskApprove(ids: ids, later: later, drop: drop, ship: ship) } }.value
        switch r {
        case let .success(d):
            desk = d
            deskError = nil
        case let .failure(e):
            await reloadDesk()
            throw e
        }
    }

    /// 자동 정리 한 건 되돌리기 (op_id). 보고함·목록을 다시 읽는다
    func deskUndo(opId: String) async throws {
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.undoAutopilot(opId) } }.value
        await reloadDesk()
        await reloadItems()
        try r.get()
    }

    /* 자동 정리 기록 삭제 (새, 2026-11-20)
     * 변경 전 정책: 기록은 확인(닫기)만 가능했다.
     * 변경 후 정책: 우클릭 '삭제…'가 감시 로그에서 그 기록을 영구히 지운다. 저널은 그대로라 작업 되돌리기는 계속 된다.
     * 변경 이유: 보고함 기록도 제대로 삭제하고 싶다는 요청 (사용자 처리메모 4, 2026-11-20).
     * 영향 범위: 그 기록 하나. 성공하면 보고함을 다시 읽는다. */
    func deskDeleteRecord(key: String) async throws {
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.deskDeleteRecord(key: key) } }.value
        switch r {
        case let .success(d):
            desk = d
            deskError = nil
        case let .failure(e):
            await reloadDesk()
            throw e
        }
    }

    /// 화면에서 할 일 id 가 가리키는 곳 (할 일 → 메모 → 제품 순으로 아는 것)
    func deskTarget(change: String?, product: String?) -> Selection? {
        if let c = change, !c.isEmpty {
            if item("changes", c) != nil { return .change(c) }
            if item("workbench", c) != nil { return .workbench(c) }
        }
        if let p = product, item("products", p) != nil { return .product(p) }
        return nil
    }

    // ---- 자동 정리 (옛 홈 '자동 정리' 카드의 지금 정리) ------------------------------------

    func loadAutopilot() async {
        let bridge = XitaBridge()
        if case let .success(l) = await Task.detached(operation: { Result { try bridge.autopilot() } }).value {
            autopilotLog = l
            if l.running == true, !autopilotRunning { runAutopilot(alreadyRunning: true) }
        }
    }

    /// 자동 정리 한 바퀴를 시작하고(이미 돌고 있으면 기다리기만) 끝날 때까지 10초마다 본다. 끝나면 보고함·목록·현황을 다시 읽는다
    func runAutopilot(alreadyRunning: Bool = false) {
        guard !autopilotRunning else { return }
        autopilotRunning = true
        Task {
            let bridge = XitaBridge()
            if !alreadyRunning,
               case let .failure(e) = await Task.detached(operation: { Result { try bridge.runAutopilot() } }).value {
                lastError = "자동 정리를 시작하지 못했습니다 — \(Self.deskMessage(e))"
                autopilotRunning = false
                return
            }
            await watchAutopilotEnd()
        }
    }

    /* 할 일 자동정리 (새, 2026-11-19)
     * 변경 전 정책: 할 일 정리는 보고함 '지금 정리'(자가 관리 한 바퀴 전체) 안에서만, 정해진 섹션 모델로 돌았다.
     * 변경 후 정책: 할 일·보고함의 '자동정리'가 모델·effort·추가 지시를 받아 할 일 정리만 시킨다. 빈 값은 xita 기본값.
     *   끝나면 보고함·목록·현황을 다시 읽고 알림을 띄운다(결과는 보고함 '확인할 보고'에 쌓인다).
     * 변경 이유: 이미 구현·반영되어 처리할 게 없는 할 일을 에이전트에게 정리시키기 (사용자 처리메모 1, 2026-11-19).
     * 영향 범위: 새 동작 하나. 자가 관리 한 바퀴와 같은 진행 표시를 써서 겹치지 않는다.
     *
     * (변경, 2026-12-09) 묻지 않고 바로 정리
     * 변경 전 정책: 시트에서 고른 모델·effort·추가 지시와 제품 필터를 실어 보냈다.
     * 변경 후 정책: 인자 없이 빈 본문으로 시작한다(모델·effort 는 xita 기본값, 모든 제품). 데몬이 에이전트가 마친 할 일을
     *   규칙으로 먼저 닫고 남은 할 일만 AI 가 판정한다. 진행 표시·끝 알림·다시 읽기는 그대로.
     * 변경 이유: 마친 일은 규칙으로 닫으니 고를 것이 없다 (사용자 결정 2026-12-09). 웹과 같은 동작.
     * 영향 범위: 할 일·보고함 머리의 자동정리 버튼. */
    func runTidy() {
        guard !autopilotRunning else { return }
        autopilotRunning = true
        Task {
            let bridge = XitaBridge()
            let started = await Task.detached(operation: { Result { try bridge.tidyTasks() } }).value
            if case let .failure(e) = started {
                lastError = "할 일 정리를 시작하지 못했습니다 — \(Self.deskMessage(e))"
                autopilotRunning = false
                return
            }
            await watchAutopilotEnd()
            notice = Notice(text: "할 일 정리를 마쳤습니다 — 옮긴 기록은 보고함 '지난 것'에서 되돌릴 수 있습니다", target: .advice)
        }
    }

    /// 정리·자가 관리가 끝날 때까지 10초마다 보고, 끝나면 보고함·목록·현황을 다시 읽는다
    private func watchAutopilotEnd() async {
        let bridge = XitaBridge()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            if case let .success(l) = await Task.detached(operation: { Result { try bridge.autopilot() } }).value, l.running != true {
                autopilotLog = l
                break
            }
        }
        autopilotRunning = false
        await reloadDesk()
        await reloadItems()
        loadPortfolio()
    }
}

/// ASCII alphanumeric 전용 slug — 서버 TS slugify / Rust 파일 sanitize 와 동일 규칙
/// (한글 유지 & '.' 허용으로 교차-도구 id 가 발산하던 버그 수정).
func slug(_ s: String) -> String {
    let allowed = s.lowercased().map { ch -> Character in
        (ch.isASCII && (ch.isLetter || ch.isNumber)) ? ch : "-"
    }
    let collapsed = String(allowed).split(separator: "-").joined(separator: "-")
    return collapsed.isEmpty ? "item-\(Int(Date().timeIntervalSince1970).toHexString)" : collapsed
}

private extension Int {
    var toHexString: String { String(self, radix: 36) }
}