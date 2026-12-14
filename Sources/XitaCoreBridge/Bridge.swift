import Foundation

/// 관리 화면 ↔ xitad 브리지.
///
/// 옛 앱은 같은 이름의 API 로 Rust core(FFI)를 직접 불렀다. 지금은 같은 연산을 xitad 의 `/v1/ws/*` 로 부른다.
/// 응답 JSON 은 옛 FFI 와 같다(`{ok:true,…}` 또는 `{ok:false, code, message, recoverable}`).
/// `path:` 인자는 옛 호출부를 그대로 두려고 남겼고 쓰지 않는다. workspace 는 데몬이 정한다.
///
/// 호출은 동기다. 옛 FFI 도 메인 스레드에서 파일을 바로 읽었고, 같은 맥의 데몬이라 지연이 비슷하다.
public enum XitaBridgeError: Error, CustomStringConvertible {
    case rust(code: String?, message: String)
    case invalidResponse
    case daemon(String)

    public var description: String {
        switch self {
        case .rust(let code, let message):
            return "xita-core error [\(code ?? "-")]: \(message)"
        case .invalidResponse:
            return "xita-core: invalid bridge response"
        case .daemon(let message):
            return "xitad: \(message)"
        }
    }
}

public final class XitaBridge: @unchecked Sendable {
    /// 앱이 데몬에 붙을 때 정한다 (`Daemon` 과 같은 주소·토큰)
    nonisolated(unsafe) public static var base = URL(string: "http://127.0.0.1:4317")!
    nonisolated(unsafe) public static var token: String?

    public init() {}

    private static func escape(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// 데몬 호출 하나: 응답 JSON 을 [String: Any] 로 풀고 `ok:false` 면 던진다
    @discardableResult
    func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Any? = nil, timeout: TimeInterval = 15) throws -> [String: Any] {
        guard var comps = URLComponents(url: Self.base.appendingPathComponent(""), resolvingAgainstBaseURL: true) else {
            throw XitaBridgeError.invalidResponse
        }
        comps.percentEncodedPath = path
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw XitaBridgeError.invalidResponse }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let token = Self.token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        // URLSession 완료 콜백은 자기 큐에서 돈다. 메인 스레드에서 기다려도 막히지 않는다
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: (Data?, URLResponse?, Error?)
        URLSession.shared.dataTask(with: req) { d, r, e in
            result = (d, r, e)
            done.signal()
        }.resume()
        done.wait()
        if let e = result.2 { throw XitaBridgeError.daemon(e.localizedDescription) }
        let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        let data = result.0 ?? Data()
        guard (200..<300).contains(code) else {
            throw XitaBridgeError.daemon("HTTP \(code) \(String(decoding: data, as: UTF8.self))")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw XitaBridgeError.invalidResponse
        }
        if let ok = obj["ok"] as? Bool, !ok {
            throw XitaBridgeError.rust(code: obj["code"] as? String, message: obj["message"] as? String ?? "")
        }
        return obj
    }

    // ---- public API ------------------------------------------------------

    /// 데몬이 쓰는 workspace 경로 (`{ok, root}`)
    public func openWorkspace(path: String = "") throws -> [String: Any] {
        try call("GET", "/v1/ws")
    }

    public func workspaceRoot() -> String? {
        (try? openWorkspace())?["root"] as? String
    }

    public func applyOperation(
        path: String,
        opId: String,
        deviceId: String,
        target: String,
        targetId: String,
        baseRevision: UInt64,
        kind: String,
        fieldKey: String,
        fieldValue: String
    ) throws -> [String: Any] {
        try applyOperationMulti(
            path: path, opId: opId, deviceId: deviceId, target: target, targetId: targetId,
            baseRevision: baseRevision, kind: kind, fields: [Field(fieldKey, fieldValue)]
        )
    }

    public func pull(path: String, cursor: UInt64) throws -> [String: Any] {
        try call("GET", "/v1/ws/pull", query: [URLQueryItem(name: "cursor", value: String(cursor))])
    }

    /// 데몬 상태: `{"ok":true,"release":"0.2.0-beta.29", ...}` — 설정 화면의 버전 표시에 쓴다
    public func daemonHealth() throws -> [String: Any] {
        try call("GET", "/health", timeout: 5)
    }
}

