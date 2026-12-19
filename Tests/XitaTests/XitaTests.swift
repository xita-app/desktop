import Combine
import XCTest
@testable import Xita
@testable import XitaAgent

final class SSEParserTests: XCTestCase {
    func testSplitsEventsWithoutBlankLines() {
        // URLSession.bytes.lines 는 빈 줄을 주지 않는다
        var p = SSE.Parser()
        var out: [SSE.Event] = []
        for l in ["event: text", "data: {\"type\":\"text\",\"text\":\"안녕\"}", "event: summary", "data: {}", ": keep-alive"] {
            if let e = p.feed(l) { out.append(e) }
        }
        if let e = p.flush() { out.append(e) }
        XCTAssertEqual(out.map(\.name), ["text", "summary"])
        XCTAssertEqual(out[0].data, "{\"type\":\"text\",\"text\":\"안녕\"}")
    }

    func testBlankLineEndsEventAndMultilineData() {
        var p = SSE.Parser()
        XCTAssertNil(p.feed("data: a"))
        XCTAssertNil(p.feed("data: b"))
        XCTAssertEqual(p.feed(""), SSE.Event(name: "message", data: "a\nb"))
        XCTAssertNil(p.flush())
    }
    func testCompleteJSONIsReadyWithoutNextEvent() {
        var p = SSE.Parser()
        XCTAssertNil(p.feed("event: tool/call"))
        XCTAssertNil(p.feed("data: {\"name\":\"bash\"}"))
        XCTAssertEqual(p.ready(), SSE.Event(name: "tool/call", data: "{\"name\":\"bash\"}"))
        XCTAssertNil(p.feed("data: a"))
        XCTAssertNil(p.ready(), "not JSON: wait for the end of the event")
    }
}

