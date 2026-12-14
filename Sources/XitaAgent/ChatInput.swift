import AppKit
import SwiftUI

/* 채팅 입력창 (기본 한 줄)
 * 변경 전 정책: 여러 줄 입력창(NSTextView)이 기본 3줄 높이에서 시작해 8줄까지 늘었다. 높이는 글 상자 배치 결과
 *   그대로(소수점 포함) 쓰여 글을 칠 때마다 1px 안팎으로 흔들렸다.
 * 변경 후 정책: 기본 한 줄. 줄이 늘어나면(개행·줄바꿈) 위로 자라 8줄까지, 그 위로는 스크롤한다. 높이는 "필요한 줄 수"를
 *   세어 줄 높이의 정수배로만 정한다 — 글이 늘어 한 줄이 새로 필요해질 때에만 높이가 바뀌어 더는 흔들리지 않는다.
 *   ↩ 는 보내기, ⇧↩·⌥↩ 는 줄바꿈, 한글 조합 중 ↩ 는 입력기가 먼저 글자를 확정한다. 그림 붙여넣기는 그대로 받는다.
 * 변경 이유: 입력창 높이가 흔들린다 — 기본 한 줄에서 개행 시 위로 늘어나게 (소유자 2026-11-12).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 입력창. */
struct ChatInput: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    /// ↩ (⇧ 없이)
    var onSubmit: () -> Void
    /// 그림이 든 붙여넣기 (글이 없을 때)
    var onPasteImage: (Data) -> Void
    /// ↑(true)·↓(false) 로 이전에 보낸 말 불러오기 — 지금 글을 받아 바꿀 글을 돌려준다. nil 이면 키를 그대로 둔다(커서 이동)
    var onRecall: ((_ up: Bool, _ current: String) -> String?)? = nil
    /* 키 가로채기·긴 붙여넣기 (새, 2026-11-14)
     * 변경 전 정책: ↑↓ 는 이전 메시지 불러오기, ↩ 는 보내기, Tab·Esc 는 글 상자 기본 동작이었다. 긴 글도 그대로 붙었다.
     * 변경 후 정책: onKey 가 있으면 ↑·↓·Tab·↩·Esc 를 먼저 물어 true 면 거기서 끝낸다(자동완성 고르기·Esc 멈춤). 한글 조합 중에는
     *   묻지 않는다. onPasteText 가 토큰을 돌려주면 붙여넣은 글 대신 그 토큰을 넣는다(20줄·15,000자 이상, 화면이 원문을 든다).
     * 변경 이유: / · @ 자동완성, Esc 멈춤, 긴 붙여넣기 토큰 지원 (소유자 2026-11-14).
     * 영향 범위: 채팅 입력창의 그 키들과 글 붙여넣기. onKey·onPasteText 를 안 주면 전과 같다. */
    enum Key: Equatable { case up, down, tab, enter, escape }
    var onKey: ((Key) -> Bool)? = nil
    /// 붙여넣은 글 → 넣을 토큰 (nil 이면 그대로 붙인다)
    var onPasteText: ((String) -> String?)? = nil

    static let minLines = 1
    static let maxLines = 8
    /* 입력창 높이 모델 — 고정값 (재설계, 2026-11-13)
     * 변경 전 정책: 한 줄 높이를 "빈 칸 한 글자"를 배치해 실측했다 — 폰트가 한글·영어(폴백)마다 줄 높이가 미세하게 달라
     *   입력하는 순간(특히 한글) 상자 높이가 1~2px 흔들렸다. 측정 기반으로는 흔들림을 못 없앤다.
     * 변경 후 정책: 줄 높이·줄 간격을 고정 상수로 정한다(어떤 글자를 넣어도 같다). 14pt 글꼴의 어떤 폴백 높이보다 넉넉한 24pt 를
     *   줄 높이로, 줄 간격 5. 높이 = 줄 수 × 24 + (줄 수 − 1) × 5 + 안쪽 여백 × 2 — 어느 나라 글이든 똑같고 첫 입력에도 변하지 않는다.
     * 변경 이유: 입력 안 했을 때와 입력할 때 크기가 미세하게 달라진다 + 땜빵 없이 한 번에 고쳐라 (소유자 2026-11-13).
     * 영향 범위: 입력창 높이 계산·줄 간격만. 개행 성장·최대 8줄·테두리는 그대로. */
    /* 줄 모델을 화면에도 적용 (재정비, 2026-11-13 오늘 작업 검토)
     * 변경 전 정책: 높이 공식은 줄당 24 + 줄 간격 5 로 셌지만 실제 그리기는 글꼴 기본 줄 높이(14pt 약 17)에 간격 5 만 썼다 —
     *   한 줄일 때 글이 위로 치우치고, 줄이 늘수록 아래 빈칸이 한 줄에 약 7 씩 커졌다(8줄 상자에 약 10줄이 보임). 높이 재는
     *   글 상자 폭도 정하지 않아, 개행 없이 자동 줄바꿈된 긴 문장은 줄 수에 안 들어가 상자가 자라지 않았다.
     * 변경 후 정책: 줄 높이 24 를 문단 속성(최소=최대)으로 실제 그리기에도 고정하고, 글자를 그 줄 세로 가운데에 앉힌다(기준선 올림).
     *   줄 간격은 따로 두지 않는다(줄 높이 24 = 줄 피치) — 공식·화면·웹(line-height 24px)이 같은 값이다. 높이 재는 글 상자는
     *   입력창 글 폭과 같게 둬 자동 줄바꿈도 한 줄로 센다. 줄은 최대 줄 수 + 1 까지만 배치해 센다(긴 붙여넣기도 가볍게).
     * 변경 이유: 오늘 작업 검토에서 공식-화면 불일치와 자동 줄바꿈 미반영을 테스트로 확인 (소유자 2026-11-13 검토 요청).
     * 영향 범위: 입력창 줄 간격(약 22 → 24)·여러 줄 상자 높이(줄당 5 줄어듦)·자동 줄바꿈 시 상자 성장·한 줄 글자 세로 위치.
     *   한 줄 상자 높이(62)·↩ 동작·최대 8줄은 그대로. */
    /// 한 줄의 높이(고정, 줄 피치) — 글자와 무관하게 항상 같다
    static let lineHeight: CGFloat = 24
    /* 입력창 모양 (변경, 2026-11-17) — 웹과 같은 수치
     * 변경 전 정책: 상하 여백 19 · 한 줄 상자 62(=24+19×2) · 글자 14pt(systemFontSize+1). 상자가 한 줄 공식과 같았다.
     * 변경 후 정책: 상하 여백 10 · 글자 13pt(systemFontSize) · 상자 최소 높이 70 — 한 줄 공식(44)과 최소 높이가 분리돼
     *   한 줄 글은 상자 위쪽에 앉고 단추는 수직 가운데(웹과 같다). 여러 줄 판정은 공식 높이(oneLineHeight) 기준이라 최소 높이와 무관하다.
     * 변경 이유: 입력창 상하 패딩 줄이고 높이 자체는 조금 늘리며 폰트 한 단계 낮춤 (소유자 2026-11-17).
     * 영향 범위: 입력창 모양만. 줄 피치 24 · 최대 8줄 · ↩ 동작은 그대로. */
    /// 상하 안쪽 여백
    static let insetV: CGFloat = 10
    /// 상자 최소 높이 — 한 줄 공식보다 크다 (글은 위쪽, 단추는 가운데)
    static let minHeight: CGFloat = 70
    /// 한 줄 입력창 높이 (단추 정렬 판단의 기준)
    static var oneLineHeight: CGFloat { lineHeight + insetV * 2 }

    /// 입력창 글 속성 — 줄 높이 고정(최소=최대) + 글자를 줄 세로 가운데에. 그리기·높이 재기·자리 글자가 모두 이 값을 쓴다
    static func attributes(_ font: NSFont) -> [NSAttributedString.Key: Any] {
        let ps = NSMutableParagraphStyle()
        ps.minimumLineHeight = lineHeight
        ps.maximumLineHeight = lineHeight
        // 줄 높이를 키우면 남는 자리는 글자 위로 간다 — 그 절반만큼 기준선을 올려 가운데에 앉힌다
        let natural = font.ascender - font.descender + font.leading
        return [.font: font, .paragraphStyle: ps, .foregroundColor: NSColor.textColor,
                .baselineOffset: max((lineHeight - natural) / 2, 0)]
    }

    /// 글 전체에 입력창 속성을 다시 입힌다 — 코드로 글을 바꿀 때(제안 채우기·다시 쓰기·보낸 뒤 비우기)도 줄 높이가 풀리지 않게
    static func restyle(_ tv: NSTextView) {
        guard let storage = tv.textStorage, storage.length > 0, let font = tv.font else { return }
        storage.setAttributes(attributes(font), range: NSRange(location: 0, length: storage.length))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let tv = InputTextView()
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        tv.font = font
        // 상하 안쪽 여백 (2026-11-17: 19 → 10, 웹과 같은 수치)
        tv.textContainerInset = NSSize(width: 4, height: Self.insetV)
        // 줄 높이 고정 — 기본 문단 속성·입력 속성으로 심어 빈 칸·한 줄·여러 줄이 같은 줄 높이를 쓰게 한다 (높이 재기와 같은 값)
        let attrs = Self.attributes(font)
        tv.defaultParagraphStyle = attrs[.paragraphStyle] as? NSParagraphStyle
        tv.typingAttributes = attrs
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.placeholder = placeholder
        tv.onPasteImage = onPasteImage
        tv.onPasteText = onPasteText
        tv.string = text
        Self.restyle(tv)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? InputTextView else { return }
        if tv.string != text, !tv.hasMarkedText() {
            tv.string = text
            Self.restyle(tv)
        }
        tv.onPasteImage = onPasteImage
        tv.onPasteText = onPasteText
        if tv.placeholder != placeholder {
            tv.placeholder = placeholder
            tv.needsDisplay = true
        }
    }

    /* 입력창 높이 재기
     * 변경 전 정책: SwiftUI 가 묻는 폭으로 입력창 자신의 글 상자(textContainer) 폭을 바꿔 쟀다.
     *   (a) 바꾼 채 두면 묻는 폭이 실제 폭과 다를 때 줄이 안 접히고 입력창 밖으로 나갔고,
     *   (b) 재고 나서 폭을 되돌리면 배치가 무효가 돼 그리기 도중 다시 배치·크기 변경이 일어나 AppKit 예외로 앱이 죽었다(긴 글 붙여넣기).
     * 변경 후 정책: 높이는 따로 둔 측정용 글 상자에서 잰다. 입력창 자신의 글 상자는 늘 실제 폭을 따르고,
     *   여기서는 그 폭 그대로 배치만 끝내 둬서 그리기 도중에는 크기가 바뀌지 않는다.
     * 변경 이유: 줄 접기 수정 뒤 붙여넣기를 거듭하면 앱 크래시 (소유자 2026-11-04, 다른 맥 크래시 기록).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅 입력창의 줄 접기·높이. */
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let tv = nsView.documentView as? NSTextView else { return nil }
        let asked = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = asked ?? (nsView.frame.width > 0 ? nsView.frame.width : 300)
        if let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
        return CGSize(width: width, height: context.coordinator.measure.height(of: tv, width: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInput
        let measure = Measure()

        init(_ parent: ChatInput) { self.parent = parent }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            parent.text = tv.string
            tv.needsDisplay = true
        }

        func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
            if let onKey = parent.onKey, !tv.hasMarkedText(), let key = Self.key(selector, shift: (tv as? InputTextView)?.shiftDown == true),
               onKey(key) {
                return true
            }
            if selector == #selector(NSResponder.moveUp(_:)) { return recall(tv, up: true) }
            if selector == #selector(NSResponder.moveDown(_:)) { return recall(tv, up: false) }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            // ⇧↩ 는 줄바꿈 (⌥↩ 는 insertNewlineIgnoringFieldEditor 로 따로 와서 그대로 줄바꿈)
            if (tv as? InputTextView)?.shiftDown == true {
                tv.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            parent.onSubmit()
            return true
        }

        /// 글 상자 명령 → 가로챌 키 (⇧↩ 는 줄바꿈이라 넘기지 않는다)
        static func key(_ selector: Selector, shift: Bool) -> Key? {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return .up
            case #selector(NSResponder.moveDown(_:)): return .down
            case #selector(NSResponder.insertTab(_:)): return .tab
            case #selector(NSResponder.insertNewline(_:)): return shift ? nil : .enter
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)): return .escape
            default: return nil
            }
        }

        /* ↑↓ 로 이전 메시지 (새)
         * 변경 전 정책: ↑↓ 는 커서만 위·아래 줄로 옮겼다. 보냈던 말을 다시 쓰려면 대화에서 '다시 쓰기'를 눌러야 했다.
         * 변경 후 정책: ↑ 는 캐럿이 첫 줄(앞에 줄바꿈 없음, 빈 칸 포함)일 때 이전에 보낸 내 말로 바꾸고, 계속 누르면 더 이전으로 간다.
         *   ↓ 는 기록을 보는 중이고 캐럿이 마지막 줄일 때 더 최근 말로, 맨 끝을 지나면 처음 쓰던 글로 돌아간다. 캐럿은 글 끝으로.
         *   한글 조합 중(키를 누른 순간 조합 글이 있었으면)이나 ⇧·⌥·⌘ 를 같이 누르면(다른 명령으로 온다) 가로채지 않는다.
         *   기록 상태(어디를 보는지·쓰던 글)는 화면(`InputRecall`)이 들고, 여기서는 줄 조건만 본다.
         * 변경 이유: 입력창에서 ↑/↓ 로 이전에 보낸 메시지를 불러오게 (소유자 2026-11-13). xita 웹 입력창과 같은 규칙.
         * 영향 범위: 채팅 입력창의 ↑↓ (첫 줄·마지막 줄에서만). 여러 줄 글 안의 줄 이동·↩ 규칙은 그대로. */
        private func recall(_ tv: NSTextView, up: Bool) -> Bool {
            guard let onRecall = parent.onRecall, !tv.hasMarkedText(), (tv as? InputTextView)?.markedAtKeyDown != true
            else { return false }
            let s = tv.string as NSString
            let sel = tv.selectedRange()
            let before = s.substring(to: min(sel.location, s.length))
            let after = s.substring(from: min(NSMaxRange(sel), s.length))
            if up ? before.contains("\n") : after.contains("\n") { return false }
            guard let next = onRecall(up, tv.string) else { return false }
            tv.string = next
            ChatInput.restyle(tv)
            let end = NSRange(location: (next as NSString).length, length: 0)
            tv.setSelectedRange(end)
            tv.scrollRangeToVisible(end)
            tv.needsDisplay = true
            parent.text = next
            return true
        }
    }
}