// MARK: - multi-field / handoff / agents / git

public extension XitaBridge {
    struct Field {
        public let key: String
        public let value: String
        public init(_ key: String, _ value: String) {
            self.key = key
            self.value = value
        }
    }

    /// 필드는 [키, 값] 목록으로 보낸다 (옛 TSV 와 달리 값의 줄바꿈·탭이 그대로 간다)
    @discardableResult
    func applyOperationMulti(
        path: String, opId: String, deviceId: String, target: String, targetId: String,
        baseRevision: UInt64, kind: String, fields: [Field]
    ) throws -> [String: Any] {
        try call("POST", "/v1/ws/op", body: [
            "op_id": opId, "device_id": deviceId, "target": target, "target_id": targetId,
            "base_revision": baseRevision, "kind": kind,
            "fields": fields.map { [$0.key, $0.value] },
        ])
    }

    /// canonical Agent Handoff(markdown)
    func buildHandoff(path: String, product: String, change: String) throws -> String {
        let out = try call("GET", "/v1/ws/handoff/\(Self.escape(product))/\(Self.escape(change))")
        return out["markdown"] as? String ?? ""
    }

    func detectAgents() throws -> [String] {
        let out = try call("GET", "/v1/ws/agents")
        return out["agents"] as? [String] ?? []
    }

    struct GitInfo {
        public let isRepo: Bool
        public let branch: String?
        public let remote: String?
        public let head: String?
    }

    func gitInspect(dir: String) throws -> GitInfo {
        let out = try call("GET", "/v1/ws/git", query: [URLQueryItem(name: "dir", value: dir)])
        return GitInfo(
            isRepo: out["is_repo"] as? Bool ?? false,
            branch: out["branch"] as? String,
            remote: out["remote"] as? String,
            head: out["head"] as? String
        )
    }
}

// MARK: - conflicts / doc detail / transitions / body

public extension XitaBridge {
    struct DocDetail {
        public let fields: [String: String]
        public let body: String
    }

    func conflicts(path: String) throws -> [[String: Any]] {
        let out = try call("GET", "/v1/ws/conflicts")
        return out["conflicts"] as? [[String: Any]] ?? []
    }

    func getDoc(path: String, target: String, id: String) throws -> DocDetail {
        let out = try call("GET", "/v1/ws/doc/\(Self.escape(target))/\(Self.escape(id))")
        return DocDetail(fields: out["fields"] as? [String: String] ?? [:], body: out["body"] as? String ?? "")
    }

    func validTransitions(from status: String) -> [String] {
        guard let out = try? call("GET", "/v1/ws/transitions/\(Self.escape(status))") else { return [] }
        return out["transitions"] as? [String] ?? []
    }

    @discardableResult
    func setBody(path: String, target: String, id: String, body: String) throws -> [String: Any] {
        try call("PUT", "/v1/ws/doc/\(Self.escape(target))/\(Self.escape(id))/body", body: ["body": body])
    }

    @discardableResult
    func deleteDoc(path: String, target: String, id: String) throws -> [String: Any] {
        try applyOperationMulti(
            path: path, opId: "del-\(UUID().uuidString)", deviceId: "xita-macos",
            target: target, targetId: id, baseRevision: 0, kind: "delete", fields: []
        )
    }
}

// MARK: - readiness / ship template

public extension XitaBridge {
    struct ReadinessSummary {
        public let overall: Int
        public let blockers: [String]
    }

    @discardableResult
    func applyShipTemplate(path: String, product: String, productType: String = "MOBILE_SAAS") throws -> Int {
        let out = try call("POST", "/v1/ws/ship-template/\(Self.escape(product))", body: ["product_type": productType])
        return out["groups"] as? Int ?? 0
    }

