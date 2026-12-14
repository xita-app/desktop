import XCTest
import WebKit
@testable import XitaCoreBridge

/// 기록(이어가기) 턴의 시각 표시 — 업데이트 전에 만든 세션도 다시 열면 로그 시각(ts_ms)으로
/// 메시지 시각과 턴 머리 '시작 – 끝 · 소요'가 보이는지 실제 데몬 + WebKit 으로 확인한다.
@MainActor
final class WebChatTimeTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    func testPastSessionsShowTurnTimesFromLog() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        guard let rp = realpath(dir, nil) else { return XCTFail("realpath \(dir)") }
        let real = String(cString: rp)
        free(rp)

        // 어제 턴(61초)과 오늘 턴(5초) — 로그 ts_ms 만으로 그린다
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let y0 = now - 26 * 3_600_000
        let t0 = now - 3_600_000
        let sid = "18f00000002-000001"
        let d = URL(fileURLWithPath: home).appendingPathComponent("sessions/\(sid)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try "\(real)\n".write(to: d.appendingPathComponent("cwd"), atomically: true, encoding: .utf8)
        var log = ""
        for rec: [String: Any] in [
            ["seq": 0, "ts_ms": y0, "type": "user/message", "text": "어제 질문"],
            ["seq": 1, "ts_ms": y0 + 61_000, "type": "assistant/message", "text": "어제 답"],
            ["seq": 2, "ts_ms": t0, "type": "user/message", "text": "오늘 질문"],
            ["seq": 3, "ts_ms": t0 + 5_000, "type": "assistant/message", "text": "오늘 답"],
        ] {
            log += String(decoding: try JSONSerialization.data(withJSONObject: rec), as: UTF8.self) + "\n"
        }
        try log.write(to: d.appendingPathComponent("session.v1.jsonl"), atomically: true, encoding: .utf8)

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
        _ = await js(web, "location.hash = '#/p/demo/chat/\(sid)'")
        try await expectEventually(web, "(document.querySelector('.ws-log')?.innerText || '').includes('오늘 답')", "기록 대화 열림")

        let heads = await str(web, "[...document.querySelectorAll('details.msg.turn-work summary, .ws-log .turn-meta')].map((s) => s.textContent).join(' | ')")
        let parts = heads.components(separatedBy: " | ")
        guard parts.count == 2 else { return XCTFail("턴 머리 2개여야: \(heads)") }
        // 풀포맷(YYYY-MM-DD HH:mm) — 상대 표기 없음
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let stamp = { (ms: Int) in f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) }
        XCTAssertEqual(parts[0], "\(stamp(y0)) – \(stamp(y0 + 61_000)) · 1분 1초 작업함", "어제 턴 머리: \(parts[0])")
        XCTAssertEqual(parts[1], "\(stamp(t0)) – \(stamp(t0 + 5_000)) · 5초 작업함", "오늘 턴 머리: \(parts[1])")

        let times = await str(web, "[...document.querySelectorAll('.ws-log .msg-time')].map((s) => s.textContent).join(' | ')")
        let tp = times.components(separatedBy: " | ")
        guard tp.count == 4 else { return XCTFail("메시지 시각 4개여야: \(times)") }
        XCTAssertEqual(tp, [stamp(y0), stamp(y0 + 61_000), stamp(t0), stamp(t0 + 5_000)], "메시지 시각 풀포맷: \(times)")

        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }
}