/* 입력창 기록 보기 상태 (새 — 위 Coordinator.recall 주석 참고)
 * 어디를 보는지(index)·처음 쓰던 글(draft)·넣어 준 글(shown)을 든다. 입력창 글이 넣어 준 글과 다르면 고친 것이라
 * 기록 보기를 끝낸다(글은 그대로, 다음 ↑ 는 처음부터). 보내면 화면이 reset 한다. */
struct InputRecall {
    /// 보고 있는 기록 자리 (nil = 기록을 보고 있지 않다)
    private(set) var index: Int?
    /// 처음 ↑ 했을 때 쓰던 글 (맨 끝을 지나 ↓ 하면 돌려준다)
    private var draft = ""
    /// 입력창에 넣어 준 글
    private var shown: String?

    /// 보낸 말 → 불러올 기록: 그림 꼬리를 떼고, 바로 앞과 같은 말은 하나로, 빈 말은 뺀다
    static func entries<S: Sequence>(_ sent: S) -> [String] where S.Element == String {
        var out: [String] = []
        for s in sent {
            var t = s
            if let r = t.range(of: #"\n\[그림 \d+장\]$"#, options: .regularExpression) { t = String(t[..<r.lowerBound]) }
            if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || out.last == t { continue }
            out.append(t)
        }
        return out
    }

    mutating func reset() {
        index = nil
        draft = ""
        shown = nil
    }

    /// 입력창 글이 넣어 준 글과 다르면(고쳤으면) 기록 보기를 끝낸다
    private mutating func sync(_ current: String) {
        if index != nil, current != shown { reset() }
    }

    /// ↑: 한 칸 더 이전 말 (맨 처음이면 그대로). 기록이 없으면 nil
    mutating func older(_ current: String, _ entries: [String]) -> String? {
        sync(current)
        guard !entries.isEmpty else { return nil }
        let i: Int
        if let index {
            i = max(min(index, entries.count) - 1, 0)
        } else {
            draft = current
            i = entries.count - 1
        }
        index = i
        shown = entries[i]
        return entries[i]
    }

    /// ↓: 더 최근 말, 맨 끝을 지나면 처음 쓰던 글. 기록을 보고 있지 않으면 nil
    mutating func newer(_ current: String, _ entries: [String]) -> String? {
        sync(current)
        guard let index else { return nil }
        if index + 1 < entries.count {
            self.index = index + 1
            shown = entries[index + 1]
            return entries[index + 1]
        }
        let back = draft
        reset()
        return back
    }
}

/// 입력창 높이를 재는 따로 둔 글 상자 (입력창 자신의 배치는 건드리지 않는다)
final class Measure {
    private let storage = NSTextStorage()
    private let lm = NSLayoutManager()
    private let tc = NSTextContainer()