    @discardableResult
    func patchReadiness(path: String, product: String, kind: String, item: String, status: String, progress: UInt64) throws -> Bool {
        let out = try call("POST", "/v1/ws/readiness/\(Self.escape(product))", body: [
            "kind": kind, "item": item, "status": status, "progress": progress,
        ])
        return out["changed"] as? Bool ?? false
    }

    func readiness(path: String, product: String) throws -> ReadinessSummary {
        let out = try call("GET", "/v1/ws/readiness/\(Self.escape(product))")
        return ReadinessSummary(
            overall: out["overall"] as? Int ?? 0,
            blockers: out["blockers"] as? [String] ?? []
        )
    }
}

public extension XitaBridge {
    @discardableResult
    func approveChange(path: String, changeId: String) throws -> [String: Any] {
        try call("POST", "/v1/ws/changes/\(Self.escape(changeId))/approve")
    }

    /// 에이전트 승인 요청(정책표)에 답한다. 승인하면 데몬이 바로 실행하고 결과를 돌려준다 (`approval.status`·`result`)
    @discardableResult
    func decideApproval(id: String, approve: Bool, note: String? = nil) throws -> [String: Any] {
        var body: [String: Any] = ["decision": approve ? "approve" : "reject"]
        if let note { body["note"] = note }
        let out = try call("POST", "/v1/approvals/\(Self.escape(id))", body: body, timeout: 60)
        if out["ok"] as? Bool == false {
            throw XitaBridgeError.daemon(out["message"] as? String ?? "승인 요청을 처리하지 못했습니다")
        }
        return out
    }
}

public extension XitaBridge {
    struct TemplateGroup {
        public let kind: String
        public let items: [String]
    }

    static func shipTemplatePreview(type: String) -> [TemplateGroup] {
        guard let out = try? XitaBridge().call("GET", "/v1/ws/ship-template", query: [URLQueryItem(name: "type", value: type)]) else {
            return []
        }
        let groups = out["groups"] as? [[String: Any]] ?? []
        return groups.map { g in
            TemplateGroup(kind: g["kind"] as? String ?? "", items: g["items"] as? [String] ?? [])
        }
    }
}

// MARK: - workspace 메타 (옛 앱은 파일을 직접 읽었다)

public extension XitaBridge {
    /// `.xita/settings.json`
    func settings() -> [String: Any] {
        (try? call("GET", "/v1/ws/settings"))?["settings"] as? [String: Any] ?? [:]
    }

    func saveSettings(_ value: [String: Any]) throws {
        try call("PUT", "/v1/ws/settings", body: value)
    }

    /// `.xita/handoffs/*.md` 이름 (최근 것 먼저)
    func handoffFiles() -> [String] {
        (try? call("GET", "/v1/ws/handoffs"))?["files"] as? [String] ?? []
    }

    /// `.xita/events.jsonl` (최근 것 먼저). product 를 주면 그 제품 기록만
    func events(limit: Int, product: String? = nil) -> [[String: Any]] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let product, !product.isEmpty { query.append(URLQueryItem(name: "product", value: product)) }
        return (try? call("GET", "/v1/events", query: query))?["events"] as? [[String: Any]] ?? []
    }
}

// 기억 보기·편집 클라이언트 제거 (2026-11-20) — 앱·웹은 제품 관리 전용, 기억은 CLI 에이전트가 자율 관리한다.
// /v1/memory API 자체는 데몬에 그대로 있고 에이전트 도구(memory_write/memory_read)가 쓴다.

// MARK: - 에이전트 세션 (xitad `/v1/sessions?dir=`)

