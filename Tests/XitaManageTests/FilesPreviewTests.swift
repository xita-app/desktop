import XCTest
import SwiftUI
import AppKit
import WebKit
@testable import XitaManage
@testable import XitaCoreBridge

/// 탐색기 미리보기 (소유자 2026-11-17): 파일 분류(글·그림·안내) + 코드 에디터 WKWebView 배선
@MainActor
final class FilesPreviewTests: XCTestCase {
    private var dir: URL!

    /// 1x1 투명 PNG
    private let png1x1 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory() + "xita-files-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testReadClassifiesTextImageBinaryAndSizes() throws {
        let txt = dir.appendingPathComponent("a.txt")
        try "alpha\nbeta\n".write(to: txt, atomically: true, encoding: .utf8)
        guard case .text(let t) = FilesPane.read(txt) else { return XCTFail("글 파일은 .text 여야 한다") }
        XCTAssertEqual(t, "alpha\nbeta\n")

        let png = dir.appendingPathComponent("pic.png")
        try XCTUnwrap(Data(base64Encoded: png1x1)).write(to: png)
        guard case .image = FilesPane.read(png) else { return XCTFail("png 는 .image 여야 한다") }

        let bin = dir.appendingPathComponent("a.bin")
        try Data([0xff, 0xfe, 0x00, 0x01]).write(to: bin)
        guard case .note(let n) = FilesPane.read(bin) else { return XCTFail("바이너리는 .note 여야 한다") }
        XCTAssertTrue(n.contains("글자 파일이 아니라"), n)

        let big = dir.appendingPathComponent("big.txt")
        try String(repeating: "x", count: 400_001).write(to: big, atomically: true, encoding: .utf8)
        guard case .note(let n2) = FilesPane.read(big) else { return XCTFail("큰 글은 .note 여야 한다") }
        XCTAssertTrue(n2.contains("파일이 커서"), n2)

        let bigImg = dir.appendingPathComponent("big.png")
        try Data(count: 10_000_001).write(to: bigImg)
        guard case .note(let n3) = FilesPane.read(bigImg) else { return XCTFail("10MB 넘는 그림은 .note 여야 한다") }
        XCTAssertTrue(n3.contains("파일이 커서"), n3)

        guard case .note = FilesPane.read(nil) else { return XCTFail("없는 파일은 .note 여야 한다") }
    }

    /* 에디터 주소·이스케이프 (새, 2026-11-17): 웹 iframe 과 같은 형식 — token·path·theme 프래그먼트 */
    func testEditorURLCarriesTokenPathTheme() throws {
        let old = XitaBridge.token
        XitaBridge.token = "tok123"
        defer { XitaBridge.token = old }
        let url = EditorWebView.pageURL(path: "/tmp/한 글/a.swift", theme: "dark").absoluteString
        XCTAssertTrue(url.contains("app/editor.html#token=tok123"), url)
        XCTAssertTrue(url.contains("&theme=dark"), url)
        XCTAssertTrue(url.contains("/tmp/%ED%95%9C%20%EA%B8%80/a.swift"), url)
        XCTAssertEqual(EditorWebView.jsString("a'b\\c"), "a\\'b\\\\c")
    }

    /* 탐색기 글 파일 → 에디터 WKWebView (새, 2026-11-17): 채팅 경로 링크(revealFile)로 열려도 에디터가 뜬다 */
    /* 고정 대기 → 투표 (변경, 2026-11-19)
     * 변경 전 정책: 창을 띄우고 RunLoop 을 0.8초 돌린 뒤 WKWebView 의 url 을 바로 확인했다.
     * 변경 후 정책: url 이 에디터를 가리킬 때까지 0.2초 간격으로 최대 8초 기다린다 (WebDiagramTest 와 같은 방식).
     * 변경 이유: 전체 스위트를 돌리면 다른 테스트의 창·부하 때문에 0.8초 안에 로드가 안 끝나 간헐 실패했다
     *   (단독 실행은 통과, 전체 실행에서 2회 실패 확인).
     * 영향 범위: 이 테스트의 대기 방식만. 검사 내용은 그대로다. */
    func testFilesPaneShowsEditorForTextFile() throws {
        let txt = dir.appendingPathComponent("a.txt")
        try "alpha\nbeta\n".write(to: txt, atomically: true, encoding: .utf8)
        WorkspaceStore.shared.revealFile = txt
        let host = NSHostingView(rootView: FilesPane(root: dir.path).frame(width: 420, height: 500))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500),
                           styleMask: [.titled], backing: .buffered, defer: false)
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.orderOut(nil) }
        var url = ""
        for _ in 0..<40 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            url = Self.firstWebView(in: host)?.url?.absoluteString ?? ""
            if url.contains("app/editor.html") && url.contains("a.txt") { break }
        }
        XCTAssertNotNil(Self.firstWebView(in: host), "글 파일인데 에디터 WKWebView 가 없다")
        XCTAssertTrue(url.contains("app/editor.html"), url)
        XCTAssertTrue(url.contains("a.txt"), url)
    }

    private static func firstWebView(in view: NSView) -> WKWebView? {
        if let w = view as? WKWebView { return w }
        for sub in view.subviews {
            if let w = firstWebView(in: sub) { return w }
        }
        return nil
    }
}