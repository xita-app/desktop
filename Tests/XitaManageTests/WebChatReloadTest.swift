import XCTest
import WebKit
@testable import XitaCoreBridge

/// 새로고침 대화 복원 (소유자 2026-11-16): xita 웹을 새로고침하면 이 탭에서 보던 대화를 다시 열어 기록을 보인다.
/// 같은 폴더에 더 나중에 만든 대화가 있어도 보던 대화를 열고, 보고함 대화는 새 세션을 만들지 않는다.
/// 보던 대화가 지워졌으면(404) 오류 없이 폴더의 최근 대화를 연다. 실제 데몬에서 WebKit 으로 띄운다.
@MainActor
final class WebChatReloadTest: DaemonCase {
    private let older = "18f00000000-000001"
    private let newer = "18f00000001-000001"

    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    /// 데몬 홈에 그 폴더에서 시작한 대화 기록(내 말 하나·답 하나)을 깐다
    private func seed(_ id: String, cwd: String, ask: String, answer: String) throws {
        let d = URL(fileURLWithPath: home).appendingPathComponent("sessions/\(id)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try "\(cwd)\n".write(to: d.appendingPathComponent("cwd"), atomically: true, encoding: .utf8)
        var log = ""
        for rec: [String: Any] in [
            ["seq": 0, "ts_ms": 1, "type": "user/message", "text": ask],
            ["seq": 1, "ts_ms": 2, "type": "assistant/message", "text": answer],
        ] {
            log += String(decoding: try JSONSerialization.data(withJSONObject: rec), as: UTF8.self) + "\n"
        }
        try log.write(to: d.appendingPathComponent("session.v1.jsonl"), atomically: true, encoding: .utf8)
    }

    /// 데몬 홈의 세션 폴더 수 (새 세션이 생겼는지)
    private func sessionCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: home + "/sessions"))?.count ?? 0
    }

    func testReloadReopensTheConversationYouWereViewing() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        // 데몬은 `?dir=` 를 실경로로 맞춰 비교한다 (임시 폴더 /var → /private/var)
        guard let rp = realpath(dir, nil) else { return XCTFail("realpath \(dir)") }
        let real = String(cString: rp)
        free(rp)
        try seed(older, cwd: real, ask: "A 대화 질문", answer: "A 대화 답")
        try seed(newer, cwd: real, ask: "B 대화 질문", answer: "B 대화 답")

        let cfg = WKWebViewConfiguration()
        let catcher = """
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        """
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)
        let log = "document.querySelector('.ws-log')?.innerText || ''"
        let remembered = { (key: String) async -> String in await self.str(web, "sessionStorage.getItem('\(key)') || ''") }
        let errorToasts = "[...document.querySelectorAll('#toasts .toast.error')].map((t) => t.innerText).join(' | ')"

        // 고정 대기 뒤에도 기록이 아직 안 그려졌으면 보일 때까지 더 기다린다 (맥이 바쁘면 늦게 뜬다). 단언은 그대로 아래에서 한다.
        // 고정 대기를 먼저 두는 이유: 새로고침 직전 화면에 남은 같은 글을 새 화면으로 잘못 보지 않게
        let settle = { (text: String) async throws in _ = try await self.waitUntil(web, "(\(log)).includes('\(text)')") }

        // 처음 연 탭: 폴더의 최근 대화(B)
        _ = await js(web, "location.hash = '#/p/demo/chat'")
        try await Task.sleep(for: .milliseconds(2500))
        try await settle("B 대화 답")
        var shown = await str(web, log)
        XCTAssertTrue(shown.contains("B 대화 답") && !shown.contains("A 대화"), "처음 연 탭은 폴더의 최근 대화: \(shown.prefix(200))")

        // ⌘K 로 A 대화로 바꾼다 (실제 고르기 경로)
        _ = await js(web, "document.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', metaKey: true, bubbles: true, cancelable: true }))")
        try await Task.sleep(for: .milliseconds(300))
        _ = await js(web, """
            (() => { const q = document.querySelector('#modal .palette-q'); q.value = 'A 대화'; q.dispatchEvent(new Event('input', { bubbles: true }));
              q.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true })) })()
            """)
        try await Task.sleep(for: .milliseconds(1500))
        try await settle("A 대화 답")
        shown = await str(web, log)
        XCTAssertTrue(shown.contains("A 대화 답") && !shown.contains("B 대화"), "A 대화로 바꿈: \(shown.prefix(200))")

        // 새로고침: 보던 A 를 다시 연다 (전에는 폴더의 최근 대화 B 가 열렸다)
        _ = await js(web, "location.reload()")
        try await Task.sleep(for: .seconds(3))
        try await settle("A 대화 답")
        shown = await str(web, log)
        XCTAssertTrue(shown.contains("A 대화 질문") && shown.contains("A 대화 답") && !shown.contains("B 대화"), "새로고침해도 보던 A 대화: \(shown.prefix(200))")
        let afterReload = await remembered("xita.chat.sid.demo")
        XCTAssertEqual(afterReload, older)

        // 보던 대화가 지워졌으면(404) 오류 없이 폴더의 최근 대화로
        _ = await js(web, "sessionStorage.setItem('xita.chat.sid.demo', 'gone-session'); location.reload()")
        try await Task.sleep(for: .seconds(3))
        try await settle("B 대화 답")
        shown = await str(web, log)
        XCTAssertTrue(shown.contains("B 대화 답"), "지워진 대화 대신 폴더의 최근 대화: \(shown.prefix(200))")
        let afterGone = await remembered("xita.chat.sid.demo")
        XCTAssertEqual(afterGone, newer, "지워진 대화는 잊고 연 대화를 기억")
        let goneToasts = await str(web, errorToasts)
        XCTAssertEqual(goneToasts, "", "404 는 오류로 알리지 않는다")

        // 보고함 대화: 새로고침해도 새 세션을 만들지 않고 같은 대화를 연다 (전에는 새로고침마다 새 세션)
        _ = await js(web, "location.hash = '#/desk/chat'")
        try await Task.sleep(for: .milliseconds(2500))
        _ = try await waitUntil(web, "!!sessionStorage.getItem('xita.chat.sid.')")
        let deskSid = await remembered("xita.chat.sid.")
        XCTAssertFalse(deskSid.isEmpty, "보고함 대화를 기억")
        let before = sessionCount()
        for _ in 0..<2 {
            _ = await js(web, "location.reload()")
            try await Task.sleep(for: .seconds(3))
        }
        XCTAssertEqual(sessionCount(), before, "새로고침해도 세션이 늘지 않는다")
        let deskAfter = await remembered("xita.chat.sid.")
        XCTAssertEqual(deskAfter, deskSid, "같은 보고함 대화")

        let toasts = await str(web, errorToasts)
        XCTAssertEqual(toasts, "")
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }
}
