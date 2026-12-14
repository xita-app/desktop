import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import XitaAgent

/// 앱의 mermaid 다이어그램 (소유자 2026-11-18): 파서가 블록을 알아보고, 웹뷰가 실제로 그림을 그리는지.
/// 라이브러리는 데몬이 내장한 자산을 전용 스킴으로 받는다 — 외부 네트워크는 막혀 있어야 한다.
@MainActor
final class MermaidRenderTests: XCTestCase {
    /// 파서가 mermaid 를 미리보기 언어로 알아보는지 (코드 글자로만 보이지 않게)
    func testParserMarksMermaidForPreview() {
        XCTAssertTrue(Markdown.previewLangs.contains("mermaid"))
        let blocks = Markdown.parse("```mermaid\nflowchart LR\n  A[시작] --> B[끝]\n```")
        guard case let .code(lang, text, closed)? = blocks.first else {
            return XCTFail("코드 블록으로 읽혀야 한다: \(blocks)")
        }
        XCTAssertEqual(lang, "mermaid")
        XCTAssertTrue(closed)
        XCTAssertTrue(text.contains("A[시작] --> B[끝]"))
    }

    /// 실제로 그려지는지: 자산을 스킴 핸들러로 주고 웹뷰가 SVG 를 만들면 높이를 알려준다
    func testDiagramDrawsAndReportsHeight() async throws {
        let code = "flowchart LR\n  A[시작] --> B{조건}\n  B -->|예| C[실행]"
        let html = MermaidPreview.page(code)
        XCTAssertTrue(html.contains("xita-diagram://local/mermaid.js"), "외부 CDN 이 아니라 전용 스킴을 쓴다")
        XCTAssertTrue(html.contains("securityLevel:'strict'"), "스크립트 삽입을 막는 설정")

        // 라이브러리 원문은 데몬이 내장한 파일을 그대로 읽는다 (테스트에서는 저장소의 자산)
        let asset = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("core/crates/xita-daemon/web/vendor/mermaid.min.js")
        let library = try String(contentsOf: asset, encoding: .utf8)
        XCTAssertGreaterThan(library.count, 1_000_000, "내장 라이브러리가 있어야 한다")

        final class Handler: NSObject, WKURLSchemeHandler, WKScriptMessageHandler {
            let library: String
            var height: Double = 0
            init(library: String) { self.library = library }
            func webView(_ w: WKWebView, start task: WKURLSchemeTask) {
                let body = task.request.url?.lastPathComponent == "mermaid.js" ? library : ""
                let res = URLResponse(url: task.request.url!, mimeType: "text/javascript",
                                      expectedContentLength: body.utf8.count, textEncodingName: "utf-8")
                task.didReceive(res)
                task.didReceive(Data(body.utf8))
                task.didFinish()
            }
            func webView(_ w: WKWebView, stop task: WKURLSchemeTask) {}
            func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
                if m.name == "diagram", let h = m.body as? Double { height = h }
            }
        }
        let handler = Handler(library: library)
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.setURLSchemeHandler(handler, forURLScheme: "xita-diagram")
        cfg.userContentController.add(handler, name: "diagram")
        // 화면과 같은 차단 규칙
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        let store = try XCTUnwrap(WKContentRuleListStore.default())
        let list = try await withCheckedThrowingContinuation { (c: CheckedContinuation<WKContentRuleList?, Error>) in
            store.compileContentRuleList(forIdentifier: "xita-diagram-test", encodedContentRuleList: rules) { l, e in
                if let e { c.resume(throwing: e) } else { c.resume(returning: l) }
            }
        }
        if let list { cfg.userContentController.add(list) }

        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), configuration: cfg)
        web.loadHTMLString(html, baseURL: URL(string: "xita-diagram://local/"))
        // 5MB 파싱·그리기 시간
        for _ in 0..<40 where handler.height == 0 {
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertGreaterThan(handler.height, 40, "그림을 그리고 높이를 알려야 한다")
        let svg = try await web.evaluateJavaScript("document.querySelectorAll('svg').length") as? Int ?? 0
        XCTAssertGreaterThan(svg, 0, "실제로 SVG 가 만들어져야 한다")
        let err = try await web.evaluateJavaScript("document.querySelector('.err')?.textContent || ''") as? String ?? ""
        XCTAssertTrue(err.isEmpty, "그리기 오류가 없어야 한다: \(err)")
    }
}