import XCTest
import WebKit
@testable import XitaCoreBridge
@testable import XitaManage

/// xita 웹 보고함 (소유자 2026-11-13): 실제 데몬에 제안 4개(제품 있음 3·없음 1)·자동 정리 기록 2개를 깔고 WebKit 으로 띄워
/// 카드 동작이 서버까지 가서 탭이 바뀌는지 본다 — 삭제(이유 필수)·나중에·할 일로·물어보기(제품 없는 제안 → 보고함 대화와 제안 막대)·
/// 다시 꺼내기·즉시 처리(모델이 없어 실패 보고로 끝난다)·기록 확인·모두 확인, 현황 요약 카드, `#/advice` → `#/desk`, 제품 개요 칸.
@MainActor
final class WebDeskTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    private func wait(_ ms: Int = 700) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    /// 서버의 보고함 (app.js 는 모듈이라 페이지 상태를 밖에서 못 읽는다 — 데몬에서 직접 읽는다)
    private func server() -> [String: Any] {
        (try? XitaBridge().call("GET", "/v1/desk")) ?? [:]
    }

    /// 보고함 상태: 탭 이름 → 그 탭의 카드 id(또는 기록 key) 목록
    private func desk(_ web: WKWebView) async -> [String: [String]] {
        let s = server()
        var out: [String: [String]] = [:]
        for k in ["decide", "working", "reports", "past"] {
            out[k] = (s[k] as? [[String: Any]] ?? []).compactMap { ($0["id"] ?? $0["key"]) as? String }
        }
        return out
    }

    /// 서버 보고함에서 제안 카드 하나 (어느 탭이든)
    private func card(_ id: String) -> [String: Any] {
        let s = server()
        for k in ["decide", "working", "reports", "past"] {
            if let c = (s[k] as? [[String: Any]] ?? []).first(where: { $0["id"] as? String == id }) { return c }
        }
        return [:]
    }

    /// 지금 화면의 알림 글 (실패 원인 보기용)
    private func toasts(_ web: WKWebView) async -> String {
        await str(web, "document.getElementById('toasts')?.textContent || ''")
    }

    private static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    private func seed() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo() // 제품 novel
        let mon = dir + "/monitor"
        try FileManager.default.createDirectory(atPath: mon, withIntermediateDirectories: true)
        let now = Date()
        let report: [String: Any] = [
            "at": Self.iso(now.addingTimeInterval(-600)), "source": "rule",
            "signals": [["key": "crash:novel", "product": "novel", "severity": "high", "title": "크래시율 높음", "detail": "1.2%"]],
            "advice": [
                ["id": "a1", "product": "novel", "kind": "revenue", "impact": "high", "title": "배너 위치 바꾸기", "why": "eCPM 하락", "action": "배너를 하단으로"],
                ["id": "a2", "product": "novel", "kind": "error", "impact": "medium", "title": "크래시 고치기", "why": "NPE 12건", "action": "널 검사"],
                ["id": "a3", "product": NSNull(), "kind": "marketing", "impact": "low", "title": "포트폴리오 정리", "why": "오래된 할 일", "action": "정리"],
                ["id": "a4", "product": "novel", "kind": "feature", "impact": "medium", "title": "오프라인 저장", "why": "리뷰 요청", "action": "초안 로컬 저장"],
            ],
            "errors": [String](),
        ]
        try JSONSerialization.data(withJSONObject: report).write(to: URL(fileURLWithPath: mon + "/latest.json"))
        let records: [[String: Any]] = [
            ["at": Self.iso(now.addingTimeInterval(-3600)), "kind": "move", "product": "novel", "target": "ai-recommendation",
             "name": "AI 추천", "from": "BUILD", "to": "SHIPPED", "reason": "커밋에 반영됨", "by": "xita", "op_id": "op-test-1"],
            ["at": Self.iso(now.addingTimeInterval(-1800)), "kind": "new", "product": "novel", "target": "novel-c-x",
             "name": "리뷰에서 온 할 일", "from": NSNull(), "to": "IDEA", "reason": "별점 2 리뷰 3건", "by": "xita", "op_id": "op-test-2"],
        ]
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try (lines.joined(separator: "\n") + "\n").write(toFile: mon + "/autopilot.jsonl", atomically: true, encoding: .utf8)
    }

    func testDeskPageActions() async throws {
        try seed()
        let cfg = WKWebViewConfiguration()
        let catcher = #"""
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        window.confirm = () => true;
        """#
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try await waitForAppReady(web)

        // 옛 제안 주소는 보고함으로
        _ = await js(web, "location.hash = '#/advice'")
        await wait(1200)
        let hash = await str(web, "location.hash")
        XCTAssertEqual(hash, "#/desk", "#/advice → #/desk")

        // 결정할 것: 앱마다 보고 하나(그 앱의 제안 전부), 제품 없는 제안은 한 장. 탭 숫자 = 정할 보고, 사이드바 배지 = 결정할 것 + 답할 보고(자동 기록 제외)
        let first = await str(web, """
            (() => { const ids = [...document.querySelectorAll('[data-desk-list="decide"] .desk-card')].map(c => c.dataset.card).join(',');
              const tab = (document.querySelector('[data-desk-tab="decide"]')?.textContent || '').match(/\\((\\d+)\\)/)?.[1] || '?';
              const badge = [...document.querySelectorAll('#nav .nav-item')].find(a => a.textContent.includes('보고함'))?.querySelector('.badge')?.textContent || '';
              const groups = document.querySelectorAll('.desk-group').length;
              return [ids, tab === '2' ? 'tab ok' : 'tab ' + tab, badge === '2' ? 'badge ok' : 'badge ' + badge, groups === 0 ? 'no approvals' : 'groups ' + groups].join('|') })()
            """)
        XCTAssertEqual(first, "a1,a2,a4,a3|tab ok|badge ok|no approvals")
        let next = await str(web, "[...document.querySelectorAll('[data-fold=\"backlog\"] .desk-card')].map(c => c.dataset.card).join(',')")
        XCTAssertEqual(next, "", "한 앱의 제안은 다음 보고로 갈라지지 않는다")
        let approve = await str(web, "[...document.querySelectorAll('[data-card=\"a1\"] .desk-tools button')].map(b => b.textContent).join(',')")
        XCTAssertTrue(approve.contains("승인,작업만 하고 배포 안 함"), approve)
        // 앱 보고 카드: 항목 셋이 켜져 있고, 하나를 빼면 승인 개수가 준다. 다시 그려도 뺀 것이 남는다
        let app = "document.querySelector('[data-desk-list=\"decide\"] .desk-app[data-app=\"novel\"]')"
        let button = "\(app).querySelector('[data-mode=\"ship\"]').textContent.trim()"
        let before = await str(web, "[...\(app).querySelectorAll('[data-desk-pick]')].map(i => i.dataset.deskPick + i.checked).join(',') + '|' + \(button)")
        XCTAssertEqual(before, "a1true,a2true,a4true|3건 승인")
        _ = await js(web, "\(app).querySelector('[data-desk-pick=\"a2\"]').click()")
        await wait(200)
        let after = await str(web, "[...\(app).querySelectorAll('[data-desk-pick]')].map(i => i.dataset.deskPick + i.checked).join(',') + '|' + \(button)")
        XCTAssertEqual(after, "a1true,a2false,a4true|2건 승인")
        _ = await js(web, "\(app).querySelector('[data-desk-pick=\"a2\"]').click()")
        await wait(200)

        // 삭제: 이유 없이 보내면 거절(빨간 글), 이유·메모를 넣으면 지난 것으로
        _ = await js(web, "document.querySelector('[data-act=\"desk-delete\"][data-id=\"a1\"]').click()")
        await wait(300)
        _ = await js(web, "document.querySelector('form.desk-del').requestSubmit()")
        await wait(300)
        let noReason = await str(web, "document.querySelector('[data-card=\"a1\"] .desk-err')?.textContent || ''")
        XCTAssertTrue(noReason.contains("이유"), "이유 없이 삭제하면 안내: \(noReason)")
        _ = await js(web, """
            (() => { const f = document.querySelector('form.desk-del'); f.querySelector('input[value="already"]').checked = true;
              f.note.value = '지난주에 했다'; f.requestSubmit() })()
            """)
        await wait()
        var d = await desk(web)
        XCTAssertFalse(d["decide"]?.contains("a1") ?? true, "지운 제안은 결정할 것에서 빠진다")
        XCTAssertTrue(d["past"]?.contains("a1") ?? false)
        let deleted = card("a1")
        XCTAssertEqual(deleted["reason"] as? String, "already")
        XCTAssertEqual(deleted["note"] as? String, "지난주에 했다")

        // 나중에: 메뉴에서 1주 뒤
        _ = await js(web, "document.querySelector('[data-act=\"desk-later\"][data-id=\"a2\"]').click()")
        await wait(300)
        _ = await js(web, "[...document.querySelectorAll('#popmenu button')].find(b => b.textContent.startsWith('1주'))?.click()")
        await wait()
        let a2 = card("a2")
        XCTAssertEqual(a2["status"] as? String, "later")
        XCTAssertEqual((a2["until"] as? String)?.count, 10, "나중에 날짜: \(a2)")

        // 할 일로: 제품 할 일이 생기고, 알림의 '할 일 열기'가 그 할 일을 연다
        _ = await js(web, "document.querySelector('[data-act=\"desk-todo\"][data-id=\"a4\"]').click()")
        await wait(1200)
        let a4 = card("a4")
        XCTAssertEqual(a4["status"] as? String, "todo")
        let change = a4["change"] as? String ?? ""
        XCTAssertFalse(change.isEmpty, "할 일 id")
        let link = await str(web, "[...document.querySelectorAll('#toasts a')].map(a => a.dataset.act + ':' + a.dataset.id).pop() || ''")
        let toastText = await toasts(web)
        XCTAssertEqual(link, "desk-change:\(change)", "알림 링크가 그 할 일을 연다 (\(toastText))")
        _ = await js(web, "document.querySelector('#toasts a')?.click()")
        await wait(800)
        let modal = await str(web, "document.getElementById('modal') ? 'modal' : 'no modal'")
        XCTAssertEqual(modal, "modal", "할 일 창이 열린다")
        _ = await js(web, "document.querySelector('#modal [data-close]')?.click()")
        await wait(300)

        // 물어보기 (제품 없는 제안): 이제 내 의견 작성 모달을 먼저 띄운다(2026-11-27) → '대화 시작'으로 넘기면 보고함 대화가 열리고 채팅 위에 제안 막대
        _ = await js(web, "document.querySelector('[data-act=\"desk-ask\"][data-id=\"a3\"]').click()")
        await wait(500)
        _ = await js(web, "document.querySelector('#modal form[data-act=\"desk-ask-go\"] .btn.primary')?.click()")
        await wait(2500)
        let chat = await str(web, """
            [location.hash, document.querySelector('.ws-desk-chat') ? 'desk chat' : 'no desk chat',
             (b => b && !b.hidden ? b.textContent.replace(/\\s+/g, ' ').trim() : 'no bar')(document.querySelector('.ws-desk-chat .ws-desk'))].join('|')
            """)
        let chatToasts = await toasts(web)
        let chatErrs = await str(web, "window.__errs.join(' / ')")
        XCTAssertTrue(chat.hasPrefix("#/desk/chat|desk chat|"), "\(chat) · 알림: \(chatToasts) · 오류: \(chatErrs)")
        XCTAssertTrue(chat.contains("제안: 포트폴리오 정리"), "제안 막대: \(chat)")

        // 바로 완료 (2026-12-09): 대화 중인 제안도 결정할 것에서 '완료' 하나로 지난 것
        _ = await js(web, "location.hash = '#/desk/decide'")
        await wait(1000)
        let doneBtn = await str(web, "document.querySelector('[data-act=\"desk-done\"][data-id=\"a3\"]')?.textContent || 'none'")
        XCTAssertEqual(doneBtn, "완료", "결정할 것 카드에 완료 단추")
        _ = await js(web, "document.querySelector('[data-act=\"desk-done\"][data-id=\"a3\"]').click()")
        await wait()
        d = await desk(web)
        XCTAssertFalse(d["decide"]?.contains("a3") ?? true, "완료하면 결정할 것에서 빠진다: \(d)")
        XCTAssertTrue(d["past"]?.contains("a3") ?? false, "완료하면 지난 것으로: \(d)")
        XCTAssertEqual(card("a3")["status"] as? String, "done")

        // 다시 꺼내기 → 즉시 처리 (모델이 없어 곧 실패 보고로 끝난다)
        _ = await js(web, "location.hash = '#/desk/past'")
        await wait(1200)
        _ = await js(web, "document.querySelector('[data-act=\"desk-reopen\"][data-id=\"a1\"]').click()")
        await wait()
        d = await desk(web)
        XCTAssertTrue(d["decide"]?.contains("a1") ?? false, "다시 꺼내면 결정할 것으로")
        _ = await js(web, "location.hash = '#/desk/decide'")
        await wait(1000)
        _ = await js(web, "document.querySelector('[data-act=\"desk-process\"][data-id=\"a1\"]').click()")
        await wait(1000)
        d = await desk(web)
        XCTAssertTrue((d["working"]?.contains("a1") ?? false) || (d["reports"]?.contains("a1") ?? false), "즉시 처리하면 처리 중 또는 보고로: \(d)")

        // 자동 정리 기록은 지난 것에 확인 단추 없이, 답할 보고에는 없다
        _ = await js(web, "location.hash = '#/desk/past'")
        await wait(1200)
        let recs = await str(web, "[document.querySelectorAll('.desk-rec').length, document.querySelectorAll('[data-act^=\"desk-ack\"]').length].join('|')")
        XCTAssertEqual(recs, "2|0", "기록 2개, 확인 단추 없음")
        _ = await js(web, "location.hash = '#/desk/reports'")
        await wait(1000)
        let inReports = await js(web, "document.querySelectorAll('.desk-rec').length") as? Int ?? -1
        XCTAssertEqual(inReports, 0, "답할 보고에 자동 기록이 없다")
        // 처리 보고가 아직 안 왔으면 조금 더 기다린다 (모델 없음 → 곧 실패 보고)
        for _ in 0..<10 where !((await desk(web))["reports"]?.contains("a1") ?? false) { await wait(500) }
        _ = await js(web, "location.hash = '#/desk/decide'")
        await wait(600)
        _ = await js(web, "location.hash = '#/desk/reports'")
        await wait(1000)
        let reportCard = await str(web, "document.querySelector('[data-card=\"a1\"] .desk-result')?.textContent.replace(/\\s+/g, ' ').trim() || 'none'")
        XCTAssertTrue(reportCard.hasPrefix("실패"), "처리 보고 카드 (모델 없음 → 실패): \(reportCard)")
        _ = await js(web, "document.querySelector('[data-act=\"desk-ack-all\"]').click()")
        await wait()
        d = await desk(web)
        XCTAssertEqual(d["reports"] ?? ["?"], [], "모두 닫으면 답할 보고가 빈다")

        // 현황 요약 카드 · 제품 개요 칸
        _ = await js(web, "location.hash = '#/home'")
        await wait(1000)
        let home = await str(web, "[document.querySelector('.desk-summary') ? 'summary' : 'no summary', document.querySelectorAll('.desk-summary .desk-num').length].join('|')")
        XCTAssertEqual(home, "summary|3")
        _ = await js(web, "location.hash = '#/p/novel'")
        await wait(1500)
        let prod = await str(web, "document.getElementById('desk-product') ? 'section' : 'no section'")
        XCTAssertEqual(prod, "section")

        let errs = await str(web, "window.__errs.join(' / ')")
        XCTAssertEqual(errs, "", "JS 오류 없음")
    }
}
