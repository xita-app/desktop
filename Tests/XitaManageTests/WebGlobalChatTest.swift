import XCTest
import WebKit
@testable import XitaCoreBridge

/// 전역 채팅(#/chat) — 폴더 없는 세션이 워크스페이스 루트에서 열리는지, nav·머리줄·탭 복원이 맞는지
/// 실제 데몬 + WebKit 으로 본다 (워크스페이스 폴더에서 xita 실행과 같은 방식).
@MainActor
final class WebGlobalChatTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    /// 오류를 모으는 WKWebView 로 웹을 띄운다
    private func openWeb() async -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let catcher = """
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
        """
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try? await waitForAppReady(web)
        return web
    }

    /// 워크스페이스 루트에서 열린 세션 id들 (데몬이 기록한 cwd 기준)
    private func workspaceSessions() throws -> [(id: String, cwd: String)] {
        let rows = try XitaBridge().call("GET", "/v1/sessions")["sessions"] as? [[String: Any]] ?? []
        let want = URL(fileURLWithPath: dir).resolvingSymlinksInPath().path
        return rows.compactMap { r in
            guard let id = r["id"] as? String, let cwd = r["cwd"] as? String else { return nil }
            guard URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path == want else { return nil }
            return (id, cwd)
        }
    }

    func testGlobalChatOpensWorkspaceSession() async throws {
        let web = await openWeb()
        // 사이드바 항목
        let nav = await str(web, "document.querySelector('#nav a[href=\"#/chat\"] .label')?.textContent || ''")
        XCTAssertEqual(nav, "전역 채팅", "사이드바 전역 채팅 항목")

        _ = await js(web, "location.hash = '#/chat'")
        try await expectEventually(web, "document.querySelector('#main .ws-name')?.textContent === '전역 채팅'", "전역 채팅 머리줄")
        try await expectEventually(web, "!!document.querySelector('#main .ws-input textarea')", "전역 채팅 입력창")

        // 폴더 없는 새 세션이 열리고 작업 폴더는 워크스페이스 루트
        var sid = ""
        for _ in 0..<100 {
            if let s = try workspaceSessions().first { sid = s.id; break }
            try await Task.sleep(for: .milliseconds(150))
        }
        XCTAssertFalse(sid.isEmpty, "전역 채팅이 워크스페이스 루트 세션을 열지 않았다")

        // 머리 오른쪽 '현황으로', 사이드바 숨김, 안내 문구, 탭 복원 키
        let back = await str(web, "document.querySelector('#main .ws-top a[href=\"#/home\"]')?.textContent || ''")
        XCTAssertEqual(back, "현황으로")
        let sideHidden = await js(web, "document.querySelector('#main [data-ws=\"side\"]').hidden") as? Bool ?? false
        XCTAssertTrue(sideHidden, "사이드바 단추 숨김")
        let placeholder = await str(web, "document.querySelector('#main .ws-placeholder')?.textContent || ''")
        XCTAssertTrue(placeholder.contains("제품 전체를 관리하는 대화"), placeholder)
        // 세션은 데몬에 먼저 생기고, 화면은 그 응답을 받은 뒤에 키를 적는다 — 적힐 때까지 기다렸다가 값을 본다
        try await expectEventually(web, "!!sessionStorage.getItem('xita.chat.sid.global')", "탭 복원 키가 저장되지 않았다")
        let remembered = await str(web, "sessionStorage.getItem('xita.chat.sid.global') || ''")
        XCTAssertEqual(remembered, sid, "탭 복원 키(xita.chat.sid.global)")

        // 다른 화면 갔다가 #/chat/{세션} 으로 돌아와도 같은 대화 (새 세션을 만들지 않는다)
        _ = await js(web, "location.hash = '#/home'")
        try await expectEventually(web, "document.querySelector('#main h1')?.textContent === '현황'", "현황으로 이동")
        _ = await js(web, "location.hash = '#/chat/\(sid)'")
        try await expectEventually(web, "document.querySelector('#main .ws-name')?.textContent === '전역 채팅'", "전역 채팅 복귀")
        try await expectEventually(web, "location.hash === '#/chat'", "주소에서 세션 id를 뺀다")
        let count = try workspaceSessions().count
        XCTAssertEqual(count, 1, "복귀가 새 세션을 만들지 않는다")

        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertEqual(errs, "", "전역 채팅 동작 중 오류 없음")
    }
}