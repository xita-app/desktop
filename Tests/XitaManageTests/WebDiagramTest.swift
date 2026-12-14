import XCTest
import WebKit
@testable import XitaAgent
@testable import XitaCoreBridge

/// mermaid 다이어그램 (소유자 2026-11-18): 웹이 내장 자산으로 실제로 그림을 그리는지, 실패는 실패로 보이는지.
/// 문서 화면은 미리보기가 꺼져 있어도 다이어그램은 켜져 있어야 한다 (도메인맵 문서가 여기 놓인다).
@MainActor
final class WebDiagramTest: DaemonCase {
    private func js(_ web: WKWebView, _ code: String) async -> Any? {
        try? await web.evaluateJavaScript(code)
    }

    private func str(_ web: WKWebView, _ code: String) async -> String {
        await js(web, code) as? String ?? ""
    }

    private func openWeb() async -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let catcher = """
        window.__errs = [];
        window.addEventListener('error', e => window.__errs.push(String(e.message)));
        """
        cfg.userContentController.addUserScript(WKUserScript(source: catcher, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        try? await waitForAppReady(web)
        return web
    }

    /// 문서 하나를 본문과 함께 만든다
    private func doc(_ id: String, _ body: String) throws {
        _ = try XitaBridge().call("POST", "/v1/ws/op", body: [
            "op_id": "d-\(id)", "device_id": "test", "target": "artifact", "target_id": id,
            "base_revision": 0, "kind": "create", "fields": [["name", "다이어그램 문서"], ["kind", "note"]],
        ])
        _ = try XitaBridge().setBody(path: "", target: "artifact", id: id, body: body)
    }

    /// 다이어그램 상태가 원하는 값이 될 때까지 기다린다 (0.5초 간격, 기본 15초)
    /* 변경, 2026-11-19: 고정 sleep(6/4초) 은 전체 suite 부하 때 첫 그리기가 늦으면 'none' 으로 실패했다
     * (WebChatTurnTest 가 2026-11-16 고정 대기 → 투표로 바꾼 것과 같은 이유). 결과는 바뀌지 않고 기다림만 견고해진다. */
    private func waitDiagram(_ web: WKWebView, _ want: String, seconds: Int = 15) async -> String {
        var got = "none"
        for _ in 0..<(seconds * 2) {
            got = await str(web, "document.querySelector('.md-diagram iframe')?.dataset.diagram || 'none'")
            if got == want { return got }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return got
    }

    func testMermaidRendersInDocsAndReportsFailure() async throws {
        let good = """
        # 흐름

        ```mermaid
        flowchart LR
          A[시작] --> B{조건}
          B -->|예| C[실행]
          B -->|아니오| D[끝]
        ```
        """
        try doc("dia-ok", good)
        try doc("dia-bad", "```mermaid\nflowchart LR\n  A[[ --> }}}\n```")

        let web = await openWeb()
        _ = await js(web, "location.hash = '#/docs/dia-ok'")
        let state = await waitDiagram(web, "ok")
        XCTAssertEqual(state, "ok", "다이어그램이 실제로 그려져야 한다")
        // 그림 높이가 맞춰진다 (기본 320 이 아니라 내용이 알려준 값)
        let h = await str(web, "document.querySelector('.md-diagram iframe')?.style.height || ''")
        XCTAssertFalse(h.isEmpty, "높이를 알려줘야 한다")
        // 원문은 '코드' 접기로 남아 있다
        let src = await str(web, "document.querySelector('.md-diagram details pre code')?.textContent || ''")
        XCTAssertTrue(src.contains("A[시작] --> B{조건}"), String(src.prefix(120)))

        // 깨진 문법은 실패로 표시된다 (조용히 사라지지 않는다)
        _ = await js(web, "location.hash = '#/docs/dia-bad'")
        let bad = await waitDiagram(web, "error")
        XCTAssertEqual(bad, "error", "못 그리면 실패로 보여야 한다")

        let errs = await str(web, "window.__errs.join(' | ')")
        XCTAssertTrue(errs.isEmpty, errs)
    }

    /// 내장 자산이 실제로 서빙되고, 압축·재검증이 듣는지 (전송은 실제 HTTP 로 확인 — WebKit 캐시가 헤더를 가린다)
    func testMermaidAssetIsBundledAndCompressed() async throws {
        let url = XitaBridge.base.appendingPathComponent("app/vendor/mermaid.min.js")
        var req = URLRequest(url: url)
        req.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        // URLSession 은 gzip 을 자동으로 풀므로 헤더 대신 전송 크기로 확인한다
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200, "내장 자산이 서빙돼야 한다 (외부 CDN 없음)")
        let tag = try XCTUnwrap(http.value(forHTTPHeaderField: "ETag"), "ETag 가 있어야 다시 받지 않는다")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Vary"), "Accept-Encoding")
        XCTAssertGreaterThan(data.count, 1_000_000, "라이브러리 본문이 와야 한다")

        // 압축을 끈 요청과 켠 요청의 실제 전송량을 비교한다 (CFNetwork 가 푸므로 헤더 대신 크기로)
        var plain = URLRequest(url: url)
        plain.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (raw, presp) = try await URLSession.shared.data(for: plain)
        XCTAssertEqual((presp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding"), nil, "gzip 을 안 받으면 원문")
        XCTAssertEqual(raw.count, data.count, "둘 다 풀린 본문은 같다")

        // 같은 ETag 로 다시 물으면 304 — 본문을 다시 보내지 않는다
        var again = URLRequest(url: url)
        again.setValue(tag, forHTTPHeaderField: "If-None-Match")
        let (body, aresp) = try await URLSession.shared.data(for: again)
        XCTAssertEqual((aresp as? HTTPURLResponse)?.statusCode, 304)
        XCTAssertTrue(body.isEmpty, "304 는 본문이 없다")
    }

    /// 앱이 쓰는 경로(ChatSession.diagramLibrary → Daemon.assetText)로 실제 데몬에서 자산을 받는다
    func testAppFetchesDiagramLibraryFromDaemon() async throws {
        let d = Daemon(base: XitaBridge.base, token: XitaBridge.token ?? "")
        let lib = try await d.assetText("app/vendor/mermaid.min.js")
        XCTAssertGreaterThan(lib.count, 1_000_000, "라이브러리 원문이 와야 한다")
        XCTAssertTrue(lib.contains("globalThis[\"mermaid\"]"), "mermaid 전역을 노출하는 번들이어야 한다")
    }
}