import AppKit
import SwiftUI

/* 채팅 렌더링 공용 (새, 2026-11-13) — 답 서식(드래그 한 번에 선택되는 한 장의 글) · 코드 문법 강조 · 화면 동작 묶음.
 * 변경 전 정책: 답의 제목·목록·인용·표를 SwiftUI Text 하나에 글자 스타일로만 근사했다. Text 는 문단 속성(내어쓰기·문단 간격)을
 *   못 써서 목록이 들여쓰기 없이 붙고, 인용은 ❝ 글자, 표는 고정폭 문자표였다. 끝난 답도 그릴 때마다 처음부터 다시 파싱했다 —
 *   입력 한 글자·스트리밍 60ms·폭 조절 한 프레임마다 보이는 답을 모두 재파싱해 버벅임의 주원인이 됐다.
 * 변경 후 정책: 텍스트 블록 구간은 TextKit(NSTextView) 한 장으로 그린다 — 제목 위계·문단 간격·목록 내어쓰기(겹침·번호·체크)·
 *   인용(왼쪽 강조 막대)·진짜 표(NSTextTable)를 쓰면서 구간 전체가 드래그 한 번에 선택·복사된다. 끝난 답은 글 내용으로 캐시해
 *   다시 파싱하지 않는다. 코드블록은 언어별 문법 강조(Xcode 기본 색, 라이트·다크 대응)를 한다.
 * 변경 이유: 채팅 응답 가독성·서식 품질과 렌더링 성능 개선 (소유자 2026-11-13).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 답 표시. 마크다운 파싱 규칙·대화 데이터는 그대로. */

// MARK: - 배치 기준

public enum ChatLayout {
    /// 대화 읽기 칼럼 최대 폭 — 넓은 창에서는 가운데 칼럼으로 정렬
    static let column: CGFloat = 760
    /// 칼럼 좌우 여백 (웹 .ws-log 와 같다) — 오른쪽 미니맵(18) 과 글이 겹치지 않는 폭
    static let gutter: CGFloat = 20
    /* 머리줄 높이 (공용, 2026-11-13)
     * 채팅 머리줄(ChatHeader)과 제품 채팅 오른쪽 패널 탭 줄이 같이 쓴다 — 아래 선은 둘 다 이 높이 안쪽 바닥에 겹쳐 그린다.
     * 변경 전: 둘 다 34 였지만 채팅은 선을 34 아래에 따로 쌓아(35) 선·내용 시작이 오른쪽 패널보다 1pt 아래였다 (소유자 2026-11-13). */
    public static let headerHeight: CGFloat = 34
}

