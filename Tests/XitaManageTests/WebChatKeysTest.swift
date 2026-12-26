import XCTest
import WebKit
@testable import XitaCoreBridge

/// xita 웹 채팅의 키 동작 (소유자 2026-11-13): 도구 실행 확인 목록 카드(입력창 자리·숫자·↑↓·↩·Esc·5번 메모)와 입력창 ↑↓ 이전 메시지.
/// 실제 데몬에서 WebKit 으로 띄우고, 지켜보기 스트림(`/events`)에 확인 요청을 흘려 넣고, `/approve` 로 가는 본문을 기록한다.
@MainActor
final class WebChatKeysTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    /// 화면에서 누른 것처럼 지금 포커스 자리(없으면 document)에 keydown 을 보낸다
    private func press(_ web: WKWebView, _ key: String, composing: Bool = false, on target: String = "document.activeElement || document") async {
        _ = await js(web, "(\(target)).dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', bubbles: true, cancelable: true, isComposing: \(composing) }))")
        try? await Task.sleep(for: .milliseconds(250))
    }

    func testApprovalCardKeysAndInputRecall() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "ANDROID"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        // 오류 모으기 + `/approve` 본문 기록(실패 흉내 가능) + `/events` 스텁
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__sent = []; window.__fail = false; window.__stubs = {};
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          const json = (v, status = 200) => Promise.resolve(new Response(JSON.stringify(v), { status, headers: { 'Content-Type': 'application/json' } }));
          if (String(url).includes('/approve')) {
            if (window.__fail) return json({ error: 'boom' }, 500);
            window.__sent.push(JSON.parse(opts.body));
            return json({ answered: true });
          }
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }));
            return json(v);
          } }
          return __realFetch(url, opts);
        };
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // 860px 이하면 오른쪽 사이드바(터미널)가 닫힌 채 열린다 — 터미널이 연결되며 포커스를 가져가는 시점과 카드가 뜨는 시점이
        // 테스트에서는 겹치므로 닫아 둔다 (카드는 터미널 같은 다른 입력칸의 키를 일부러 건드리지 않는다)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)

        // 다른 화면이 돌린 턴(지켜보기)에서 내 말 하나와 확인 요청 다섯이 온다
        _ = await js(web, #"""
            window.__stubs['/events'] = { __sse: [
              ['watch/turn', { input: '지난 말', images: 1 }],
              ['approval/request', { id: 'c1', name: 'shell', summary: '$ cargo test' }],
              ['approval/request', { id: 'c2', name: 'shell', summary: '⚠ 다시 확인: 변경을 버리는 git 명령\n왜: 되돌린다\n$ git reset --hard' }],
              ['approval/request', { id: 'c3', name: 'shell', summary: '⚠ 처음 보는 주소: a.example — 토큰으로 외부 주소 호출\n왜: 확인\n감지: 변수 $T → 요청 헤더\n$ rm x' }],
              ['approval/request', { id: 'c4', name: 'shell', summary: '$ echo hi' }],
              ['approval/request', { id: 'c5', name: 'shell', summary: '⚠ 다시 확인: git 강제 push\n왜: rebase\n$ git push -f' }],
            ].map(([e, d]) => `event: ${e}\ndata: ${JSON.stringify(d)}\n\n`).join('') }
            // 지켜보기가 다시 붙으면 `/view` 로 대화를 다시 읽는다: 데몬 기록에도 같은 말이 있는 것으로 둔다
            window.__stubs['/view'] = { status: {}, models: [], transcript: [{ kind: 'user', text: '지난 말\n[그림 1장]' }] }
            location.hash = '#/p/demo/chat'
            """#)
        // 카드가 입력창 자리에 뜰 때까지 기다린다 (고정 2.5초 대체 — 부하 시 렌더가 늦어도 통과)
        try await expectEventually(web, "(() => { const b = document.querySelector('.ws-approval'); return !!b && !b.hidden && b.querySelectorAll('.ap-opt').length === 5 && document.activeElement === b })()", "승인 카드(선택지 5·포커스)가 뜰 때까지")
        // 다시 붙을 때 같은 요청을 또 받지 않게 스텁을 걷는다 (이후는 실제 데몬 스트림)
        _ = await js(web, "delete window.__stubs['/events']")

        // 카드가 입력창 자리에: 입력창은 숨고, 카드가 포커스를 받는다. 쓰던 글은 숨은 입력창에 그대로 둔다
        _ = await js(web, "document.querySelector('.ws-input textarea').value = '쓰던 글'")
        let layout = await str(web, """
            (() => { const b = document.querySelector('.ws-approval'), f = document.querySelector('.ws-input');
              return [b.hidden ? 'card hidden' : '', f.hidden ? '' : 'input shown', b.nextElementSibling === f ? '' : 'not in input place',
                document.activeElement === b ? '' : 'no focus ' + (document.activeElement?.className || document.activeElement?.tagName),
                b.querySelectorAll('.ap-opt').length === 5 ? '' : 'options ' + b.querySelectorAll('.ap-opt').length,
                b.querySelector('.ap-more')?.textContent === '+4 대기' ? '' : 'more ' + b.querySelector('.ap-more')?.textContent,
                b.querySelector('.ap-body')?.textContent === '$ cargo test' ? '' : 'body'].filter(Boolean).join(',') })()
            """)
        XCTAssertEqual(layout, "", "card layout")

        // c1: ↓ 로 2번 → ↩
        await press(web, "ArrowDown")
        let picked = await str(web, "document.querySelector('.ap-opt.on')?.dataset.apPick || ''")
        XCTAssertEqual(picked, "2", "↓ 로 고른 줄 강조")
        await press(web, "Enter")
        try await expectEventually(web, "window.__sent.length === 1", "c1 승인 전송")
        var sent = await str(web, "JSON.stringify(window.__sent)")
        XCTAssertEqual(sent, #"[{"id":"c1","decision":"always"}]"#)
        var notice = await str(web, "[...document.querySelectorAll('.msg.notice')].pop()?.textContent || ''")
        XCTAssertEqual(notice, "? shell · 이 세션 동안 같은 종류 허용")

        // c2 (심각): 주황·다시 확인·판정 이유와 왜 줄이 위에, 3번 없음(번호 1·2·4·5). 3 은 무시, 1 은 바로
        let severe = await str(web, """
            (() => { const b = document.querySelector('.ws-approval');
              return [b.classList.contains('severe'), b.querySelector('.ap-flag')?.textContent, [...b.querySelectorAll('.ap-opt')].map(o => o.dataset.apPick).join(''),
                [...b.querySelectorAll('.ap-why')].map(w => w.textContent).join('|'), b.querySelector('.ap-body')?.textContent].join(' / ') })()
            """)
        XCTAssertEqual(severe, "true / 다시 확인 / 1245 / ⚠ 다시 확인: 변경을 버리는 git 명령|왜: 되돌린다 / $ git reset --hard")
        await press(web, "3")
        sent = await str(web, "JSON.stringify(window.__sent)")
        XCTAssertFalse(sent.contains("c2"), "숨긴 3번은 받지 않는다")
        await press(web, "1")
        try await expectEventually(web, "window.__sent.length === 2", "c2 허용 전송")
        sent = await str(web, "JSON.stringify(window.__sent.slice(-1))")
        XCTAssertEqual(sent, #"[{"id":"c2","decision":"allow"}]"#)

        // c3 (처음 보는 주소): 감지 이유가 위에, 다섯 가지를 다 고를 수 있고 3번(앞으로 항상)부터
        let newHost = await str(web, """
            (() => { const b = document.querySelector('.ws-approval');
              return [b.classList.contains('severe'), b.querySelector('.ap-flag')?.textContent, [...b.querySelectorAll('.ap-opt')].map(o => o.dataset.apPick).join(''),
                b.querySelector('.ap-opt.on')?.dataset.apPick, [...b.querySelectorAll('.ap-why')].pop()?.textContent].join(' / ') })()
            """)
        XCTAssertEqual(newHost, "true / 처음 보는 주소 / 12345 / 3 / 감지: 변수 $T → 요청 헤더")
        // 보내기 실패 → 카드 유지 + 오류, 다시 Esc → 거절
        _ = await js(web, "window.__fail = true")
        await press(web, "1")
        let failed = await str(web, "[document.querySelector('.ap-body')?.textContent, document.querySelector('.ap-err')?.textContent || 'no error'].join(' / ')")
        XCTAssertTrue(failed.hasPrefix("$ rm x / 답을 보내지 못했습니다"), failed)
        _ = await js(web, "window.__fail = false")
        await press(web, "Escape")
        try await expectEventually(web, "window.__sent.length === 3", "c3 거절 전송")
        sent = await str(web, "JSON.stringify(window.__sent.slice(-1))")
        XCTAssertEqual(sent, #"[{"id":"c3","decision":"deny"}]"#)
        notice = await str(web, "[...document.querySelectorAll('.msg.notice')].pop()?.textContent || ''")
        XCTAssertEqual(notice, "? shell · 거절")

        // c4: 숨은 입력창에 키가 가도 카드가 먼저 — ↑ 로 5번(맨 아래), ↩ 는 메모 칸, Esc 는 목록, 다시 ↩ → 적고 ↩ 로 거절 + 메모
        await press(web, "ArrowUp", on: "document.querySelector('.ws-input textarea')")
        await press(web, "Enter")
        try await expectEventually(web, "document.activeElement?.className === 'ap-note'", "5번 메모 칸 포커스")
        var noteFocus = await str(web, "document.activeElement?.className || ''")
        XCTAssertEqual(noteFocus, "ap-note", "5번은 메모 칸을 열고 포커스")
        _ = await js(web, "(() => { const n = document.querySelector('.ap-note'); n.value = '취소할 말'; n.dispatchEvent(new Event('input', { bubbles: true })) })()")
        await press(web, "Escape")
        let back = await str(web, "[!!document.querySelector('.ap-note'), document.activeElement === document.querySelector('.ws-approval'), window.__sent.length].join(',')")
        XCTAssertEqual(back, "false,true,3", "Esc 는 목록으로 (보내지 않는다)")
        await press(web, "Enter")
        try await expectEventually(web, "document.activeElement?.className === 'ap-note'", "메모 칸 다시 포커스")
        noteFocus = await str(web, "document.activeElement?.className || ''")
        XCTAssertEqual(noteFocus, "ap-note")
        _ = await js(web, "(() => { const n = document.querySelector('.ap-note'); n.value = 'force-with-lease 로 해'; n.dispatchEvent(new Event('input', { bubbles: true })) })()")
        await press(web, "Enter")
        try await expectEventually(web, "window.__sent.length === 4", "c4 메모 거절 전송")
        sent = await str(web, "JSON.stringify(window.__sent.slice(-1))")
        XCTAssertEqual(sent, #"[{"id":"c4","decision":"deny","note":"force-with-lease 로 해"}]"#)
        notice = await str(web, "[...document.querySelectorAll('.msg.notice')].pop()?.textContent || ''")
        XCTAssertEqual(notice, "? shell · 거절 · 다르게: force-with-lease 로 해")

        // c5 (심각): 한글 조합 중 키는 무시, 5 → 빈 메모 칸에서 ↩ 는 그냥 거절
        await press(web, "Escape", composing: true)
        let count = await str(web, "String(window.__sent.length)")
        XCTAssertEqual(count, "4", "조합 중 키는 가로채지 않는다")
        await press(web, "5")
        await press(web, "Enter")
        try await expectEventually(web, "window.__sent.length === 5", "c5 거절 전송")
        sent = await str(web, "JSON.stringify(window.__sent.slice(-1))")
        XCTAssertEqual(sent, #"[{"id":"c5","decision":"deny"}]"#)

        // 카드가 끝나면 입력창이 돌아오고 쓰던 글·포커스가 그대로
        let restored = await str(web, """
            [document.querySelector('.ws-approval').hidden, document.querySelector('.ws-input').hidden,
             document.querySelector('.ws-input textarea').value, document.activeElement === document.querySelector('.ws-input textarea')].join(',')
            """)
        XCTAssertEqual(restored, "true,false,쓰던 글,true")

        // ↑↓ 이전 메시지: 쓰던 글을 기억했다가 ↓ 로 복원, 그림 꼬리는 뗀다, 첫 줄이 아니면·조합 중이면 무시
        let ta = "document.querySelector('.ws-input textarea')"
        let caretEnd = "(() => { const t = \(ta); t.selectionStart = t.selectionEnd = t.value.length })()"
        let value = { await self.str(web, "\(ta).value") }
        _ = await js(web, caretEnd)
        await press(web, "ArrowUp", on: ta)
        var v = await value()
        XCTAssertEqual(v, "지난 말", "↑ → 이전 내 말 (그림 꼬리 없이)")
        await press(web, "ArrowDown", on: ta)
        v = await value()
        XCTAssertEqual(v, "쓰던 글", "↓ → 쓰던 글 복원")
        _ = await js(web, "\(ta).value = 'a\\nb'")
        _ = await js(web, caretEnd)
        await press(web, "ArrowUp", on: ta)
        v = await value()
        XCTAssertEqual(v, "a\nb", "첫 줄이 아니면 ↑ 무시")
        _ = await js(web, "\(ta).value = ''")
        await press(web, "ArrowUp", composing: true, on: ta)
        v = await value()
        XCTAssertEqual(v, "", "조합 중 ↑ 무시")
        await press(web, "ArrowUp", on: ta)
        v = await value()
        XCTAssertEqual(v, "지난 말", "빈 칸 ↑")

        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }
}
