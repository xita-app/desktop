import XCTest
import WebKit
@testable import XitaCoreBridge
@testable import XitaManage

/// 처리메모 13개 개선의 웹 이식 검증 (사용자 지시 2026-11-19 "앱 기능 수정은 웹에도 동일한 경우 같이 적용해").
/// 실제 데몬 + WebKit 으로 문서 목록·우클릭 삭제·할 일 자동정리(시트 없이 바로)·현황 카드 배치·작업보드 수정일시를 본다.
@MainActor
final class WebApplyParityTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    private func wait(_ ms: Int = 800) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    private func op(_ target: String, _ id: String, _ fields: [String: String]) throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "t-\(UUID().uuidString)", "device_id": "test", "target": target, "target_id": id,
            "base_revision": 0, "kind": "create", "fields": fields.map { [$0.key, $0.value] },
        ])
    }

    private func docs() -> [String] {
        let out = (try? XitaBridge().call("GET", "/v1/portfolio/docs")) ?? [:]
        return (out["docs"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    private func open() async throws -> WKWebView {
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
        return web
    }

    private func go(_ web: WKWebView, _ hash: String) async {
        _ = await js(web, "location.hash = '\(hash)'")
        await wait()
    }

    /// 할 일 정리가 도는 동안 머리 버튼은 '정리 중…'(data-act 없음)으로 바뀐다. 앞 경로에서 시작한
    /// run이 끝나고 10초 폴링이 상태를 갱신해 자동정리 버튼이 다시 나타날 때까지 기다린다 (최대 60초).
    private func waitTidyButton(_ web: WKWebView) async {
        for _ in 0..<120 {
            let has = await js(web, "!!document.querySelector('#main [data-act=\"tidy\"]')") as? Bool ?? false
            if has { return }
            await wait(500)
        }
    }

    /// 문서 목록: 종류 아이콘·부제(수정일시)·묶음 개수, 우클릭 삭제가 서버까지 간다
    func testDocsListDesignAndRightClickDelete() async throws {
        try AppModel(workspaceDir: dir).bootstrapDemo()
        try op("artifact", "doc-runbook", ["name": "새 앱 절차", "kind": "runbook", "portfolio": "my-apps"])
        try op("artifact", "doc-spec", ["name": "기획서", "kind": "spec", "product": "novel", "imported_from": "planner"])
        XCTAssertTrue(docs().contains("doc-runbook"), "심은 문서가 목록에 있어야 한다")

        let web = try await open()
        await go(web, "#/docs")
        let rows = await js(web, "document.querySelectorAll('#main .doc-row').length") as? Int ?? 0
        XCTAssertEqual(rows, 2, "문서 행이 종류 아이콘 행으로 그려진다")
        let icons = await js(web, "document.querySelectorAll('#main .doc-row .doc-ico svg').length") as? Int ?? 0
        XCTAssertEqual(icons, 2, "행마다 종류 아이콘")
        let meta = await str(web, "[...document.querySelectorAll('#main .doc-row .meta')].map(n => n.textContent).join(' | ')")
        XCTAssertTrue(meta.contains("수정 "), "행 부제에 최근 수정일시: \(meta)")
        let heads = await str(web, "[...document.querySelectorAll('#main .card-head')].map(n => n.textContent).join(' | ')")
        XCTAssertTrue(heads.contains("운영 문서") && heads.contains("1개"), "묶음 머리에 개수: \(heads)")

        // 우클릭 → 삭제… → 확인(스텁) → 서버에서 사라짐
        _ = await js(web, """
        (() => { const r = document.querySelector('#main .doc-row[data-id="doc-runbook"]');
          r.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true })); return 1 })()
        """)
        await wait(300)
        let menu = await str(web, "[...document.querySelectorAll('#popmenu button')].map(b => b.textContent).join(' | ')")
        XCTAssertTrue(menu.contains("삭제"), "우클릭 메뉴에 삭제: \(menu)")
        _ = await js(web, "[...document.querySelectorAll('#popmenu button')].find(b => b.textContent.includes('삭제'))?.click()")
        await wait(1200)
        XCTAssertFalse(docs().contains("doc-runbook"), "우클릭 삭제가 데몬까지 갔다")
        XCTAssertTrue(docs().contains("doc-spec"), "다른 문서는 그대로")
        let errs = await str(web, "(window.__errs || []).join(' | ')")
        XCTAssertTrue(errs.isEmpty, "화면 오류 없음: \(errs)")
    }

    /// 할 일 파일의 상태 (데몬이 쓴 workspace 를 읽기만)
    private func changeStatus(_ id: String) -> String {
        let text = (try? String(contentsOfFile: dir + "/changes/\(id).md", encoding: .utf8)) ?? ""
        let line = text.split(separator: "\n").first { $0.hasPrefix("status:") } ?? ""
        return line.dropFirst("status:".count).trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
    }

    /* 할 일·보고함 머리의 자동정리 (변경, 2026-12-09)
     * 변경 전 단언: 누르면 모델·effort·추가 지침 시트가 뜨고 제출하면 닫힌다.
     * 변경 후 단언: 시트 없이 바로 빈 본문으로 정리가 시작되고, 데몬이 작업 결과가 있는 소유자 REVIEW 를 규칙으로 SHIPPED 로 닫는다
     *   (모델 설정이 없어도). 결과가 없는 REVIEW 는 그대로. 닫히기 전에도 마친 일은 '에이전트 기록 보기' 뒤로 숨는다. */
    func testTidyRunsWithoutSheetFromTasksAndDesk() async throws {
        try AppModel(workspaceDir: dir).bootstrapDemo()
        try op("change", "novel-c-done", ["name": "마친 일", "product": "novel", "status": "REVIEW", "origin": "owner"])
        try op("review", "novel-c-done-r1", ["name": "마친 일 — 작업 결과", "change": "novel-c-done", "status": "ready_for_review"])
        try op("change", "novel-c-wait", ["name": "검토 대기", "product": "novel", "status": "REVIEW", "origin": "owner"])
        XCTAssertEqual(changeStatus("novel-c-done"), "REVIEW", "심은 그대로")
        let web = try await open()

        // 닫히기 전: 마친 일은 기본 목록에서 숨고, 토글을 켜면 보인다
        await go(web, "#/tasks")
        let names = "document.querySelector('#main').textContent"
        let text = await str(web, names)
        XCTAssertTrue(text.contains("검토 대기"), "작업 결과가 없는 리뷰는 내 할 일")
        XCTAssertFalse(text.contains("마친 일"), "작업 결과가 있는 리뷰는 기본 숨김")
        _ = await js(web, "document.querySelector('#main [data-act=\"task-toggle-agent\"]').click()")
        try await expectEventually(web, "document.querySelector('#main').textContent.includes('마친 일')", "토글을 켜면 마친 일도 보인다")
        _ = await js(web, "document.querySelector('#main [data-act=\"task-toggle-agent\"]').click()")
        await wait(400)

        for route in ["#/tasks", "#/desk"] {
            await go(web, route)
            await waitTidyButton(web)
            let has = await js(web, "!!document.querySelector('#main [data-act=\"tidy\"]')") as? Bool ?? false
            XCTAssertTrue(has, "\(route) 머리에 자동정리 버튼")
            _ = await js(web, "document.querySelector('#main [data-act=\"tidy\"]').click()")
            await wait(700)
            let modal = await js(web, "!!document.querySelector('#modal')") as? Bool ?? true
            XCTAssertFalse(modal, "\(route) 시트(모달) 없이 바로 시작한다")
            let errs = await str(web, "(window.__errs || []).join(' | ')")
            XCTAssertTrue(errs.isEmpty, "\(route) 오류 없음: \(errs)")
            if route == "#/tasks" {
                // 데몬이 규칙으로 닫았다 (모델 없이)
                for _ in 0..<60 where changeStatus("novel-c-done") != "SHIPPED" { await wait(250) }
                XCTAssertEqual(changeStatus("novel-c-done"), "SHIPPED", "작업 결과가 있는 소유자 리뷰는 규칙으로 닫힌다")
                XCTAssertEqual(changeStatus("novel-c-wait"), "REVIEW", "작업 결과가 없으면 그대로")
                let log = (try? String(contentsOfFile: dir + "/monitor/autopilot.jsonl", encoding: .utf8)) ?? ""
                XCTAssertTrue(log.contains("novel-c-done") && log.contains("\"by\":\"rule\""), "보고함에서 되돌릴 기록이 남는다: \(log.prefix(300))")
            }
        }
    }

    /// 보고함 자동정리 기록: 우클릭 삭제가 감시 로그에서 그 줄을 지운다 (앱과 같은 API, 처리메모 4)
    func testDeskRecordRightClickDelete() async throws {
        try AppModel(workspaceDir: dir).bootstrapDemo()
        let mon = dir + "/monitor"
        try FileManager.default.createDirectory(atPath: mon, withIntermediateDirectories: true)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = Date()
        let records: [[String: Any]] = [
            ["at": f.string(from: now.addingTimeInterval(-3600)), "kind": "move", "product": "novel", "target": "ai-recommendation",
             "name": "AI 추천", "from": "BUILD", "to": "SHIPPED", "reason": "커밋에 반영됨", "by": "xita", "op_id": "op-t1"],
            ["at": f.string(from: now.addingTimeInterval(-1800)), "kind": "new", "product": "novel", "target": "novel-c-x",
             "name": "리뷰에서 온 할 일", "to": "IDEA", "reason": "별점 2 리뷰", "by": "xita", "op_id": "op-t2"],
        ]
        let lines = try records.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        try (lines.joined(separator: "\n") + "\n").write(toFile: mon + "/autopilot.jsonl", atomically: true, encoding: .utf8)

        let web = try await open()
        await go(web, "#/desk/past")
        await wait(600)
        let keys = await js(web, "[...document.querySelectorAll('#main .desk-rec')].map(n => n.dataset.id)") as? [String] ?? []
        XCTAssertEqual(keys.count, 2, "기록 2개가 보인다: \(keys)")
        let key = try XCTUnwrap(keys.first)

        _ = await js(web, """
        (() => { const r = document.querySelectorAll('#main .desk-rec')[0];
          r.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true })); return 1 })()
        """)
        await wait(300)
        let menu = await str(web, "[...document.querySelectorAll('#popmenu button')].map(b => b.textContent).join(' | ')")
        XCTAssertTrue(menu.contains("삭제"), "우클릭 메뉴에 삭제: \(menu)")
        XCTAssertFalse(menu.contains("확인"), "자동 기록은 확인할 것이 없다: \(menu)")
        _ = await js(web, "[...document.querySelectorAll('#popmenu button')].find(b => b.textContent.includes('삭제'))?.click()")
        await wait(1500)
        let log = try String(contentsOfFile: mon + "/autopilot.jsonl", encoding: .utf8)
        XCTAssertEqual(log.split(separator: "\n").count, 1, "감시 로그에서 그 줄이 지워졌다")
        let left = await js(web, "[...document.querySelectorAll('#main .desk-rec')].map(n => n.dataset.id)") as? [String] ?? []
        XCTAssertFalse(left.contains(key), "화면에서도 사라졌다")
        XCTAssertEqual(left.count, 1, "다른 기록은 그대로")
        let errs = await str(web, "(window.__errs || []).join(' | ')")
        XCTAssertTrue(errs.isEmpty, "오류 없음: \(errs)")
    }

    /// 현황 제품 카드: 수익 줄이 상태 줄보다 위(전체 너비), 상태 줄은 하단 우측. 작업보드 카드에 수정일시
    func testProductCardLayoutAndBoardTimestamp() async throws {
        try AppModel(workspaceDir: dir).bootstrapDemo()
        try op("change", "novel-c-build", ["name": "만드는 중 작업", "product": "novel", "status": "BUILD"])
        let web = try await open()
        await go(web, "#/home")
        let geo = await js(web, """
        (() => { const c = document.querySelector('#main .pcard'); if (!c) return 'none';
          const f = c.querySelector('.pfoot'), g = c.querySelector('.pcard-flags');
          if (!f || !g) return 'missing';
          const fr = f.getBoundingClientRect(), gr = g.getBoundingClientRect(), cr = c.getBoundingClientRect();
          return [gr.top >= fr.bottom - 1, Math.abs(gr.right - cr.right) < 24, getComputedStyle(g).justifyContent].join(',') })()
        """) as? String ?? ""
        XCTAssertEqual(geo, "true,true,flex-end", "수익 줄 아래·카드 우측에 상태 줄: \(geo)")

        await go(web, "#/board")
        let boardMeta = await str(web, "[...document.querySelectorAll('#main .bcard')].map(n => n.textContent).join(' | ')")
        XCTAssertTrue(boardMeta.contains("수정 "), "작업보드 카드에 최근 수정일시: \(boardMeta.prefix(200))")
        let errs = await str(web, "(window.__errs || []).join(' | ')")
        XCTAssertTrue(errs.isEmpty, "화면 오류 없음: \(errs)")
    }

    /* 에셋 삭제 단추·가이드 수정 (새, 2026-12-23)
     * 변경 전 정책: 에셋은 우클릭 메뉴로만 지울 수 있었고, 가이드는 올리기만 하고 고칠 수 없었다.
     * 변경 후 정책: 에셋 카드에 삭제 단추가 보이고, 가이드 문서 머리의 '가이드 수정' 단추로 이름·본문을 고쳐 같은 문서에 저장한다.
     * 변경 이유: 올린 에셋을 눈에 보이는 단추로 지우고, 등록한 가이드를 고칠 수 있게 (소유자 요청 2026-12-23).
     * 영향 범위: xita 웹 문서 화면. 데몬 경로는 `/v1/portfolio/assets/{id}/delete`·`/v1/portfolio/guides/{id}`. */
    func testAssetDeleteButtonAndGuideEdit() async throws {
        try AppModel(workspaceDir: dir).bootstrapDemo()
        let g = try XitaBridge().call("POST", "/v1/portfolio/guides", body: ["name": "게임 가이드", "body": "# 옛 지침"])
        guard let gid = (g["guide"] as? [String: Any])?["id"] as? String else { return XCTFail("가이드 id 없음: \(g)") }
        let png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        let a = try XitaBridge().call("POST", "/v1/portfolio/assets", body: ["name": "참고.png", "data_url": png])
        guard let aid = (a["asset"] as? [String: Any])?["id"] as? String else { return XCTFail("에셋 id 없음: \(a)") }

        let web = try await open()
        await go(web, "#/docs")
        let del = await js(web, "!!document.querySelector('#main .asset[data-id=\"\(aid)\"] [data-act=\"asset-delete\"]')") as? Bool ?? false
        XCTAssertTrue(del, "에셋 카드에 삭제 단추가 보인다")
        _ = await js(web, "document.querySelector('#main .asset[data-id=\"\(aid)\"] [data-act=\"asset-delete\"]').click()")
        await wait(1200)
        let left = try XitaBridge().call("GET", "/v1/portfolio/assets")
        let ids = (left["assets"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertFalse(ids.contains(aid), "단추로 에셋을 지웠다 (파일·문서 모두)")
        let cardLeft = await js(web, "!!document.querySelector('#main .asset[data-id=\"\(aid)\"]')") as? Bool ?? true
        XCTAssertFalse(cardLeft, "화면에서도 카드가 사라졌다")

        await go(web, "#/docs/\(gid)")
        let editBtn = await str(web, "document.querySelector('#main [data-act=\"guide-edit\"]')?.textContent || ''")
        XCTAssertTrue(editBtn.contains("가이드 수정"), "가이드 문서에 수정 단추: \(editBtn)")
        _ = await js(web, "document.querySelector('#main [data-act=\"guide-edit\"]').click()")
        try await expectEventually(web, "!!document.querySelector('#modal form[data-act=\"guide-save\"]')", "가이드 수정 창")
        let filledName = await str(web, "document.querySelector('#modal [name=\"name\"]').value")
        let filledBody = await str(web, "document.querySelector('#modal [name=\"body\"]').value").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(filledName, "게임 가이드", "지금 이름이 채워져 열린다")
        XCTAssertEqual(filledBody, "# 옛 지침", "지금 본문이 채워져 열린다")
        _ = await js(web, """
        (() => { const f = document.querySelector('#modal form[data-act="guide-save"]');
          f.elements.name.value = '앱 가이드'; f.elements.body.value = '# 새 지침';
          f.querySelector('button.primary').click(); return 1 })()
        """)
        try await expectEventually(web, "(document.querySelector('#main h1')?.textContent || '') === '앱 가이드'", "고친 이름으로 다시 그려진다")
        let doc = try XitaBridge().call("GET", "/v1/portfolio/docs/\(gid)")
        let body = ((doc["doc"] as? [String: Any])?["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(body, "# 새 지침", "같은 가이드 문서의 본문이 바뀌었다")
        let guides = try XitaBridge().call("GET", "/v1/portfolio/guides")
        let names = (guides["guides"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["앱 가이드"], "새 가이드가 생기지 않고 그 가이드가 고쳐졌다 (id 하나)")
        let errs = await str(web, "(window.__errs || []).join(' | ')")
        XCTAssertTrue(errs.isEmpty, "화면 오류 없음: \(errs)")
    }
}