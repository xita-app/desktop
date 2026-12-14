import XCTest
import WebKit
import XitaCoreBridge

/// 관리 화면 테스트용 xitad. 테스트마다 빈 workspace(또는 주어진 workspace 의 사본)로 데몬을 띄우고 브리지를 붙인다.
///
/// 데몬 바이너리는 `XITAD_BIN`, 없으면 옆 저장소의 `core/target/debug/xitad`. 둘 다 없으면 건너뛴다.
@MainActor
class DaemonCase: XCTestCase {
    /// 데몬이 쓰는 workspace
    var dir: String = ""
    /// 데몬 홈 (XITA_HOME) — 세션 기록을 직접 깔아 둘 때 쓴다
    private(set) var home: String = ""
    private var process: Process?

    /// 사본을 떠서 쓸 workspace (nil 이면 빈 workspace)
    var seedWorkspace: String? { nil }

    static func xitadPath() -> String? {
        if let p = ProcessInfo.processInfo.environment["XITAD_BIN"], FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        // Tests/XitaManageTests/DaemonFixture.swift → 저장소 루트 → ../core
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let p = repo.deletingLastPathComponent().appendingPathComponent("core/target/debug/xitad").path
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    override func setUp() async throws {
        guard let bin = Self.xitadPath() else { throw XCTSkip("xitad 없음 (core 에서 cargo build 하거나 XITAD_BIN 지정)") }
        let root = NSTemporaryDirectory() + "xita-manage-" + UUID().uuidString
        dir = root + "/ws"
        home = root + "/home"
        let fm = FileManager.default
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        if let seed = seedWorkspace {
            guard fm.fileExists(atPath: seed) else { throw XCTSkip("workspace 없음: \(seed)") }
            try fm.copyItem(atPath: seed, toPath: dir)
        } else {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let port = Self.freePort()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["serve", "--listen", "127.0.0.1:\(port)"]
        var env = ProcessInfo.processInfo.environment
        env["XITA_HOME"] = home
        env["XITA_WORKSPACE"] = dir
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
        XitaBridge.base = URL(string: "http://127.0.0.1:\(port)")!
        for _ in 0..<100 {
            if let t = try? String(contentsOfFile: home + "/daemon.token", encoding: .utf8),
               !t.isEmpty,
               await healthy(port) {
                XitaBridge.token = t.trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("xitad 가 뜨지 않았다")
    }

    private func healthy(_ port: Int) async -> Bool {
        guard let (_, r) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/health")!) else { return false }
        return (r as? HTTPURLResponse)?.statusCode == 200
    }

    /* 포트 고르기 (변경, 2026-11-16)
     * 변경 전 정책: 43_000..<48_000 에서 무작위로 골라 곧장 썼다. 그 범위를 다른 앱(Aside·Linear 등)이 이미 듣고 있으면
     *   데몬이 못 뜨거나(또는 브리지가 그 앱을 때려 HTTP 400) 테스트가 드물게 깨져 릴리스가 멈췄다.
     * 변경 후 정책: 무작위 후보를 socket bind 로 한 번 열어 보고, 열리는(=비어 있는) 포트를 고른다. 이미 들린 포트는 건너뛴다.
     * 변경 이유: beta.23 릴리스 중 testOverdueMilestone 이 Aside 가 듣는 45103 과 겹쳐 실패 — 무작위 포트 충돌 (2026-11-16).
     * 영향 범위: 테스트 데몬 포트 선택만. 후보를 고른 뒤 데몬이 여는 사이 누가 새로 잡는 극한 경쟁은 여전히 가능하나
     *   실제로 깨던 충돌(처음부터 들린 포트)은 사라진다. */
    private static func freePort() -> Int {
        for _ in 0..<100 {
            let p = Int.random(in: 43_000..<48_000)
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { break }
            defer { close(fd) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(p).bigEndian
            guard inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr) == 1 else { break }
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
            if ok { return p }
        }
        return Int.random(in: 43_000..<48_000)
    }

    override func tearDown() async throws {
        process?.terminate()
        process?.waitUntilExit()
        process = nil
        if !dir.isEmpty {
            try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent)
        }
    }

    // ---- WKWebView 조건 기반 대기 (안정화, 2026-11-20) ----
    /* 변경 전 정책: 웹 테스트가 web.load 뒤 3초, 렌더 뒤 1.5~2.5초처럼 고정 sleep 으로 기다렸다.
     *   전체 스위트·부하 시 WKWebView 렌더/재접속이 늦으면 단언이 먼저 돌아 드물게 실패하고 릴리스가 멈췄다.
     * 변경 후 정책: 고정 sleep 대신 JS 조건이 참이 될 때까지 폴링한다(넉넉한 timeout). 이미 빨라도 곧바로 통과.
     * 변경 이유: WebChatKeysTest·WebChatTurnTest 가 릴리스 중 flaky 실패 (2026-11-20). 기존에도 일부는 폴링으로 보완했음.
     * 영향 범위: DaemonCase 를 쓰는 웹 테스트의 대기 방식만. 단언 내용·화면 동작은 그대로. */

    /// JS 조건이 참이 될 때까지 기다린다. timeout 안에 참이면 true, 아니면 false (단언은 호출부가 한다).
    @discardableResult
    func waitUntil(_ web: WKWebView, _ condition: String, timeout: TimeInterval = 15) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if ((try? await web.evaluateJavaScript(condition)) as? Bool) == true { return true }
            if Date() >= deadline { return false }
            try await Task.sleep(for: .milliseconds(120))
        }
    }

    /// 조건이 참이 될 때까지 기다렸다가 단언한다. 못 이루면 어떤 조건이었는지 남긴다.
    func expectEventually(_ web: WKWebView, _ condition: String, timeout: TimeInterval = 15, _ what: String,
                          file: StaticString = #file, line: UInt = #line) async throws {
        let ok = try await waitUntil(web, condition, timeout: timeout)
        XCTAssertTrue(ok, what, file: file, line: line)
    }

    /// 앱 셸이 로드돼 내비게이션이 그려질 때까지 기다린다 (web.load 직후 고정 3초 sleep 대체).
    func waitForAppReady(_ web: WKWebView, timeout: TimeInterval = 25) async throws {
        try await expectEventually(web, "!!document.querySelector('#nav .nav-item')", timeout: timeout,
                                   "앱 로드(nav 렌더) 대기 시간 초과")
    }
}