extension View {
    /// 대화 칼럼에 맞춘다 — 최대 760, 넓으면 가운데, 좁으면 좌우 20 여백
    func chatColumn(_ alignment: Alignment = .leading) -> some View {
        frame(maxWidth: ChatLayout.column, alignment: alignment)
            .padding(.horizontal, ChatLayout.gutter)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - 판 폭 끄는 중 (무거운 판은 놓을 때 한 번만 다시 배치)

/* 판 폭 끄는 중 (새, 2026-11-13)
 * 변경 전 정책: 구분선을 끄는 동안 채팅·터미널이 프레임마다 새 폭으로 다시 배치됐다. 측정(폭 60번 변경): 긴 답이 있는 채팅은
 *   프레임당 평균 21ms(최악 181ms), 터미널(3000줄)은 4ms — 한 프레임 16ms 를 넘어 끌기가 버벅였다. 줄 배치 비용 자체라 재는 횟수를
 *   줄여도 거의 그대로였다.
 * 변경 후 정책: 끄는 동안(PaneDrag.active)은 이 수정자를 단 판의 폭을 끌기 시작 때 폭으로 묶어 안을 다시 배치하지 않는다.
 *   남는 자리는 fill 색으로 채우고(빈칸이 안 보이게), 모자라면 잘린다. 놓으면 새 폭으로 한 번만 다시 배치한다.
 *   구분선·판 경계는 실시간으로 움직인다.
 * 변경 이유: 터미널 폭 끌 때 성능 저하·부드럽지 않음 (소유자 2026-11-13).
 * 영향 범위: 구분선을 끄는 동안의 채팅·터미널 배치 시점만. 놓은 뒤 모양은 그대로. */
@MainActor
public final class PaneDrag: ObservableObject {
    public static let shared = PaneDrag()
    @Published public private(set) var active = false

    public func begin() {
        if !active { active = true }
    }

    public func end() {
        if active { active = false }
    }
}

public struct FreezeWidthWhileDragging: ViewModifier {
    @ObservedObject private var drag = PaneDrag.shared
    /// 끌기 시작 때 폭 (끄는 동안만)
    @State private var frozen: CGFloat?
    let fill: Color

    public init(fill: Color) {
        self.fill = fill
    }

    public func body(content: Content) -> some View {
        GeometryReader { g in
            content
                .frame(width: frozen ?? g.size.width, height: g.size.height)
                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
                .background(fill)
                .clipped()
                .onChange(of: drag.active) { _, on in
                    frozen = on ? g.size.width : nil
                }
        }
    }
}

public extension View {
    /// 구분선을 끄는 동안 이 판의 폭을 묶어 다시 배치하지 않는다 (놓으면 한 번만). 남는 자리는 fill 색
    func freezeWidthWhileDragging(fill: Color) -> some View {
        modifier(FreezeWidthWhileDragging(fill: fill))
    }
}

// MARK: - 스크롤 위치 (맨 아래까지 남은 거리)

/* 스크롤 위치 읽기 (새, 2026-11-13)
 * macOS ScrollView 는 스크롤해도 내용 GeometryReader 의 preference 를 다시 보내지 않는다 — 200줄을 끝까지 스크롤해도 값은 처음
 * 한 번(0)만 왔다(직접 확인). 그래서 실제 NSScrollView 의 보이는 영역 변화(스크롤)와 문서 크기 변화(내용 늘어남)를 AppKit 알림으로
 * 받아 맨 아래까지 남은 거리를 알린다. 그 변화가 사람이 스크롤해서 생긴 것인지(byUser)도 함께 준다 — 휠·트랙패드 이벤트나 스크롤
 * 막대 끌기(live scroll)가 막 있었을 때만 사람으로 본다. 보이는 위치가 움직였는지만으로는 못 가른다: LazyVStack 이 줄 높이 추정을
 * 고치면 SwiftUI 가 보이는 내용을 붙잡으려고 위치를 옮겨, 사람이 안 건드려도 '움직임'이 생겼다(직접 확인).
 * 알림은 다음 런루프로 미뤄 한 번만 보낸다 (SwiftUI 배치 도중 상태를 바꾸지 않게, 스크롤 중 몰리지 않게). */
struct ScrollBottomReader: NSViewRepresentable {
    /// (맨 아래까지 남은 거리 pt, 사람이 스크롤해서 바뀐 것인가)
    let onChange: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
        view.attachIfNeeded()
    }

    final class ReaderView: NSView {
        var onChange: ((CGFloat, Bool) -> Void)?
        private weak var observed: NSScrollView?
        private var pending = false
        /// 지난번에 알린 보이는 위치 (사람 스크롤이라도 위치가 그대로면 알릴 것이 없다)
        private var lastOrigin: CGFloat?
        /// 스크롤 막대를 끌거나 트랙패드로 미는 중 (live scroll)
        private var liveScrolling = false
        /// 사람이 마지막으로 스크롤한 때 (휠 이벤트·live scroll 끝)
        private var lastUserScroll: TimeInterval = 0
        /// 휠 이벤트 감시 (이 스크롤 뷰 위에서 굴렸는지 본다)
        private var wheelMonitor: Any?

        deinit {
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachIfNeeded()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attachIfNeeded()
        }

        /// 감싼 스크롤 뷰가 바뀌었으면 다시 붙는다 — SwiftUI 는 뷰를 창에 붙인 뒤 스크롤 뷰 안으로 옮기기도 해서 처음 한 번으로는 못 찾는다
        func attachIfNeeded() {
            guard window != nil, enclosingScrollView !== observed else { return }
            attach()
        }

        private func attach() {
            let nc = NotificationCenter.default
            nc.removeObserver(self)
            observed = enclosingScrollView
            guard let scroll = observed else { return }
            scroll.contentView.postsBoundsChangedNotifications = true
            nc.addObserver(self, selector: #selector(changed(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            if let doc = scroll.documentView {
                doc.postsFrameChangedNotifications = true
                nc.addObserver(self, selector: #selector(changed(_:)), name: NSView.frameDidChangeNotification, object: doc)
            }
            nc.addObserver(self, selector: #selector(liveStarted(_:)), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            nc.addObserver(self, selector: #selector(liveEnded(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            if wheelMonitor == nil {
                wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    self?.wheel(event)
                    return event
                }
            }
            schedule()
        }

        @objc private func changed(_ note: Notification) {
            schedule()
        }

        @objc private func liveStarted(_ note: Notification) {
            liveScrolling = true
        }

        @objc private func liveEnded(_ note: Notification) {
            liveScrolling = false
            lastUserScroll = ProcessInfo.processInfo.systemUptime
            schedule()
        }

        /// 이 스크롤 뷰 위에서 휠·트랙패드를 굴렸으면 사람 스크롤로 적어 둔다
        private func wheel(_ event: NSEvent) {
            guard let scroll = observed, event.window === scroll.window else { return }
            if scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
                lastUserScroll = ProcessInfo.processInfo.systemUptime
            }
        }

        /// 지금 바뀐 것이 사람 스크롤 때문인가 — live scroll 중이거나 방금(0.4초 안) 굴렸다
        private var byUser: Bool {
            liveScrolling || ProcessInfo.processInfo.systemUptime - lastUserScroll < 0.4
        }

        private func schedule() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private func report() {
            pending = false
            guard let scroll = observed, let doc = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let distance = doc.isFlipped ? doc.bounds.height - visible.maxY : visible.minY
            let moved = lastOrigin.map { abs($0 - visible.minY) > 0.5 } ?? false
            lastOrigin = visible.minY
            onChange?(max(distance, 0), moved && byUser)
        }
    }
}

// MARK: - 화면 동작 묶음

