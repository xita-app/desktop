import XCTest
import WebKit
@testable import XitaCoreBridge
@testable import XitaManage

/// xita 웹 'AI 사용량' (소유자 2026-11-26): 사이드바에 'AI 사용량' 이 '활동' 바로 아래에 있고, `#/usage` 에서 provider 카드마다
/// 사용률·초기화까지 남은 시간·예상 소진 문구가 보인다. 가져오지 못한 provider 는 상태별 우리말로만 안내하고 서버의 오류 문구는
/// 내보내지 않으며, '새로 고침'은 `?refresh=1` 로 다시 읽는다. 화면의 `/v1/usage` 는 가짜 응답으로 바꿔 끼운다 (바깥 조회 없음).
/// 실제 데몬의 `GET /v1/usage` 는 provider 가 없을 때 빈 목록을 주는지만 따로 본다.
@MainActor
final class WebUsageTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    /// JS 문자열 글자 (따옴표·줄바꿈 escape)
    private func jsonString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    private func json(_ object: Any) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8) ?? "{}"
    }

    /// 계약 모양의 가짜 응답. 남은 시간은 화면이 `fetched_at` 기준으로 계산하므로 고정 시각을 쓴다
    private func reply(fetched: Int, fiveHourPercent: Double) -> String {
        func window(_ kind: String, _ label: String, percent: Double, used: Int, total: Int, resets: Int?, minutes: Int?, pace: [String: Any]) -> [String: Any] {
            [
                "kind": kind, "label": label, "used_percent": percent, "used": used, "total": total,
                "resets_at": resets.map { $0 as Any } ?? NSNull(), "window_minutes": minutes.map { $0 as Any } ?? NSNull(), "pace": pace as Any,
            ]
        }
        let zaiWindows: [[String: Any]] = [
            window("session", "5시간", percent: fiveHourPercent, used: 320, total: 524, resets: fetched + 7_980, minutes: 300,
                   pace: ["expected_percent": 58.0, "eta_at": fetched + 20_400, "lasts_to_reset": false, "stage": "slightly_ahead"]),
            window("weekly", "주간", percent: 12.0, used: 600, total: 5_000, resets: fetched + 183_600, minutes: 10_080,
                   pace: ["expected_percent": 20.0, "eta_at": NSNull(), "lasts_to_reset": true, "stage": "behind"]),
        ]
        let providers: [[String: Any]] = [
            ["id": "zai", "name": "Z.ai Coding Plan", "kind": "zai", "state": "ok", "error": NSNull(), "updated_at": fetched - 180, "windows": zaiWindows],
            ["id": "ali", "name": "Alibaba Token Plan", "kind": "alibaba", "state": "unsupported", "error": "RAW_ERROR ali", "updated_at": NSNull(), "windows": [[String: Any]]()],
            ["id": "misc", "name": "mine", "kind": "unsupported", "state": "unsupported", "error": "RAW_ERROR misc", "updated_at": NSNull(), "windows": [[String: Any]]()],
            ["id": "sub", "name": "Claude subscription (Claude Code login)", "kind": "claude", "state": "login_required", "error": "RAW_ERROR sub", "updated_at": NSNull(), "windows": [[String: Any]]()],
            ["id": "broken", "name": "broken", "kind": "zai", "state": "error", "error": "RAW_ERROR broken", "updated_at": NSNull(), "windows": [[String: Any]]()],
        ]
        return json(["fetched_at": fetched, "providers": providers])
    }

    func testSidebarAndUsagePage() async throws {
        // 실제 데몬: provider 가 없는 임시 홈에서는 빈 목록 (같은 맥·토큰으로만 읽는다)
        let live = (try? XitaBridge().call("GET", "/v1/usage")) ?? [:]
        XCTAssertEqual((live["providers"] as? [Any])?.count, 0, "provider 가 없으면 빈 목록: \(live)")
        XCTAssertTrue(live["fetched_at"] is NSNumber, "fetched_at 은 초 단위 시각: \(live)")

        let fetched = 1_800_000_000
        let cfg = WKWebViewConfiguration()
        // 오류 모으기 + `/v1/usage` 가짜 응답 (차례로 꺼내고, 비면 마지막 것을 준다) + 부른 주소 기록
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.__usageCalls = []; window.__usageReplies = [];
        const __realFetch = window.fetch.bind(window);
        window.fetch = (url, opts) => {
          if (String(url).includes('/v1/usage')) {
            window.__usageCalls.push(String(url));
            const body = window.__usageReplies.length > 1 ? window.__usageReplies.shift() : window.__usageReplies[0];
            return Promise.resolve(new Response(body, { status: 200, headers: { 'Content-Type': 'application/json' } }));
          }
          return __realFetch(url, opts);
        };
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)

        // 사이드바: '활동' 바로 아래 'AI 사용량'. 화면을 열기 전에는 usage 를 읽지 않는다
        let nav = await str(web, "[...document.querySelectorAll('#nav .nav-item')].map((a) => (a.getAttribute('href') || '') + '=' + a.querySelector('.label')?.textContent).join(',')")
        XCTAssertTrue(nav.contains("#/activity=활동,#/usage=AI 사용량"), "사이드바: \(nav)")
        let before = await js(web, "window.__usageCalls.length") as? Int
        XCTAssertEqual(before, 0, "다른 화면에서는 usage 를 읽지 않는다")

        _ = await js(web, "window.__usageReplies = [\(jsonString(reply(fetched: fetched, fiveHourPercent: 61.0))), \(jsonString(reply(fetched: fetched, fiveHourPercent: 84.0)))]; location.hash = '#/usage'")
        try await expectEventually(web, "document.querySelectorAll('.usage-card').length === 5", "AI 사용량 카드 5개")

        // 보통 카드: 이름·종류·상태, 창마다 퍼센트·초기화까지·예상 소진, 업데이트
        let card = await str(web, "(() => { const c = document.querySelector('.usage-card[data-usage=\"zai\"]'); return c ? c.textContent.replace(/\\s+/g, ' ').trim() : 'no card' })()")
        XCTAssertTrue(card.contains("Z.ai Coding Plan") && card.contains("정상"), "이름·상태: \(card)")
        XCTAssertTrue(card.contains("61%") && card.contains("2시간 13분 뒤 초기화"), "5시간 창: \(card)")
        XCTAssertTrue(card.contains("지금 페이스면 약 5시간 40분 뒤 소진 예상"), "초기화 전에 소진 예상: \(card)")
        XCTAssertTrue(card.contains("12%") && card.contains("2일 3시간 뒤 초기화") && card.contains("지금 페이스면 초기화까지 충분합니다"), "주간 창: \(card)")
        XCTAssertTrue(card.contains("업데이트 3분 전"), "마지막 받은 시각: \(card)")
        let bars = await str(web, "[...document.querySelectorAll('.usage-card[data-usage=\"zai\"] .usage-bar > i')].map((i) => i.style.width).join('|')")
        XCTAssertEqual(bars, "61%|12%", "진행 막대는 사용률만큼")
        // 퍼센트는 제목 줄이 아니라 막대와 같은 줄의 오른쪽 끝에 (소유자 2026-11-26)
        let pcts = await str(web, "[...document.querySelectorAll('.usage-card[data-usage=\"zai\"] .usage-bar-row .usage-pct')].map((e) => e.textContent).join('|')")
        XCTAssertEqual(pcts, "61%|12%")
        let heads = await str(web, "[...document.querySelectorAll('.usage-card[data-usage=\"zai\"] .usage-win-head')].map((h) => h.textContent).join('|')")
        XCTAssertEqual(heads, "5시간|주간", "제목 줄에는 창 이름만")

        // 가져오지 못한 종류: 상태별 우리말만 (서버의 오류 문구를 그대로 보이지 않는다)
        let notes = await str(web, "[...document.querySelectorAll('.usage-card')].map((c) => c.dataset.usage + ':' + (c.querySelector('.chip')?.textContent || '') + ':' + (c.querySelector('.empty')?.textContent || '')).join(' | ')")
        XCTAssertTrue(notes.contains("ali:조회 불가:이 모델 연결의 사용량은 조회할 수 없습니다 — 토큰 플랜은 bl CLI 가, 코딩 플랜은 코딩 플랜 키가 필요합니다"), "Alibaba: \(notes)")
        XCTAssertTrue(notes.contains("misc:조회 불가:이 모델 연결은 사용량 조회를 지원하지 않습니다"), "조회 방법 없는 provider: \(notes)")
        XCTAssertTrue(notes.contains("sub:로그인 필요:Claude Code 로그인이 필요합니다"), "Claude 구독: \(notes)")
        XCTAssertTrue(notes.contains("broken:조회 실패:사용량을 가져오지 못했습니다. 잠시 뒤 새로 고침해 주세요."), "조회 실패: \(notes)")
        let mainText = await str(web, "document.getElementById('main').textContent")
        XCTAssertFalse(mainText.contains("RAW_ERROR"), "서버의 오류 문구는 내보내지 않는다")

        // 새로 고침: 캐시를 건너뛰도록 `?refresh=1` 로 다시 읽어 바뀐 값으로 그린다
        _ = await js(web, "document.querySelector('#main [data-act=\"usage-refresh\"]').click()")
        try await expectEventually(web, "document.querySelector('.usage-card[data-usage=\"zai\"] .usage-pct')?.textContent === '84%'", "새로 고침이 바뀐 사용률을 그리기까지")
        let calls = await str(web, "window.__usageCalls.join(',')")
        // 추이(2026-12-06): 사용량을 읽을 때마다 24시간 샘플도 함께 읽는다
        XCTAssertEqual(calls, "/v1/usage,/v1/usage/trend?hours=24,/v1/usage?refresh=1,/v1/usage/trend?hours=24", "부른 주소")

        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "", "JS 오류 없음")
    }
}
