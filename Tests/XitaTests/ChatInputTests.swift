import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 채팅 입력창: 기본 한 줄(개행하면 위로 늘어남), ↩ 는 보내기, ⇧↩ 는 줄바꿈 (실제 창에 키 이벤트를 보내 확인)
@MainActor
final class ChatInputTests: XCTestCase {
    final class Box: ObservableObject {
        @Published var text = ""
        var sent: [String] = []
    }

    struct Host: View {
        @ObservedObject var box: Box
        var body: some View {
            ChatInput(text: $box.text, placeholder: "메시지", onSubmit: { box.sent.append(box.text); box.text = "" }, onPasteImage: { _ in })
                .frame(width: 400)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func key(_ win: NSWindow, _ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code)!
            NSApp.sendEvent(e)
        }
    }

    func testEnterSendsShiftEnterBreaksAndStartsAtOneLine() async throws {
        _ = NSApplication.shared
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        let line = tv.layoutManager!.defaultLineHeight(for: tv.font!)
        // 기본은 한 줄 — 고정 라인 모델: 24 + 안쪽 여백×2 (빈 칸·한 글자·한글 모두 같은 값)
        let oneLine = ChatInput.lineHeight + tv.textContainerInset.height * 2
        XCTAssertGreaterThanOrEqual(tv.enclosingScrollView!.frame.height, line, "starts at one line")
        XCTAssertEqual(tv.enclosingScrollView!.frame.height, oneLine, accuracy: 0.5, "one line only")

        tv.insertText("첫 줄", replacementRange: NSRange(location: NSNotFound, length: 0))
        key(win, "\r", code: 36, flags: .shift)
        tv.insertText("둘째 줄", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(box.text, "첫 줄\n둘째 줄")
        XCTAssertTrue(box.sent.isEmpty, "shift+enter must not send")
        // 줄바꿈이 생기면 입력창이 위로 한 줄 늘어난다 (고정 모델: 2줄 = 24×2 + 여백)
        XCTAssertEqual(tv.enclosingScrollView!.frame.height, ChatInput.lineHeight * 2 + tv.textContainerInset.height * 2, accuracy: 0.5, "grows on newline")
        key(win, "\r", code: 36)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(box.sent, ["첫 줄\n둘째 줄"])
        XCTAssertEqual(tv.string, "")
        // 보내고 나면 다시 한 줄로 돌아간다
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(tv.enclosingScrollView!.frame.height, oneLine, accuracy: 0.5, "back to one line")
        win.close()
    }

    /// 긴 한 줄은 입력창 폭에서 접혀 여러 줄이 된다 (가로로 밀려 나가지 않는다)
    func testLongLineWrapsAtInputWidth() async throws {
        _ = NSApplication.shared
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        tv.insertText(String(repeating: "긴 문장을 입력하면 줄이 바뀌어야 합니다 ", count: 6), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(200))
        let lm = tv.layoutManager!, tc = tv.textContainer!
        lm.ensureLayout(for: tc)
        let line = lm.defaultLineHeight(for: tv.font!)
        XCTAssertLessThanOrEqual(tc.size.width, tv.enclosingScrollView!.contentSize.width + 1, "container \(tc.size.width) vs view \(tv.enclosingScrollView!.contentSize.width)")
        XCTAssertGreaterThan(lm.usedRect(for: tc).height, line * 2.5, "wrapped to several lines (used \(lm.usedRect(for: tc)))")
        XCTAssertLessThanOrEqual(lm.usedRect(for: tc).width, tv.enclosingScrollView!.contentSize.width + 1)
        win.close()
    }

    /// 개행 없이 긴 문장이 자동 줄바꿈되면 상자도 그 줄 수만큼 위로 자란다 (높이 재는 글 상자 폭이 입력창 글 폭과 같아야 한다)
    func testSoftWrappedLongLineGrowsTheBox() async throws {
        _ = NSApplication.shared
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        tv.insertText(String(repeating: "긴 문장을 입력하면 줄이 바뀌어야 합니다 ", count: 3), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(tv.string.contains("\n"), "개행 없는 한 문단")
        let lm = tv.layoutManager!, tc = tv.textContainer!
        lm.ensureLayout(for: tc)
        var shown = 0
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(for: tc)) { _, _, _, _, _ in shown += 1 }
        XCTAssertGreaterThan(shown, 1, "화면에서는 여러 줄로 접힌다")
        let expected = ChatInput.lineHeight * CGFloat(min(shown, ChatInput.maxLines)) + tv.textContainerInset.height * 2
        XCTAssertEqual(tv.enclosingScrollView!.frame.height, expected, accuracy: 0.5, "접힌 \(shown)줄만큼 상자가 자란다")
        win.close()
    }

    /// 그리기도 고정 줄 높이를 쓴다 — 줄 조각 높이가 24 이고, 글자 상자(ascender~descender)가 그 줄의 세로 가운데에 앉는다
    func testDrawnLineMatchesFixedModelAndIsCentered() {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize + 1)
        let attrs = ChatInput.attributes(font)
        let storage = NSTextStorage(attributedString: NSAttributedString(string: "가A\n둘", attributes: attrs))
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 300, height: 1000))
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        let first = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let second = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: 3), effectiveRange: nil)
        XCTAssertEqual(first.height, ChatInput.lineHeight, accuracy: 0.01, "줄 높이 고정")
        XCTAssertEqual(second.minY - first.minY, ChatInput.lineHeight, accuracy: 0.01, "줄 피치 = 줄 높이 (높이 공식과 같다)")
        let baseline = lm.location(forGlyphAt: 0).y
        let top = baseline - font.ascender
        let bottom = first.height - (baseline - font.descender)
        XCTAssertEqual(top, bottom, accuracy: 1.0, "글자가 줄 가운데 (위 \(top) · 아래 \(bottom) · 기준선 \(baseline))")
    }

    /// 실제 채팅 화면처럼 버튼 사이 HStack 에 놓여도 긴 줄이 입력창 폭에서 접힌다
    func testLongLineWrapsInsideComposerRow() async throws {
        _ = NSApplication.shared
        let box = Box()
        let row = HStack(spacing: 8) {
            Button("+") {}
            ChatInput(text: Binding(get: { box.text }, set: { box.text = $0 }), placeholder: "메시지", onSubmit: {}, onPasteImage: { _ in })
                .padding(8)
            Button("보내기") {}
        }
        .padding()
        let host = NSHostingView(rootView: row)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        for _ in 0..<8 {
            tv.insertText("긴 문장을 입력하면 줄이 바뀌어야 합니다 ", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(50))
        }
        win.setContentSize(NSSize(width: 500, height: 300))
        try await Task.sleep(for: .milliseconds(200))
        let lm = tv.layoutManager!, tc = tv.textContainer!
        lm.ensureLayout(for: tc)
        let visible = tv.enclosingScrollView!.contentSize.width
        XCTAssertLessThanOrEqual(tc.size.width, visible + 1, "container \(tc.size.width) vs view \(visible)")
        XCTAssertLessThanOrEqual(lm.usedRect(for: tc).width, visible + 1, "text runs past the box")
        win.close()
    }

    /// 실제 채팅 화면(ChatView)에서 긴 줄을 쳐도 입력창 안에서 접히고 끝이 보인다
    func testRealChatViewWrapsLongLine() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        for _ in 0..<10 {
            for ch in "긴 문장을 입력하면 줄이 바뀌어야 합니다 " {
                key(win, String(ch), code: 0)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .milliseconds(300))
        let scroll = tv.enclosingScrollView!
        let lm = tv.layoutManager!, tc = tv.textContainer!
        lm.ensureLayout(for: tc)
        let inWin = scroll.convert(scroll.bounds, to: nil)
        XCTAssertGreaterThan(tv.string.count, 100)
        XCTAssertEqual(tc.size.width, tv.frame.width - tv.textContainerInset.width * 2, accuracy: 1, "text container follows the box width")
        XCTAssertLessThanOrEqual(inWin.maxX, host.bounds.maxX, "input box runs past the window")
        XCTAssertLessThanOrEqual(lm.usedRect(for: tc).width, scroll.contentSize.width + 1, "text runs past the box")
        win.close()
    }

    /// 긴 글을 거듭 붙여넣어도 그리기 도중 크기가 바뀌어 죽지 않는다 (그리기 중 제약 갱신 예외 → 앱 종료였다)
    func testRepeatedLongPastesDoNotCrash() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        // 19줄 — 20줄 이상은 붙여넣기 토큰이 되므로(2026-11-14) 그 아래로 거듭 붙여 크기 변경 경로를 그대로 시험한다
        let chunk = (0..<19).map { "붙여넣은 \($0)번째 줄 — 긴 문장을 계속 붙여넣으면 입력창이 늘어나고 스크롤이 생긴다" }.joined(separator: "\n")
        let pb = NSPasteboard.general
        for _ in 0..<15 {
            pb.clearContents()
            pb.setString(chunk + "\n", forType: .string)
            tv.paste(nil)
            win.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(40))
            win.displayIfNeeded()
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(tv.string.count, chunk.count * 10)
        // 높이 = 고정 모델: 줄 수 × 24 + 안쪽 여백×2
        XCTAssertEqual(tv.enclosingScrollView!.frame.height, ChatInput.lineHeight * 8 + tv.textContainerInset.height * 2, accuracy: 2, "grows to eight lines, then scrolls")
        win.close()
    }

    /// 실제 채팅 화면: 20줄 이상 붙여넣으면 입력에는 토큰만 들어가고(원문은 화면이 든다), 짧은 글은 그대로 붙는다 (2026-11-14)
    func testRealChatViewLongPasteBecomesToken() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        let tv = try XCTUnwrap(host.findInputTextView())
        win.makeFirstResponder(tv)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString((1...40).map { "줄 \($0)" }.joined(separator: "\n"), forType: .string)
        tv.paste(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(tv.string, "[Paste #1 +40 lines]", "긴 붙여넣기는 토큰으로")
        pb.clearContents()
        pb.setString(" 짧은 글", forType: .string)
        tv.paste(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(tv.string, "[Paste #1 +40 lines] 짧은 글", "짧은 글은 그대로 붙는다")
        win.close()
    }

    /// 입력창 키 가로채기: onKey 가 true 를 돌려준 ↑·Esc 는 거기서 끝나고(이전 메시지 불러오기·글 상자 기본 동작 없음), ⇧↩ 는 넘기지 않는다
    func testOnKeyInterceptsArrowAndEscape() async throws {
        _ = NSApplication.shared
        final class Keys { var got: [ChatInput.Key] = [] }
        let keys = Keys()
        struct KeyHost: View {
            @State var text = ""
            let keys: Keys
            var body: some View {
                ChatInput(text: $text, placeholder: "", onSubmit: {}, onPasteImage: { _ in },
                          onRecall: { _, _ in "불러온 말" },
                          onKey: { k in keys.got.append(k); return k != .enter })
                    .frame(width: 400)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let host = NSHostingView(rootView: KeyHost(keys: keys))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findInputTextView())
        win.makeFirstResponder(tv)
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "", "가로챈 ↑ 는 이전 메시지를 부르지 않는다")
        key(win, "\u{1b}", code: 53)
        key(win, "\r", code: 36, flags: .shift)
        XCTAssertEqual(keys.got, [.up, .escape], "⇧↩ 는 줄바꿈이라 묻지 않는다")
        XCTAssertEqual(ChatInput.Coordinator.key(#selector(NSResponder.insertTab(_:)), shift: false), .tab)
        XCTAssertNil(ChatInput.Coordinator.key(#selector(NSResponder.insertNewline(_:)), shift: true))
        win.close()
    }

    /// Home·End 는 줄 처음·끝으로, PgUp·PgDn 은 커서를 화면(한 줄)만큼 위·아래로 옮긴다 (기본은 스크롤만 해서 아무 일도 없어 보였다)
    func testHomeEndPageKeysMoveCaret() async throws {
        _ = NSApplication.shared
        let box = Box()
        let host = NSHostingView(rootView: Host(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        tv.insertText("abc\ndef", replacementRange: NSRange(location: NSNotFound, length: 0))
        let home = String(UnicodeScalar(NSHomeFunctionKey)!), end = String(UnicodeScalar(NSEndFunctionKey)!)
        let pgUp = String(UnicodeScalar(NSPageUpFunctionKey)!), pgDn = String(UnicodeScalar(NSPageDownFunctionKey)!)
        key(win, home, code: 115, flags: .function)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 4, length: 0), "home → line start")
        key(win, end, code: 119, flags: [.function, .shift])
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 4, length: 3), "shift+end selects to line end")
        key(win, end, code: 119, flags: .function)
        XCTAssertEqual(tv.selectedRange().location, 7, "end → line end")
        // 입력창이 한 줄이라 PgUp·PgDn 은 한 줄씩 오간다 (예전 3줄에서는 화면 전체=두 줄이라 0 까지 갔다).
        // 상하 여백이 커진 뒤로는 두 줄이 모두 보여 PgUp 이 처음(0) 또는 한 줄 위(3), PgDn 이 끝(7) 또는 끝 한 칸 전(6)에 닿는다 — 모두 정상.
        key(win, pgUp, code: 116, flags: .function)
        XCTAssertTrue((0...3).contains(tv.selectedRange().location), "page up moves the caret up")
        key(win, pgDn, code: 121, flags: .function)
        XCTAssertTrue((6...7).contains(tv.selectedRange().location), "page down moves the caret down")
        win.close()
    }

    // MARK: - ↑↓ 이전 메시지 (소유자 2026-11-13)

    final class RecallBox: ObservableObject {
        @Published var text = ""
        var recall = InputRecall()
        var sent: [String] = []
    }

    struct RecallHost: View {
        @ObservedObject var box: RecallBox
        var body: some View {
            ChatInput(text: $box.text, placeholder: "메시지", onSubmit: {}, onPasteImage: { _ in }, onRecall: { up, current in
                let entries = InputRecall.entries(box.sent)
                return up ? box.recall.older(current, entries) : box.recall.newer(current, entries)
            })
            .frame(width: 400)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func arrow(_ win: NSWindow, up: Bool) {
        let ch = String(UnicodeScalar(up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey)!)
        key(win, ch, code: up ? 126 : 125, flags: [.function, .numericPad])
    }

    private func recallWindow(_ box: RecallBox) async throws -> (NSWindow, NSTextView) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: RecallHost(box: box))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(300))
        let tv = try XCTUnwrap(host.findTextView())
        win.makeFirstResponder(tv)
        return (win, tv)
    }

    /// 기록 원천: 그림 꼬리를 떼고, 연속 중복은 하나로, 빈 말은 뺀다
    func testRecallEntriesStripImagesAndDuplicates() {
        XCTAssertEqual(InputRecall.entries(["첫 말\n[그림 2장]", "둘", "둘", "  ", "", "셋\n줄", "둘"]), ["첫 말", "둘", "셋\n줄", "둘"])
        let m = ChatSession { nil }
        m.items = [ChatItem(.user, "가\n[그림 1장]"), ChatItem(.assistant, "답"), ChatItem(.notice, "안내"), ChatItem(.user, "나")]
        XCTAssertEqual(m.sentHistory, ["가", "나"], "내 말만, 그림 꼬리 없이")
    }

    /// 빈 입력창에서 ↑ 는 가장 최근 말부터 거슬러 가고, ↓ 는 돌아오며 맨 끝을 지나면 처음 쓰던 글(빈 칸)로
    func testRecallUpFromEmptyAndDownBackToDraft() async throws {
        let box = RecallBox()
        box.sent = ["첫 말\n[그림 1장]", "둘째 말", "둘째 말", "셋째\n여러 줄"]
        let (win, tv) = try await recallWindow(box)
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "셋째\n여러 줄", "빈 칸 ↑ → 가장 최근 말")
        XCTAssertEqual(box.text, "셋째\n여러 줄", "바인딩도 같이")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: (tv.string as NSString).length, length: 0), "캐럿은 글 끝")
        // 캐럿이 둘째 줄이라 ↑ 는 먼저 첫 줄로 옮긴다 (첫 줄이 아니면 기록을 부르지 않는다)
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "셋째\n여러 줄", "첫 줄이 아닌 곳의 ↑ 는 커서 이동")
        XCTAssertLessThanOrEqual(tv.selectedRange().location, 2, "캐럿이 첫 줄로")
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "둘째 말", "연속 중복은 하나")
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "첫 말", "그림 꼬리는 뗀다")
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "첫 말", "맨 처음에서는 그대로")
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "둘째 말")
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "셋째\n여러 줄")
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "", "맨 끝을 지나면 처음 쓰던 글(빈 칸)")
        XCTAssertEqual(box.text, "")
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "", "기록을 보는 중이 아니면 ↓ 는 아무 일 없음")
        win.close()
    }

    /// 쓰던 글은 기억했다가 ↓ 로 돌려준다. 첫 줄이 아니면 ↑ 를 무시하고, 불러온 글을 고치면 기록 보기가 끝난다
    func testRecallKeepsDraftIgnoresNonFirstLineAndEndsOnEdit() async throws {
        let box = RecallBox()
        box.sent = ["하나", "둘"]
        let (win, tv) = try await recallWindow(box)
        tv.insertText("쓰던 글", replacementRange: NSRange(location: NSNotFound, length: 0))
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "둘")
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "쓰던 글", "↓ 로 쓰던 글 복원")
        XCTAssertEqual(box.text, "쓰던 글")

        // 여러 줄 글에서 캐럿이 둘째 줄이면 ↑ 는 커서만 옮긴다
        tv.string = ""
        tv.insertText("a\nb", replacementRange: NSRange(location: NSNotFound, length: 0))
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "a\nb", "첫 줄이 아닌 곳 ↑ 무시")
        XCTAssertNil(box.recall.index, "기록 보기를 시작하지 않는다")
        // 캐럿이 이제 첫 줄 — 다음 ↑ 는 기록을 부른다
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "둘")

        // 불러온 글을 고치면 기록 보기는 끝나고(글은 남고) 다음 ↑ 는 처음(가장 최근)부터, ↓ 는 고친 글로 돌아온다
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "하나")
        tv.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(box.text, "하나!")
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "둘", "고친 뒤 ↑ 는 가장 최근부터")
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "하나!", "고친 글이 '쓰던 글'로 남는다")
        win.close()
    }

    /// 한글 조합 중에는 ↑ 를 가로채지 않는다
    func testRecallIgnoredWhileComposing() async throws {
        let box = RecallBox()
        box.sent = ["이전 말"]
        let (win, tv) = try await recallWindow(box)
        tv.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(tv.hasMarkedText())
        arrow(win, up: true)
        XCTAssertFalse(tv.string.contains("이전 말"), "조합 중 ↑ 는 기록을 부르지 않는다: \(tv.string)")
        XCTAssertNil(box.recall.index)
        tv.unmarkText()
        win.close()
    }

    /// 실제 채팅 화면: 대화의 내 말을 ↑ 로 불러오고 보내면 기록 보기가 처음으로
    func testRealChatViewRecallsSentMessages() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        session.items = [ChatItem(.user, "지난 말\n[그림 2장]"), ChatItem(.assistant, "답"), ChatItem(.user, "최근 말")]
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        // 대화 줄도 NSTextView 라 입력창(InputTextView)만 찾는다
        let tv = try XCTUnwrap(host.findInputTextView())
        win.makeFirstResponder(tv)
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "최근 말")
        arrow(win, up: true)
        XCTAssertEqual(tv.string, "지난 말", "그림 꼬리 없이")
        arrow(win, up: false)
        arrow(win, up: false)
        XCTAssertEqual(tv.string, "", "처음 쓰던 빈 칸으로")
        win.close()
    }

    // MARK: - 도구 실행 확인 카드 (소유자 2026-11-13)

    /// 선택지·키 처리 (화면 없이): 심각한 작업은 3번이 없고 번호는 그대로, ↑↓ 는 끝에서 돌아간다, Esc 는 4
    func testApprovalChoicesAndPicker() {
        let severe = "⚠ 다시 확인: git 강제 push\n왜: rebase 한 브랜치를 올린다\n$ git push -f"
        XCTAssertEqual(ApprovalChoice.choices(for: "$ ls").map(\.number), [1, 2, 3, 4, 5])
        XCTAssertEqual(ApprovalChoice.choices(for: severe).map(\.number), [1, 2, 4, 5])
        let parts = ApprovalChoice.split(severe)
        XCTAssertEqual(parts.head, ["⚠ 다시 확인: git 강제 push", "왜: rebase 한 브랜치를 올린다"])
        XCTAssertEqual(parts.body, "$ git push -f")
        XCTAssertEqual(ApprovalChoice.split("$ ls").head, [])
        // 처음 보는 주소: 다섯 가지를 다 고를 수 있고 감지 이유가 머리에 온다
        let host = "⚠ 처음 보는 주소: a.example — 토큰으로 외부 주소 호출\n왜: 확인\n감지: 변수 $T → 요청 헤더\n$ curl a.example"
        XCTAssertEqual(ApprovalChoice.choices(for: host).map(\.number), [1, 2, 3, 4, 5])
        XCTAssertEqual(ApprovalChoice.split(host).head.count, 3)
        XCTAssertEqual(ApprovalChoice.split(host).body, "$ curl a.example")
        XCTAssertEqual([host, severe, "$ ls"].map(ApprovalChoice.flag), ["처음 보는 주소", "다시 확인", nil])
        var p = ApprovalPicker()
        let numbers = [1, 2, 4, 5]
        XCTAssertEqual(p.press(.up, among: numbers), .move)
        XCTAssertEqual(p.pick, 5, "맨 위에서 ↑ 는 맨 아래로")
        XCTAssertEqual(p.press(.down, among: numbers), .move)
        XCTAssertEqual(p.pick, 1)
        XCTAssertEqual(p.press(.digit(3), among: numbers), .ignore, "숨긴 3번")
        XCTAssertEqual(p.press(.down, among: numbers), .move)
        XCTAssertEqual(p.press(.enter, among: numbers), .choose(2))
        XCTAssertEqual(p.press(.escape, among: numbers), .choose(4))
        XCTAssertEqual(p.press(.digit(5), among: numbers), .choose(5))
        XCTAssertEqual(ChatSession.approvalMark("deny", note: String(repeating: "가", count: 70)), "거절 · 다르게: " + String(repeating: "가", count: 60) + "…")
        XCTAssertEqual(ChatSession.approvalMark("remember", note: nil), "앞으로 항상 허용 (/permissions 로 해제)")
    }

    final class Sent {
        var answers: [ChatSession.ApprovalAnswer] = []
        var fail = false
    }

    private func waitFor(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0..<40 where !ok() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(ok(), what)
    }

    /// 실제 창에서 확인 카드가 입력창 자리에 뜨고 키를 받는다: ↓↩·숫자·↑·Esc 가 카드로 가 맞는 decision·note 를 보내고,
    /// 5번 메모 칸은 ↩ 로 메모와 함께 거절·Esc 로 목록으로, 실패하면 카드가 남고, 끝나면 쓰던 글과 포커스가 입력창으로 돌아온다
    func testApprovalCardTakesKeysAndSendsDecisions() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        let sent = Sent()
        session.approvalSender = { _, a in
            if sent.fail { throw URLError(.cannotConnectToHost) }
            sent.answers.append(a)
            return true
        }
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        session.sessionID = "s1"
        let input = try XCTUnwrap(host.findInputTextView())
        win.makeFirstResponder(input)
        input.insertText("쓰던 글", replacementRange: NSRange(location: NSNotFound, length: 0))
        let ask = { (id: String, summary: String) in
            session.handle(.init(name: "approval/request", data: String(
                data: try! JSONSerialization.data(withJSONObject: ["type": "approval/request", "id": id, "name": "shell", "summary": summary]),
                encoding: .utf8)!))
        }
        ask("c1", "$ cargo test")
        ask("c2", "⚠ 다시 확인: 변경을 버리는 git 명령\n왜: 되돌린다\n$ git reset --hard")
        ask("c3", "$ rm x")
        ask("c4", "$ echo hi")
        ask("c5", "⚠ 다시 확인: git 강제 push\n왜: rebase\n$ git push -f")
        let card = { win.firstResponder is ApprovalKeyView }
        try await waitFor("카드가 뜨면 카드 키 받개가 첫 응답자") { card() }
        XCTAssertNil(host.findInputTextView(), "입력창 자리에 카드가 뜬다")

        // c1: ↓ 로 2번을 고르고 ↩
        arrow(win, up: false)
        key(win, "\r", code: 36)
        try await waitFor("c1 always") { sent.answers.count == 1 }
        XCTAssertEqual(sent.answers.first, ChatSession.ApprovalAnswer(id: "c1", decision: "always", note: nil))
        XCTAssertEqual(session.items.last?.text, "? shell · 이 세션 동안 같은 종류 허용")

        // c2 (심각): 숫자 3 은 숨긴 번호라 무시, 1 은 바로 확정
        try await waitFor("다음 카드") { session.approvals.first?.id == "c2" && card() }
        key(win, "3", code: 20)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sent.answers.count, 1, "심각한 작업의 3번은 받지 않는다")
        key(win, "1", code: 18)
        try await waitFor("c2 allow") { sent.answers.count == 2 }
        XCTAssertEqual(sent.answers.last, ChatSession.ApprovalAnswer(id: "c2", decision: "allow", note: nil))
        XCTAssertEqual(session.items.last?.text, "? shell · 허용 (이번만)")

        // c3: 보내기 실패 → 카드가 남고 오류, 다시 Esc → 거절
        try await waitFor("c3 카드") { session.approvals.first?.id == "c3" && card() }
        sent.fail = true
        key(win, "1", code: 18)
        try await waitFor("실패 표시") { session.approvalFailure?.id == "c3" }
        XCTAssertEqual(session.approvals.first?.id, "c3", "실패하면 카드 유지")
        XCTAssertTrue(card(), "카드가 계속 키를 받는다")
        sent.fail = false
        key(win, "\u{1b}", code: 53)
        try await waitFor("c3 deny") { sent.answers.count == 3 }
        XCTAssertEqual(sent.answers.last, ChatSession.ApprovalAnswer(id: "c3", decision: "deny", note: nil))
        XCTAssertEqual(session.items.last?.text, "? shell · 거절")

        // c4: ↑ 로 5번(맨 아래) → ↩ 는 메모 칸, 글을 치다 Esc 는 목록으로, 다시 ↩ → 메모 → ↩ 로 거절 + 메모
        try await waitFor("c4 카드") { session.approvals.first?.id == "c4" && card() }
        arrow(win, up: true)
        key(win, "\r", code: 36)
        try await waitFor("메모 칸이 키를 받는다") { (win.firstResponder as? NSTextView)?.delegate is NSTextField }
        for ch in "취소할 말" { key(win, String(ch), code: 0) }
        key(win, "\u{1b}", code: 53)
        try await waitFor("Esc 는 목록으로") { card() }
        XCTAssertEqual(sent.answers.count, 3, "Esc 는 메모 칸만 닫는다")
        key(win, "\r", code: 36)
        try await waitFor("메모 칸 다시") { (win.firstResponder as? NSTextView)?.delegate is NSTextField }
        for ch in "force-with-lease 로 해" { key(win, String(ch), code: 0) }
        key(win, "\r", code: 36)
        try await waitFor("c4 deny + note") { sent.answers.count == 4 }
        XCTAssertEqual(sent.answers.last, ChatSession.ApprovalAnswer(id: "c4", decision: "deny", note: "force-with-lease 로 해"))
        XCTAssertEqual(session.items.last?.text, "? shell · 거절 · 다르게: force-with-lease 로 해")

        // c5 (심각): 5번 메모 칸을 비운 채 ↩ 는 그냥 거절
        try await waitFor("c5 카드") { session.approvals.first?.id == "c5" && card() }
        key(win, "5", code: 23)
        try await waitFor("메모 칸") { (win.firstResponder as? NSTextView)?.delegate is NSTextField }
        key(win, "\r", code: 36)
        try await waitFor("c5 deny") { sent.answers.count == 5 }
        XCTAssertEqual(sent.answers.last, ChatSession.ApprovalAnswer(id: "c5", decision: "deny", note: nil))

        // 카드가 끝나면 입력창이 돌아오고 쓰던 글·포커스가 그대로
        try await waitFor("입력창 복귀") { session.approvals.isEmpty && host.findInputTextView() != nil }
        let back = try XCTUnwrap(host.findInputTextView())
        XCTAssertEqual(back.string, "쓰던 글", "쓰던 글 보존")
        try await waitFor("포커스가 입력창으로") { win.firstResponder === back }
        win.close()
    }

    /// 경로 상자는 경로 길이만큼만 (좁게 접혀 세로로 길어지지 않는다)
    func testPathPopoverIsCompact() {
        let path = "/Users/example/workspace/apps/SampleApp/apps/android/app/src/main"
        let v = NSHostingView(rootView: PathCopy(path: path) {})
        let size = v.fittingSize
        print("PATHCOPY size", size)
        XCTAssertLessThan(size.height, 90, "height \(size)")
    }
}

private extension NSView {
    func findTextView() -> NSTextView? {
        if let t = self as? NSTextView { return t }
        for v in subviews { if let t = v.findTextView() { return t } }
        return nil
    }

    /// 채팅 입력창(InputTextView)만 찾는다 — 카드의 선택 가능한 글은 빼고
    func findInputTextView() -> InputTextView? {
        if let t = self as? InputTextView { return t }
        for v in subviews { if let t = v.findInputTextView() { return t } }
        return nil
    }
}