/// 대화 줄의 단추가 부르는 동작 묶음. ChatLog 가 한 번 만든 같은 객체를 환경에 심어 두므로(닫힘 값을 환경에 직접 심으면
/// 그릴 때마다 '바뀐 값'이 돼 모든 줄이 다시 그려진다) 줄을 다시 그리게 만들지 않는다.
final class ChatActions {
    /// 입력창에 글을 채운다 (내 말 '다시 쓰기' — 보내지 않는다)
    var fillInput: (String) -> Void = { _ in }
    /* 턴·인용 동작 (새, 2026-11-14): 턴 복사 글 · 갈라치기 · 다시 시도 · 입력창에 인용 */
    /// 그 답이 든 턴의 답 글들 (빈 줄로 이은 것)
    var turnText: (UUID) -> String = { _ in "" }
    var fork: () -> Void = {}
    var retry: () -> Void = {}
    /// 고른 글을 입력창 끝에 인용으로
    var quote: (String) -> Void = { _ in }
    /// 경로 링크를 열 곳 (앱이 chatOpenFile 로 준 것 — 없으면 Finder 에서 보기)
    var openFile: ((String, Int?) -> Void)?
    /// http(s) 링크를 열 곳 (앱이 chatOpenURL 로 준 것 — 없으면 기본 브라우저)
    var openURL: ((URL) -> Void)?
}

struct ChatActionsKey: EnvironmentKey {
    static var defaultValue: ChatActions? { nil }
}

extension EnvironmentValues {
    var chatActions: ChatActions? {
        get { self[ChatActionsKey.self] }
        set { self[ChatActionsKey.self] = newValue }
    }
}

/* 파일 경로 링크 환경값 (새, 2026-11-14)
 * chatCwd: 답 속 상대 경로를 풀 기준 폴더 (ChatView 가 세션 작업 폴더를 심는다 — 없으면 경로 링크를 만들지 않는다).
 * chatOpenFile: 경로 링크를 누르면 부를 곳 (경로, 줄). 앱이 제품 화면 탐색기에서 열도록 심는다. 없으면 Finder 에서 보기.
 *   닫힘 값이라 줄마다 읽지 않는다 — ChatLog 가 한 번 읽어 ChatActions.openFile 로 넘긴다(줄을 다시 그리게 만들지 않게). */
private struct ChatCwdKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct ChatOpenFileKey: EnvironmentKey {
    static let defaultValue: ((String, Int?) -> Void)? = nil
}

/* 링크 열기 환경값 (새, 2026-11-19)
 * 변경 전 정책: http(s) 링크는 NSTextView 기본 동작으로 늘 기본 브라우저에서 열렸다.
 * 변경 후 정책: chatOpenURL 을 심으면 그쪽(제품 화면 사이드바 브라우저)으로 연다. 없으면 기본 브라우저.
 * 변경 이유: 채팅 답의 링크를 우측 사이드바 브라우저에서 열기 (사용자 처리메모 11, 2026-11-19).
 * 영향 범위: 채팅 답의 http(s) 링크. ⌘클릭은 늘 기본 브라우저. */
private struct ChatOpenURLKey: EnvironmentKey {
    static let defaultValue: ((URL) -> Void)? = nil
}

public extension EnvironmentValues {
    var chatCwd: String? {
        get { self[ChatCwdKey.self] }
        set { self[ChatCwdKey.self] = newValue }
    }

    var chatOpenFile: ((String, Int?) -> Void)? {
        get { self[ChatOpenFileKey.self] }
        set { self[ChatOpenFileKey.self] = newValue }
    }

    var chatOpenURL: ((URL) -> Void)? {
        get { self[ChatOpenURLKey.self] }
        set { self[ChatOpenURLKey.self] = newValue }
    }
}