public struct AgentSessionRow: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let cwd: String
    public let updatedAt: Date?
    public let empty: Bool
    /// 지금 턴이 도는 중 (데몬이 알려준다. 옛 데몬은 주지 않아 nil)
    public let busy: Bool?
    /* 답을 기다리는 카드 (새, 2026-11-19, C8+D2)
     * 변경 전 정책: 행에는 busy 뿐이라 질문·승인을 기다리는 대화인지 알 수 없었다.
     * 변경 후 정책: 데몬이 준 waiting(열린 카드 수)·waiting_kind(question·approval)를 담는다.
     * 변경 이유: 목록에서 사람이 답해야 하는 대화를 찾게 (소유자 지시 2026-11-19).
     * 영향 범위: 필드 2개 추가. 옛 데몬은 주지 않아 0·nil 이며 그때 동작은 지금과 같다. */
    /// 답을 기다리는 카드 수 (질문·승인)
    public let waiting: Int
    /// 첫 대기 카드 종류 — `question` · `approval`
    public let waitingKind: String?

    public init(
        id: String, title: String, cwd: String, updatedAt: Date?, empty: Bool, busy: Bool? = nil,
        waiting: Int = 0, waitingKind: String? = nil
    ) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.updatedAt = updatedAt
        self.empty = empty
        self.busy = busy
        self.waiting = waiting
        self.waitingKind = waitingKind
    }
}

public extension XitaBridge {
    /// 이 폴더(또는 그 아래)에서 시작한 세션, 최근 것 먼저 (빈 세션 제외)
    func sessions(in dir: String) -> [AgentSessionRow] {
        rows(query: [URLQueryItem(name: "dir", value: dir)])
    }

    /* 전체 활성 세션 (새)
     * 변경 전 정책: 세션 목록은 `?dir=` 로 특정 폴더 것만 구할 수 있었다.
     * 변경 후 정책: 폴더 걸러냄 없이 최근 50개를 그대로 돌려준다 (빈 세션 표시 포함). 사이드바 에이전트 섹션이
     *   최근 수정 시각으로 활동 중 에이전트를 가려낸다.
     * 변경 이유: 활동 중인 에이전트를 한눈에 보는 사이드바 섹션 (소유자 2026-11-12).
     * 영향 범위: 읽기 전용. `sessions(in:)` 동작은 그대로. */
    func allSessions() -> [AgentSessionRow] {
        rows(query: [])
    }

    private func rows(query: [URLQueryItem]) -> [AgentSessionRow] {
        let obj = try? call("GET", "/v1/sessions", query: query)
        return (obj?["sessions"] as? [[String: Any]] ?? []).map {
            AgentSessionRow(
                id: $0["id"] as? String ?? "",
                title: $0["title"] as? String ?? "",
                cwd: $0["cwd"] as? String ?? "",
                updatedAt: ($0["updated_at"] as? Double).map { Date(timeIntervalSince1970: $0) },
                empty: ($0["empty"] as? Bool) ?? true,
                busy: $0["busy"] as? Bool,
                waiting: ($0["waiting"] as? Int) ?? 0,
                waitingKind: $0["waiting_kind"] as? String
            )
        }
    }
}

// MARK: - xita 웹 이름·아이콘 (xitad `/v1/web/brand`)

/// `GET /v1/web/brand` — 브라우저 탭·사이드바·홈 화면에 보이는 xita 웹 이름과 아이콘 (이 앱의 Dock 아이콘·창 제목과는 별개)
public struct WebBrand: Codable, Sendable, Equatable {
    /// 적지 않았으면 데몬이 'Xita' 로 채워 준다
    public var title: String
    public var icon: Icon

    public struct Icon: Codable, Sendable, Equatable {
        /// `default` · `image` · `text`
        public var kind: String
        /// `text` 일 때 글자·배경색 `#RRGGBB`
        public var text: String?
        public var color: String?
        /// 아이콘이 바뀔 때마다 커진다 (`/app/icon?v=`)
        public var version: Int?

        public init(kind: String, text: String? = nil, color: String? = nil, version: Int? = nil) {
            self.kind = kind
            self.text = text
            self.color = color
            self.version = version
        }
    }

    public init(title: String = "Xita", icon: Icon = Icon(kind: "default")) {
        self.title = title
        self.icon = icon
    }
}

