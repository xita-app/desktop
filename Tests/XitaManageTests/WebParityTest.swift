import XCTest
import WebKit
@testable import XitaCoreBridge

/// 웹·앱 패리티 (소유자 2026-11-17): ① 제품 상단 '현황 | 만드는 중 | 채팅' 전환 ② 사이드바 에이전트 섹션
/// ③ 탐색기 줄번호·그림 렌더링. 실제 데몬 + WebKit 으로 확인한다.
@MainActor
final class WebParityTest: DaemonCase {
    /// 1x1 투명 PNG
    private let png1x1 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    private func op(_ target: String, _ id: String, _ fields: [String: String]) throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": target, "target_id": id,
            "base_revision": 0, "kind": "create", "fields": fields.map { [$0.key, $0.value] },
        ])
    }

    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    /// 오류를 모으고 URL 별 응답 스텁(window.__stubs)을 쓰는 WKWebView 로 웹을 띄운다
    private func openWeb() async -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let catcher = """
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
        """
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try? await waitForAppReady(web)
        return web
    }

    /// 데몬 홈에 세션 기록을 깐다 (목록 API 가 읽는 모양: cwd 파일 + 첫 메시지 jsonl)
    private func seedSession(_ id: String, cwd: String, title: String, age: TimeInterval = 0) throws {
        let s = home + "/sessions/" + id
        try FileManager.default.createDirectory(atPath: s, withIntermediateDirectories: true)
        try cwd.write(toFile: s + "/cwd", atomically: true, encoding: .utf8)
        try ("{\"type\":\"user/message\",\"text\":\"\(title)\"}\n").write(toFile: s + "/session.v1.jsonl", atomically: true, encoding: .utf8)
        if age > 0 {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: s + "/session.v1.jsonl")
        }
    }

    func testProductModeSwitchHasBuildingBetween() async throws {
        try op("product", "demo", ["name": "Demo", "status": "production", "app_type": "OTHER", "repo_path": dir])
        let web = await openWeb()
        _ = await js(web, "location.hash = '#/p/demo'")
        try await Task.sleep(for: .milliseconds(1200))
        // 상단 전환은 현황 | 만드는 중 | 채팅 순서
        let labels = await str(web, "[...document.querySelectorAll('.page-head .segmented button')].map(b => b.textContent).join('|')")
        XCTAssertEqual(labels, "현황|만드는 중|채팅", labels)
        // 하위 탭에는 만드는 중이 없다
        let tabs = await str(web, "[...document.querySelectorAll('#main .tabs button')].map(b => b.textContent).join('|')")
        XCTAssertFalse(tabs.contains("만드는 중"), tabs)
        XCTAssertTrue(tabs.contains("개요"), tabs)
        // 만드는 중으로 가면 하위 탭 줄이 숨고 진행 중 화면이 뜬다
        _ = await js(web, "document.querySelector('.page-head .segmented button[data-go=\"#/p/demo/building\"]').click()")
        try await Task.sleep(for: .milliseconds(1200))
        let building = await str(web, "document.querySelector('#main').innerText")
        XCTAssertTrue(building.contains("진행 중"), String(building.prefix(200)))
        let noTabs = await js(web, "!document.querySelector('#main .tabs')") as? Bool ?? false
        XCTAssertTrue(noTabs, "만드는 중인데 하위 탭 줄이 보인다")
        let onLabel = await str(web, "document.querySelector('.page-head .segmented button.on')?.textContent || ''")
        XCTAssertEqual(onLabel, "만드는 중")
        // 채팅 머리에도 같은 전환 (채팅이 선택됨)
        _ = await js(web, "location.hash = '#/p/demo/chat'")
        try await Task.sleep(for: .milliseconds(2500))
        let chatLabels = await str(web, "[...document.querySelectorAll('.ws-top .segmented button')].map(b => b.textContent).join('|')")
        XCTAssertEqual(chatLabels, "현황|만드는 중|채팅", chatLabels)
        let chatOn = await str(web, "document.querySelector('.ws-top .segmented button.on')?.textContent || ''")
        XCTAssertEqual(chatOn, "채팅")
        // 사이드바에서 제품을 누르면 마지막으로 본 화면(만드는 중)으로 열린다
        _ = await js(web, "location.hash = '#/p/demo/building'")
        try await Task.sleep(for: .milliseconds(1200))
        _ = await js(web, "location.hash = '#/home'")
        try await Task.sleep(for: .milliseconds(800))
        _ = await js(web, "document.querySelector('#nav a[href=\"#/p/demo\"]').click()")
        try await Task.sleep(for: .milliseconds(1200))
        let back = await str(web, "document.querySelector('#main').innerText")
        XCTAssertTrue(back.contains("진행 중"), "마지막 화면(만드는 중)으로 열리지 않았다: \(back.prefix(120))")
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertTrue(errs.isEmpty, errs)
    }

    func testAgentsSectionShowsActiveSessionsAndOpensChat() async throws {
        try op("product", "demo", ["name": "Demo", "status": "production", "app_type": "OTHER", "repo_path": dir])
        // 세션 cwd 는 실경로(/private/var…)로 깐다 — 제품 저장소(/var…)와 글자가 달라도 같은 폴더로 알아봐야 한다
        guard let rp = realpath(dir, nil) else { return XCTFail("realpath \(dir)") }
        let real = String(cString: rp)
        free(rp)
        try seedSession("s-live", cwd: real, title: "탐색기 작업", age: 0)
        try seedSession("s-old", cwd: real, title: "오래된 대화", age: 600)
        let web = await openWeb()
        try await Task.sleep(for: .milliseconds(1500))
        // 방금 움직인 세션만 보인다 (5분 지난 것은 빠진다)
        let nav = await str(web, "document.querySelector('#nav-agents')?.innerText || ''")
        XCTAssertTrue(nav.contains("에이전트 1"), nav)
        XCTAssertTrue(nav.contains("탐색기 작업"), nav)
        XCTAssertFalse(nav.contains("오래된 대화"), nav)
        // 방금(45초 안) 움직였으니 초록점
        let dot = await str(web, "document.querySelector('#nav-agents .dot')?.getAttribute('style') || ''")
        XCTAssertTrue(dot.contains("--green"), dot)
        // 누르면 그 제품 채팅에서 그 세션이 열린다 (주소에서 세션은 빠진다)
        let href = await str(web, "document.querySelector('#nav-agents a')?.getAttribute('href') || ''")
        XCTAssertEqual(href, "#/p/demo/chat/s-live", href)
        _ = await js(web, "document.querySelector('#nav-agents a').click()")
        try await Task.sleep(for: .milliseconds(2500))
        let hash = await str(web, "location.hash")
        XCTAssertTrue(hash.hasPrefix("#/p/demo/chat"), hash)
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertTrue(errs.isEmpty, errs)
    }

    /* 탐색기 코드 에디터 (소유자 2026-11-17): 글 파일은 에디터 iframe, 그림은 <img>.
     * 에디터 페이지 자체(색상·저장·단축키·변경 보호)는 testEditorPage 에서 직접 검증한다. */
    func testExplorerShowsEditorAndRendersImage() async throws {
        try op("product", "demo", ["name": "Demo", "status": "production", "app_type": "OTHER", "repo_path": dir])
        try "alpha\nbeta\ngamma\n".write(toFile: dir + "/code.txt", atomically: true, encoding: .utf8)
        try Data(base64Encoded: png1x1)?.write(to: URL(fileURLWithPath: dir + "/pic.png"))
        let web = await openWeb()
        _ = await js(web, "location.hash = '#/p/demo/chat'")
        try await Task.sleep(for: .milliseconds(2500))
        // 사이드바 기본 안 열림(2026-11-27)이라 먼저 연다
        _ = await js(web, "document.querySelector('[data-ws=\"side\"]').click()")
        try await Task.sleep(for: .milliseconds(500))
        _ = await js(web, "document.querySelector('[data-side=\"files\"]').click()")
        try await Task.sleep(for: .milliseconds(1200))
        _ = await js(web, "document.querySelector('.ws-file[data-path$=\"code.txt\"]')?.click()")
        try await Task.sleep(for: .milliseconds(1000))
        // 에디터 iframe 이 뜨고 주소에 파일이 실린다
        let edState = await str(web, """
        (() => { const f = document.querySelector('.ws-editor');
          return [f && !f.hidden, (f?.src || '').includes('editor.html'), (f?.src || '').includes('code.txt')].join('|') })()
        """)
        XCTAssertEqual(edState, "true|true|true", edState)
        // iframe 안에서 CodeMirror 가 파일을 읽는다 (같은 출처라 contentDocument 접근 가능)
        var value = ""
        for _ in 0..<10 {
            value = await str(web, "document.querySelector('.ws-editor')?.contentDocument?.querySelector('.CodeMirror')?.CodeMirror?.getValue() || ''")
            if !value.isEmpty { break }
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTAssertEqual(value, "alpha\nbeta\ngamma\n")
        // 그림 파일은 <img> 로 그려지고 에디터는 숨는다
        _ = await js(web, "document.querySelector('.ws-file[data-path$=\"pic.png\"]')?.click()")
        try await Task.sleep(for: .milliseconds(1200))
        let imgState = await str(web, """
        (() => { const box = document.querySelector('.ws-img'); const img = box?.querySelector('img');
          return [box && !box.hidden, img?.src.slice(0, 14), img?.naturalWidth, document.querySelector('.ws-editor').hidden].join('|') })()
        """)
        XCTAssertEqual(imgState, "true|data:image/png|1|true", imgState)
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertTrue(errs.isEmpty, errs)
    }

    /* 에디터 페이지 직접 검증 (소유자 2026-11-17): syntax 색상·줄번호·편집 저장·Home/End 단축키·저장 안 한 글 보호 */
    func testEditorPage() async throws {
        let jsPath = dir + "/sample.js"
        try "const a = 1\nfunction f() { return a }\n".write(toFile: jsPath, atomically: true, encoding: .utf8)
        try "other\n".write(toFile: dir + "/other.txt", atomically: true, encoding: .utf8)
        let cfg = WKWebViewConfiguration()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: cfg)
        let token = XitaBridge.token ?? ""
        let path = jsPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jsPath
        let url = URL(string: XitaBridge.base.appendingPathComponent("app/editor.html").absoluteString + "#token=\(token)&path=\(path)&theme=light")!
        web.load(URLRequest(url: url))
        try await Task.sleep(for: .seconds(2))
        // 내용·줄번호·색상
        let state = await str(web, """
        (() => { const cm = document.querySelector('.CodeMirror')?.CodeMirror; if (!cm) return 'no cm';
          return [cm.getValue() === 'const a = 1\\nfunction f() { return a }\\n',
            document.querySelectorAll('.CodeMirror-linenumber').length >= 2,
            document.querySelectorAll('.cm-keyword').length >= 2].join('|') })()
        """)
        XCTAssertEqual(state, "true|true|true", state)
        // End 단축키 — 줄 중간에서 끝으로 (CodeMirror 기본 키맵)
        let endCh = await js(web, """
        (() => { const cm = document.querySelector('.CodeMirror').CodeMirror;
          cm.setCursor({ line: 0, ch: 2 });
          cm.getInputField().dispatchEvent(new KeyboardEvent('keydown', { key: 'End', code: 'End', keyCode: 35, which: 35, bubbles: true, cancelable: true }));
          return cm.getCursor().ch })()
        """) as? Int ?? -1
        XCTAssertEqual(endCh, 11, "End 가 줄 끝(11)으로 가지 않았다")
        // Home 단축키 — 줄 끝에서 처음으로
        let homeCh = await js(web, """
        (() => { const cm = document.querySelector('.CodeMirror').CodeMirror;
          cm.getInputField().dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', code: 'Home', keyCode: 36, which: 36, bubbles: true, cancelable: true }));
          return cm.getCursor().ch })()
        """) as? Int ?? -1
        XCTAssertEqual(homeCh, 0, "Home 이 줄 처음으로 가지 않았다")
        // 편집 → 저장 단추 활성 → 저장 → 디스크 반영
        _ = await js(web, """
        (() => { const cm = document.querySelector('.CodeMirror').CodeMirror;
          cm.replaceRange('2', { line: 0, ch: 10 }, { line: 0, ch: 11 }, '+input') })()
        """)
        try await Task.sleep(for: .milliseconds(300))
        let enabled = await js(web, "!document.querySelector('#ed-save').disabled") as? Bool ?? false
        XCTAssertTrue(enabled, "편집했는데 저장 단추가 비활성")
        _ = await js(web, "document.querySelector('#ed-save').click()")
        try await Task.sleep(for: .milliseconds(800))
        let disk = try String(contentsOfFile: jsPath, encoding: .utf8)
        XCTAssertTrue(disk.hasPrefix("const a = 2"), disk)
        let status = await str(web, "document.querySelector('.ed-status').textContent")
        XCTAssertTrue(status.contains("저장됨"), status)
        // 저장 안 한 글이 있으면 파일 전환 때 확인 바가 뜬다 (취소하면 그대로)
        _ = await js(web, """
        (() => { const cm = document.querySelector('.CodeMirror').CodeMirror;
          cm.replaceRange('!', { line: 0, ch: 0 }, { line: 0, ch: 0 }, '+input');
          window.postMessage({ type: 'open', path: '\(dir)/other.txt', line: 0 }, location.origin) })()
        """)
        try await Task.sleep(for: .milliseconds(500))
        let guardShown = await js(web, "!document.querySelector('#ed-guard').hidden") as? Bool ?? false
        XCTAssertTrue(guardShown, "저장 안 한 글인데 확인 바가 안 떴다")
        _ = await js(web, "document.querySelector('#guard-cancel').click()")
        try await Task.sleep(for: .milliseconds(300))
        let kept = await str(web, "document.querySelector('.CodeMirror').CodeMirror.getValue().slice(0, 1)")
        XCTAssertEqual(kept, "!", "취소했는데 글이 바뀌었다")
    }

    /* 입력창 모양 (소유자 2026-11-17): 상하 패딩 10 · 최소 높이 70 · 글자 13px.
     * 한 줄에서는 여러 줄 판정이 아니어야 하고(최소 높이가 한 줄 공식보다 커도), 개행하면 여러 줄이 된다. */
    func testInputBoxGeometry() async throws {
        try op("product", "demo", ["name": "Demo", "status": "production", "app_type": "OTHER", "repo_path": dir])
        let web = await openWeb()
        _ = await js(web, "location.hash = '#/p/demo/chat'")
        try await Task.sleep(for: .milliseconds(2500))
        let style = await str(web, """
        (() => { const t = document.querySelector('.ws-input textarea'); const s = getComputedStyle(t);
          return [s.fontSize, s.paddingTop, s.paddingBottom, t.offsetHeight >= 70,
            !t.closest('.ws-input-row').classList.contains('multi')].join('|') })()
        """)
        XCTAssertEqual(style, "13px|10px|10px|true|true", style)
        // 개행하면 여러 줄 판정 — 단추가 바닥으로
        _ = await js(web, """
        (() => { const t = document.querySelector('.ws-input textarea'); t.value = 'a\\nb';
          t.dispatchEvent(new Event('input', { bubbles: true })) })()
        """)
        try await Task.sleep(for: .milliseconds(400))
        let multi = await js(web, "document.querySelector('.ws-input-row').classList.contains('multi')") as? Bool ?? false
        XCTAssertTrue(multi, "두 줄인데 여러 줄 판정이 아니다")
        // 다시 한 줄로 지우면 가운데 정렬로 돌아온다
        _ = await js(web, """
        (() => { const t = document.querySelector('.ws-input textarea'); t.value = '';
          t.dispatchEvent(new Event('input', { bubbles: true })) })()
        """)
        try await Task.sleep(for: .milliseconds(400))
        let back = await js(web, "!document.querySelector('.ws-input-row').classList.contains('multi')") as? Bool ?? false
        XCTAssertTrue(back, "한 줄로 돌아왔는데 여러 줄 판정이 남았다")
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertTrue(errs.isEmpty, errs)
    }

    /* 코드블록 복사 (소유자 2026-11-17 버그): 원격 주소(http://IP)는 비보안 컨텍스트라 navigator.clipboard 가 없다.
     * clipboard 를 undefined 로 흉내 내도 복사 단추가 execCommand 폴백으로 동작해야 한다 (예전엔 동기 TypeError 로 무반응). */
    func testCodeCopyWorksInInsecureContext() async throws {
        try op("product", "demo", ["name": "Demo", "status": "production", "app_type": "OTHER", "repo_path": dir])
        let web = await openWeb()
        // 채팅 열기 응답에 코드블록이 있는 답을 싣는다
        _ = await js(web, """
        const __view = { status: {}, models: [], transcript: [
          { kind: 'user', text: '코드 줘' },
          { kind: 'assistant', text: '여기 있습니다\\n```js\\nconst a = 1\\n```' } ] };
        // 지켜보기가 다시 붙으면 `/view` 로 대화를 다시 읽는다. 앞에 둔 스텁이 먼저 맞는다
        window.__stubs['/v1/sessions/s-copy/view'] = __view;
        window.__stubs['/v1/sessions'] = { id: 's-copy', view: __view };
        Object.defineProperty(navigator, 'clipboard', { get: () => undefined, configurable: true });
        window.__copied = null;
        const __origExec = document.execCommand.bind(document);
        document.execCommand = (cmd) => { if (cmd === 'copy') { window.__copied = document.activeElement?.value ?? ''; return true } return __origExec(cmd) };
        location.hash = '#/p/demo/chat'
        """)
        try await Task.sleep(for: .milliseconds(2500))
        let hasCopy = await js(web, "!!document.querySelector('.md-copy')") as? Bool ?? false
        XCTAssertTrue(hasCopy, "코드블록 복사 단추가 없다")
        _ = await js(web, "document.querySelector('.md-copy').click()")
        try await Task.sleep(for: .milliseconds(600))
        let state = await str(web, """
        (() => { const b = document.querySelector('.md-copy');
          return [window.__copied, b?.textContent, !!document.querySelector('#toasts .toast.ok')].join('|') })()
        """)
        XCTAssertEqual(state, "const a = 1|복사됨|true", state)
        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertTrue(errs.isEmpty, errs)
    }
}