/// 경로 링크 열기 — 앱이 준 곳(탐색기)이 있으면 거기, 없으면 Finder 에서 보기
@MainActor
func openChatFile(_ path: String, line: Int?, _ handler: ((String, Int?) -> Void)?) {
    if let handler { return handler(path, line) }
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

/// 링크 열기 — 앱이 준 곳(사이드바 브라우저)이 있으면 거기, 없으면 기본 브라우저
@MainActor
func openChatURL(_ url: URL, _ handler: ((URL) -> Void)?) {
    if let handler { return handler(url) }
    NSWorkspace.shared.open(url)
}

/// ⌘클릭인가 — 링크를 앱 밖(Finder·기본 브라우저)으로 여는 조건
@MainActor
func linkCommandHeld() -> Bool {
    NSApp.currentEvent?.modifierFlags.contains(.command) == true
}

/// ⌘+파일 링크 — 폴더는 Finder 에서 열고, 파일은 Finder 에서 보기
@MainActor
func revealInFinder(_ url: URL) {
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
        NSWorkspace.shared.open(url)
    } else {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

// MARK: - 색 (라이트·다크)

enum MDColors {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
    }

    /// 인라인 코드 — 배경 음영 없이 글자색으로만 구분 (음영이 가독성을 떨어뜨렸다)
    static let inlineCode = dynamic(0xB8335C, 0xF28BA8)
    static let codeBackground = dynamic(0xF6F7F9, 0x1D1E21)
    static let codeHeader = dynamic(0xECEEF1, 0x27282C)
    static let tableHeader = dynamic(0xF1F3F6, 0x2A2B30)
    // 문법 강조 — Xcode 기본 테마 색
    static let keyword = dynamic(0xAD3DA4, 0xFC5FA3)
    static let string = dynamic(0xC41A16, 0xFC6A5D)
    static let number = dynamic(0x1C00CF, 0xD0BF69)
    static let comment = dynamic(0x6C7986, 0x7F8C98)
    static let type = dynamic(0x0B6E99, 0x5DD8FF)
}

// MARK: - 답 렌더 파트

/// 렌더 파트: 연속된 텍스트 블록은 한 장의 서식 글(선택 한 덩어리), 코드·그림·구분선은 블록
enum RichPart {
    case rich(NSAttributedString)
    case block(MDBlock)
}

extension Markdown {
    /// base: 답 속 파일 경로를 풀 기준 폴더 (있으면 실제 파일 경로를 링크로)
    static func richParts(_ blocks: [MDBlock], scale: Double, base: String? = nil) -> [RichPart] {
        var parts: [RichPart] = []
        var run: [MDBlock] = []
        func flush() {
            guard !run.isEmpty else { return }
            parts.append(.rich(MDRich.build(run, scale: scale, base: base)))
            run = []
        }
        for b in blocks {
            if isTextual(b) {
                run.append(b)
            } else {
                flush()
                parts.append(.block(b))
            }
        }
        flush()
        return parts
    }
}

/// 끝난 답의 렌더 파트 캐시 (글 내용 + 글자 배율이 열쇠). 같은 답은 다시 파싱하지 않는다
final class RichCache {
    static let shared = RichCache()
    private final class Box {
        let parts: [RichPart]
        init(_ parts: [RichPart]) { self.parts = parts }
    }

    private let cache = NSCache<NSString, Box>()

    init() { cache.countLimit = 400 }

    func parts(_ text: String, scale: Double, base: String? = nil) -> [RichPart] {
        let key = "\(scale)|\(base ?? "")|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.parts }
        let parts = Markdown.richParts(Markdown.parse(text), scale: scale, base: base)
        cache.setObject(Box(parts), forKey: key)
        return parts
    }
}

// MARK: - 마크다운 → 서식 글 (TextKit)

enum MDRich {
    /// base: 답 속 파일 경로를 풀 기준 폴더 (nil 이면 경로 링크를 만들지 않는다 — 문서 화면 등)
    static func build(_ blocks: [MDBlock], scale: Double, base: String? = nil) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, b) in blocks.enumerated() {
            let start = out.length
            add(b, out, scale: scale, first: i == 0, quote: nil, base: base)
            // 표 바로 다음 글 위에 여백 — 표 자체의 아래 여백(margin)은 TextKit 이 무시해 다음 글이 표에 붙었다 (2026-11-13)
            if i > 0, case .table = blocks[i - 1], !isTable(b), out.length > start {
                spaceBefore(out, at: start, 14 * scale)
            }
        }
        trimTrailingNewlines(out)
        return out
    }

    private static func isTable(_ b: MDBlock) -> Bool {
        if case .table = b { return true }
        return false
    }

    /// start 가 든 문단의 위 간격을 적어도 gap 으로
    private static func spaceBefore(_ out: NSMutableAttributedString, at start: Int, _ gap: CGFloat) {
        let range = (out.string as NSString).paragraphRange(for: NSRange(location: start, length: 0))
        let current = out.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
        let ps = (current?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        ps.paragraphSpacingBefore = max(ps.paragraphSpacingBefore, gap)
        out.addAttribute(.paragraphStyle, value: ps, range: range)
    }

    static func trimTrailingNewlines(_ s: NSMutableAttributedString) {
        while s.length > 0, (s.string as NSString).character(at: s.length - 1) == 10 {
            s.deleteCharacters(in: NSRange(location: s.length - 1, length: 1))
        }
    }

    /* 인라인 꾸밈(굵게·기울임·코드·취소선·링크)을 AppKit 서식으로. 문단 안 줄바꿈은 같은 문단으로 남긴다(U+2028)
     * 파일 경로 링크 (변경, 2026-11-14)
     * 변경 전 정책: 링크는 마크다운 링크([글](주소))뿐이었다. 답 속 파일 경로는 그냥 글이었다.
     * 변경 후 정책: base(세션 작업 폴더)가 있으면 백틱 코드 조각 전체나 맨 글 속 경로 글자(src/app.ts · src/app.ts:42 ·
     *   /Users/…/x.swift)가 base 기준 실제 파일일 때 file 링크(줄은 #L42)로 만든다. 누르면 RichText 가 탐색기(없으면 Finder)에서 연다.
     *   http(s) 링크는 그대로 기본 브라우저로.
     * 변경 이유: 답변 속 파일 경로를 눌러 탐색기에서 바로 열 수 있게 (소유자 2026-11-14).
     * 영향 범위: 채팅 답의 인라인 글. base 를 안 주는 문서 화면은 그대로. */
    static func inline(_ s: String, font: NSFont, color: NSColor, base: String? = nil) -> NSAttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
        let out = NSMutableAttributedString()
        let fm = NSFontManager.shared
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            var code = false
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    f = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .regular)
                    attrs[.foregroundColor] = MDColors.inlineCode
                    code = true
                }
                if intent.contains(.stronglyEmphasized) { f = fm.convert(f, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { f = fm.convert(f, toHaveTrait: .italicFontMask) }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let url = run.link {
                attrs[.link] = url
                attrs[.foregroundColor] = NSColor.linkColor
            } else if code, let base, let file = ChatRules.fileLink(text, base: base) {
                attrs[.link] = file
            }
            attrs[.font] = f
            if let base, !code, run.link == nil {
                appendLinkingPaths(text, attrs, base: base, to: out)
            } else {
                out.append(NSAttributedString(string: text, attributes: attrs))
            }
        }
        out.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: NSRange(location: 0, length: out.length))
        return out
    }

    /// 맨 글을 붙이며 그 안의 실제 파일 경로 글자에 file 링크를 단다
    private static func appendLinkingPaths(_ text: String, _ attrs: [NSAttributedString.Key: Any], base: String,
                                           to out: NSMutableAttributedString) {
        let ns = text as NSString
        var cursor = 0
        for r in ChatRules.pathCandidates(text) {
            guard let file = ChatRules.fileLink(ns.substring(with: r), base: base) else { continue }
            if r.location > cursor {
                out.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: r.location - cursor)), attributes: attrs))
            }
            var linked = attrs
            linked[.link] = file
            out.append(NSAttributedString(string: ns.substring(with: r), attributes: linked))
            cursor = r.location + r.length
        }
        if cursor < ns.length {
            out.append(NSAttributedString(string: ns.substring(from: cursor), attributes: attrs))
        }
    }

    private static func para(_ scale: Double, before: CGFloat = 0, after: CGFloat, head: CGFloat = 0, first: CGFloat? = nil,
                             tab: CGFloat? = nil, blocks: [NSTextBlock] = [], align: NSTextAlignment = .natural,
                             line: CGFloat = 4) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = line * scale
        p.paragraphSpacingBefore = before * scale
        p.paragraphSpacing = after * scale
        p.headIndent = head
        p.firstLineHeadIndent = first ?? head
        p.tabStops = tab.map { [NSTextTab(textAlignment: .left, location: $0)] } ?? []
        p.textBlocks = blocks
        p.alignment = align
        return p
    }

    /// 한 문단 (끝 줄바꿈 + 문단 속성)
    private static func paragraph(_ s: NSAttributedString, font: NSFont, _ style: NSParagraphStyle) -> NSAttributedString {
        let m = NSMutableAttributedString(attributedString: s)
        m.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        m.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: m.length))
        return m
    }

    private static func add(_ b: MDBlock, _ out: NSMutableAttributedString, scale: Double, first: Bool, quote: NSTextBlock?,
                            base: String?) {
        let size = 14 * scale
        let body = NSFont.systemFont(ofSize: size)
        let color: NSColor = quote == nil ? .labelColor : .secondaryLabelColor
        let qb: [NSTextBlock] = quote.map { [$0] } ?? []
        switch b {
        case let .heading(level, text):
            let f = NSFont.systemFont(ofSize: (level <= 1 ? 20 : level == 2 ? 17 : 15) * scale, weight: level <= 2 ? .bold : .semibold)
            out.append(paragraph(inline(text, font: f, color: color, base: base), font: f,
                                 para(scale, before: first ? 0 : (level <= 2 ? 16 : 12), after: 6, blocks: qb, line: 2)))
        case let .paragraph(text):
            out.append(paragraph(inline(text, font: body, color: color, base: base), font: body, para(scale, after: 10, blocks: qb)))
        case let .list(items):
            for (i, it) in items.enumerated() {
                let indent = CGFloat(it.depth) * 22 * scale
                let numbered = it.checked == nil && (it.marker.map { $0 != "•" } ?? false)
                let markerWidth = (numbered ? 26 : 18) * scale
                var markerFont = body
                let marker: String
                let markerColor: NSColor
                if let checked = it.checked {
                    marker = checked ? "☑" : "☐"
                    markerColor = checked ? .controlAccentColor : .tertiaryLabelColor
                } else if numbered {
                    marker = it.marker ?? "1."
                    markerColor = .controlAccentColor // 머리표는 강조색 — 목록이 구조로 읽히게 (소유자 2026-11-12 규칙)
                    markerFont = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                } else {
                    marker = it.depth % 2 == 0 ? "•" : "◦"
                    markerColor = .controlAccentColor // 머리표는 강조색 — 목록이 구조로 읽히게 (소유자 2026-11-12 규칙)
                }
                let s = NSMutableAttributedString(string: marker + "\t", attributes: [.font: markerFont, .foregroundColor: markerColor])
                s.append(inline(it.text, font: body, color: it.checked == true ? .secondaryLabelColor : color, base: base))
                let last = i == items.count - 1
                out.append(paragraph(s, font: body, para(scale, after: last ? 10 : 4, head: indent + markerWidth, first: indent,
                                                        tab: indent + markerWidth, blocks: qb)))
            }
        case let .quote(inner):
            let block = quote ?? quoteBlock(scale)
            for (i, ib) in inner.enumerated() {
                add(ib, out, scale: scale, first: first && i == 0, quote: block, base: base)
            }
        case let .table(head, align, rows):
            table(head, align, rows, out, scale: scale, color: color, base: base)
        case let .code(_, text, _):
            // 인용 안의 코드 (본문 코드블록은 블록 렌더가 따로 그린다)
            let f = NSFont.monospacedSystemFont(ofSize: 12.5 * scale, weight: .regular)
            let s = NSAttributedString(string: text.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: [.font: f, .foregroundColor: color])
            out.append(paragraph(s, font: f, para(scale, after: 10, blocks: qb)))
        case let .image(alt, _):
            guard !alt.isEmpty else { return }
            let s = NSAttributedString(string: "[그림] \(alt)", attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor])
            out.append(paragraph(s, font: body, para(scale, after: 10, blocks: qb)))
        case .rule:
            return
        }
    }

    /// 인용 — 왼쪽 강조 막대 + 안쪽 여백
    private static func quoteBlock(_ scale: Double) -> NSTextBlock {
        let b = NSTextBlock()
        b.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        b.setBorderColor(NSColor.controlAccentColor.withAlphaComponent(0.5), for: .minX)
        b.setWidth(12 * scale, type: .absoluteValueType, for: .padding, edge: .minX)
        b.setWidth(2, type: .absoluteValueType, for: .margin, edge: .minY)
        b.setWidth(10 * scale, type: .absoluteValueType, for: .margin, edge: .maxY)
        return b
    }

    /// 진짜 표 — 머리 행 굵게·옅은 배경, 칸마다 정렬, 가는 경계선. 표 안 글도 드래그로 같이 선택된다
    private static func table(_ head: [String], _ align: [TextAlignment], _ rows: [[String]],
                              _ out: NSMutableAttributedString, scale: Double, color: NSColor, base: String?) {
        let cols = max(head.count, 1)
        /* 표 선 (변경, 2026-11-13)
         * 변경 전 정책: 칸마다 네 변에 1pt 선을 두고 겹친 선을 합치게(collapsesBorders) 했다. 반투명 선(separatorColor)이 이웃 칸과
         *   같은 자리에 한 번씩 그려져 안쪽 선만 두 배 진했다(측정: 바깥 선 불투명도 0.10, 안쪽 0.19) — 중간 선이 굵어 보였다.
         * 변경 후 정책: 칸마다 오른쪽·아래 선만, 첫 열은 왼쪽, 첫 행은 위 선까지 — 모든 선이 한 번만 그려져 진하기가 같다.
         *   표 위·아래 여백(margin)은 TextKit 이 무시해 표 다음 글이 표에 붙었다 → 여백은 다음 문단 위 간격으로 준다(build).
         * 변경 이유: 표 중간 선이 가끔 굵다 + 표 다음 줄이 너무 붙는다 (소유자 2026-11-13).
         * 영향 범위: 답·문서 표의 선·아래 여백. 칸 내용·정렬은 그대로. */
        let t = NSTextTable()
        t.numberOfColumns = cols
        t.collapsesBorders = false
        t.hidesEmptyCells = false
        for (r, row) in ([head] + rows).enumerated() {
            let header = r == 0
            let f = NSFont.systemFont(ofSize: 13 * scale, weight: header ? .semibold : .regular)
            for c in 0..<cols {
                let cell = NSTextTableBlock(table: t, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxX)
                cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                if c == 0 { cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .minX) }
                if r == 0 { cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY) }
                cell.setBorderColor(NSColor.separatorColor)
                cell.setWidth(10 * scale, type: .absoluteValueType, for: .padding, edge: .minX)
                cell.setWidth(10 * scale, type: .absoluteValueType, for: .padding, edge: .maxX)
                cell.setWidth(5 * scale, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(5 * scale, type: .absoluteValueType, for: .padding, edge: .maxY)
                if header { cell.backgroundColor = MDColors.tableHeader }
                let a: NSTextAlignment = c < align.count ? (align[c] == .center ? .center : align[c] == .trailing ? .right : .left) : .left
                let text = c < row.count ? row[c] : ""
                out.append(paragraph(inline(text, font: f, color: color, base: base), font: f, para(scale, after: 0, blocks: [cell], align: a, line: 2)))
            }
        }
    }
}

