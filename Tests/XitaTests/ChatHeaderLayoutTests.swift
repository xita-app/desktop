import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 채팅 머리줄 — 아래 선까지 합쳐 공용 높이(34) 안에 들어가, 대화 내역이 정확히 그 아래에서 시작한다.
/// 오른쪽 패널 탭 줄도 같은 높이·같은 방식이라 두 머리줄 선이 나란하다 (예전엔 채팅만 선을 따로 쌓아 1pt 아래였다, 2026-11-13)
@MainActor
final class ChatHeaderLayoutTests: XCTestCase {
    func testTranscriptStartsRightBelowHeaderHeight() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        session.items = (0..<20).map { ChatItem(.assistant, "답 \($0)\n\n" + String(repeating: "줄을 채운다. ", count: 20)) }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(500))
        // 문서가 가장 큰 스크롤 뷰가 대화 내역 (입력창도 스크롤 뷰다)
        var log: NSScrollView?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > (log?.documentView?.frame.height ?? -1) { log = s }
            v.subviews.forEach(walk)
        }
        walk(host)
        let s = try XCTUnwrap(log)
        let frame = s.convert(s.bounds, to: host)
        let top = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
        XCTAssertEqual(top, ChatLayout.headerHeight, accuracy: 0.5, "대화 내역은 머리줄(선 포함) 바로 아래에서 시작 (지금 \(top))")
    }
}
