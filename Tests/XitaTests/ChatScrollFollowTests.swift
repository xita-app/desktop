import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 대화 내역 스크롤 — 실제 NSScrollView 에서 맨 아래까지 남은 거리를 읽고(ScrollBottomReader), 그 판정으로
/// 위로 올려 읽는 중엔 응답이 늘어도 끌어내리지 않고, 맨 아래에 있으면 따라 내려간다 (2026-11-13)
@MainActor
final class ChatScrollFollowTests: XCTestCase {
    final class Sink {
        var last: (distance: CGFloat, moved: Bool)?
    }

    struct ReaderHost: View {
        let sink: Sink
        var body: some View {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<200, id: \.self) { Text("row \($0)").frame(height: 20) }
                }
                .background(ScrollBottomReader { d, moved in sink.last = (d, moved) })
            }
        }
    }

    private func window(_ view: NSView, _ size: NSSize) -> NSWindow {
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = view
        win.makeKeyAndOrderFront(nil)
        return win
    }

    /// 문서 높이가 가장 큰 스크롤 뷰 (입력창도 NSScrollView 라 대화 내역을 고른다)
    private func biggestScrollView(in v: NSView) -> NSScrollView? {
        var best: NSScrollView?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > (best?.documentView?.frame.height ?? -1) { best = s }
            v.subviews.forEach(walk)
        }
        walk(v)
        return best
    }

    /// 프로그램이 옮긴 스크롤 (사람 스크롤 아님)
    private func scroll(_ s: NSScrollView, toY y: CGFloat) {
        s.contentView.scroll(to: NSPoint(x: 0, y: y))
        s.reflectScrolledClipView(s.contentView)
    }

    /// 사람이 스크롤 막대를 끌어 옮긴 것처럼 (live scroll 알림 사이에서 옮긴다)
    private func userScroll(_ s: NSScrollView, toY y: CGFloat) {
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: s)
        scroll(s, toY: y)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: s)
    }

    private func distanceFromBottom(_ s: NSScrollView) -> CGFloat {
        guard let doc = s.documentView else { return .infinity }
        let visible = s.documentVisibleRect
        return doc.isFlipped ? doc.bounds.height - visible.maxY : visible.minY
    }

    func testReaderReportsDistanceWhileScrolling() async throws {
        _ = NSApplication.shared
        let sink = Sink()
        let host = NSHostingView(rootView: ReaderHost(sink: sink).frame(width: 300, height: 300))
        let win = window(host, NSSize(width: 300, height: 300))
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(300))
        let s = try XCTUnwrap(biggestScrollView(in: host))
        let docH = s.documentView?.frame.height ?? 0
        userScroll(s, toY: docH - s.contentView.bounds.height)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertLessThan(sink.last?.distance ?? .infinity, 1, "맨 아래면 남은 거리 0")
        XCTAssertEqual(sink.last?.moved, true, "사람 스크롤")
        userScroll(s, toY: 0)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(sink.last?.distance ?? 0, 1000, "맨 위로 올리면 거리가 크다 (예전 preference 는 스크롤 중 값이 안 왔다)")
        XCTAssertEqual(sink.last?.moved, true)
        // 사람 손을 뗀 뒤 프로그램이 옮긴 것(따라가기·높이 추정)은 사람 스크롤로 치지 않는다
        try await Task.sleep(for: .milliseconds(500))
        scroll(s, toY: 400)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sink.last?.moved, false, "프로그램이 옮긴 스크롤은 사람 것이 아니다")
    }

    /// 따라가기 규칙 — 사람이 올리면 멈추고(↓ 단추), 사람이 아닌 변화로는 멈추지 않으며, 붙어 있었으면 다시 붙인다
    func testFollowDecision() {
        typealias F = ChatLog
        // 사람이 올렸다 → 맨 아래 아님 (↓ 단추가 뜨고 따라가기를 멈춘다)
        XCTAssertEqual(F.follow(distance: 900, byUser: true, atBottom: true), .setAtBottom(false))
        // 사람이 끝까지 내렸다 → 다시 맨 아래 (따라가기)
        XCTAssertEqual(F.follow(distance: 10, byUser: true, atBottom: false), .setAtBottom(true))
        // 사람이 조금 움직였지만 판정은 그대로
        XCTAssertEqual(F.follow(distance: 300, byUser: true, atBottom: false), .none)
        // 응답이 늘어 맨 아래에서 떨어졌다 (사람 아님) → 판정은 두고 다시 맨 아래로 붙인다
        XCTAssertEqual(F.follow(distance: 900, byUser: false, atBottom: true), .stickToEnd)
        XCTAssertEqual(F.follow(distance: 0.5, byUser: false, atBottom: true), .none)
        // 위로 올려 읽는 중 응답이 늘었다 (사람 아님) → 끌어내리지 않는다
        XCTAssertEqual(F.follow(distance: 1500, byUser: false, atBottom: false), .none)
        // 읽는 중 내용이 줄어 맨 아래가 보이게 됐다 → 붙은 것으로
        XCTAssertEqual(F.follow(distance: 20, byUser: false, atBottom: false), .setAtBottom(true))
    }

    /// 실제 대화 화면 — 열면 맨 아래(최신 응답)이고, 맨 아래에서 응답이 늘면 따라 내려간다 (줄 높이 추정이 바뀌어도 붙어 있다)
    func testOpensAtBottomAndFollowsGrowth() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        session.items = (0..<40).map { ChatItem(.assistant, "답 \($0)\n\n" + String(repeating: "긴 문장으로 줄을 채운다. ", count: 12)) }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = window(host, NSSize(width: 700, height: 500))
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(800))
        let s = try XCTUnwrap(biggestScrollView(in: host))
        XCTAssertLessThan(distanceFromBottom(s), 80, "들어오면 맨 아래 (남은 거리 \(distanceFromBottom(s)))")
        for round in 0..<3 {
            session.items[session.items.count - 1].text += "\n\n" + String(repeating: "늘어나는 응답 \(round). ", count: 40)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertLessThan(distanceFromBottom(s), 80, "응답이 늘면 따라 내려간다 (\(round)번째, 남은 거리 \(distanceFromBottom(s)))")
        }
    }

    /* 내가 보낸 말은 맨 아래로 (2026-11-30)
     * 긴 말을 보내 새 줄의 높이가 늦게 정해져도, 방금 보낸 말이 화면 아래로 남지 않고 맨 아래에 붙는지
     * 실제 스크롤 뷰에서 확인한다 (보내기 직후 한 번 + 높이 확정 뒤 한 번). */
    func testSendingMyMessageLandsAtTheBottom() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        session.items = (0..<40).map { ChatItem(.assistant, "답 \($0)\n\n" + String(repeating: "긴 문장으로 줄을 채운다. ", count: 12)) }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = window(host, NSSize(width: 700, height: 500))
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(800))
        let s = try XCTUnwrap(biggestScrollView(in: host))
        XCTAssertLessThan(distanceFromBottom(s), 80, "보내기 전 맨 아래다")
        // 말을 보낸다 (send 가 하는 일: 내 말을 끝에 붙인다). 화면보다 큰 말이라 높이가 늦게 정해진다
        session.items.append(ChatItem(.user, "지금 보낸 말\n\n" + String(repeating: "길게 쓴 질문입니다. ", count: 60)))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertLessThan(distanceFromBottom(s), 80, "내가 보낸 말은 맨 아래로 내려 보인다 (남은 거리 \(distanceFromBottom(s)))")
    }
}