// MARK: - 서식 글 뷰 (선택 가능한 한 장)

/* 서식 글 뷰 — TextKit 1(NSTextView)
 * (성능, 2026-11-13) 변경 전 정책: 높이를 따로 둔 측정용 글 상자에서 재고, 표시 뷰는 그 뒤 제 폭으로 또 배치했다 — 폭이 바뀔 때마다
 *   같은 글을 두 번 배치했다. 측정 기억도 폭 하나뿐이라, 이상적 크기 질문(폭 없음 → 520)과 실제 폭을 번갈아 물으면 매번 다시 쟀다.
 *   패널 폭을 끄는 동안 긴 답이 보이면 한 프레임에 평균 24ms(최악 87ms)가 들었다(측정).
 * 변경 후 정책: 표시 뷰의 글 상자를 그 폭으로 두고 한 번만 배치해 높이를 잰다(곧 그 폭으로 그릴 때 다시 배치하지 않는다).
 *   폭별 높이를 기억하고(같은 글 동안), 폭 없는 질문에는 새로 배치하지 않고 마지막 크기로 답한다.
 * 영향 범위: 답·문서 서식 글의 높이 재기 시점만. 모양·선택은 그대로. */
/* 경로 링크·선택 인용 (변경, 2026-11-14)
 * 변경 전 정책: 링크를 누르면 시스템이 그 주소를 열었다(파일 경로 링크는 없었다). 우클릭 메뉴는 글 상자 기본 메뉴뿐이었다.
 * 변경 후 정책: file 링크(답 속 파일 경로)를 누르면 chatOpenFile(제품 화면 탐색기, 없으면 Finder 에서 보기)로 연다. http(s) 는 그대로.
 *   글을 고른 채 우클릭하면 맨 위에 "입력창에 인용" — 고른 글을 "> " 인용으로 입력창 끝에 붙인다(대화 화면에서만).
 * 변경 이유: 답변 속 파일 경로 열기와 고른 글 인용 지원 (소유자 2026-11-14).
 * 영향 범위: 채팅 답의 서식 글. 문서 화면(동작 묶음 없음)은 메뉴가 그대로고 file 링크도 만들지 않는다. */
