import XCTest
import WebKit
@testable import XitaCoreBridge

/// xita 웹 채팅의 턴 표시 (소유자 2026-11-14): 과정 상자·추론 시간·변경 파일·도구별 결과·턴 복사·갈라치기·
/// Esc 멈춤·긴 붙여넣기·초안·고른 글 인용. 실제 데몬에서 WebKit 으로 띄우고, 지켜보기 스트림(`/events`)을 두 번에 나눠 흘린다 —
/// 1단계(응답 중)를 흘린 뒤 스트림이 끝나면 화면이 3초 뒤 다시 붙으므로, 그 사이 2단계(마지막 답·summary)로 바꿔 둔다.
@MainActor
final class WebChatTurnTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    func testTurnFoldsAndShowsResults() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        // 오류 모으기 + 스텁(`/events` SSE·`/view`) + `/cancel` 세기
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__stubs = {}; window.__cancel = 0;
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          const json = (v) => Promise.resolve(new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } }));
          if (String(url).includes('/cancel')) { window.__cancel++; return json({ ok: true }) }
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }));
            return json(v);
          } }
          return __realFetch(url, opts);
        };
        window.__sse = (list) => ({ __sse: list.map(([e, d]) => `event: ${e}\ndata: ${JSON.stringify(d)}\n\n`).join('') });
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)

        // 1단계: 다른 화면이 돌리는 턴 — 추론 → 수정(+3 −1) → 중간 답 → shell (아직 끝나지 않음)
        let edit = "edited \(dir)/src/a.ts (+3 -1)\n--- a\n+++ b\n@@ -1,2 +1,4 @@\n+새 줄\n-옛 줄"
        let shell = (1...12).map { "out \($0)" }.joined(separator: "\n")
        _ = await js(web, """
            window.__stubs['/events'] = window.__sse([
              ['watch/turn', { input: '파일 고쳐줘' }],
              ['reasoning', { text: '어디를 고칠지 본다' }],
              ['tool/call', { name: 'edit_file', arguments: JSON.stringify({ path: '\(dir)/src/a.ts', old_string: 'a', new_string: 'b' }) }],
              ['tool/result', { name: 'edit_file', outcome: 'OK', content: \(jsonString(edit)) }],
              ['text', { text: '확인했습니다' }],
              ['tool/call', { name: 'shell', arguments: '{"command":"ls"}' }],
              ['tool/result', { name: 'shell', outcome: 'OK', content: \(jsonString(shell)) }],
            ])
            location.hash = '#/p/demo/chat'
            """)
        try await expectEventually(web, "!!document.querySelector('details.msg.turn-work') && !!document.querySelector('.ws-busy')", "응답 중 과정 상자·진행 줄이 뜰 때까지")
        let running = await str(web, """
            (() => { const b = document.querySelector('details.msg.turn-work'); if (!b) return 'no box';
              return [b.open, /^작업 중 · \\d+초$/.test(b.querySelector('summary').textContent), document.querySelector('.msg.reasoning summary')?.textContent,
                !!document.querySelector('.ws-busy')].join(',') })()
            """)
        XCTAssertEqual(running, "true,true,1초 생각함,true", "응답 중: 펼친 과정 상자 · 추론 시간 · 진행 줄")
        // Esc 로 멈춤 (응답 중, 메뉴·카드 없음, 포커스는 문서)
        _ = await js(web, "(document.activeElement || document.body).blur?.(); document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))")
        try await expectEventually(web, "window.__cancel === 1", "Esc 멈춤(/cancel) 전송")
        let cancels = await js(web, "window.__cancel") as? Int ?? -1
        XCTAssertEqual(cancels, 1, "Esc 는 응답을 멈춘다 (/cancel)")

        // 2단계: 다시 붙은 스트림 — 마지막 답과 summary. 끝나면 대화를 다시 읽는다(`/view`: 화면과 같은 기록이라 다시 그리지 않는다)
        _ = await js(web, """
            window.__stubs['/view'] = { status: {}, models: [], transcript: [
              { kind: 'user', text: '파일 고쳐줘' }, { kind: 'reasoning', text: '어디를 고칠지 본다' }, { kind: 'tool', text: '← edit_file Ok · 10자' },
              { kind: 'assistant', text: '확인했습니다' }, { kind: 'tool', text: '← shell Ok · 5자' }, { kind: 'assistant', text: '끝났습니다 `src/a.ts:2`' } ] }
            window.__stubs['/events'] = window.__sse([
              ['watch/turn', { input: '파일 고쳐줘' }],
              ['text', { text: '끝났습니다 `src/a.ts:2`' }],
              ['summary', { reason: 'Completed' }],
            ])
            """)
        try await expectEventually(web, "!document.querySelector('.ws-busy') && /초 작업함/.test(document.querySelector('details.msg.turn-work summary')?.textContent || '')", timeout: 20, "턴 종료(다시 붙어 마지막 답·summary 반영)까지")
        _ = await js(web, "delete window.__stubs['/events']")
        let done = await str(web, """
            (() => { const b = document.querySelector('details.msg.turn-work'); if (!b) return 'no box';
              const log = document.querySelector('.ws-log'), kids = [...log.children], last = kids.filter((n) => n.matches('.msg.assistant')).pop();
              const files = document.querySelector('.ws-turn-files summary')?.textContent;
              return [b.open, /^\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2} – \\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2} · \\d+초 작업함$/.test(b.querySelector('summary').textContent), last?.parentElement === log, last?.textContent.includes('끝났습니다'),
                !!last?.querySelector('code.md-path[data-line="2"]'), files, !document.querySelector('.ws-busy')].join(',') })()
            """)
        XCTAssertEqual(done, "false,true,true,true,true,파일 1개 변경 · +3 −1,true", "끝: 상자 접힘·시간·마지막 답은 밖·경로 링크·변경 파일·진행 줄 없음")
        let tools = await str(web, """
            (() => [document.querySelector('.tg-chip')?.textContent, !!document.querySelector('.tg-diff .add'), !!document.querySelector('.tg-diff .del'),
              document.querySelector('pre.tg-shell')?.textContent.split('\\n').length, document.querySelector('details.msg.tool-group summary')?.textContent].join(' | '))()
            """)
        // 칩 경로는 작업 폴더 기준 상대 경로 (임시 폴더가 /var·/private/var 로 갈리면 절대 경로라 끝부분만 본다)
        let parts = tools.components(separatedBy: " | ")
        XCTAssertTrue(parts.first?.hasSuffix("src/a.ts +3 −1") == true, "수정 칩: \(tools)")
        XCTAssertEqual(Array(parts.dropFirst()), ["true", "true", "12", "파일 1개 수정함"], "색칠한 diff·shell 상자·완료형 머리")
        let acts = await str(web, """
            (() => { const last = [...document.querySelectorAll('.ws-log > .msg.assistant')].pop();
              const tc = last.querySelector('[data-msg-act="turn-copy"]'), fk = last.querySelector('[data-msg-act="fork"]');
              return [tc && !tc.hidden, fk && getComputedStyle(fk).display !== 'none', !!last.querySelector('.msg-time')].join(',') })()
            """)
        XCTAssertEqual(acts, "true,true,true", "마지막 답: 턴 복사(답 둘) · 갈라치기 · 작성 시각")

        // 긴 붙여넣기 → 토큰, 쓰던 글은 이 기기 저장소에 (0.3초 모아서)
        _ = await js(web, """
            (() => { const t = document.querySelector('.ws-input textarea'); t.focus(); t.value = '봐줘 '; t.selectionStart = t.selectionEnd = t.value.length;
              const dt = new DataTransfer(); dt.setData('text/plain', Array.from({ length: 25 }, (_, i) => 'log ' + i).join('\\n'));
              t.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true })) })()
            """)
        /* 초안 대기는 값으로 본다 (안정화 2026-12-06)
         * 변경 전: "draft 키가 하나라도 있으면" 통과라, 오래된 빈 초안이 남아 있으면 0.3초 모아 쓰기가 끝나기 전에
         *   기다림이 끝나 초안 값 단언이 어긋났다 (릴리스 테스트에서 간헐 실패 2회).
         * 변경 후: 붙여넣기 토큰이 들어간 초안 값이 저장될 때까지 기다리고, 값 존재로 단언한다. */
        try await expectEventually(web,
            "Object.keys(localStorage).some((k) => k.startsWith('xita.chat.draft.') && (localStorage.getItem(k) || '').includes('[Paste #1 +25 lines]'))",
            "붙여넣기 토큰·초안 저장까지")
        let pasted = await str(web, """
            [document.querySelector('.ws-input textarea').value,
             Object.keys(localStorage).some((k) => k.startsWith('xita.chat.draft.') && (localStorage.getItem(k) || '').includes('[Paste #1 +25 lines]'))].join(' / ')
            """)
        XCTAssertTrue(pasted.hasPrefix("봐줘 [Paste #1 +25 lines] "), "긴 붙여넣기 토큰: \(pasted)")
        XCTAssertTrue(pasted.hasSuffix(" / true"), "초안에 토큰 원문이 저장됨: \(pasted)")

        // 고른 글 인용: 마지막 답의 글을 고르면 단추가 뜨고, 누르면 입력창 끝에 "> " 로 붙는다
        _ = await js(web, """
            (() => { const p = [...document.querySelectorAll('.ws-log > .msg.assistant')].pop().querySelector('.msg-body p');
              const r = document.createRange(); r.selectNodeContents(p.firstChild); const s = getSelection(); s.removeAllRanges(); s.addRange(r);
              p.dispatchEvent(new MouseEvent('mouseup', { bubbles: true })) })()
            """)
        try await expectEventually(web, "!document.querySelector('.ws-quote').hidden", "고른 글 옆 인용 단추")
        let quoteShown = await js(web, "!document.querySelector('.ws-quote').hidden") as? Bool ?? false
        XCTAssertTrue(quoteShown, "고른 글 옆에 인용 단추")
        _ = await js(web, "document.querySelector('.ws-quote').dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }))")
        try await expectEventually(web, "document.querySelector('.ws-input textarea').value.includes('> 끝났습니다')", "인용이 입력창에 붙기까지")
        let quoted = await str(web, "document.querySelector('.ws-input textarea').value")
        XCTAssertTrue(quoted.hasSuffix("\n\n> 끝났습니다\n\n"), "인용: \(quoted)")

        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }

    /// 에이전트 질문 카드와 승인 범위 (소유자 2026-11-14): 질문(하나 고르기·여러 개 고르기)과 범위가 붙은 승인 요청이 함께 오면
    /// 먼저 온 질문 카드가 입력창 자리에 뜨고, 숫자·↩ 로 답하면 `/answer` 로 질문 순서대로 보낸 뒤 승인 카드가 범위를 보인다
    func testQuestionCardThenScopedApproval() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__stubs = {}; window.__answers = []; window.__approves = [];
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          const json = (v) => Promise.resolve(new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } }));
          if (String(url).includes('/answer')) { window.__answers.push(JSON.parse(opts.body)); return json({ answered: true }) }
          if (String(url).includes('/approve')) { window.__approves.push(JSON.parse(opts.body)); return json({ answered: true }) }
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }));
            return json(v);
          } }
          return __realFetch(url, opts);
        };
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)
        _ = await js(web, #"""
            const ask = { questions: [
              { question: '어느 쪽으로 할까요?', header: '방식', options: [{ label: 'A', description: '빠름' }, { label: 'B' }] },
              { question: '범위는?', options: [{ label: '웹' }, { label: '앱' }], multi_select: true } ] };
            window.__stubs['/events'] = { __sse: [
              ['watch/turn', { input: '고를 게 있어' }],
              ['tool/call', { id: 'q1', name: 'ask_user', arguments: JSON.stringify(ask) }],
              ['approval/request', { id: 'c9', name: 'shell', summary: '$ cargo test', scope: '`cargo` 로 시작하는 명령' }],
            ].map(([e, d]) => `event: ${e}\ndata: ${JSON.stringify(d)}\n\n`).join('') }
            location.hash = '#/p/demo/chat'
            """#)
        try await expectEventually(web, "(() => { const q = document.querySelector('.ws-qcard'); return !!q && !q.hidden && q.querySelector('.ap-title')?.textContent === '질문 1/2' })()", "질문 카드가 입력창 자리에 뜰 때까지")
        _ = await js(web, "delete window.__stubs['/events']")
        let card = await str(web, """
            (() => { const q = document.querySelector('.ws-qcard'), a = document.querySelector('.ws-approval'), f = document.querySelector('.ws-input');
              return [q.hidden, a.hidden, f.hidden, q.querySelector('.ap-title')?.textContent, q.querySelector('.q-chip')?.textContent,
                q.querySelectorAll('.ap-opt').length, q.querySelector('.ap-more')?.textContent, q.querySelector('.q-desc')?.textContent].join(' | ') })()
            """)
        XCTAssertEqual(card, "false | true | true | 질문 1/2 | 방식 | 3 | +1 대기 | 빠름", "먼저 온 질문 카드가 입력창 자리에 (확인 카드는 뒤)")
        let press = { (key: String) async in
            _ = await self.js(web, "(document.activeElement || document).dispatchEvent(new KeyboardEvent('keydown', { key: '\(key)', bubbles: true, cancelable: true }))")
            try? await Task.sleep(for: .milliseconds(200))
        }
        await press("2")
        try await expectEventually(web, "document.querySelector('.ws-qcard .ap-title')?.textContent === '질문 2/2'", "두 번째 질문으로 전환")
        let second = await str(web, "[document.querySelector('.ws-qcard .ap-title')?.textContent, document.querySelectorAll('.ws-qcard .q-check').length].join(' | ')")
        XCTAssertEqual(second, "질문 2/2 | 2", "한 질문을 고르면 다음 질문 (여러 개 고르기는 체크 칸)")
        await press("Enter")
        let none = await js(web, "window.__answers.length") as? Int ?? -1
        XCTAssertEqual(none, 0, "여러 개 고르기는 하나도 안 켜면 확정하지 않는다")
        await press("1")
        await press("2")
        await press("Enter")
        try await expectEventually(web, "window.__answers.length === 1", "질문 답변 전송")
        let sent = await str(web, "JSON.stringify(window.__answers)")
        XCTAssertEqual(sent, #"[{"id":"q1","answers":[{"selected":["B"]},{"selected":["웹","앱"]}]}]"#)
        let after = await str(web, """
            (() => { const a = document.querySelector('.ws-approval');
              return [document.querySelector('.ws-qcard').hidden, a.hidden, [...document.querySelectorAll('.msg.notice')].map((n) => n.textContent).find((t) => t.startsWith('? 질문')),
                a.querySelector('[data-ap-pick="2"]')?.textContent.replace(/\\s+/g, ' ').trim(), a.querySelector('.ap-scope code')?.textContent].join(' | ') })()
            """)
        XCTAssertEqual(after, "true | false | ? 질문 · B / 웹, 앱 | ›2예, 이 세션 동안 같은 종류는 묻지 않기 · cargo 로 시작하는 명령 | cargo",
                       "답한 뒤 안내 줄, 이어서 확인 카드가 범위를 보인다")
        await press("Escape")
        try await expectEventually(web, "window.__approves.length === 1", "승인 거절 전송")
        let denied = await str(web, "JSON.stringify(window.__approves)")
        XCTAssertEqual(denied, #"[{"id":"c9","decision":"deny"}]"#)
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }

    /// 질문 선택지 글자 드래그 복사 (소유자 2026-11-25): 줄은 단추가 아니라 이름·설명을 끌어 고를 수 있고,
    /// 카드 안 글을 끌어 고른 채 누르면 답이 가지 않으며, 고른 글을 지우고 누르면 전처럼 답이 간다
    func testQuestionOptionTextIsSelectableAndASelectionClickDoesNotAnswer() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__stubs = {}; window.__answers = [];
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          const json = (v) => Promise.resolve(new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } }));
          if (String(url).includes('/answer')) { window.__answers.push(JSON.parse(opts.body)); return json({ answered: true }) }
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }));
            return json(v);
          } }
          return __realFetch(url, opts);
        };
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)
        _ = await js(web, #"""
            const ask = { questions: [
              { question: '어떻게 진행할까요?', options: [{ label: '빠르게 진행', description: '한 번에 끝낸다' }, { label: '천천히 확인' }] } ] };
            window.__stubs['/events'] = { __sse: [
              ['watch/turn', { input: '고를 게 있어' }],
              ['tool/call', { id: 'q1', name: 'ask_user', arguments: JSON.stringify(ask) }],
            ].map(([e, d]) => `event: ${e}\ndata: ${JSON.stringify(d)}\n\n`).join('') }
            location.hash = '#/p/demo/chat'
            """#)
        try await expectEventually(web, "(() => { const q = document.querySelector('.ws-qcard'); return !!q && !q.hidden && q.querySelector('.ap-title')?.textContent === '질문' })()", "질문 카드가 입력창 자리에 뜰 때까지")
        _ = await js(web, "delete window.__stubs['/events']")
        // 줄은 단추가 아니다 — 브라우저는 단추 안 글의 마우스 선택을 막는다 (WebKit 은 userSelect 계산 값을 돌려주지 않으므로 요소로 본다)
        let shape = await str(web, """
            (() => { const rows = document.querySelectorAll('.ws-qcard .ap-opt');
              return [rows.length, rows[0].tagName, rows[0].getAttribute('role'), rows[0].matches('button, [disabled]')].join(' | ') })()
            """)
        XCTAssertEqual(shape, "3 | DIV | option | false", "선택지 줄은 글을 끌어 고를 수 있는 줄 (단추 아님)")
        let dragged = await str(web, """
            (() => { const row = document.querySelectorAll('.ws-qcard .ap-opt')[0];
              const sel = getSelection(); sel.removeAllRanges();
              const range = document.createRange(); range.selectNodeContents(row.querySelector('.q-opt')); sel.addRange(range);
              const picked = String(sel).length > 10;
              row.click();
              return [picked, window.__answers.length].join(' | ') })()
            """)
        XCTAssertEqual(dragged, "true | 0", "이름·설명이 선택되고, 고른 글이 남아 있는 누름은 답으로 보지 않는다")
        _ = await js(web, """
            (() => { getSelection().removeAllRanges();
              document.querySelectorAll('.ws-qcard .ap-opt')[0].click();
              return window.__answers.length })()
            """)
        try await expectEventually(web, "window.__answers.length === 1", "고른 글을 지우고 누르면 답이 간다")
        let sent = await str(web, "JSON.stringify(window.__answers)")
        XCTAssertEqual(sent, #"[{"id":"q1","answers":[{"selected":["빠르게 진행"]}]}]"#)
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }

    /// 다시 붙은 화면 (소유자 2026-11-16): 데몬이 다시 보낸 질문 카드(replay)는 대화에 도구 줄 없이 카드로만 뜨고,
    /// 데몬 릴리스가 이 페이지를 받을 때와 다르면 새로고침 안내 띠가 뜬다
    func testReplayedQuestionCardAndUpdateBanner() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__stubs = {};
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }));
            return Promise.resolve(new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } }));
          } }
          return __realFetch(url, opts);
        };
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)
        _ = await js(web, #"""
            const ask = { questions: [{ question: '어느 쪽으로 할까요?', options: [{ label: 'A' }, { label: 'B' }] }] };
            window.__stubs['/health'] = { ok: true, release: '9.9.9-test', version: '9.9.9' };
            window.__stubs['/events'] = { __sse: [
              ['watch/turn', { input: '고를 게 있어' }],
              ['tool/call', { id: 'c0', name: 'shell', arguments: JSON.stringify({ command: 'ls' }) }],
              ['tool/call', { id: 'q1', name: 'ask_user', arguments: JSON.stringify(ask), replay: true }],
            ].map(([e, d]) => `event: ${e}\ndata: ${JSON.stringify(d)}\n\n`).join('') }
            location.hash = '#/p/demo/chat'
            """#)
        try await expectEventually(web, "(() => { const q = document.querySelector('.ws-qcard'); return !!q && !q.hidden && q.querySelector('.ap-title')?.textContent === '질문' })()", "다시 받은 질문 카드가 뜰 때까지")
        let got = await str(web, """
            (() => { const lines = [...document.querySelectorAll('.tg-line')].map((l) => l.textContent);
              const s = document.querySelector('.ws-stale'), q = document.querySelector('.ws-qcard');
              return [q.hidden, q.querySelector('.ap-title')?.textContent, lines.some((t) => t.includes('shell')),
                lines.some((t) => t.includes('ask_user')), s.hidden, s.textContent.replace(/\\s+/g, ' ').trim()].join(' | ') })()
            """)
        XCTAssertEqual(got, "false | 질문 | true | false | false | xita 가 새 버전으로 업데이트됐습니다 · 새로고침",
                       "다시 받은 질문은 카드만 (셸 줄은 있고 ask_user 줄은 없다), 릴리스가 바뀌면 새로고침 띠")
        // 다른 화면이 먼저 답하면(card/closed) 이 화면의 질문 카드도 닫힌다 — 지켜보기가 3초 뒤 다시 붙으며 받는다
        _ = await js(web, #"window.__stubs['/events'] = { __sse: 'event: card/closed\ndata: {"type":"card/closed","id":"q1","kind":"question"}\n\n' }"#)
        try await expectEventually(web, "document.querySelector('.ws-qcard').hidden && !document.querySelector('.ws-input').hidden", timeout: 20, "다른 화면이 답해 카드가 닫히기까지")
        _ = await js(web, "delete window.__stubs['/events']")
        let closed = await str(web, "[document.querySelector('.ws-qcard').hidden, document.querySelector('.ws-input').hidden].join(' | ')")
        XCTAssertEqual(closed, "true | false", "카드가 닫히고 입력창이 돌아온다")
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }

    /// 다시 붙은 턴의 "작업 중" 시계는 서버 시작 시각부터 (소유자 2026-11-16): 작업 중 새로고침해도 턴을 시작한 화면과
    /// 같은 경과를 보인다. watch/turn 이 t(epoch ms)를 주면 65초 전 시작 턴은 "1분 5초"처럼 1분 대부터 보인다.
    func testWatchedTurnClockStartsAtServerTime() async throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": "product", "target_id": "demo",
            "base_revision": 0, "kind": "create",
            "fields": [["name", "Demo"], ["status", "production"], ["app_type", "OTHER"], ["repo_path", dir]],
        ])
        let cfg = WKWebViewConfiguration()
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__stubs = {};
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          const json = (v) => Promise.resolve(new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } }));
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }));
            return json(v);
          } }
          return __realFetch(url, opts);
        };
        window.__sse = (list) => ({ __sse: list.map(([e, d]) => `event: ${e}\ndata: ${JSON.stringify(d)}\n\n`).join('') });
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)

        // 다시 붙는 화면: 65초 전에 시작해 아직 도는 턴 — 서버가 시작 시각 t 를 준다
        _ = await js(web, """
            window.__stubs['/events'] = window.__sse([
              ['watch/turn', { input: '긴 작업', t: Date.now() - 65000 }],
              ['reasoning', { text: '돌아가는 중' }],
            ])
            location.hash = '#/p/demo/chat'
            """)
        try await expectEventually(web, "!!document.querySelector('.ws-busy .ws-elapsed') && !!document.querySelector('details.msg.turn-work')", "서버 시작 시각부터 세는 진행 줄·과정 상자")
        let running = await str(web, """
            [document.querySelector('.ws-busy .ws-elapsed')?.textContent,
             document.querySelector('details.msg.turn-work summary')?.textContent].join(' | ')
            """)
        XCTAssertTrue(running.range(of: #"^작업 중 · 1:0\d \| 작업 중 · 1분 \d초$"#, options: .regularExpression) != nil,
                      "진행 줄·과정 상자 머리 모두 서버 시작 시각(65초 전)부터 센다: \(running)")
        // 끝나면 진행 줄이 사라진다
        _ = await js(web, """
            window.__stubs['/events'] = window.__sse([
              ['text', { text: '끝났습니다' }],
              ['summary', { reason: 'Completed' }],
            ])
            """)
        // 끝나면 진행 줄이 사라진다 — 지켜보기는 몇 초 뒤 다시 붙어 종료 이벤트를 받으므로(같은 파일의 3.5초 대기와 같은 근거)
        // 한 번 재보지 않고 5초 안에 사라지는지 투표한다. 전체 suite 를 돌리면 WKWebView 가 늦게 재접속해 1.2초 안에 안 사라진 적이 있다.
        var gone = ""
        for _ in 0..<20 where gone != "gone" {
            try await Task.sleep(for: .milliseconds(250))
            gone = await str(web, "!document.querySelector('.ws-busy') ? 'gone' : 'still'")
        }
        XCTAssertEqual(gone, "gone", "턴이 끝나면 진행 줄이 사라진다")
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "")
    }

    /// JS 문자열 글자 (따옴표·줄바꿈 escape)
    private func jsonString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }
}