@MainActor
final class StreamingTests: XCTestCase {
    func testDeltasAppendToSameItem() {
        let m = ChatSession { nil }
        m.handle(.init(name: "text", data: #"{"type":"text","text":"Hel"}"#))
        m.handle(.init(name: "text", data: #"{"type":"text","text":"lo"}"#))
        m.handle(.init(name: "tool/call", data: #"{"type":"tool/call","name":"clock"}"#))
        m.handle(.init(name: "text", data: #"{"type":"text","text":"done"}"#))
        /* 도구 줄 접기: 도구 호출은 낱줄이 아니라 묶음 안에 들어간다 — 머리는 종류별 문구(clock 은 탐색, 2026-11-14) */
        XCTAssertEqual(m.items.map(\.text), ["Hello", "1건 탐색함"], "글 조각은 모았다가 반영한다")
        XCTAssertEqual(m.items.last?.children.map(\.text), ["→ clock"], "도구 줄은 묶음 안으로")
        m.flush()
        XCTAssertEqual(m.items.map(\.text), ["Hello", "1건 탐색함", "done"])
        m.handle(.init(name: "summary", data: #"{"session":"s","provider":"m5","model":"q","effort":"low","reason":"Completed","steps":1,"context_used":10,"context_window":100}"#))
        XCTAssertEqual(m.status.provider, "m5")
        XCTAssertEqual(m.status.ctx_window, 100)
    }

    /// 토큰마다 화면을 다시 그리지 않는다 (응답 중 UI 잠김)
    func testStreamingDeltasAreCoalesced() async throws {
        let m = ChatSession { nil }
        var changes = 0
        let sub = m.objectWillChange.sink { changes += 1 }
        for i in 0..<500 {
            m.handle(.init(name: "text", data: #"{"type":"text","text":"t\#(i) "}"#))
        }
        XCTAssertLessThan(changes, 5, "500 조각에 화면 갱신 \(changes)번")
        // 몰아 그리기(60ms) 타이머가 기계 상태에 따라 늦게 돌 수 있어 여유 있게 반영을 기다린다 (실패해도 [0] 크래시를 내지 않게)
        for _ in 0..<40 where m.items.isEmpty {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard m.items.count == 1 else { return XCTFail("500 조각이 한 항목으로 몰아 반영돼야 한다: \(m.items.count)") }
        XCTAssertTrue(m.items[0].text.hasPrefix("t0 t1 ") && m.items[0].text.hasSuffix("t499 "))
        sub.cancel()
    }

    func testApprovalRequestQueuesAndStatusModeDefaults() throws {
        let m = ChatSession { nil }
        m.handle(.init(name: "approval/request", data: #"{"type":"approval/request","id":"c1","name":"shell","summary":"$ ls"}"#))
        // scope 가 없으면 nil, 받은 순서(seq)는 1부터 (질문 카드와 같이 있을 때 먼저 온 것부터)
        XCTAssertEqual(m.approvals, [Approval(id: "c1", name: "shell", summary: "$ ls", seq: 1)])
        let old = try JSONDecoder().decode(Status.self, from: Data(#"{"provider":"p","model":"m"}"#.utf8))
        XCTAssertEqual(old.mode, "auto", "옛 데몬은 mode 를 보내지 않는다")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
        m.attach(png)
        XCTAssertEqual(m.attachments.first?.media_type, "image/png")
    }

    func testProductChatKeepsItsFolder() {
        let m = ChatSession(cwd: "/tmp/repo") { nil }
        XCTAssertEqual(m.cwd, "/tmp/repo", "제품 채팅은 제품 폴더에서 세션을 연다")
    }

    /* 다시 붙은 턴의 시계 — 서버 시작 시각 기준 (2026-11-16)
     * 작업 중 새로고침·재실행한 화면도 턴을 시작한 화면과 같은 경과를 보이게: watch/turn 이 주는 t(epoch ms) 로 시계를 맞춘다. */
    func testWatchedTurnClockStartsAtServerTime() {
        let m = ChatSession { nil }
        let t = Date().addingTimeInterval(-65).timeIntervalSince1970 * 1000
        m.observe(.init(name: "watch/turn", data: #"{"input":"긴 작업","t":\#(Int(t))}"#))
        let started = m.items.last?.startedAt
        XCTAssertEqual(started?.timeIntervalSinceNow ?? 0, -65, accuracy: 2, "65초 전에 시작한 턴은 65초부터 센다 (지금부터 0이 아니다)")
        XCTAssertEqual(m.items.last?.text, "긴 작업")
        // 옛 데몬(t 없음)은 종전대로 지금부터
        let old = ChatSession { nil }
        old.observe(.init(name: "watch/turn", data: #"{"input":"옛 데몬 턴"}"#))
        XCTAssertEqual(old.items.last?.startedAt?.timeIntervalSinceNow ?? -99, 0, accuracy: 2, "t 가 없으면 받은 지금부터")
    }

    /* 턴 도중 연 대화 — 데몬이 그 턴의 지금까지 기록을 준다 (2026-12-19)
     * 기록에 이 턴 시작(t) 뒤 시각의 사용자 줄이 있으면 watch/turn 이 사용자 말을 한 번 더 붙이지 않는다. */
    func testWatchedTurnDoesNotRepeatLoggedUserLine() {
        let m = ChatSession { nil }
        m.items = [ChatItem(line: Line(kind: "user", text: "계속", at: 1_000)), ChatItem(line: Line(kind: "assistant", text: "답", at: 1_500)),
                   ChatItem(line: Line(kind: "user", text: "계속", at: 3_000)), ChatItem(line: Line(kind: "tool", text: "← shell Ok", at: 3_200))]
        m.observe(.init(name: "watch/turn", data: #"{"input":"계속","t":2900}"#))
        XCTAssertEqual(m.items.filter { $0.kind == .user }.count, 2, "이미 기록에 있는 이 턴의 말은 다시 붙이지 않는다")
        // 쉬는 중 다른 화면이 같은 말로 새 턴을 시작 — 기록에는 아직 없다
        let idle = ChatSession { nil }
        idle.items = [ChatItem(line: Line(kind: "user", text: "계속", at: 1_000)), ChatItem(line: Line(kind: "assistant", text: "답", at: 1_500))]
        idle.observe(.init(name: "watch/turn", data: #"{"input":"계속","t":4000}"#))
        XCTAssertEqual(idle.items.last?.kind, .user, "지난 턴의 같은 말은 이 턴 것이 아니다")
        XCTAssertEqual(idle.items.last?.text, "계속")
    }
}

final class DecodingTests: XCTestCase {
    func testCommandResponseWithGroupedPick() throws {
        let json = #"""
        {"result":{"lines":["x"],"exit":false,"clear_screen":false,"session_changed":false,"session":null,
          "pick":{"title":"Models","command":"/models","items":[{"value":"m5/q","label":"q","detail":"ctx 262K","current":true,"group":"m5"}],
                  "groups":[{"id":"m5","detail":"openai-chat"}]}},
         "view":{"status":{"provider":"m5","model":"q","api":"openai-chat","effort":"low","ctx_used":1,"ctx_window":2,"ctx_estimated":true,"cache_read":0,"session":"s","cwd":"/"},
                 "transcript":[{"kind":"user","text":"hi"}],"status_line":"","models":["m5/q"],"language":"ko","profiles":[],"sessions":[]}}
        """#
        let r = try JSONDecoder().decode(CommandResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.result.pick?.items.first?.group, "m5")
        XCTAssertEqual(r.view.transcript.map(\.kind), ["user"])
    }
}

/// 실제 xitad 에 붙는 확인 (`XITA_E2E=1 swift test` 일 때만). 모델 한 턴을 실제로 돈다.
final class LiveDaemonTests: XCTestCase {
    func testOpenSessionAndStreamTurn() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["XITA_E2E"] == "1", "XITA_E2E=1 일 때만")
        let token = try XCTUnwrap(Daemon.readToken())
        let base = ProcessInfo.processInfo.environment["XITA_DAEMON"].flatMap(URL.init(string:)) ?? Daemon.defaultURL
        let d = Daemon(base: base, token: token)
        let ok = await d.health()
        XCTAssertTrue(ok)
        struct Open: Encodable { let id: String? }
        let opened = try await d.post("/v1/sessions", Open(id: nil), as: Opened.self)
        var names: [String] = []
        var text = ""
        for try await e in d.turn(session: opened.id, input: "Reply with exactly one word: pong") {
            names.append(e.name)
            if e.name == "text",
               let v = try JSONSerialization.jsonObject(with: Data(e.data.utf8)) as? [String: Any] {
                text += v["text"] as? String ?? ""
            }
        }
        XCTAssertEqual(names.last, "summary", "\(names)")
        XCTAssertFalse(text.isEmpty)
        let projects = try await d.get("/v1/projects", as: ProjectList.self)
        if let p = projects.projects.first {
            _ = try await d.get("/v1/projects/\(p.id)/work", as: Board.self)
        }
        _ = try await d.get("/v1/events?limit=5", as: ActivityList.self)
        _ = try await d.get("/v1/sessions", as: SessionList.self)
        print("turn events:", names.count, "text:", text.prefix(40), "projects:", projects.projects.count)
    }
}

final class SetupTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("xita-setup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func dir(_ name: String, create: Bool = true) throws -> URL {
        let d = root.appendingPathComponent(name)
        if create { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return d
    }

    func testLinksIntoFirstWritableDir() throws {
        let missing = try dir("missing", create: false)
        let brew = try dir("brew")
        let local = try dir("local", create: false)
        let target = try dir("Xita.app/Contents/Helpers").appendingPathComponent("xita")
        XCTAssertEqual(Setup.linkAction(name: "xita", target: target, dirs: [missing, brew, local]),
                       .link(brew.appendingPathComponent("xita")))
        // 쓸 수 있는 폴더가 없으면 마지막(~/.local/bin)에 만든다
        XCTAssertEqual(Setup.linkAction(name: "xita", target: target, dirs: [missing, local]),
                       .link(local.appendingPathComponent("xita")))
    }

    func testKeepsUserInstallAndRelinksOldApp() throws {
        let fm = FileManager.default
        let brew = try dir("brew")
        let local = try dir("local")
        let target = try dir("New/Xita.app/Contents/Helpers").appendingPathComponent("xita")
        fm.createFile(atPath: target.path, contents: Data())

        // 사람이 깐 파일 (뒤 폴더라도) 은 그대로
        fm.createFile(atPath: local.appendingPathComponent("xita").path, contents: Data())
        XCTAssertEqual(Setup.linkAction(name: "xita", target: target, dirs: [brew, local]), .keep)

        // 옛 Xita.app 을 가리키는 링크는 바꾼다
        let old = brew.appendingPathComponent("xitad")
        try fm.createSymbolicLink(atPath: old.path, withDestinationPath: "/Applications/Old/Xita.app/Contents/Helpers/xitad")
        XCTAssertEqual(Setup.linkAction(name: "xitad", target: target.deletingLastPathComponent().appendingPathComponent("xitad"),
                                        dirs: [brew, local]), .relink(old))

        // 이 앱을 가리키면 그대로, 다른 곳(예전 cask) 링크도 그대로
        let same = brew.appendingPathComponent("same")
        try fm.createSymbolicLink(at: same, withDestinationURL: target)
        XCTAssertEqual(Setup.linkAction(name: "same", target: target, dirs: [brew]), .keep)
        let other = brew.appendingPathComponent("other")
        try fm.createSymbolicLink(atPath: other.path, withDestinationPath: "/opt/homebrew/Caskroom/xita/latest/xita")
        XCTAssertEqual(Setup.linkAction(name: "other", target: target, dirs: [brew]), .keep)
    }

    func testDaemonInstallDecision() {
        let mine = "/Applications/Xita.app/Contents/Helpers/xitad"
        let ok = Setup.Health(ok: true, release: "0.1.0-beta.6", full_disk_access: nil)
        func decide(_ program: String?, exists: Bool = true, health: Setup.Health? = ok, want: String? = "0.1.0-beta.6") -> Bool {
            Setup.needsInstall(program: program, programExists: exists, bundled: mine, health: health, bundledRelease: want)
        }
        XCTAssertTrue(decide(nil), "LaunchAgent 없음")
        XCTAssertFalse(decide(mine), "이 앱 데몬, 같은 버전")
        XCTAssertTrue(decide(mine, health: nil), "이 앱 데몬인데 응답 없음")
        XCTAssertTrue(decide(mine, health: .init(ok: true, release: "0.1.0-beta.5", full_disk_access: nil)), "버전 다름 (앱 업데이트 후)")
        XCTAssertFalse(decide(mine, health: .init(ok: true, release: nil, full_disk_access: nil), want: nil), "로컬 빌드 앱은 버전 비교 안 함")
        XCTAssertTrue(decide("/Users/x/Downloads/Xita.app/Contents/Helpers/xitad"), "다른 Xita.app")
        XCTAssertTrue(decide("/opt/homebrew/Caskroom/xita/latest/xitad", exists: false), "지워진 경로")
        XCTAssertFalse(decide("/Users/x/.local/bin/xitad", health: nil), "소스 빌드 데몬은 건드리지 않는다")
    }
}