/// 바꿀 아이콘. `png` 는 화면이 그린 512px PNG (없으면 데몬이 SVG·원본을 그대로 쓴다)
public enum WebBrandIconChange: Sendable {
    case keep
    case standard
    case image(mime: String, data: Data, png: Data?)
    case text(String, color: String, png: Data?)
}

public extension XitaBridge {
    /// 데몬 응답(JSON 객체) → `WebBrand`. 옛 데몬처럼 모양이 다르면 던진다
    static func decodeWebBrand(_ obj: [String: Any]) throws -> WebBrand {
        let data = try JSONSerialization.data(withJSONObject: obj)
        do {
            return try JSONDecoder().decode(WebBrand.self, from: data)
        } catch {
            throw XitaBridgeError.daemon("응답 형식이 다릅니다 (/v1/web/brand): \(error)")
        }
    }

    func webBrand() throws -> WebBrand {
        try Self.decodeWebBrand(call("GET", "/v1/web/brand"))
    }

    /* xita 웹 이름·아이콘 저장 (새)
     * 변경 전 정책: xita 웹 이름·아이콘을 바꾸는 길이 없었다.
     * 변경 후 정책: 데몬 `PUT /v1/web/brand` 로 이름(nil·빈 글자 = 기본 'Xita')과 아이콘을 보낸다. `.keep` 이면 아이콘은 그대로.
     *   이미지·PNG 는 base64 로 싣는다 (원본 1MB, 형식 검사는 데몬이 한다). xita 웹 설정 화면과 같은 API 다.
     * 변경 이유: 앱 설정에서도 xita 웹 이름·아이콘을 바꾸게 (소유자 2026-11-13, 웹·앱 동시 반영).
     * 영향 범위: 데몬 settings.toml `[web_brand]`·`$XITA_HOME/web-icon*`. 이 앱의 Dock 아이콘·창 제목은 그대로. */
    @discardableResult
    func setWebBrand(title: String?, icon: WebBrandIconChange = .keep) throws -> WebBrand {
        var body: [String: Any] = ["title": title.map { $0 as Any } ?? NSNull()]
        switch icon {
        case .keep:
            break
        case .standard:
            body["icon"] = ["kind": "default"]
        case let .image(mime, data, png):
            var i: [String: Any] = ["kind": "image", "mime": mime, "data": data.base64EncodedString()]
            if let png { i["png"] = png.base64EncodedString() }
            body["icon"] = i
        case let .text(text, color, png):
            var i: [String: Any] = ["kind": "text", "text": text, "color": color]
            if let png { i["png"] = png.base64EncodedString() }
            body["icon"] = i
        }
        return try Self.decodeWebBrand(call("PUT", "/v1/web/brand", body: body, timeout: 30))
    }
}

// MARK: - 활동·검색 (xitad `/v1/portfolio/search`·`changelog`·`sync`, `/v1/deploy/jobs`)

/// 전체 검색 결과 한 건 (제목·본문에서 찾은 것 — `/v1/portfolio/search`)
public struct SearchHit: Hashable, Sendable {
    public let kind: String
    public let id: String
    public let name: String
    /// 붙은 제품 id (없는 문서·메모는 nil)
    public let product: String?
    /// 포트폴리오 전체 문서(docs) — 앱에서는 문서 화면으로 간다
    public let portfolio: Bool
    public let snippet: String
    /// 목록 식별자 — 종류가 달라 id 가 같은 것끼리 겹치지 않게
    public var hitId: String { "\(kind)/\(id)" }

    public init(kind: String, id: String, name: String, product: String?, portfolio: Bool, snippet: String) {
        self.kind = kind
        self.id = id
        self.name = name
        self.product = product
        self.portfolio = portfolio
        self.snippet = snippet
    }
}

/// 저장소 커밋 한 줄 (`/v1/portfolio/changelog`)
public struct ChangelogEntry: Hashable, Sendable {
    public let product: String
    public let app: String
    public let hash: String
    /// "YYYY-MM-DD HH:MM"
    public let when: String
    /// "YYYY-MM-DD" — 날짜 묶음 키
    public let date: String
    public let author: String
    public let title: String
    public var rowId: String { "\(product)/\(hash)" }

