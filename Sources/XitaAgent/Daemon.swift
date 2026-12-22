import Foundation

/// xitad HTTP API 클라이언트. 같은 맥의 데몬에 `$XITA_HOME/daemon.token` 으로 붙는다.
public struct Daemon: Sendable {
    public var base: URL
    public var token: String

    public init(base: URL, token: String) {
        self.base = base
        self.token = token
    }

    public static let defaultURL = URL(string: "http://127.0.0.1:4317")!

    /// `XITA_HOME` 이 없으면 `~/.xita` (데몬·CLI 와 같은 규칙)
    public static func home() -> URL {
        if let h = ProcessInfo.processInfo.environment["XITA_HOME"], !h.isEmpty {
            return URL(fileURLWithPath: (h as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".xita")
    }

    public static func readToken(home: URL = home()) -> String? {
        let url = home.appendingPathComponent("daemon.token")
        guard let t = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public enum Failure: LocalizedError {
        case http(Int, String)
        case decode(String)

        public var errorDescription: String? {
            switch self {
            case let .http(code, msg): return "HTTP \(code): \(msg)"
            case let .decode(msg): return msg
            }
        }
    }

    private func request(_ path: String, method: String = "GET", body: Encodable? = nil) throws -> URLRequest {
        var req = URLRequest(url: URL(string: path, relativeTo: base)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        }
        return req
    }

    /// 정적 자산 원문 (JSON 이 아닌 것 — 다이어그램 라이브러리 등)
    public func assetText(_ path: String) async throws -> String {
        let (data, resp) = try await URLSession.shared.data(for: try request(path))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Failure.http(code, "asset \(path)") }
        return String(decoding: data, as: UTF8.self)
    }

    private func send<T: Decodable>(_ req: URLRequest, as: T.Type) async throws -> T {
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                ?? String(decoding: data, as: UTF8.self)
            throw Failure.http(code, msg)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw Failure.decode("\(req.url?.path ?? ""): \(error)")
        }
    }

    public func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try await send(request(path), as: type)
    }

    public func post<T: Decodable>(_ path: String, _ body: Encodable? = nil, as type: T.Type) async throws -> T {
        try await send(request(path, method: "POST", body: body ?? [String: String]()), as: type)
    }