    init() {
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
    }

    /* 높이 재기 (고정 모델, 2026-11-13 재설계 — 위 lineSpacing 주석 참고)
     * 줄 수만 세고(배치된 줄 조각 + 끝 개행의 빈 줄) 높이는 고정 상수로 잇는다 — 글자(한글·영어·이모지)와 무관하게 항상 같다. */
    func height(of tv: NSTextView, width: CGFloat) -> CGFloat {
        let font = tv.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        tc.lineFragmentPadding = tv.textContainer?.lineFragmentPadding ?? 5
        // 입력창 글 폭과 같게 — 개행 없이 자동 줄바꿈된 줄도 센다 (폭을 안 정하면 한 줄로 끝까지 배치됐다)
        let inner = max(width - tv.textContainerInset.width * 2, 20)
        tc.size = NSSize(width: inner, height: .greatestFiniteMagnitude)
        storage.setAttributedString(NSAttributedString(string: tv.string, attributes: ChatInput.attributes(font)))
        // 최대 줄 수 + 1 줄까지만 배치해 센다 — 그 위로는 어차피 스크롤이라 긴 붙여넣기도 전부 배치하지 않는다
        let probe = NSRect(x: 0, y: 0, width: inner, height: ChatInput.lineHeight * CGFloat(ChatInput.maxLines + 1))
        var count = 0
        lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forBoundingRect: probe, in: tc)) { _, _, _, _, _ in count += 1 }
        // 끝의 개행은 빈 줄을 만들지만 조각이 배치되지 않아 세어지지 않는다 — 개행한 순간 바로 높이가 늘게 한 줄로 친다
        if !tv.string.isEmpty, tv.string.hasSuffix("\n") { count += 1 }
        let lines = CGFloat(min(max(count, ChatInput.minLines), ChatInput.maxLines))
        return lines * ChatInput.lineHeight + tv.textContainerInset.height * 2
    }
}

