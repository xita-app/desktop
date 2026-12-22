import XCTest
import WebKit
@testable import XitaCoreBridge

/// xita 웹 채팅 대기열 표시 (소유자 2026-12-22): 응답 중에 보낸 말이 화면에서 사라지지 않는다.
/// 내 턴 스트림과 지켜보기 스트림은 따로 오므로, 다음 턴 시작이 앞 턴 정리보다 먼저 와도 내 말과 답이 그려져야 한다.
@MainActor
final class WebChatQueueTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func open() async throws -> WKWebView {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        // 지켜보기·보내기 스트림을 테스트가 직접 흘린다. window.__turns 의 앞에서부터 보내기 응답을 정한다
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__turns = []; window.__posts = [];
        const enc = new TextEncoder();
        const live = () => { let c; const s = new ReadableStream({ start(x) { c = x } });
          return { res: new Response(s, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }),
            emit: (e, d) => c.enqueue(enc.encode(`event: ${e}\ndata: ${JSON.stringify(d)}\n\n`)), end: () => c.close() } };
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          const u = String(url);
          if (u.endsWith('/events') && u.includes('/sessions/')) { window.__watch = live(); return Promise.resolve(window.__watch.res) }
          if (u.endsWith('/turn')) {
            window.__posts.push(JSON.parse(opts.body).input);
            const how = window.__turns.shift();
            if (how === 202) return Promise.resolve(new Response(JSON.stringify({ ok: true, queued: true, id: 7, position: 1, held: false }), { status: 202 }));
            const s = live(); (window.__own ||= []).push(s); return Promise.resolve(s.res);
          }
          return __realFetch(url, opts);
        };
        window.__say = (t) => { const i = document.querySelector('.ws-input textarea'); i.value = t; i.dispatchEvent(new Event('input', { bubbles: true }));
          document.querySelector('.ws-input').requestSubmit?.() };
        window.__log = () => [...document.querySelectorAll('.ws-log .msg.user, .ws-log .msg.assistant')].map(n => (n.matches('.user') ? '나:' : '답:') + (n.querySelector('.msg-body') || n).textContent.trim()).join('|');
        window.__cards = () => [...document.querySelectorAll('.ws-queue .ws-q-text')].map(n => n.textContent.trim()).join('|');
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)
        _ = await js(web, "location.hash = '#/p/demo/chat'")
        try await expectEventually(web, "!!window.__watch && !!document.querySelector('.ws-input textarea') && !document.querySelector('.ws-input textarea').disabled", "채팅이 열릴 때까지")
        _ = await js(web, "window.__say('첫째')")
        try await expectEventually(web, "window.__posts.length === 1 && window.__log().includes('나:첫째')", "첫 말 보내기")
        _ = await js(web, "window.__own[0].emit('text', { text: '첫 답' })")
        return web
    }

    /// 대기열에 넣은 말은 바로 카드로 보이고, 다음 턴 시작이 내 스트림의 끝보다 먼저 와도 내 말·답이 순서대로 그려진다
    func testQueuedMessageStaysVisibleWhenItsTurnStartsBeforeMyStreamEnds() async throws {
        let web = try await open()
        // 지켜보기의 queue 이벤트가 아직 안 와도(끊김·지연) 카드가 보인다
        _ = await js(web, "window.__turns = [202]; window.__say('둘째')")
        try await expectEventually(web, "window.__posts.length === 2 && window.__cards() === '둘째'", timeout: 5, "보내자마자 대기열 카드")
        // 데몬: 앞 턴 끝 → 대기열에서 꺼냄 → 다음 턴 시작·답. 내 스트림은 아직 닫히지 않았다
        _ = await js(web, """
            window.__watch.emit('queue', { queue: [], held: false });
            window.__watch.emit('watch/turn', { origin: null, input: '둘째', images: 0, t: Date.now() });
            window.__watch.emit('text', { text: '둘째 답' })
            """)
        try await Task.sleep(for: .milliseconds(300))
        _ = await js(web, "window.__own[0].emit('summary', { reason: 'Completed' }); window.__own[0].end()")
        try await expectEventually(web, "window.__log() === '나:첫째|답:첫 답|나:둘째|답:둘째 답'", timeout: 5, "대기열에서 돈 내 말과 답이 보인다")
        let cards = await js(web, "window.__cards()") as? String
        XCTAssertEqual(cards, "", "돌기 시작한 말의 카드는 사라진다")
        let busy = await js(web, "!!document.querySelector('.ws-busy')") as? Bool
        XCTAssertEqual(busy, true, "다음 턴이 도는 중으로 보인다")
        let errs = await js(web, "window.__errs.join(' | ')") as? String
        XCTAssertEqual(errs, "")
    }

    /// 보내는 사이 앞 턴이 끝나 바로 돈 말도 화면에 남는다
    func testMessageThatRunsAtOnceIsShown() async throws {
        let web = try await open()
        _ = await js(web, "window.__say('둘째'); window.__own[0].emit('summary', { reason: 'Completed' }); window.__own[0].end()")
        try await expectEventually(web, "window.__own.length === 2", "둘째 말이 바로 돈다")
        _ = await js(web, "window.__own[1].emit('text', { text: '둘째 답' })")
        try await expectEventually(web, "window.__log() === '나:첫째|답:첫 답|나:둘째|답:둘째 답'", timeout: 5, "바로 돈 말도 보인다")
        let errs = await js(web, "window.__errs.join(' | ')") as? String
        XCTAssertEqual(errs, "")
    }
}