    /// 앱이 끝나는 중이라 async 를 기다릴 수 없을 때 쓰는 세션 close (최대 1초, 실패 무시)
    public func closeBlocking(session: String) {
        guard var req = try? request("/v1/sessions/\(session)/close", method: "POST", body: [String: String]()) else { return }
        req.timeoutInterval = 1
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 1.5)
    }

    public func health() async -> Bool {
        var req = URLRequest(url: URL(string: "/health", relativeTo: base)!)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    private struct TurnBody: Encodable {
        let input: String
        let images: [ImagePart]
        /// 이 화면 id (지켜보기 스트림에서 자기 턴을 거른다)
        let origin: String?
    }

    /// 턴 하나를 SSE 로 받는다. 이벤트마다 `(이름, data JSON)`.
    public func turn(
        session: String, input: String, images: [ImagePart] = [], origin: String? = nil
    ) -> AsyncThrowingStream<SSE.Event, Error> {
        stream {
            try request(
                "/v1/sessions/\(session)/turn", method: "POST",
                body: TurnBody(input: input, images: images, origin: origin))
        }
    }

    /* 대기열은 데몬이 가진다 (새, 2026-12-21)
     * 변경 전 정책: 응답 중에 보낸 말은 화면 메모리에 쌓아 두고 턴이 끝날 때 보냈다 — 창이 닫히거나 숨으면 대기열이 실행되지 않았다.
     * 변경 후 정책: `POST /turn` 이 바쁠 때 202 로 대기열에 넣고, 턴이 끝나면 데몬이 순서대로 돌린다. 상태는 `queue` 지켜보기 이벤트로 온다.
     *   `POST /queue` {action: continue|clear|remove, id?} 로 멈춤을 풀거나 비우거나 한 말을 뺀다.
     * 변경 이유: 화면이 숨어도 작업이 끝나면 다음 메시지가 자동으로 실행되게 (소유자 2026-12-21).
     * 영향 범위: 데몬 호출 두 개. 턴 스트림·지켜보기는 그대로. */
    public struct QueueItem: Decodable {
        public let id: Int
        public let input: String
        public let images: Int?
    }

    /// 데몬 대기열 상태 — `POST /turn` 이 바쁠 때 돌려주는 `202 {queued, position}` 과 `POST /queue` 의 결과 `{queue, held}`
    public struct QueueState: Decodable {
        public let queued: Bool?
        public let position: Int?
        public let queue: [QueueItem]?
        public let held: Bool?
    }

    /* 대기열에 넣기 (변경, 2026-12-22)
     * 변경 전 정책: 보내는 사이 앞 턴이 끝나 요청이 바로 돌면(200 스트림) 턴이 끝날 때까지 기다린 뒤 해석 실패로 보고 글을 칸에 되돌렸다.
     *   이미 돈 말이라 다시 보내면 두 번 돌았고, 화면 id 를 실어 보내 지켜보기에서도 걸러져 보이지 않았다.
     * 변경 후 정책: 응답 머리만 보고 정한다 — 202 면 대기열 상태를, 200 이면 `queued: false`(바로 돌았다)를 돌려주고 스트림은 놓는다.
     *   화면 id 를 싣지 않아 그 턴은 지켜보기로 그려진다. 턴은 데몬이 계속 돌린다.
     * 변경 이유: 대기열에 넣어 보낸 말이 화면에 안 보임 (사용자 2026-12-22).
     * 영향 범위: 응답 중에 보낸 말. 거절(409 등)은 전처럼 `Failure.http`. */
    public func enqueueTurn(session: String, input: String, images: [ImagePart] = []) async throws -> QueueState {
        let req = try request("/v1/sessions/\(session)/turn", method: "POST", body: TurnBody(input: input, images: images, origin: nil))
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 {
            bytes.task.cancel()
            return QueueState(queued: false, position: nil, queue: nil, held: nil)
        }
        var data = Data()
        for try await b in bytes { data.append(b) }
        guard code == 202 else {
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? String(decoding: data, as: UTF8.self)
            throw Failure.http(code, msg)
        }
        do { return try JSONDecoder().decode(QueueState.self, from: data) } catch { throw Failure.decode("\(req.url?.path ?? ""): \(error)") }
    }

    /// 대기열 조작 — continue (멈춤 풀기) · clear (모두 비우기) · remove (하나 빼기, `id`)
    public func queueAction(session: String, _ action: String, id: Int? = nil) async throws -> QueueState {
        struct Body: Encodable { let action: String; let id: Int? }
        return try await post("/v1/sessions/\(session)/queue", Body(action: action, id: id), as: QueueState.self)
    }

    /// 같은 세션의 턴을 지켜본다 (다른 화면이 보낸 턴도). 이벤트 data 에 `origin` 이 붙는다.
    public func watch(session: String) -> AsyncThrowingStream<SSE.Event, Error> {
        stream { try request("/v1/sessions/\(session)/events") }
    }

    private func stream(_ make: @escaping () throws -> URLRequest) -> AsyncThrowingStream<SSE.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try make()
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else {
                        var data = Data()
                        for try await b in bytes { data.append(b) }
                        let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
                            ?? String(decoding: data, as: UTF8.self)
                        throw Failure.http(code, msg)
                    }
                    var parser = SSE.Parser()
                    for try await line in bytes.lines {
                        if let e = parser.feed(line) { continuation.yield(e) }
                        // 다음 event: 를 기다리지 않고 낸다 (도구 실행 전 마지막 이벤트가 끝날 때까지 안 보이지 않게)
                        if let e = parser.ready() { continuation.yield(e) }
                    }
                    // bytes.lines 는 빈 줄을 건너뛰므로 남은 이벤트를 마저 낸다
                    if let e = parser.flush() { continuation.yield(e) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// text/event-stream 파서. `URLSession.bytes.lines` 가 빈 줄을 주지 않아서 `event:` 가 새로 오면 앞 이벤트를 끝낸다.
public enum SSE {
    public struct Event: Equatable, Sendable {
        public var name: String
        public var data: String

        public init(name: String, data: String) {
            self.name = name
            self.data = data
        }
    }

    public struct Parser {
        public init() {}

        private var name: String?
        private var data: [String] = []

        /// 한 줄을 넣고, 이벤트 하나가 끝났으면 돌려준다
        public mutating func feed(_ line: String) -> Event? {
            if line.isEmpty { return flush() }
            if line.hasPrefix(":") { return nil }
            let (field, value) = split(line)
            switch field {
            case "event":
                let done = data.isEmpty ? nil : flush()
                name = value
                return done
            case "data":
                data.append(value)
                return nil
            default:
                return nil
            }
        }

        /* 변경 전 정책: 이벤트는 빈 줄이나 다음 `event:` 가 와야 끝났다. `bytes.lines` 가 빈 줄을 주지 않아
         *   마지막 이벤트(예: 오래 도는 도구 호출 `tool/call`)는 다음 이벤트가 올 때까지 화면에 안 나왔다.
         * 변경 후 정책: 모인 data 가 온전한 JSON 이면 바로 끝낸다. JSON 이 아니면 전처럼 기다린다.
         * 변경 이유: 데스크탑 채팅이 실시간으로 안 보였다 (소유자 2026-11-03). xitad 는 data 를 한 줄 JSON 으로 보낸다.
         * 영향 범위: 턴·지켜보기 스트림. 여러 줄 data 는 줄마다 JSON 이 되지 않아 전과 같다. */
        public mutating func ready() -> Event? {
            guard !data.isEmpty, let d = data.joined(separator: "\n").data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])) is [String: Any]
            else { return nil }
            return flush()
        }

        public mutating func flush() -> Event? {
            defer { name = nil; data = [] }
            guard !data.isEmpty else { return nil }
            return Event(name: name ?? "message", data: data.joined(separator: "\n"))
        }

        private func split(_ line: String) -> (String, String) {
            guard let i = line.firstIndex(of: ":") else { return (line, "") }
            var v = line[line.index(after: i)...]
            if v.hasPrefix(" ") { v = v.dropFirst() }
            return (String(line[..<i]), String(v))
        }
    }
}

/// `Encodable` 존재 타입을 JSONEncoder 에 넘기기 위한 상자
private struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
