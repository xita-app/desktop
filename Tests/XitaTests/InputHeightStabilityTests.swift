import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 입력창 높이 안정성 — 빈 칸이나 한 글자나(한 줄) 높이가 똑같아야 한다 (소유자 2026-11-13: 미세하게 달라진다)
@MainActor
final class InputHeightStabilityTests: XCTestCase {
    final class Box: ObservableObject {
        @Published var text = ""
    }

    struct Host: View {
        @ObservedObject var box: Box
        var body: some View {
            ChatInput(text: $box.text, placeholder: "메시지", onSubmit: {}, onPasteImage: { _ in })
                .frame(width: 400)
        }
    }

    func testEmptyAndOneLineHeightsAreIdentical() async throws {
        _ = NSApplication.shared
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))

        let empty1 = host.fittingSize.height
        box.text = "a"
        try await Task.sleep(for: .milliseconds(250))
        let typed = host.fittingSize.height
        box.text = ""
        try await Task.sleep(for: .milliseconds(250))
        let empty2 = host.fittingSize.height
        box.text = "한글 입력"
        try await Task.sleep(for: .milliseconds(250))
        let typedKr = host.fittingSize.height

        XCTAssertEqual(empty1, typed, accuracy: 0.6, "빈 칸 vs 한 글자 (empty1=\(empty1) typed=\(typed))")
        XCTAssertEqual(empty1, empty2, accuracy: 0.6, "빈 칸 재측정 (empty1=\(empty1) empty2=\(empty2))")
        XCTAssertEqual(typed, typedKr, accuracy: 0.6, "영어 vs 한글 (typed=\(typed) typedKr=\(typedKr))")
        win.close()
    }

    /* 상자 최소 높이·여백·폰트 (새, 2026-11-17): 여백 10 · 최소 높이 70 · 글자 13pt — 웹과 같은 수치.
     * 한 줄 공식(44)은 최소 높이 아래로 바닥되고, 두 줄(68)도 아직 70, 세 줄(92)부터 공식이 보인다. */
    func testMinHeightFloorAndTighterInset() async throws {
        struct Host: View {
            @ObservedObject var box: Box
            var body: some View {
                ChatInput(text: $box.text, placeholder: "메시지", onSubmit: {}, onPasteImage: { _ in })
                    .frame(width: 400)
                    .frame(minHeight: ChatInput.minHeight, alignment: .top)
            }
        }
        _ = NSApplication.shared
        XCTAssertEqual(ChatInput.insetV, 10)
        XCTAssertEqual(ChatInput.minHeight, 70)
        XCTAssertEqual(ChatInput.oneLineHeight, 44)
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(host.fittingSize.height, 70, accuracy: 0.6, "빈 칸은 최소 높이 70")
        box.text = "a\nb"
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(host.fittingSize.height, 70, accuracy: 0.6, "두 줄(공식 68)도 아직 최소 높이 70")
        box.text = "a\nb\nc"
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(host.fittingSize.height, 92, accuracy: 0.6, "세 줄부터 공식 높이(3×24+20)")
        win.close()
    }
}
