import Foundation
import XCTest
@testable import XitaAgent

/* 데몬 재시작·연결 끊김에서 대화를 잃지 않기 (2026-12-05)
 * 가짜 xitad(URLProtocol, SSE 를 조각으로 흘린다)에 붙여 네 경우를 확인한다:
 *   S1 내 턴 스트림이 끊겨도 오류로 끝내지 않고, 데몬에서 도는 내 턴을 지켜보기로 이어 받는다(다시 보낸 카드·끝·/view).
 *   S2 지켜보기가 끊겼다 다시 붙으면 /view 로 대화를 다시 읽는다.
 *   S3 보내기가 다른 턴과 겹치면(409) 오류 줄 대신 보낸 말을 대기열에 두고 도는 턴에 붙었다가 끝나면 보낸다.
 *   S4 watch/lagged 를 받으면 '다시 맞추는 중' 으로 두고 /view 로 다시 읽는다.
 * 실제 ~/.xita·workspace 는 건드리지 않는다 (가짜 호스트만 쓴다). */
@MainActor
final class ChatReconnectTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FakeXitad.reset()
        URLProtocol.registerClass(FakeXitad.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(FakeXitad.self)
        FakeXitad.reset()
        super.tearDown()
    }

    private func session() -> ChatSession {
        let d = Daemon(base: URL(string: "http://fake.xitad")!, token: "t")
        return ChatSession { d }
    }

    private func until(_ what: String, timeout: Double = 6, _ ok: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !ok() {
            if Date() > end { return XCTFail("기다림 초과: \(what)") }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// SSE 이벤트 한 덩어리
    nonisolated static func sse(_ name: String, _ fields: [String: Any]) -> String {
        "event: \(name)\ndata: \(FakeXitad.json(fields))\n\n"
    }

    private func ev(_ name: String, _ fields: [String: Any]) -> SSE.Event {
        SSE.Event(name: name, data: FakeXitad.json(fields))
    }

    nonisolated static func summary(_ origin: String?) -> [String: Any] {
        var v: [String: Any] = ["reason": "Completed", "provider": "p", "model": "m", "steps": 1,
                                "context_used": 1, "context_window": 2]
        if let origin { v["origin"] = origin }
        return v
    }

    func testLostOwnTurnIsAdoptedFromWatch() async {
        let m = session()
        let me = m.origin
        FakeXitad.busy = true
        FakeXitad.view = [("user", "긴 작업"), ("assistant", "다 했습니다")]
        FakeXitad.onTurn = { p in
            // 조금 받다가 데몬이 죽은 것처럼 연결이 끊긴다
            p.open()
            p.push(Self.sse("text", ["text": "하는 중"]))
            p.fail()
        }
        FakeXitad.onEvents = { p, n in
            p.open()
            guard n >= 2 else { return } // 처음 붙은 지켜보기는 조용히 둔다
            // 다시 붙으면 도는 턴의 시작과 기다리는 카드를 다시 보낸다 (내 origin 이 실려 있다)
            p.push(Self.sse("watch/turn", ["origin": me, "input": "긴 작업"]))
            p.push(Self.sse("approval/request", ["origin": me, "id": "a1", "name": "shell", "summary": "$ ls", "replay": true]))
        }
        m.sessionID = "s"
        m.send("긴 작업")
        await until("이어 받은 턴의 확인 카드") { !m.approvals.isEmpty }
        XCTAssertTrue(m.busy, "이어 받은 턴은 응답 중")
        XCTAssertTrue(m.watching)
        XCTAssertTrue(m.resyncing, "끝날 때까지 다시 맞추는 중")
        XCTAssertEqual(m.approvals.map(\.id), ["a1"])
        XCTAssertFalse(m.items.contains { $0.kind == .error }, "끊김은 오류 줄로 남기지 않는다: \(m.items.map(\.text))")
        XCTAssertEqual(m.items.filter { $0.kind == .user }.map(\.text), ["긴 작업"], "내 말을 두 번 그리지 않는다")

        FakeXitad.busy = false
        FakeXitad.lastEvents?.push(Self.sse("summary", Self.summary(me)))
        await until("이어 받은 턴의 끝") { !m.busy && m.items.map(\.text) == ["긴 작업", "다 했습니다"] }
        XCTAssertFalse(m.resyncing)
        XCTAssertTrue(m.approvals.isEmpty)
        XCTAssertFalse(m.items.contains { $0.kind == .error })
        m.sessionID = nil
    }

    func testLostOwnTurnThatAlreadyEndedRereadsView() async {
        let m = session()
        FakeXitad.busy = false
        FakeXitad.view = [("user", "짧은 일"), ("assistant", "끝")]
        FakeXitad.onTurn = { p in
            p.open()
            p.finish() // 끝 이벤트 없이 닫힘
        }
        FakeXitad.onEvents = { p, _ in p.open() }
        m.sessionID = "s"
        m.send("짧은 일")
        await until("대화 다시 읽기") { !m.busy && m.items.map(\.text) == ["짧은 일", "끝"] }
        XCTAssertFalse(m.resyncing)
        XCTAssertFalse(m.items.contains { $0.kind == .error })
        m.sessionID = nil
    }

    /* 겹침(409)·대기열은 데몬이 가진다 (변경, 2026-12-21)
     * 변경 전 정책: 다른 화면의 턴과 겹치면 보낸 말을 화면 대기열에 두고, 그 턴이 끝나면 화면이 다시 보냈다(POST /turn 두 번째).
     * 변경 후 정책: 겹친 말은 바로 데몬 대기열에 넣는다(POST /turn → 202). 화면의 대기열은 `queue` 지켜보기 이벤트의 거울이고,
     *   그 턴이 끝나면 데몬이 그 말을 돌린다 — 화면은 지켜보기로 받아 그린다. 화면은 다시 보내지 않는다.
     * 변경 이유: 화면이 숨어도 대기열이 실행되게 (소유자 2026-12-21).
     * 영향 범위: 테스트만. */
    func testConflictGoesToTheDaemonQueueAndRunsThere() async {
        let m = session()
        FakeXitad.busy = true
        FakeXitad.view = [("user", "남의 말"), ("assistant", "남의 답")]
        var posts = 0
        FakeXitad.onTurn = { p in
            posts += 1
            if posts == 1 { return p.reply(409, FakeXitad.json(["error": "session busy"])) }
            p.reply(202, FakeXitad.json(["ok": true, "queued": true, "id": 1, "position": 1, "held": false]))
        }
        FakeXitad.onEvents = { p, n in
            p.open()
            guard n >= 2 else { return }
            p.push(Self.sse("watch/turn", ["origin": "other", "input": "남의 말"]))
            p.push(Self.sse("queue", ["queue": [["id": 1, "input": "내 말", "images": 0]], "held": false]))
        }
        m.sessionID = "s"
        m.send("내 말")
        await until("도는 턴에 붙고 데몬 대기열이 보인다") {
            m.items.contains { $0.kind == .user && $0.text == "남의 말" } && m.queued.map(\.input) == ["내 말"]
        }
        XCTAssertTrue(m.busy)
        XCTAssertEqual(posts, 2, "겹친 말은 데몬 대기열에 넣는다(409 뒤 202)")
        XCTAssertEqual(m.queued.first?.serverID, 1, "거울 항목은 데몬 대기열 번호를 가진다")
        XCTAssertFalse(m.items.contains { $0.kind == .user && $0.text == "내 말" }, "아직 보내지 않은 말은 대화에 없다")
        XCTAssertFalse(m.items.contains { $0.kind == .error }, "겹침은 오류 줄이 아니다")
        XCTAssertFalse(m.items.contains { $0.text.contains("409") }, "숫자 코드를 보이지 않는다")

        // 남의 턴이 끝나면 데몬이 대기열의 말을 돌린다 — 화면은 지켜보기로 그리고 카드에서 뺀다
        FakeXitad.lastEvents?.push(Self.sse("summary", Self.summary("other")))
        await until("남의 턴이 끝남") { !m.busy }
        FakeXitad.busy = true
        FakeXitad.lastEvents?.push(Self.sse("watch/turn", ["input": "내 말"]))
        FakeXitad.lastEvents?.push(Self.sse("queue", ["queue": [Any](), "held": false]))
        await until("데몬이 돌리는 내 말이 보인다") {
            m.busy && m.items.contains { $0.kind == .user && $0.text == "내 말" }
        }
        XCTAssertTrue(m.queued.isEmpty, "꺼내진 말은 대기열 카드에서 빠진다")
        FakeXitad.lastEvents?.push(Self.sse("summary", Self.summary(nil)))
        await until("내 턴이 끝남") { !m.busy }
        XCTAssertEqual(posts, 2, "화면은 대기열을 다시 보내지 않는다 — 데몬이 돌렸다")
        m.sessionID = nil
    }

    /// 대기열의 다음 턴이 내 턴 정리보다 먼저 시작해도 내 말과 답이 순서대로 보인다 (사용자 2026-12-22)
    func testQueuedTurnThatStartsBeforeMyTurnClosesIsShown() async {
        let m = session()
        let me = m.origin
        var mine: FakeXitad?
        FakeXitad.onEvents = { p, _ in p.open() }
        FakeXitad.onTurn = { p in
            if mine == nil { mine = p; p.open(); p.push(Self.sse("text", ["text": "첫 답"])); return }
            p.reply(202, FakeXitad.json(["ok": true, "queued": true, "id": 1, "position": 1, "held": false]))
        }
        m.sessionID = "s"
        m.send("첫째")
        await until("첫 턴 시작") { mine != nil && m.busy && FakeXitad.lastEvents != nil }
        m.enqueue("둘째")
        FakeXitad.lastEvents?.push(Self.sse("queue", ["queue": [["id": 1, "input": "둘째", "images": 0]], "held": false]))
        await until("대기열 카드") { m.queued.map(\.input) == ["둘째"] }
        // 데몬은 앞 턴이 끝나자마자 다음 말을 돌린다 — 내 스트림은 아직 닫히지 않았다
        FakeXitad.lastEvents?.push(Self.sse("queue", ["queue": [Any](), "held": false]))
        FakeXitad.lastEvents?.push(Self.sse("watch/turn", ["input": "둘째"]))
        FakeXitad.lastEvents?.push(Self.sse("text", ["text": "둘째 답"]))
        await until("카드가 빠짐") { m.queued.isEmpty }
        mine?.push(Self.sse("summary", Self.summary(me)))
        mine?.finish()
        await until("둘째 말과 답") { m.items.map(\.text) == ["첫째", "첫 답", "둘째", "둘째 답"] }
        XCTAssertTrue(m.busy && m.watching, "다음 턴이 도는 중")
        m.sessionID = nil
    }

    /// 대기열에 넣는 순간 앞 턴이 끝나 바로 돌면, 실패로 보고 입력창에 되돌리지 않는다 (다시 보내면 두 번 돈다)
    func testEnqueueThatRunsAtOnceIsNotPutBackInTheInput() async throws {
        FakeXitad.onTurn = { p in p.open(); p.push(Self.sse("text", ["text": "도는 중"])) }
        let d = Daemon(base: URL(string: "http://fake.xitad")!, token: "t")
        let r = try await d.enqueueTurn(session: "s", input: "둘째")
        XCTAssertEqual(r.queued, false, "턴이 끝나기를 기다리지 않고 '바로 돌았다'로 돌려준다")
    }

    /* 멈춘 대기열 (2026-12-21) — 취소·오류로 끝나면 데몬이 대기열을 멈추고 알린다. '계속'은 데몬에 맡긴다 */
    func testHeldQueueShowsNoticeAndContinueGoesToTheDaemon() async {
        let m = session()
        FakeXitad.queueCalls = 0
        m.sessionID = "s"
        m.setQueue(["queue": [["id": 7, "input": "다음 일", "images": 2]], "held": true])
        XCTAssertEqual(m.queued.map(\.input), ["다음 일"])
        XCTAssertEqual(m.queued.first?.images.count, 2, "그림은 개수만 안다")
        XCTAssertTrue(m.queueHeld)
        XCTAssertTrue(m.items.contains { $0.kind == .notice && $0.text.contains("대기열이 멈춰 있습니다") })
        m.setQueue(["queue": [["id": 7, "input": "다음 일", "images": 2]], "held": true])
        XCTAssertEqual(m.items.filter { $0.kind == .notice }.count, 1, "멈춤 알림은 한 번만")
        m.continueQueue()
        await until("계속 요청") { FakeXitad.queueCalls == 1 }
        m.setQueue(["queue": [Any](), "held": false])
        XCTAssertFalse(m.queueHeld)
        XCTAssertTrue(m.queued.isEmpty)
        m.sessionID = nil
    }

    func testConflictAfterTurnEndedRestoresInput() async {
        let m = session()
        FakeXitad.busy = false
        FakeXitad.onTurn = { p in p.reply(409, FakeXitad.json(["error": "session busy"])) }
        FakeXitad.onEvents = { p, _ in p.open() }
        m.sessionID = "s"
        m.send("다시 보낼 말")
        await until("입력창으로 돌려놓기") { m.draft == "다시 보낼 말" && !m.busy }
        XCTAssertTrue(m.queued.isEmpty)
        XCTAssertFalse(m.items.contains { $0.kind == .error || $0.kind == .user })
        m.sessionID = nil
    }

    func testWatchReconnectRereadsView() async {
        let m = session()
        FakeXitad.busy = false
        FakeXitad.view = [("user", "끊긴 동안"), ("assistant", "끝난 답")]
        FakeXitad.onEvents = { p, n in
            p.open()
            if n == 1 { p.fail() } // 데몬 재시작처럼 지켜보기가 끊긴다
        }
        m.sessionID = "s"
        await until("다시 붙은 뒤 대화 다시 읽기", timeout: 8) { m.items.map(\.text) == ["끊긴 동안", "끝난 답"] }
        XCTAssertFalse(m.busy)
        m.sessionID = nil
    }

    func testLaggedRereadsViewNowOrAfterTurn() async {
        let m = session()
        FakeXitad.busy = false
        FakeXitad.view = [("user", "앞 대화")]
        FakeXitad.onEvents = { p, _ in p.open() }
        m.sessionID = "s"
        // 응답 중이 아니면 바로 다시 읽는다
        m.observe(ev("watch/lagged", ["skipped": 3]))
        XCTAssertTrue(m.resyncing)
        await until("바로 다시 읽기") { !m.resyncing && m.items.map(\.text) == ["앞 대화"] }

        // 응답 중이면 턴이 끝날 때까지 다시 맞추는 중으로 둔다
        FakeXitad.busy = true
        FakeXitad.view = [("user", "앞 대화"), ("user", "남의 말"), ("assistant", "남의 답")]
        m.observe(ev("watch/turn", ["origin": "other", "input": "남의 말"]))
        m.observe(ev("watch/lagged", ["skipped": 3]))
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(m.resyncing, "응답 중에는 끝날 때까지")
        XCTAssertTrue(m.busy)
        FakeXitad.busy = false
        m.observe(ev("summary", Self.summary("other")))
        await until("턴 끝 뒤 다시 읽기") { !m.resyncing && m.items.map(\.text) == ["앞 대화", "남의 말", "남의 답"] }
        m.sessionID = nil
    }
}

/// 테스트용 가짜 xitad. `fake.xitad` 로 가는 요청만 받는다. 상태는 잠금으로 보호하고, 스크립트(onTurn·onEvents)는 메인 스레드에서 돈다.
final class FakeXitad: URLProtocol {
    private static let lock = NSRecursiveLock()
    private static var _busy = false
    private static var _view: [(String, String)] = []
    private static var _onTurn: ((FakeXitad) -> Void)?
    private static var _onEvents: ((FakeXitad, Int) -> Void)?
    private static var _events = 0
    private static var _queueCalls = 0
    private static weak var _lastEvents: FakeXitad?

    private static func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    static var busy: Bool { get { locked { _busy } } set { locked { _busy = newValue } } }
    static var view: [(String, String)] { get { locked { _view } } set { locked { _view = newValue } } }
    static var onTurn: ((FakeXitad) -> Void)? { get { locked { _onTurn } } set { locked { _onTurn = newValue } } }
    static var onEvents: ((FakeXitad, Int) -> Void)? { get { locked { _onEvents } } set { locked { _onEvents = newValue } } }
    static var lastEvents: FakeXitad? { locked { _lastEvents } }
    /// `POST /v1/sessions/s/queue` 가 몇 번 왔나 (대기열 조작 테스트)
    static var queueCalls: Int { get { locked { _queueCalls } } set { locked { _queueCalls = newValue } } }

    static func reset() {
        locked {
            _busy = false
            _view = []
            _onTurn = nil
            _onEvents = nil
            _events = 0
            _queueCalls = 0
            _lastEvents = nil
        }
    }

    static func json(_ v: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: v), as: UTF8.self)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake.xitad" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var done = false

    override func startLoading() {
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/health"):
            reply(200, "{}")
        case ("GET", "/v1/sessions/s"):
            reply(200, Self.json(["id": "s", "busy": Self.busy]))
        case ("GET", "/v1/sessions/s/view"):
            let lines = Self.view.map { ["kind": $0.0, "text": $0.1] }
            reply(200, Self.json(["status": ["provider": "p", "model": "m"], "transcript": lines,
                                  "status_line": "", "models": [String]()] as [String: Any]))
        case ("GET", "/v1/sessions"):
            reply(200, Self.json(["sessions": [Any]()]))
        case ("POST", "/v1/sessions/s/turn"):
            if let f = Self.onTurn { DispatchQueue.main.async { f(self) } } else { reply(500, "{}") }
        case ("POST", "/v1/sessions/s/queue"):
            Self.locked { Self._queueCalls += 1 }
            reply(200, Self.json(["ok": true, "queue": [Any](), "held": false]))
        case ("GET", "/v1/sessions/s/events"):
            let n = Self.locked { () -> Int in
                Self._events += 1
                Self._lastEvents = self
                return Self._events
            }
            if let f = Self.onEvents { DispatchQueue.main.async { f(self, n) } } else { open() }
        default:
            reply(404, Self.json(["error": "not found"]))
        }
    }

    override func stopLoading() { done = true }

    func reply(_ code: Int, _ body: String) {
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// SSE 응답 머리만 보내고 열어 둔다
    func open() {
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    }

    func push(_ s: String) {
        guard !done else { return }
        client?.urlProtocol(self, didLoad: Data(s.utf8))
    }

    func finish() {
        guard !done else { return }
        done = true
        client?.urlProtocolDidFinishLoading(self)
    }

    /// HTTP 응답 없이 끊긴다 (데몬 재시작)
    func fail() {
        guard !done else { return }
        done = true
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    }
}