struct RichText: NSViewRepresentable {
    let text: NSAttributedString

    final class Coordinator: NSObject, NSTextViewDelegate {
        /// 지금 표시 중인 글 (같은 객체면 다시 넣지 않는다)
        var shown: NSAttributedString?
        /// 표시 뷰의 글 체계 — NSTextView 는 글 저장소를 소유하지 않아 여기서 붙들어 둔다
        var displayStorage: NSTextStorage?
        /// 지금 글의 폭별 높이 (반 pt 단위 열쇠)
        var heights: [Int: CGFloat] = [:]
        /// 마지막으로 답한 크기 (폭 없는 질문에 쓴다)
        var lastSize: CGSize?
        /// 대화 줄 동작 (인용·경로 링크 열기) — 대화 화면이 심는다
        var actions: ChatActions?

        /* 링크 누름 (변경, 2026-11-19)
         * 변경 전 정책: file 링크만 탐색기(없으면 Finder)로 열고, http(s) 는 NSTextView 기본 동작(기본 브라우저)에 맡겼다.
         * 변경 후 정책: file 링크는 탐색기, http(s) 링크는 사이드바 브라우저(chatOpenURL, 없으면 기본 브라우저)로 연다.
         *   ⌘클릭은 둘 다 앱 밖으로 — 파일·폴더는 Finder, 링크는 기본 브라우저.
         * 변경 이유: 채팅 경로·링크를 사이드바에서 열고 ⌘클릭은 밖으로 (사용자 처리메모 10·11, 2026-11-19).
         * 영향 범위: 채팅 답의 링크 누름만. 그 밖의 스킴(mailto 등)은 전처럼 시스템이 연다. */
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            let fileHandler = actions?.openFile
            let urlHandler = actions?.openURL
            if url.isFileURL {
                MainActor.assumeIsolated {
                    if linkCommandHeld() { revealInFinder(url) }
                    else { openChatFile(url.path, line: ChatRules.linkLine(url), fileHandler) }
                }
                return true
            }
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
            MainActor.assumeIsolated {
                if linkCommandHeld() { NSWorkspace.shared.open(url) } else { openChatURL(url, urlHandler) }
            }
            return true
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard actions != nil, view.selectedRange().length > 0 else { return menu }
            let item = NSMenuItem(title: "입력창에 인용", action: #selector(quoteSelection(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = view
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        @objc func quoteSelection(_ sender: NSMenuItem) {
            guard let tv = sender.representedObject as? NSTextView else { return }
            let r = tv.selectedRange()
            guard r.length > 0, NSMaxRange(r) <= (tv.string as NSString).length else { return }
            actions?.quote((tv.string as NSString).substring(with: r))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let tv = NSTextView(frame: .zero, textContainer: container)
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        tv.delegate = context.coordinator
        storage.setAttributedString(text)
        context.coordinator.displayStorage = storage
        context.coordinator.shown = text
        context.coordinator.actions = context.environment.chatActions
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        context.coordinator.actions = context.environment.chatActions
        show(tv, context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        let c = context.coordinator
        show(tv, c)
        guard let w = proposal.width, w.isFinite, w > 1 else {
            // 이상적 크기 질문 — 새로 배치하지 않고 마지막 크기로 답한다
            return c.lastSize ?? measure(tv, c, width: tv.frame.width > 1 ? tv.frame.width : 520)
        }
        return measure(tv, c, width: w)
    }

    /// 글이 바뀌었으면 표시 뷰에 넣고 높이 기억을 비운다
    private func show(_ tv: NSTextView, _ c: Coordinator) {
        guard c.shown !== text else { return }
        tv.textStorage?.setAttributedString(text)
        c.shown = text
        c.heights.removeAll(keepingCapacity: true)
        c.lastSize = nil
    }

    /// 그 폭의 높이 — 기억에 있으면 그대로, 없으면 표시 뷰의 글 상자를 그 폭으로 두고 한 번 배치해 잰다
    private func measure(_ tv: NSTextView, _ c: Coordinator, width: CGFloat) -> CGSize {
        let key = Int((width * 2).rounded())
        let height: CGFloat
        if let h = c.heights[key] {
            height = h
        } else if let lm = tv.layoutManager, let tc = tv.textContainer {
            if abs(tc.size.width - width) > 0.25 { tc.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
            lm.ensureLayout(for: tc)
            height = ceil(lm.usedRect(for: tc).height)
            if c.heights.count >= 16 { c.heights.removeAll(keepingCapacity: true) }
            c.heights[key] = height
        } else {
            height = 0
        }
        let size = CGSize(width: width, height: height)
        c.lastSize = size
        return size
    }
}

// MARK: - 코드 문법 강조

/// 가벼운 문법 강조 — 주석·문자열·숫자·예약어·타입(대문자로 시작하는 이름). 언어를 모르면 그대로 둔다. 결과는 캐시한다
enum CodeHighlight {
    private struct Family {
        let regex: NSRegularExpression
        let keywords: Set<String>
        let caseInsensitive: Bool
        let types: Bool
    }

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 300
        return c
    }()

    /// 1 주석 · 2 문자열 · 3 숫자 · 4 이름. 주석 규칙이 없는 언어는 1번 무리가 아무것도 잡지 않는다
    private static func regex(comment: String) -> NSRegularExpression {
        let string = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`"#
        let number = #"\b(?:0[xX][0-9a-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
        let ident = #"[A-Za-z_$][A-Za-z0-9_$]*"#
        let first = comment.isEmpty ? "(?!)" : comment
        // swiftlint:disable:next force_try
        return try! NSRegularExpression(pattern: "(\(first))|(\(string))|(\(number))|(\(ident))")
    }

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

    private static let families: [String: Family] = {
        let slash = #"//[^\n]*|/\*[\s\S]*?\*/"#
        let hash = #"#[^\n]*"#
        let swift = words("let var func if else guard return import struct class enum case switch default for in while repeat break continue protocol extension init deinit self Self nil true false try catch throw throws rethrows async await public private fileprivate internal open static final override where some any inout defer do is as typealias associatedtype weak unowned lazy mutating nonmutating get set willSet didSet subscript convenience required actor nonisolated")
        let rust = words("fn let mut pub use mod struct enum impl trait for in if else match loop while return self Self crate super as where async await move ref true false const static type dyn unsafe break continue extern")
        let js = words("const let var function return if else for while do switch case default break continue new this class extends import from export async await try catch finally throw typeof instanceof in of null undefined true false interface type enum implements readonly public private protected yield delete void as")
        let go = words("func package import var const type struct interface map chan go defer return if else for range switch case default break continue select nil true false fallthrough goto")
        let kotlin = words("fun val var class object interface if else when for while do return import package public private protected internal override open data sealed companion null true false this super new static final void try catch throw throws extends implements abstract enum")
        let c = words("int char float double void long short unsigned signed bool struct union enum typedef const static extern return if else for while do switch case default break continue sizeof true false nullptr NULL class public private protected virtual template typename namespace using new delete auto")
        let py = words("def class if elif else for while return import from as with try except finally raise pass break continue lambda yield None True False and or not in is global nonlocal async await self")
        let sh = words("if then else elif fi for in do done while until case esac function return export local echo cd exit set unset source alias sudo")
        let sql = words("select from where insert into values update set delete create table drop alter index join left right inner outer on group by order having limit as and or not null is in like distinct union all primary key foreign references default")
        let lit = words("true false null")
        func fam(_ comment: String, _ kw: Set<String>, ci: Bool = false, types: Bool = true) -> Family {
            Family(regex: regex(comment: comment), keywords: kw, caseInsensitive: ci, types: types)
        }
        var m: [String: Family] = [:]
        func put(_ names: [String], _ f: Family) { for n in names { m[n] = f } }
        put(["swift"], fam(slash, swift))
        put(["rust", "rs"], fam(slash, rust))
        put(["js", "javascript", "ts", "typescript", "jsx", "tsx", "mjs", "cjs", "vue"], fam(slash, js))
        put(["go", "golang"], fam(slash, go))
        put(["kotlin", "kt", "kts", "java", "scala", "dart"], fam(slash, kotlin))
        put(["c", "h", "cpp", "c++", "cc", "hpp", "objc", "objective-c", "cs", "csharp"], fam(slash, c))
        put(["python", "py"], fam(hash, py))
        put(["sh", "bash", "zsh", "shell", "console", "terminal"], fam(hash, sh, types: false))
        put(["sql"], fam(#"--[^\n]*"#, sql, ci: true, types: false))
        put(["json", "jsonc"], fam("", lit, types: false))
        put(["yaml", "yml", "toml", "ini"], fam(hash, lit, types: false))
        return m
    }()

    /// 코드 한 덩이를 강조한 글. 모르는 언어거나 너무 길면(6만 자 초과) 색 없이 둔다
    static func highlight(_ code: String, lang: String, size: CGFloat) -> AttributedString {
        let key = "\(lang)|\(size)|\(code)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let ns = code as NSString
        var out = AttributedString()
        if let fam = families[lang.lowercased()], ns.length <= 60_000 {
            var cursor = 0
            func plain(_ end: Int) {
                guard end > cursor else { return }
                out += AttributedString(ns.substring(with: NSRange(location: cursor, length: end - cursor)))
                cursor = end
            }
            func colored(_ r: NSRange, _ color: NSColor) {
                plain(r.location)
                var seg = AttributedString(ns.substring(with: r))
                seg.foregroundColor = SwiftUI.Color(nsColor: color)
                out += seg
                cursor = r.location + r.length
            }
            fam.regex.enumerateMatches(in: code, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                guard let m else { return }
                if m.range(at: 1).location != NSNotFound {
                    colored(m.range(at: 1), MDColors.comment)
                } else if m.range(at: 2).location != NSNotFound {
                    colored(m.range(at: 2), MDColors.string)
                } else if m.range(at: 3).location != NSNotFound {
                    colored(m.range(at: 3), MDColors.number)
                } else if m.range(at: 4).location != NSNotFound {
                    let r = m.range(at: 4)
                    let w = ns.substring(with: r)
                    if fam.keywords.contains(fam.caseInsensitive ? w.lowercased() : w) {
                        colored(r, MDColors.keyword)
                    } else if fam.types, let f = w.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(f), w.count > 1 {
                        colored(r, MDColors.type)
                    }
                }
            }
            plain(ns.length)
        } else {
            out = AttributedString(code)
        }
        out.font = .system(size: size, design: .monospaced)
        cache.setObject(Box(out), forKey: key)
        return out
    }
}