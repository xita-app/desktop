import XCTest
import WebKit
@testable import XitaCoreBridge

/// xita 웹을 실제 데몬에서 WebKit 으로 띄워 화면마다 오류 없이 그려지는지 본다 (브라우저 없는 환경의 렌더 확인)
@MainActor
final class WebSmokeTest: DaemonCase {
    private func op(_ target: String, _ id: String, _ fields: [String: String]) throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": target, "target_id": id,
            "base_revision": 0, "kind": "create", "fields": fields.map { [$0.key, $0.value] },
        ])
    }

    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    func testEveryScreenRendersWithoutErrors() async throws {
        try op("product", "demo", ["name": "Demo", "status": "production", "app_type": "ANDROID", "repo_path": dir, "github_repo": "o/r"])
        // 도구 묶음 검증용: 아직 한 번도 채팅을 안 연 제품 (지켜보기 스트림이 새로 열린다)
        try op("product", "demo2", ["name": "Demo2", "status": "production", "app_type": "OTHER", "repo_path": dir])
        try op("change", "demo-task", ["name": "Fix login", "product": "demo", "status": "BUILD", "intent": "users fail"])
        try op("release", "demo-1-0", ["name": "1.0", "version_label": "1.0", "product": "demo", "status": "PLANNED"])
        try op("milestone", "demo-m-mvp", ["name": "MVP", "product": "demo", "status": "planned"])
        try op("workbench", "memo-1", ["name": "an idea", "status": "captured"])

        let cfg = WKWebViewConfiguration()
        let catcher = """
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        // 테스트용 외부 API 스텁: window.__stubs 의 키가 URL 에 들으면 그 JSON 을 돌려준다.
        // 값이 {__sse: "..."} 면 SSE 스트림 몸통(채팅 지켜보기)을 낸다.
        window.__stubs = {};
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          for (const [k, v] of Object.entries(window.__stubs)) { if (String(url).includes(k)) {
            if (v && v.__sse) return Promise.resolve(new Response(v.__sse, { status: 200, headers: { 'Content-Type': 'text/event-stream' } }))
            return Promise.resolve(new Response(JSON.stringify(v), { status: 200, headers: { 'Content-Type': 'application/json' } }))
          } }
          return __realFetch(url, opts)
        };
        """
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)
        let routes = ["#/home", "#/tasks", "#/board", "#/p/demo", "#/p/demo/building", "#/p/demo/work", "#/p/demo/releases",
                      "#/p/demo/deploy", "#/p/demo/records", "#/p/demo/info", "#/inbox", "#/settings",
                      "#/advice", "#/revenue", "#/plan", "#/chat"]
        var report: [String] = []
        for r in routes {
            _ = await js(web, "location.hash = '\(r)'")
            try await Task.sleep(for: .milliseconds(1200))
            let text = await js(web, "document.querySelector('#main').innerText") as? String ?? ""
            let toastErr = await js(web, "[...document.querySelectorAll('#toasts .toast.error')].map(t=>t.innerText).join(' | ')") as? String ?? ""
            if text.contains("화면을 그리지 못했습니다") || !toastErr.isEmpty { report.append("\(r): \(toastErr) \(text.prefix(120))") }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { report.append("\(r): empty") }
        }
        // 할 일 상세·새 제품·메모 열기
        _ = await js(web, "location.hash = '#/p/demo/work'")
        try await Task.sleep(for: .milliseconds(1000))
        _ = await js(web, "document.querySelector('[data-act=\"task\"][data-id=\"demo-task\"]').click()")
        try await Task.sleep(for: .milliseconds(800))
        let modal = await js(web, "document.querySelector('#modal')?.innerText || ''") as? String ?? ""
        let intent = await js(web, "document.querySelector('#modal textarea[name=intent]')?.value || ''") as? String ?? ""
        XCTAssertTrue(modal.contains("완료 기준") && intent == "users fail", "task detail: \(modal.replacingOccurrences(of: "\n", with: " ").prefix(300)) / \(intent)")
        _ = await js(web, "document.querySelector('#modal [data-close]').click(); document.querySelector('[data-act=\"new-product\"]').click()")
        try await Task.sleep(for: .milliseconds(300))
        let np = await js(web, "document.querySelector('#modal')?.innerText || ''") as? String ?? ""
        XCTAssertTrue(np.contains("새 제품"), np)
        // 설정의 섹션별 모델 카드
        _ = await js(web, "document.querySelector('#modal [data-close]')?.click(); location.hash = '#/settings'")
        try await Task.sleep(for: .milliseconds(1200))
        let settings = await js(web, "document.querySelector('#main').innerText") as? String ?? ""
        XCTAssertTrue(settings.contains("섹션별 모델") && settings.contains("코드 리뷰") && settings.contains("경쟁 앱 조사") && settings.contains("정리 담당") && settings.contains("베타 업데이트 받기")
                      && settings.contains("이슈 정리") && settings.contains("자동 조사"), String(settings.prefix(400)))
        // 섹션 스위치는 바로 저장된다
        _ = await js(web, "document.querySelector('input[data-act=\"sec-on\"][data-id=\"issues\"]').click()")
        try await Task.sleep(for: .milliseconds(1000))
        let off = try XitaBridge().sectionModels().sections.first { $0.id == "issues" }?.enabled
        XCTAssertEqual(off, false, "issues switch")
        // 자동 조사를 끄면 앱이 받은 값도 꺼짐이어야 한다 (snake_case 키를 디코더가 바꿔 늘 켬으로 보이던 문제)
        XCTAssertNotEqual(try XitaBridge().sectionModels().autoResearch, false, "기본은 켬")
        try XitaBridge().setAutoResearch(false)
        XCTAssertEqual(try XitaBridge().sectionModels().autoResearch, false, "auto research off")
        try XitaBridge().setAutoResearch(true)
        // '웹 조사는 Aside 로' 스위치는 행 오른쪽 끝
        let switchGap = await js(web, """
            (() => { const s = document.querySelector('form[data-act="save-sections"] input.switch'); if (!s) return -1;
              const r = s.closest('.list-row').getBoundingClientRect(), b = s.getBoundingClientRect(); return Math.round(r.right - b.right) })()
            """) as? Int ?? -1
        XCTAssertTrue((0...2).contains(switchGap), "aside switch gap \(switchGap)")
        // Aside 모델 '직접 입력…' (2026-12-09): 고르면 예시가 있는 입력칸이 열리고, 적은 값이 저장된다 (aside 가 설치된 곳에서만 칸이 있다)
        let hasAsideModel = await js(web, "!!document.querySelector('select[name=\"aside_model\"]')") as? Bool ?? false
        if hasAsideModel {
            let hidden = await js(web, "getComputedStyle(document.querySelector('.aside-custom')).display") as? String ?? ""
            XCTAssertEqual(hidden, "none", "처음엔 입력칸이 숨어 있다")
            let opened = await js(web, """
                (() => { const s = document.querySelector('select[name="aside_model"]'); s.value = '__custom__';
                  s.dispatchEvent(new Event('change', { bubbles: true }));
                  const r = document.querySelector('.aside-custom'); const i = r.querySelector('input');
                  return [getComputedStyle(r).display, i.placeholder, r.innerText.includes('예: openai/gpt-5.6-sol')].join('|') })()
                """) as? String ?? ""
            XCTAssertEqual(opened, "flex|openai/gpt-5.6-sol|true", "직접 입력칸과 예시")
            _ = await js(web, """
                (() => { window.__asideBefore = document.querySelector('select[name="aside_model"]');
                  document.querySelector('input[name="aside_model_custom"]').value = 'openrouter/anthropic/claude-sonnet-5';
                  document.querySelector('form[data-act="save-sections"]').requestSubmit() })()
                """)
            var saved = ""
            for _ in 0..<30 where saved.isEmpty || saved == "aside/claude-sonnet-5" {
                try await Task.sleep(for: .milliseconds(100))
                saved = (try? XitaBridge().sectionModels().aside?.model) ?? ""
            }
            XCTAssertEqual(saved, "openrouter/anthropic/claude-sonnet-5", "직접 입력한 값이 저장된다")
            /* 저장 뒤 웹이 다시 그리기를 마칠 때까지 (안 기다리면 다음 화면을 덮는다).
             * 판정은 '옛 select 노드가 새 노드로 바뀌었다' (변경, 2026-12-21): 화면을 읽는 동안에는 먼저 보던 화면이 그대로 남아 있어
             * select 의 존재 여부로는 다시 그리기 전을 마친 뒤로 착각했다 — 그래서 옛 값('__custom__')을 읽었다. */
            for _ in 0..<60 {
                let done = await js(web, "document.querySelector('#toasts')?.innerText.includes('섹션별 모델을 저장했습니다') && document.querySelector('select[name=\"aside_model\"]') !== window.__asideBefore") as? Bool ?? false
                if done { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .milliseconds(300))
            let shown = await js(web, "document.querySelector('select[name=\"aside_model\"]').value") as? String ?? ""
            XCTAssertEqual(shown, "openrouter/anthropic/claude-sonnet-5", "다시 그린 화면도 직접 입력 값을 고른 상태")
            // 틀린 형식은 데몬이 예시와 함께 거절한다
            XCTAssertThrowsError(try XitaBridge().setAside(["model": "openai gpt"]))
            XCTAssertEqual(try XitaBridge().sectionModels().aside?.model, "openrouter/anthropic/claude-sonnet-5")
        }
        if let dir = ProcessInfo.processInfo.environment["XITA_WEB_SNAPSHOT"] {
            _ = await js(web, "document.querySelector('form[data-act=\"save-sections\"]').scrollIntoView()")
            try await Task.sleep(for: .milliseconds(300))
            if let img = try? await web.takeSnapshot(configuration: nil), let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("web-settings.png"))
            }
        }
        // 제품 채팅: 첨부 아이콘(글자 '그림' 없음)·멈춤 아이콘·뇌 아이콘, 한 줄 입력창에서 단추들이 글칸과 줄 맞춤(±3px), 파일 첨부 저장
        _ = await js(web, "location.hash = '#/p/demo/chat'")
        try await Task.sleep(for: .milliseconds(2500))
        let composer = await js(web, """
            (() => { const f = document.querySelector('.ws-input'); if (!f) return 'no input'; const c = (e) => { const b = e.getBoundingClientRect(); return Math.round(b.top + b.height / 2) };
              const t = c(f.querySelector('textarea')), k = c(f.querySelector('[data-ws=clip]')), s = c(f.querySelector('[data-role=send]'));
              return [f.innerText.includes('그림') ? 'has 그림' : '', f.querySelector('[data-ws=clip] svg') ? '' : 'no clip icon',
                f.querySelector('[data-ws=stop] svg') ? '' : 'no stop icon', document.querySelector('[data-ws=effort] svg') ? '' : 'no brain',
                f.querySelector('[data-role=send]').disabled ? '' : 'send not disabled on empty',
                Math.abs(t - k) <= 3 && Math.abs(t - s) <= 3 ? '' : `off center ${t} ${k} ${s}`].filter(Boolean).join(',') })()
            """) as? String ?? "?"
        XCTAssertEqual(composer, "", "composer")
        let page = await js(web, "document.scrollingElement.scrollHeight - innerHeight") as? Int ?? -1
        XCTAssertEqual(page, 0, "chat page must not scroll")
        // 최하단 이동: 사람이 위로 올리면 ↓ 단추가 뜨고, 누르면 맨 아래로 가며 숨는다.
        // 따라가기(2026-11-14): 코드가 바꾼 스크롤(휠·터치·키 없이)은 따라가기를 끄지 않는다 — 단추도 뜨지 않는다
        _ = await js(web, """
            (() => { const l = document.querySelector('.ws-log'); const d = document.createElement('div'); d.className = 'msg tmp'; d.style.height = '3000px'; d.style.flex = 'none'; l.appendChild(d);
              l.scrollTop = 0; l.dispatchEvent(new Event('scroll')) })()
            """)
        try await Task.sleep(for: .milliseconds(200))
        let codeScroll = await js(web, "document.querySelector('.ws-jump').hidden") as? Bool ?? false
        XCTAssertTrue(codeScroll, "코드가 바꾼 스크롤은 따라가기를 끄지 않는다")
        _ = await js(web, """
            (() => { const l = document.querySelector('.ws-log'); l.scrollTop = l.scrollHeight;
              l.dispatchEvent(new WheelEvent('wheel', { deltaY: -120 })); l.scrollTop = 0; l.dispatchEvent(new Event('scroll')) })()
            """)
        try await Task.sleep(for: .milliseconds(200))
        let shown = await js(web, "!document.querySelector('.ws-jump').hidden") as? Bool ?? false
        _ = await js(web, "document.querySelector('.ws-jump').click()")
        try await Task.sleep(for: .milliseconds(1200))
        let after = await js(web, """
            (() => { const l = document.querySelector('.ws-log'); const r = [document.querySelector('.ws-jump').hidden, l.scrollHeight - l.scrollTop - l.clientHeight < 80];
              document.querySelector('.ws-log .tmp').remove(); return r.join(',') })()
            """) as? String ?? ""
        XCTAssertTrue(shown, "jump button appears when scrolled up")
        XCTAssertEqual(after, "true,true", "jump scrolls to the bottom and hides")
        // 상태 줄: 모델 글자 없이 컨텍스트 링 아이콘만, 탭에 돌아오면 뒤에서 다시 맞춘다 (오류 없이)
        let status = await js(web, "document.querySelector('.ws-status').innerText + '|' + !!document.querySelector('.ws-status .ctx-ring')") as? String ?? ""
        XCTAssertTrue(status.hasSuffix("|true") && !status.contains("›"), "status: \(status)")
        _ = await js(web, "document.dispatchEvent(new Event('visibilitychange'))")
        try await Task.sleep(for: .milliseconds(800))
        let resyncErrs = await js(web, "window.__errs.join(' | ')") as? String ?? ""
        XCTAssertEqual(resyncErrs, "", "resync on return")
        let sessions = try XitaBridge().call("GET", "/v1/sessions")["sessions"] as? [[String: Any]] ?? []
        if let sid = sessions.first?["id"] as? String, let cwd = sessions.first?["cwd"] as? String {
            let r = try XitaBridge().call("POST", "/v1/sessions/\(sid)/attach", body: ["name": "../notes.txt", "data": Data("hello".utf8).base64EncodedString()])
            XCTAssertEqual(r["path"] as? String, ".xita/attachments/notes.txt")
            let saved = URL(fileURLWithPath: cwd).appendingPathComponent(".xita/attachments/notes.txt")
            XCTAssertEqual(try? String(contentsOf: saved, encoding: .utf8), "hello")
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: cwd).appendingPathComponent(".xita/attachments"))
        } else {
            XCTFail("chat opened no session")
        }
        let errs = await js(web, "window.__errs.join(' | ')") as? String ?? ""
        let main = await js(web, "document.querySelector('#nav').innerText") as? String ?? ""
        XCTAssertTrue(main.contains("작업 보드") && main.contains("Demo"), main)
        XCTAssertTrue(report.isEmpty, report.joined(separator: "\n"))
        XCTAssertTrue(errs.isEmpty, errs)

        // 이슈 → 바로 작업 시작 (실제 클릭 경로): 이슈 창 → '가져와서 시작' → 할 일 생성 + 시작 창(추가 지침 칸)
        _ = await js(web, "window.__stubs['integrations/github/issues'] = { ok: true, service: 'github', target: 'o/r', issues: [ { key: '#42', title: 'Fix login form', url: 'https://github.com/o/r/issues/42', labels: ['bug'], created_at: '2026-11-12', state: 'open', body: 'it breaks', imported: false } ] }")
        _ = await js(web, "location.hash = '#/p/demo/overview'")
        try await Task.sleep(for: .milliseconds(1500))
        _ = await js(web, "document.querySelector('[data-act=\"issues\"][data-service=\"github\"]')?.click()")
        try await Task.sleep(for: .milliseconds(900))
        var startModal = await js(web, "document.querySelector('#modal')?.innerText || ''") as? String ?? ""
        XCTAssertTrue(startModal.contains("Fix login form"), "issues modal: \(String(startModal.prefix(200)))")
        _ = await js(web, "document.querySelector('[data-act=\"issue-start\"]')?.click()")
        try await Task.sleep(for: .milliseconds(1500))
        startModal = await js(web, "document.querySelector('#modal')?.innerText || ''") as? String ?? ""
        if !startModal.contains("작업 시작") {
            let toasts = await js(web, "[...document.querySelectorAll('#toasts .toast')].map(t=>t.innerText).join(' | ')") as? String ?? ""
            startModal += " \(toasts)"
        }
        let hasInstruction = await js(web, "!!document.querySelector('#modal input[name=instruction]')") as? Bool ?? false
        XCTAssertTrue(startModal.contains("작업 시작") && startModal.contains("Fix login form"), String(startModal.prefix(200)))
        XCTAssertTrue(hasInstruction, "시작 창에 추가 지침 칸")
        // 이슈에서 만든 할 일에 이슈 주소가 남는다
        _ = await js(web, "document.querySelector('#modal [data-close]')?.click(); location.hash = '#/p/demo/work'")
        try await Task.sleep(for: .milliseconds(1500))
        let issueChangeId = await js(web, """
            [...document.querySelectorAll('[data-act="task"]')].find((a) => a.innerText.includes('Fix login form'))?.dataset.id || ''
            """) as? String ?? ""
        XCTAssertFalse(issueChangeId.isEmpty, "issue change not listed")
        if !issueChangeId.isEmpty {
            let doc = try XitaBridge().call("GET", "/v1/ws/doc/change/\(issueChangeId)")
            XCTAssertEqual((doc["fields"] as? [String: Any])?["source_url"] as? String, "https://github.com/o/r/issues/42")
        }

        // GitHub PR·Actions 상세 (실제 클릭 경로): 카드의 'PR·Actions' → 모달
        _ = await js(web, """
            window.__stubs['integrations/github/status'] = { ok: true, target: 'o/r', prs: [
                { key: '#12', title: 'Add dark mode', url: 'https://x', branch: 'feat/dark', author: 'wj', updated_at: '2026-11-12', draft: false, checks: { state: 'success', count: 2 } },
                { key: '#13', title: 'WIP something', url: 'https://x', branch: 'wip', author: 'wj', updated_at: '2026-11-12', draft: true, checks: null } ],
              runs: [ { key: '9876', name: 'CI', status: 'completed', conclusion: 'success', branch: 'main', sha: 'a1b2c3d', url: 'https://x', date: '2026-11-12', actor: 'wj' } ] }
            """)
        _ = await js(web, "location.hash = '#/p/demo/overview'")
        try await Task.sleep(for: .milliseconds(1500))
        _ = await js(web, "document.querySelector('[data-act=\"gh-status\"]')?.click()")
        try await Task.sleep(for: .milliseconds(900))
        let gh = await js(web, "document.querySelector('#modal')?.innerText || ''") as? String ?? ""
        XCTAssertTrue(gh.contains("Add dark mode") && gh.contains("초안") && gh.contains("Actions 실행") && gh.contains("통과") && gh.contains("a1b2c3d"),
                      String(gh.prefix(300)))
        _ = await js(web, "document.querySelector('#modal [data-close]')?.click()")

        // 도구 묶음 (실제 SSE 이벤트 흐름): 연속 도구가 종류별 머리("1건 탐색함 · 명령 1개 실행함 · 1개 실패", 2026-11-14 공통 규칙)로
        // 접히고 todo_write 로 펼쳐진다. 호출 인자의 비밀 키 값은 가린다. 응답 중인 턴은 펼친 과정 상자("작업 중 · …") 안에 쌓인다.
        // demo 는 위에서 이미 채팅을 열어 지켜보기가 실제 스트림을 잡고 있으니, demo2 에서 새로 연다(제품은 위에서 만들었다).
        _ = await js(web, """
            window.__stubs['/events'] = { __sse: [
              ['watch/turn', JSON.stringify({ input: '도구 돌려줘' })],
              ['tool/call', JSON.stringify({ name: 'read_file', arguments: '{"path":"src/a.rs"}' })],
              ['tool/result', JSON.stringify({ name: 'read_file', outcome: 'OK', content: 'fn main() {}' })],
              ['tool/call', JSON.stringify({ name: 'shell', arguments: '{"command":"ls","GITHUB_TOKEN":"ghp_secret"}' })],
              ['tool/result', JSON.stringify({ name: 'shell', outcome: 'ERROR', content: 'boom' })],
              ['tool/result', JSON.stringify({ name: 'todo_write', outcome: 'OK', content: '- [x] 시작' })],
              ['text', JSON.stringify({ text: '```swift\\nlet x = 1\\n```' })],
            ].map(([e, d]) => `event: ${e}\\ndata: ${d}\\n\\n`).join('') }
            location.hash = '#/p/demo2/chat'
            """)
        try await Task.sleep(for: .milliseconds(2500))
        let groupSummary = await js(web, "document.querySelector('details.msg.tool-group summary')?.textContent || ''") as? String ?? ""
        let groupOpen = await js(web, "document.querySelector('details.msg.tool-group')?.open") as? Bool ?? false
        let toolLines = await js(web, "[...document.querySelectorAll('.tg-line')].map((x) => x.textContent)") as? [String] ?? []
        XCTAssertEqual(groupSummary, "1건 탐색함 · 명령 1개 실행함 · 1개 실패", "tool group header")
        let box = await js(web, "(() => { const b = document.querySelector('details.msg.turn-work'); return b ? [b.open, b.querySelector('summary').textContent.startsWith('작업 중 · '), !!b.querySelector('.tool-group')].join(',') : 'no box' })()") as? String ?? ""
        XCTAssertEqual(box, "true,true,true", "응답 중인 턴은 펼친 과정 상자 안")
        XCTAssertTrue(toolLines.contains { $0.contains("[redacted]") } && !toolLines.contains { $0.contains("ghp_secret") }, "비밀 키 값은 가린다: \(toolLines)")
        let failTag = await js(web, "document.querySelector('.tg-line.err .tg-fail')?.textContent || ''") as? String ?? ""
        XCTAssertEqual(failTag, "실패", "실패한 결과에 '실패' 표시")
        XCTAssertTrue(groupOpen, "todo_write 결과가 오면 묶음이 펼쳐진다")
        XCTAssertTrue(toolLines.contains { $0.contains("→ read_file {\"path\"") }, "호출 줄에 인자가 보인다: \(toolLines)")
        XCTAssertTrue(toolLines.contains { $0.contains("← shell ERROR") }, "실패 줄이 결과 요약과 보인다: \(toolLines)")
        let hasErrLine = await js(web, "!!document.querySelector('.tg-line.err')") as? Bool ?? false
        XCTAssertTrue(hasErrLine, "실패 줄 표시")
        // 긴 결과는 줄 안에서 또 펼친다
        let detailClosed = await js(web, "document.querySelector('.tg-line.has-detail')?.open === false") as? Bool ?? false
        XCTAssertTrue(detailClosed, "미리보기는 기본 접힘")
        _ = await js(web, "document.querySelector('.tg-line.has-detail summary')?.click()")
        try await Task.sleep(for: .milliseconds(300))
        let preview = await js(web, "document.querySelector('.tg-line.has-detail')?.textContent || ''") as? String ?? ""
        XCTAssertTrue(preview.contains("fn main() {}"), "미리보기 펼침: \(String(preview.prefix(120)))")
        // 답 서식·줄 단추 (2026-11-13): 닫힌 코드블록은 문법 강조, 답에 복사 단추, 내 말 '다시 쓰기'는 입력창에 채우기만 한다
        let keyword = await js(web, "document.querySelector('.msg.assistant .msg-body .md-code .tk-k')?.textContent || ''") as? String ?? ""
        XCTAssertEqual(keyword, "let", "닫힌 코드블록 예약어 강조")
        let refill = await js(web, """
            (() => { const u = document.querySelector('.msg.user [data-msg-act=edit]'), c = document.querySelector('.msg.assistant [data-msg-act=copy]');
              if (!u || !c) return 'missing'; u.click(); return document.querySelector('.ws-input textarea').value })()
            """) as? String ?? ""
        XCTAssertEqual(refill, "도구 돌려줘", "다시 쓰기는 내 말을 입력창에 채운다(보내지 않는다)")
        // 진행 줄 (2026-11-14): 답 글이 흐르면 세 점만 숨고 "작업 중 · m:ss" 는 남는다
        let busyRow = await js(web, """
            (() => { const b = document.querySelector('.ws-busy'); if (!b) return 'no busy row';
              return [getComputedStyle(b.querySelector('.ws-dots')).display === 'none' ? '' : 'dots shown',
                /^작업 중 · \\d+:\\d\\d$/.test(b.querySelector('.ws-elapsed')?.textContent || '') ? '' : 'elapsed ' + b.querySelector('.ws-elapsed')?.textContent].filter(Boolean).join(',') })()
            """) as? String ?? "?"
        XCTAssertEqual(busyRow, "", "답 글이 흐르면 세 점만 숨는다")
        // / 자동완성 (2026-11-14): 데몬 view 의 내장 명령이 입력창 위에 뜨고 Tab 으로 넣는다
        _ = await js(web, """
            (() => { const t = document.querySelector('.ws-input textarea'); t.focus(); t.value = '/fo'; t.selectionStart = t.selectionEnd = 3;
              t.dispatchEvent(new Event('input', { bubbles: true })) })()
            """)
        try await Task.sleep(for: .milliseconds(400))
        let comp = await js(web, "[document.querySelector('.ws-complete').hidden, [...document.querySelectorAll('.ws-comp-label')].map((x) => x.textContent).join(' ')].join('|')") as? String ?? ""
        XCTAssertTrue(comp.hasPrefix("false|") && comp.contains("/fork"), "명령 자동완성: \(comp)")
        _ = await js(web, "document.querySelector('.ws-input textarea').dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true }))")
        try await Task.sleep(for: .milliseconds(200))
        let filled = await js(web, "[document.querySelector('.ws-input textarea').value, document.querySelector('.ws-complete').hidden].join('|')") as? String ?? ""
        XCTAssertEqual(filled, "/fork |true", "Tab 으로 넣고 닫힌다")
        _ = await js(web, "(() => { const t = document.querySelector('.ws-input textarea'); t.value = ''; t.dispatchEvent(new Event('input', { bubbles: true })) })()")
        // ⌘K 명령 팔레트 (2026-11-14): 화면·제품을 찾고 Esc 로 닫는다
        _ = await js(web, "document.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', metaKey: true, bubbles: true, cancelable: true }))")
        try await Task.sleep(for: .milliseconds(300))
        let palette = await js(web, "[...document.querySelectorAll('#modal .palette-row')].map((x) => x.textContent).join(' / ')") as? String ?? ""
        XCTAssertTrue(palette.contains("현황") && palette.contains("Demo2") && palette.contains("/fork"), "팔레트 항목: \(String(palette.prefix(300)))")
        _ = await js(web, "document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))")
        try await Task.sleep(for: .milliseconds(200))
        let closed = await js(web, "!document.getElementById('modal')") as? Bool ?? false
        XCTAssertTrue(closed, "Esc 로 팔레트를 닫는다")
        let chatErrs = await js(web, "window.__errs.join(' | ')") as? String ?? ""
        XCTAssertEqual(chatErrs, "", "채팅 동작 중 오류 없음")
        _ = await js(web, "delete window.__stubs['/events']; location.hash = '#/home'")
    }
}