    public init(product: String, app: String, hash: String, when: String, date: String, author: String, title: String) {
        self.product = product
        self.app = app
        self.hash = hash
        self.when = when
        self.date = date
        self.author = author
        self.title = title
    }
}

/// 데몬 작업표 한 건 (배포·등록정보·전체 동기화가 같은 형태 — `/v1/deploy/jobs/{id}`)
public struct DeployJob: Hashable, Sendable {
    public let id: String
    public let product: String
    public let track: String
    public let status: String
    public let log: [String]
    public var running: Bool { status == "running" }

    public init(id: String, product: String, track: String, status: String, log: [String]) {
        self.id = id
        self.product = product
        self.track = track
        self.status = status
        self.log = log
    }

    /// 데몬 작업표 JSON → 구조체 (필드가 빠져도 깨지지 않는다)
    public static func parse(_ obj: [String: Any]) -> DeployJob {
        DeployJob(
            id: obj["id"] as? String ?? "",
            product: obj["product"] as? String ?? "",
            track: obj["track"] as? String ?? "",
            status: obj["status"] as? String ?? "",
            log: obj["log"] as? [String] ?? []
        )
    }
}

public extension XitaBridge {
    /// 전체 검색 — 제품·할 일·결정·문서·메모 등 제목+본문에서 찾는다 (데몬이 처음 50건까지)
    func portfolioSearch(_ q: String) throws -> [SearchHit] {
        let out = try call("GET", "/v1/portfolio/search", query: [URLQueryItem(name: "q", value: q)], timeout: 30)
        return (out["hits"] as? [[String: Any]] ?? []).map {
            SearchHit(
                kind: $0["kind"] as? String ?? "",
                id: $0["id"] as? String ?? "",
                name: $0["name"] as? String ?? "",
                product: $0["product"] as? String,
                portfolio: ($0["portfolio"] as? Bool) == true,
                snippet: $0["snippet"] as? String ?? ""
            )
        }
    }

    /// 저장소 변경내역 — 제품 저장소마다 최근 커밋을 시각 역순으로 (합쳐서 최근 300개). 마지막 전체 동기화 작업이 함께 온다
    func portfolioChangelog(product: String?) throws -> (entries: [ChangelogEntry], syncJob: DeployJob?) {
        var query: [URLQueryItem] = []
        if let product, !product.isEmpty { query.append(URLQueryItem(name: "product", value: product)) }
        let out = try call("GET", "/v1/portfolio/changelog", query: query, timeout: 30)
        let entries = (out["entries"] as? [[String: Any]] ?? []).map {
            let when = $0["when"] as? String ?? ""
            return ChangelogEntry(
                product: $0["product"] as? String ?? "",
                app: $0["app"] as? String ?? "",
                hash: $0["hash"] as? String ?? "",
                when: when,
                date: $0["date"] as? String ?? String(when.prefix(10)),
                author: $0["author"] as? String ?? "",
                title: $0["title"] as? String ?? ""
            )
        }
        return (entries, (out["sync_job"] as? [String: Any]).map(DeployJob.parse))
    }

    /// 전체 동기화 시작 — 저장소마다 `git pull --ff-only` 뒤 스토어 수집. 작업 id 를 돌려주고 진행은 `deployJob(id:)` 로 본다
    @discardableResult
    func startPortfolioSync() throws -> String {
        let out = try call("POST", "/v1/portfolio/sync", timeout: 30)
        guard out["ok"] as? Bool != false else {
            throw XitaBridgeError.daemon(out["message"] as? String ?? "전체 동기화를 시작하지 못했습니다")
        }
        return out["job"] as? String ?? ""
    }

    /// 작업표 한 건 (없거나 지워졌으면 nil)
    func deployJob(id: String) -> DeployJob? {
        (try? call("GET", "/v1/deploy/jobs/\(Self.escape(id))"))?["job"].flatMap { $0 as? [String: Any] }.map(DeployJob.parse)
    }
}