/// 자리 글자와 그림 붙여넣기를 하는 NSTextView
final class InputTextView: NSTextView {
    var placeholder = ""
    var onPasteImage: ((Data) -> Void)?
    /// 붙여넣은 글 → 넣을 토큰 (ChatInput.onPasteText)
    var onPasteText: ((String) -> String?)?
    /// 지금 처리 중인 키에 ⇧ 가 눌려 있었나 (↩ 를 보내기와 줄바꿈 중 고른다)
    private(set) var shiftDown = false
    /// 지금 처리 중인 키를 누른 순간 한글 조합 중이었나 (↑↓ 가 조합을 확정한 뒤 와도 기록을 부르지 않는다)
    private(set) var markedAtKeyDown = false

    /* Home·End·PgUp·PgDn
     * 변경 전 정책: macOS 기본대로 Home·End·PgUp·PgDn 은 화면만 스크롤하고 커서는 그대로였다. 3~8줄 입력창에선 아무 일도 없어 보였다.
     * 변경 후 정책: Home·End 는 커서를 줄 처음·끝으로, PgUp·PgDn 은 커서를 한 화면 위·아래로 옮긴다. ⇧ 를 같이 누르면 거기까지 고른다.
     *   ⌘·⌥·⌃ 를 같이 누르거나 한글 조합 중이면 기본 동작 그대로 둔다.
     * 변경 이유: 입력창에서 Home·End·PgUp·PgDn 이 안 먹음 (소유자 2026-11-04).
     * 영향 범위: 채팅 입력창(InputTextView)의 이 네 키만. */
    override func keyDown(with event: NSEvent) {
        shiftDown = event.modifierFlags.contains(.shift)
        markedAtKeyDown = hasMarkedText()
        defer {
            shiftDown = false
            markedAtKeyDown = false
        }
        // 한글 조합 중이면 입력기가 먼저 받게 둔다
        if !hasMarkedText(), event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           let (move, select) = Self.caretKeys[event.keyCode] {
            doCommand(by: shiftDown ? select : move)
            return
        }
        super.keyDown(with: event)
    }

