import AppKit
import SwiftTerm
import SwiftUI
import XCTest
@testable import XitaAgent
@testable import XitaManage

/// 판 사이 구분선 — 경계와 양쪽 4px 을 눌러도 아래 터미널·글 뷰가 아니라 구분선이 잡히고, 실제 마우스로 끌면 폭이 바뀐다 (2026-11-13)
@MainActor
final class PaneDividerTests: XCTestCase {
    final class Box: ObservableObject { @Published var width: Double = 300 }

    struct Host: View {
        @ObservedObject var box: Box
        let term: TerminalView
        var body: some View {
            HStack(spacing: 0) {
                // 왼쪽: 글 선택이 되는 AppKit 글 뷰, 오른쪽: 터미널 — 둘 다 마우스를 가져가는 AppKit 뷰
                RichText(text: NSAttributedString(string: String(repeating: "글 선택이 되는 긴 글 ", count: 200)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                TerminalHost(view: term)
                    .frame(width: box.width)
            }
            .paneDivider(width: $box.width, range: 200...600)
        }
    }

    private func mouse(_ type: NSEvent.EventType, _ win: NSWindow, x: CGFloat, y: CGFloat) {
        let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        win.sendEvent(e)
    }

    func testHandleWinsHitTestAndDragsWidth() async throws {
        _ = NSApplication.shared
        let term = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box, term: term))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(400))

        // 경계: 왼쪽에서 900 − 300 = 600 (창 좌표). 경계와 양쪽 4px 모두 구분선이 잡는다
        for dx: CGFloat in [-4, 0, 4] {
            let hit = host.hitTest(NSPoint(x: 600 + dx, y: 200))
            XCTAssertTrue(hit is SplitHandle.HandleView, "경계 \(dx)px 에서 구분선이 잡혀야 한다 (잡힌 것: \(hit.map { String(describing: type(of: $0)) } ?? "nil"))")
        }
        // 경계에서 멀면 원래 뷰가 받는다
        XCTAssertFalse(host.hitTest(NSPoint(x: 750, y: 200)) is SplitHandle.HandleView, "터미널 안쪽은 터미널")

        // 실제 마우스로 왼쪽으로 100 끌면 오른쪽 판이 100 넓어진다. 끄는 동안만 PaneDrag 가 켜진다
        mouse(.leftMouseDown, win, x: 600, y: 200)
        XCTAssertTrue(PaneDrag.shared.active, "끄는 중")
        mouse(.leftMouseDragged, win, x: 550, y: 200)
        mouse(.leftMouseDragged, win, x: 500, y: 200)
        mouse(.leftMouseUp, win, x: 500, y: 200)
        XCTAssertEqual(box.width, 400, accuracy: 0.5, "끈 만큼 폭이 바뀐다")
        XCTAssertFalse(PaneDrag.shared.active, "놓으면 끝")

        // 범위 밖으로는 안 간다
        try await Task.sleep(for: .milliseconds(200))
        let edge = 900 - box.width
        mouse(.leftMouseDown, win, x: edge, y: 200)
        mouse(.leftMouseDragged, win, x: edge - 1000, y: 200)
        mouse(.leftMouseUp, win, x: edge - 1000, y: 200)
        XCTAssertEqual(box.width, 600, accuracy: 0.5, "최대 폭에서 멈춘다")
    }
}