    /// keyCode → (커서 옮기기, ⇧ 로 고르기)
    private static let caretKeys: [UInt16: (Selector, Selector)] = [
        115: (#selector(moveToBeginningOfLine(_:)), #selector(moveToBeginningOfLineAndModifySelection(_:))),
        119: (#selector(moveToEndOfLine(_:)), #selector(moveToEndOfLineAndModifySelection(_:))),
        116: (#selector(pageUp(_:)), #selector(pageUpAndModifySelection(_:))),
        121: (#selector(pageDown(_:)), #selector(pageDownAndModifySelection(_:))),
    ]

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        // 자리 글자도 본문과 같은 속성(고정 줄 높이·가운데 기준선)으로 그려 위치가 본문과 일치한다
        var attrs = ChatInput.attributes(font ?? .systemFont(ofSize: NSFont.systemFontSize + 1))
        attrs[.foregroundColor] = NSColor.placeholderTextColor
        let x = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5)
        placeholder.draw(at: NSPoint(x: x, y: textContainerInset.height), withAttributes: attrs)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if pb.string(forType: .string) == nil,
           let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation {
            onPasteImage?(tiff)
            return
        }
        // 긴 글은 토큰으로 (원문은 화면이 들고 보낼 때 붙인다)
        if let s = pb.string(forType: .string), let token = onPasteText?(s) {
            insertText(token, replacementRange: selectedRange())
            return
        }
        super.paste(sender)
    }
}
