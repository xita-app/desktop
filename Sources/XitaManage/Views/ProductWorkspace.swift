import SwiftUI
import AppKit
import WebKit
import SwiftTerm
import XitaAgent
import XitaCoreBridge

/* 제품 작업 공간 (채팅 + 오른쪽 사이드바)
 * 변경 전 정책: 제품 화면은 현황(개요·작업·출시·기록)만 보였다. 에이전트와 대화하려면 '에이전트 대화' 창이나 터미널의 xita cli 를 따로 열었고,
 *   그 대화는 제품 저장소와 이어지지 않았다.
 * 변경 후 정책: 제품 화면 위 '현황 | 채팅' 전환. 채팅은 제품 저장소(모노레포면 맨 위 폴더)에서 연 xitad 세션이다 (xita cli 를 그 폴더에서 연 것과 같다).
 *   오른쪽 사이드바(접기 가능)에 터미널(그 폴더의 로그인 셸) · 탐색기(파일 나무·미리보기) · Git(변경·차이·최근 커밋·커밋) · 브라우저.
 *   대화·터미널은 제품마다 앱이 켜져 있는 동안 유지한다.
 * 변경 이유: 일반 에이전트 데스크톱 앱처럼 제품 안에서 바로 일을 시키고 결과를 보기 위해 (사용자 요청).
 * 영향 범위: 제품 화면. 데이터는 xitad 세션·저장소 폴더. 커밋은 사람이 누를 때만, 확인 후. */
@MainActor
final class WorkspaceStore: ObservableObject {
    static let shared = WorkspaceStore()

    enum Mode: String { case overview, work, chat }

    @Published var modes: [String: Mode] = [:]
    /* 대화 진입 시 우측 사이드바 기본 안 열림 (변경, 2026-11-27) — 필요하면 단추·링크로 연다. 웹과 동일.
     * 변경 전 정책: 사이드바가 기본으로 열려 대화 칸을 눌렀다. */
    @Published var inspectorShown = false
    @Published var tab: InspectorTab = .terminal
    /// 채팅 답의 경로 링크가 탐색기에서 열어 달라고 한 파일·폴더 (탐색기가 가져가고 비운다)
    @Published var revealFile: URL?
    /// 채팅 답의 링크가 사이드바 브라우저에서 열어 달라고 한 주소 (브라우저가 가져가고 비운다)
    @Published var browserURL: URL?
    private var chats: [String: ChatSession] = [:]
    private var terminals: [String: LocalProcessTerminalView] = [:]
    /// 터미널을 연 폴더 — 저장소 경로가 바뀌면 옛 셸을 정리한다 (chat 캐시와 같은 규칙)
    private var terminalRoots: [String: String] = [:]
    /// 터미널마다 붙인 크기 변경 묶기 (터미널은 대리를 약하게 잡으므로 여기서 붙들어 둔다)
    private var resizers: [String: TerminalResizeCoalescer] = [:]

    func mode(_ product: String) -> Mode { modes[product] ?? .overview }

    /* 제품 채팅 세션 캐시 (변경, 2026-11-28)
     * 변경 전 정책: 제품 id 로만 캐시해서, 앱이 켜져 있는 동안 저장소 폴더(repo_path)가 바뀌어도
     *   옛 폴더(또는 폴더 없음)의 세션을 계속 썼다. 폴더 이동 뒤 경로를 정정해도 채팅이 새 폴더에 붙지 않았다.
     * 변경 후 정책: 저장소 폴더가 바뀌었고 응답 중이 아니면 옛 세션을 닫고 새 폴더로 새 세션을 만든다.
     *   응답 중이면 턴을 끊지 않게 그대로 두고, 끝난 뒤 화면 갱신에서 바꾼다 (웹 mountWorkspace 와 같은 규칙).
     * 변경 이유: 제품 작업 폴더 이동 뒤 앱 채팅이 새 폴더를 따라가지 않음 (2026-11-28).
     * 영향 범위: 제품 화면 채팅의 세션 캐시. 에이전트 대화 창은 이 캐시를 쓰지 않는다. */
    func chat(product: String, root: String?) -> ChatSession {
        if let c = chats[product] {
            if c.cwd == root || c.busy { return c }
            c.closeForFolderChange()
            chats[product] = nil
        }
        let c = ChatSession(cwd: root, product: product) {
            Daemon(base: XitaBridge.base, token: XitaBridge.token ?? "")
        }
        chats[product] = c
        return c
    }

    /* 제품 터미널 캐시 (변경, 2026-11-28)
     * 변경 전 정책: 제품 id 로만 캐시해서, 저장소 폴더가 바뀌어도 옛 폴더에서 연 셸을 계속 썼다.
     * 변경 후 정책: 폴더가 바뀌었으면 옛 셸을 끝내고 새 폴더에서 연다 (웹이 저장소 변경 시 터미널을 닫는 것과 같다).
     * 변경 이유: 제품 작업 폴더 이동 뒤 사이드바 터미널이 옛 폴더에 머물렀다 (2026-11-28).
     * 영향 범위: 제품 화면 사이드바 터미널. 같은 폴더면 닫았다 열어도 같은 셸(전과 같다). */
    func terminal(product: String, root: String) -> LocalProcessTerminalView {
        if let t = terminals[product], t.process?.running ?? false {
            if terminalRoots[product] == root { return t }
            t.process?.terminate()
            terminals[product] = nil
            resizers[product] = nil
        }
        let t = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        t.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "ko_KR.UTF-8"
        /* 셸 신원 (새, 2026-12-07)
         * 변경 전 정책: 이 터미널 탭의 셸에는 TERM·LANG 만 있었다 — 밖에서 외부 앱이 이 탭을 가리킬 수가 없었다.
         * 변경 후 정책: TERM_PROGRAM=xita, XITA_TERMINAL_ID=<탭 id> 를 넣는다. 탭 id 는 제품 id 를 [A-Za-z0-9_-] 128자 이내로
         *   맞춰 늘린다 (제품당 터미널 하나라 제품 id 가 그 탭을 유일하게 가리키고, 앱 재시작에도 같다). 외부 앱은
         *   `xita://terminal?id=<XITA_TERMINAL_ID>` 로 이 탭으로 바로 온다 (TerminalNotifier 가 받는다).
         * 변경 이유: 외부 앱이 에이전트 알림 '터미널 열기'로 정확한 탭으로 오게 (소유자 2026-12-07).
         * 영향 범위: 제품 화면 사이드바 터미널 셸 env 만. 셸 실행·cwd 는 그대로. */
        env["TERM_PROGRAM"] = "xita"
        env["XITA_TERMINAL_ID"] = Self.terminalID(product)
        resizers[product] = TerminalResizeCoalescer.attach(to: t)
        t.startProcess(executable: shell, args: ["-l"], environment: env.map { "\($0.key)=\($0.value)" },
                       execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: root)
        terminals[product] = t
        terminalRoots[product] = root
        return t
    }

    /// 채팅 경로 링크 → 사이드바를 열고 탐색기 탭에서 그 파일을 연다 (고정된 닫힘이라 환경에 심어도 화면을 다시 그리게 만들지 않는다)
    static let openInExplorer: (String, Int?) -> Void = { path, _ in
        MainActor.assumeIsolated {
            let s = WorkspaceStore.shared
            s.inspectorShown = true
            s.tab = .files
            s.revealFile = URL(fileURLWithPath: path)
        }
    }

    /* 채팅 링크 → 사이드바 브라우저 (새, 2026-11-19)
     * 변경 전 정책: 채팅 답의 http(s) 링크는 늘 기본 브라우저에서 열렸다.
     * 변경 후 정책: 사이드바를 열고 브라우저 탭으로 바꾼 뒤 그 주소를 연다(탐색기 revealFile 과 같은 신호 방식).
     * 변경 이유: 채팅 링크를 우측 사이드바 브라우저에서 열기 (사용자 처리메모 11, 2026-11-19).
     * 영향 범위: 제품 화면 채팅의 링크. 에이전트 대화 창은 이 값을 심지 않아 기본 브라우저로 열린다. */
    static let openInBrowser: (URL) -> Void = { url in
        MainActor.assumeIsolated {
            let s = WorkspaceStore.shared
            s.inspectorShown = true
            s.tab = .browser
            s.browserURL = url
        }
    }

    func restartTerminal(product: String) {
        terminals[product]?.process?.terminate()
        terminals[product] = nil
        terminalRoots[product] = nil
        resizers[product] = nil
        objectWillChange.send()
    }

    /* 탭 id 정규화 (새, 2026-12-07): 제품 id 를 셸 env 에 넣을 수 있는 모양 ([A-Za-z0-9_-], 128자 이내) 으로 맞춘다.
     * 그 밖의 문자는 '-' 로 바뀌고, 비면 "tab". 제품당 터미널 하나라 정규화 후에도 제품 id 와 1:1 이어야 하지만,
     * 다른 두 제품 id 가 같은 탭 id로 바뀌는 충돌은 실제로 드물어서 그대로 둔다 (나면 접미사를 붙이는 쪽으로 확장). */
    static func terminalID(_ product: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var s = String(product.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
        if s.count > 128 { s = String(s.prefix(128)) }
        return s.isEmpty ? "tab" : s
    }

    /// xita://terminal?id=… 로 들어온 탭 id — 이 id 를 가진 제품 화면을 열고 사이드바 터미널 탭으로 보여 준다.
    /// 이미 떠 있는 세션(terminalRoots 에 있는 제품)이 있으면 그걸로 간다. 대상을 못 찾으면 false (호출부는 앱만 앞으로 가져온다).
    /* 화면 선택은 .xitaNavigate 알림으로 (새, 2026-12-07) — selection 은 ContentView 의 @State 라 여기서 못 건드린다.
     * 사이드바 터미널은 채팅 모드 안에 있으므로 modes 를 .chat 으로 맞춘다 (상단 모드 탭과 같은 경로). */
    @discardableResult
    func openTerminal(id: String) -> Bool {
        guard let pid = terminals.keys.first(where: { Self.terminalID($0) == id })
                ?? terminalRoots.keys.first(where: { Self.terminalID($0) == id }) else { return false }
        modes[pid] = .chat
        inspectorShown = true
        tab = .terminal
        NotificationCenter.default.post(name: .xitaNavigate, object: AppModel.Selection.product(pid))
        return true
    }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case terminal, files, git, browser
    var id: String { rawValue }

    var label: String {
        switch self {
        case .terminal: return "터미널"
        case .files: return "탐색기"
        case .git: return "Git"
        case .browser: return "브라우저"
        }
    }

    var icon: String {
        switch self {
        case .terminal: return "terminal"
        case .files: return "folder"
        case .git: return "arrow.triangle.branch"
        case .browser: return "globe"
        }
    }
}

/// 제품 폴더: 구성이 여럿이면 그 공통 상위 폴더(모노레포 맨 위), 아니면 저장소 폴더
func productRoot(_ m: ProductMetrics?, repo: String?) -> String? {
    let paths = (m?.components ?? []).compactMap(\.path)
    if paths.count > 1 {
        var parts = paths[0].split(separator: "/").map(String.init)
        for p in paths.dropFirst() {
            let other = p.split(separator: "/").map(String.init)
            var n = 0
            while n < min(parts.count, other.count), parts[n] == other[n] { n += 1 }
            parts = Array(parts.prefix(n))
        }
        if parts.count >= 3 { return "/" + parts.joined(separator: "/") }
    }
    guard let repo, !repo.isEmpty else { return nil }
    let path = (repo as NSString).expandingTildeInPath
    return FileManager.default.fileExists(atPath: path) ? path : nil
}

/// 채팅 화면: 가운데 대화, 오른쪽 사이드바
struct ProductChatPane: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = WorkspaceStore.shared
    let product: AppModel.Item
    let root: String?

    @AppStorage("xita.inspector.width") private var inspectorWidth = 420.0

    /* 채팅 화면 배치
     * 변경 전 정책: 오른쪽 사이드바를 SwiftUI `.inspector`(분할 보기)로 붙였다. 분할 보기가 레이아웃 갱신 중에 다시 갱신을 부르면
     *   AppKit 예외로 앱이 죽었다 (채팅 탭을 누르면 종료, 2026-10-31·11-02 크래시 보고에 앱 코드 없이 SplitViewChildController 만 있음).
     * 변경 후 정책: 분할 보기를 쓰지 않고 가로 배치 + 끌어서 폭을 바꾸는 구분선(300~900, 기억함)으로 둔다.
     * 변경 이유: 프로젝트에서 채팅 탭을 누르면 앱이 죽는다는 제보 (소유자 2026-11-02).
     * 영향 범위: 제품 채팅 화면의 사이드바 배치. 사이드바 내용(터미널·탐색기·Git·브라우저)은 그대로. */
    var body: some View {
        let chat = store.chat(product: product.id, root: root)
        HStack(spacing: 0) {
            ChatView(placeholder: root == nil
                     ? "이 제품에 저장소 폴더가 없어 기본 폴더에서 대화합니다. 제품 정보에서 저장소를 정하면 그 폴더에서 일합니다."
                     : "\(product.name) 저장소에서 일합니다. 무엇을 할까요? 자연어로 말하거나 / 로 명령을 씁니다.")
                .environmentObject(chat)
                // 보고함 제안 세션이면 머리줄 아래 제안 막대 (DeskChatBar — 소유자 2026-11-13)
                .environment(\.chatTopBar, .desk)
                /* 답 속 파일 경로 링크 → 오른쪽 사이드바 탐색기 (새, 2026-11-14)
                 * 변경 전 정책: 답의 파일 경로는 글일 뿐이었다.
                 * 변경 후 정책: 경로 링크를 누르면 사이드바를 열고 탐색기 탭으로 바꿔 그 파일을 미리보기에 연다(FilesPane 이 revealFile 을 가져간다).
                 *   저장소 폴더가 없어 탐색기가 없으면 채팅 기본 동작(Finder 에서 보기)을 쓴다.
                 * 변경 이유: 채팅 답변 속 파일 경로를 누르면 제품 화면 탐색기에서 바로 열 수 있게 (소유자 2026-11-14).
                 * 영향 범위: 제품 화면 채팅의 경로 링크 누름. 에이전트 대화 창은 Finder 에서 보기. */
                .environment(\.chatOpenFile, root == nil ? nil : WorkspaceStore.openInExplorer)
                /* 답 속 링크 → 오른쪽 사이드바 브라우저 (새, 2026-11-19)
                 * 변경 전 정책: http(s) 링크는 기본 브라우저에서 열렸다.
                 * 변경 후 정책: 링크를 누르면 사이드바를 열고 브라우저 탭에서 그 주소를 연다(BrowserPane 이 browserURL 을 가져간다).
                 *   ⌘클릭은 기본 브라우저. 브라우저 탭은 저장소 폴더와 무관하게 있으므로 늘 심는다.
                 * 변경 이유: 채팅 링크를 사이드바 브라우저에서 열기 (사용자 처리메모 11, 2026-11-19).
                 * 영향 범위: 제품 화면 채팅의 링크 누름. 에이전트 대화 창은 기본 브라우저. */
                .environment(\.chatOpenURL, WorkspaceStore.openInBrowser)
                .onAppear {
                    let app = model
                    chat.onTurnEnd = { [weak app] in app?.refreshInBackground(); app?.loadPortfolio() }
                }
                // 구분선을 끄는 동안 채팅은 다시 배치하지 않는다 — 놓을 때 한 번 (끌기 성능, PaneDrag 주석 참고)
                .freezeWidthWhileDragging(fill: Color(nsColor: .textBackgroundColor))
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                /* 채팅 영역 배경 (변경) — 대화 내역은 흰 바탕(다크에선 진한 바탕, textBackgroundColor)으로. 입력창 상자와
                 *   같은 색이라 흐름이 이어진다. 구분선 띠·사이드바는 창 배경색 그대로라 경계가 또렷하다 (소유자 2026-11-12). */
                .background(Color(nsColor: .textBackgroundColor))
            if store.inspectorShown {
                /* 터미널 폭 — 끄는 동안은 묶었다가 놓을 때 한 번 (재변경, 2026-11-13)
                 * 변경 전 정책: 터미널이 패널 폭에 그대로 붙어 끄는 동안 프레임마다 줄을 다시 배치하고 다시 그렸다 — 끌기가 버벅였다.
                 * 변경 후 정책: 끄는 동안 터미널 폭을 끌기 시작 때 폭으로 묶고(남는 자리는 터미널 배경색, TerminalPane), 놓으면 새 폭으로
                 *   한 번 맞춘다. 패널 경계·구분선은 실시간으로 움직인다.
                 * 변경 이유: 터미널 폭 끌 때 성능 저하 (소유자 2026-11-13). */
                ProductInspector(product: product, root: root)
                    .frame(width: inspectorWidth)
                    .frame(maxHeight: .infinity)
            }
        }
        /* 채팅 | 오른쪽 패널 구분선 — 두 판 위에 얹은 AppKit 잡는 자리 (PaneDivider 주석 참고).
         * 오른쪽 패널을 숨기면 구분선·잡는 자리도 같이 뺀다. */
        .paneDivider(width: $inspectorWidth, range: 300...900, shown: store.inspectorShown)
    }
}

/* 판 사이 구분선 (재설계 2, 2026-11-13)
 * 변경 전 정책: 왼쪽 판 trailing 에 9px SwiftUI 히트영역을 얹고(muxy 방식) 그 오른쪽 끝에 1px 선을 그렸다. 그 밑에 AppKit 뷰(채팅
 *   스크롤 막대·글 선택 영역, 터미널)가 깔려 있어 마우스와 커서(글 선택 I자)를 그쪽이 먼저 가져가 잘 안 잡혔고, 잡는 자리가 경계
 *   왼쪽에만 있어 선 오른쪽(터미널)을 잡으면 터미널 글이 선택됐다. SwiftUI 끌기(DragGesture)와 커서 push/pop 도 놓쳤다.
 * 변경 후 정책: 잡는 자리를 AppKit 뷰(SplitHandle)로 두 판을 담은 HStack 위(맨 앞)에 얹는다 — 마우스·커서(좌우 크기 조절)를
 *   먼저 받는다. 자리는 경계 양쪽으로 5px 씩(10px), 보이는 건 경계의 1px 선뿐(대거나 끄는 동안 강조색). 레이아웃 폭은 여전히 0.
 *   끄는 동안 PaneDrag 를 켜 무거운 판(채팅·터미널)이 놓을 때 한 번만 다시 배치하게 한다.
 * 변경 이유: 터미널 폭 끄는 분리선이 터미널과 겹쳐 잘 안 잡힌다 + 끌 때 버벅임 (소유자 2026-11-13).
 * 영향 범위: 본 창 사이드바|본문, 제품 채팅|오른쪽 패널 구분선. 폭 저장·범위는 그대로. */
struct PaneDivider: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    /// 왼쪽 판 폭이면 true (오른쪽으로 끌면 넓어진다)
    var fromLeft = false
    @State private var start: Double?
    @State private var hover = false

    /// 잡는 자리 폭 — 경계 양쪽으로 반씩
    static let grab: CGFloat = 10

    var body: some View {
        ZStack {
            // 보이는 건 경계의 1px 선뿐 — 대고 있거나 끄는 동안엔 강조색
            Rectangle()
                .fill(hover || start != nil ? Color.accentColor : Color(nsColor: .separatorColor))
                .frame(width: 1)
                .allowsHitTesting(false)
            SplitHandle(
                onHover: { hover = $0 },
                onBegin: {
                    start = width
                    PaneDrag.shared.begin()
                },
                onDrag: { dx in
                    let base = start ?? width
                    width = min(max(base + Double(fromLeft ? dx : -dx), range.lowerBound), range.upperBound)
                },
                onEnd: {
                    start = nil
                    PaneDrag.shared.end()
                }
            )
        }
        .frame(width: Self.grab)
    }
}

extension View {
    /// 두 판을 담은 HStack 위에 구분선을 얹는다 — fromLeft 면 왼쪽 판 폭(width) 자리, 아니면 오른쪽 판 폭 자리 경계.
    /// 잡는 자리는 경계 양쪽으로 5px 씩이고 레이아웃 폭은 잡지 않는다
    func paneDivider(width: Binding<Double>, range: ClosedRange<Double>, fromLeft: Bool = false, shown: Bool = true) -> some View {
        overlay(alignment: fromLeft ? .leading : .trailing) {
            if shown {
                PaneDivider(width: width, range: range, fromLeft: fromLeft)
                    .padding(fromLeft ? .leading : .trailing, CGFloat(width.wrappedValue) - PaneDivider.grab / 2)
            }
        }
    }
}

/// 구분선 잡는 자리 — AppKit 뷰라 아래 AppKit 뷰(스크롤 막대·글 선택·터미널)보다 먼저 마우스와 커서를 받는다
struct SplitHandle: NSViewRepresentable {
    var onHover: (Bool) -> Void
    var onBegin: () -> Void
    /// 누른 자리에서 가로로 움직인 양 (오른쪽 +)
    var onDrag: (CGFloat) -> Void
    var onEnd: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.onHover = onHover
        view.onBegin = onBegin
        view.onDrag = onDrag
        view.onEnd = onEnd
    }

    final class HandleView: NSView {
        var onHover: ((Bool) -> Void)?
        var onBegin: (() -> Void)?
        var onDrag: ((CGFloat) -> Void)?
        var onEnd: (() -> Void)?
        private var startX: CGFloat?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
                                           owner: self))
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func cursorUpdate(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseEntered(with event: NSEvent) {
            onHover?(true)
        }

        override func mouseExited(with event: NSEvent) {
            if startX == nil { onHover?(false) }
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            startX = event.locationInWindow.x
            NSCursor.resizeLeftRight.set()
            onBegin?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            // 끄는 동안 자리 밖으로 나가도 크기 조절 커서를 유지한다
            NSCursor.resizeLeftRight.set()
            onDrag?(event.locationInWindow.x - startX)
        }

        override func mouseUp(with event: NSEvent) {
            guard startX != nil else { return }
            startX = nil
            onEnd?()
            if !bounds.contains(convert(event.locationInWindow, from: nil)) { onHover?(false) }
        }
    }
}

/// 오른쪽 패널 폭을 끌어서 바꾸는 세로 구분선
struct ResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    /// 왼쪽 패널 폭이면 true (오른쪽으로 끌면 넓어진다)
    var fromLeft = false
    /* 드래그 중 폭 확정 시점 (새)
     * 변경 전 정책: 드래그하는 동안 프레임마다 폭을 반영했다. 터미널 패널에서는 매 순간 frame 이 흔들려
     *   SwiftTerm 이 내용을 다시 접으며, 리사이즈할 때마다 출력이 한 줄씩 아래로 밀렸다 (PTY 묶음만으론 안 막혔다).
     * 변경 후 정책: live=false 면 드래그 중 폭을 확정하지 않고 놓을 때 마지막 값 한 번만 반영한다 — 터미널 frame 이
     *   한 번만 바뀐다. 사이드바처럼 터미널이 없는 곳은 live=true 로 즉시 따라온다.
     * 변경 이유: 우측 사이드바 터미널 출력이 리사이즈마다 깨진다 (소유자 2026-11-11).
     * 영향 범위: 이 손잡이를 쓰는 곳의 폭 확정 시점만. 최종 폭 값은 그대로. */
    var live = true
    /// 드래그가 시작/끝날 때 알린다 — 터미널처럼 드래그 중 흔들리면 안 되는 뷰를 그동안 감추는 데 쓴다
    var onDragging: ((Bool) -> Void)? = nil
    @State private var start: Double?
    @State private var target: Double?

    /* 구분선 띠 배경 없앰 (변경 2)
     * 변경 전 정책: (1차) 선(1px) 옆으로 padding 3px — 투명 띠에 창 배경이 비쳐 보였다.
     *   (2차) 띠(7px)를 windowBackgroundColor 로 칠함 — 그래도 양옆 패널 배경(사이드바 재질·본문 그라디언트)과
     *   색이 달라 단차가 남았다.
     * 변경 후 정책: 띠에 배경을 아예 두지 않는다(Color.clear). 손잡이는 패널 가장자리 위에 overlay 로 얹어
     *   띠의 절반은 왼쪽 패널 위, 절반은 오른쪽 위 — 아래 배경이 그대로 이어져 색 단차가 생길 수 없다. 선만 보인다.
     * 변경 이유: 구분선 옆 배경 띠가 계속 보인다 (소유자 2026-11-11 두 번째 지적).
     * 영향 범위: 이 손잡이를 쓰는 곳 전부(본 창 사이드바·제품 화면 오른쪽 패널) — 호출부는 overlay 로 옮긴다. */
    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)
        }
        .frame(width: 7)
        .contentShape(Rectangle())
        .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { g in
                if start == nil {
                    start = width
                    onDragging?(true)
                }
                let base = start ?? width
                let dx = fromLeft ? g.translation.width : -g.translation.width
                let next = min(max(base + dx, range.lowerBound), range.upperBound)
                if live { width = next } else { target = next }
            }
            .onEnded { _ in
                if let t = target { width = t }
                target = nil
                start = nil
                onDragging?(false)
            })
    }
}

/// 오른쪽 사이드바: 터미널 · 탐색기 · Git · 브라우저
struct ProductInspector: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = WorkspaceStore.shared
    let product: AppModel.Item
    let root: String?

    var body: some View {
        VStack(spacing: 0) {
            /* 탭 줄
             * 변경 전 정책: 같은 모양의 탭 줄을 사이드바 폭 전체로 (네 칸 같은 폭).
             * 변경 후 정책: 탭 줄은 머리 막대(.bar 재료) 안에 10pt 여백으로 두고, 막대가 사이드바 폭 전체를 채운다.
             * 변경 이유: 사이드바 폭과 위 머리의 폭이 미묘하게 다르다 (소유자 2026-11-06).
             * 영향 범위: 제품 채팅 오른쪽 사이드바 머리 모양만. 고르는 동작은 그대로. */
            HStack(spacing: 2) {
                ForEach(InspectorTab.allCases) { t in
                    let on = store.tab == t
                    Button { store.tab = t } label: {
                        Text(t.label)
                            .font(.callout.weight(on ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        // 고른 탭은 강조색 알약으로 또렷하게 (소유자 2026-11-13: 포커스 탭 구분이 힘들었다)
                        RoundedRectangle(cornerRadius: 6)
                            .fill(on ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .foregroundStyle(on ? Color.accentColor : .secondary)
                    .help(t.label)
                }
            }
            /* 머리 줄 높이 (변경) — 채팅 머리줄(ChatHeader)과 같은 34px 로 맞춘다 (양쪽 머리가 나란히 보이게).
             * 변경 이유: 채팅 우측 사이드바 헤더 높이를 채팅 상단 헤더 높이와 동일하게 (소유자 2026-11-12).
             * 영향 범위: 제품 채팅 오른쪽 패널의 탭 줄 높이만. */
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            // 채팅 머리줄과 같은 공용 높이 — 아래 선도 둘 다 높이 안쪽 바닥에 겹친다 (소유자 2026-11-13)
            .frame(height: ChatLayout.headerHeight)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            if let root {
                switch store.tab {
                case .terminal: TerminalPane(product: product.id, root: root)
                case .files: FilesPane(root: root)
                case .git: GitPane(root: root, metrics: model.metrics(product.id))
                case .browser: BrowserPane(start: model.metrics(product.id)?.webUrl ?? model.profile(product.id)["web_url"])
                }
            } else if store.tab == .browser {
                BrowserPane(start: model.metrics(product.id)?.webUrl)
            } else {
                /* 저장소 없을 때 빈 자리 — 머리(탭)가 위에 붙게
                 * 변경 전 정책: ContentUnavailableView 가 제 본래 크기만 가져, 사이드바 안에서 통째로 수직 중앙에 떠서 탭 줄까지 중앙에 있었다.
                 * 변경 후 정책: 빈 자리를 남은 공간 전체로 늘린다 (탭은 위, 안내는 그 아래 중앙).
                 * 변경 이유: 저장소 경로가 없을 때 탭들이 수직 중앙에 보인다 (소유자 2026-11-06).
                 * 영향 범위: 제품 채팅 오른쪽 사이드바에서 저장소 경로가 없는 제품의 빈 화면 배치만. */
                ContentUnavailableView("저장소 폴더가 없습니다", systemImage: "folder.badge.questionmark",
                                       description: Text("제품 정보에서 저장소 폴더를 정하면 터미널·탐색기·Git 을 씁니다."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        /* 오른쪽 패널 배경 — 재질 대신 창 배경색 (변경)
         * 변경 전 정책: .ultraThinMaterial(반투명 재질)을 깔았다 — 재질의 왼쪽 끝단이 채팅 영역과 만나 선처럼 보였다.
         * 변경 후 정책: 창 배경색 단색으로 바꿔 채팅과 같은 바탕에 구분선(1px)만 둔다.
         * 변경 이유: 채팅내역과 우측 사이드바 사이 분리선에 문제가 있다 (소유자 2026-11-11).
         * 영향 범위: 제품 화면 오른쪽 패널 배경만. 탭 줄·터미널 머리의 .bar 는 그대로. */
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// ---- 터미널 ---------------------------------------------------------------------

struct TerminalPane: View {
    @ObservedObject private var store = WorkspaceStore.shared
    let product: String
    let root: String

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(root).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                Button { store.restartTerminal(product: product) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("새 셸로 다시 시작")
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            /* 터미널 폭 (재변경, 2026-11-13) — 평소엔 패널 폭에 그대로 붙고, 구분선을 끄는 동안만 끌기 시작 때 폭으로 묶는다.
             * 남는 자리는 터미널 배경색으로 채워 빈칸이 안 보이고, 놓으면 새 폭으로 한 번 맞춘다 (끌기 성능). */
            let term = store.terminal(product: product, root: root)
            TerminalHost(view: term)
                .freezeWidthWhileDragging(fill: Color(nsColor: term.nativeBackgroundColor))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TerminalHost: NSViewRepresentable {
    let view: TerminalView

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        attach(to: box)
        return box
    }

    func updateNSView(_ box: NSView, context: Context) {
        if view.superview !== box { attach(to: box) }
    }

    private func attach(to box: NSView) {
        box.subviews.forEach { $0.removeFromSuperview() }
        view.hideBuiltInScroller()
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 0),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: 0),
            view.topAnchor.constraint(equalTo: box.topAnchor),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}

extension TerminalView {
    /* SwiftTerm 내장 스크롤 표시줄 감추기 (새, 2026-11-16)
     * 변경 전 정책: SwiftTerm 이 터미널 오른쪽 가장자리에 풀높이 NSScroller(overlay 방식)를 달고 그만큼 폭을 늘 비워 뒀다.
     *   NSScrollView 밖에 있어 자동 숨김이 되지 않아 스크롤할 게 없어도 회색 세로선이 늘 붙어 있고, 본문도 그만큼 좁아 보였다.
     * 변경 후 정책: 터미널을 화면에 붙일 때 안에 든 NSScroller 를 감춘다. 감추면 SwiftTerm 이 스크롤러 예약 폭을
     *   0으로 계산(reservedScrollerWidth)해 본문이 오른쪽 끝까지 쓴다. 휠·키보드 스크롤은 그대로 된다.
     * 변경 이유: 채팅 옆 터미널 오른쪽의 회색선이 스크롤바처럼 보여 어색하다 (소유자 2026-11-16).
     * 영향 범위: TerminalHost 로 붙는 모든 터미널(제품 터미널·작업 터미널)의 오른쪽 표시줄·여백만. 스크롤 동작은 그대로. */
    func hideBuiltInScroller() {
        subviews.compactMap { $0 as? NSScroller }.forEach { $0.isHidden = true }
    }
}

// ---- 탐색기 ---------------------------------------------------------------------

/// 감추는 폴더 (빌드 산출물·의존성)
private let hiddenNames: Set<String> = [".git", ".build", "build", "node_modules", "DerivedData", ".gradle", "target", ".DS_Store", "dist", ".idea", ".swiftpm"]

/* 탐색기 미리보기 종류 (변경, 2026-11-17 — 코드 에디터)
 * 변경 전 정책: 미리보기는 String 하나 — 글이 아니면 안내 문구를 넣었다(그림도 안내 문구).
 * 변경 후 정책: 글(에디터 페이지에서 편집·저장) · 그림(NSImage 로 렌더링) · 안내 문구 셋으로 나눈다.
 * 변경 이유: 탐색기에서 파일 편집·저장, 간이 Zed 수준 코드 에디터 (소유자 2026-11-17). 웹 탐색기와 같은 에디터.
 * 영향 범위: 탐색기 미리보기만. 파일-tree·열기·Finder 단추는 그대로. */
enum FilePreview {
    case text(String)
    case image(NSImage)
    case note(String)
}

struct FilesPane: View {
    let root: String
    @ObservedObject private var store = WorkspaceStore.shared
    @State private var selected: URL?
    @State private var preview: FilePreview = .note("")
    @State private var reload = 0
    /// 채팅 폴더 링크가 펼쳐 달라고 한 폴더 (목록을 새로 만들 때 이 경로까지 펼친다)
    @State private var expandTo: URL?

    var body: some View {
        // 분할 보기는 레이아웃 갱신 중 예외로 앱을 죽일 수 있어 위아래 고정 배치로 둔다
        VStack(spacing: 0) {
            /* 목록 머리줄 (새, 2026-11-19)
             * 변경 전 정책: 새로고침 단추가 아래 미리보기 머리줄에만 있어, 파일 목록을 다시 읽는 곳인지 알기 어려웠다.
             * 변경 후 정책: 목록 위에 폴더 이름과 새로고침 단추를 둔다. 누르면 목록·미리보기·에디터를 함께 다시 읽는다.
             * 변경 이유: 채팅 우측 사이드바 탐색기 목록에 새로고침 버튼 추가 (사용자 처리메모 12, 2026-11-19).
             * 영향 범위: 탐색기 목록. 다시 읽으면 펼침 상태는 접힌다(트리를 새로 만들기 때문 — 기존 단추와 같은 동작). */
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.caption).foregroundStyle(.secondary)
                Text(URL(fileURLWithPath: root).lastPathComponent)
                    .font(.caption.weight(.medium)).lineLimit(1).truncationMode(.head)
                    .help(root)
                Spacer(minLength: 4)
                Button { refreshTree() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("목록 새로고침")
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    FileTreeRow(url: URL(fileURLWithPath: root), depth: 0, selected: $selected, startExpanded: true, expandTo: expandTo)
                        .id(reload)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(selected?.lastPathComponent ?? "파일을 고르면 여기서 봅니다").font(.callout.weight(.medium)).lineLimit(1)
                    Spacer()
                    if let s = selected {
                        Button { NSWorkspace.shared.open(s) } label: { Image(systemName: "arrow.up.forward.app") }
                            .buttonStyle(.borderless).help("기본 앱으로 열기")
                        Button { NSWorkspace.shared.activateFileViewerSelecting([s]) } label: { Image(systemName: "folder") }
                            .buttonStyle(.borderless).help("Finder 에서 보기")
                    }
                    Button { refreshTree() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help("새로 읽기")
                }
                .padding(.horizontal, 6).padding(.vertical, 6)
                .background(.bar)
                .overlay(alignment: .bottom) { Divider() }
                switch preview {
                case .text:
                    if let url = selected {
                        EditorWebView(fileURL: url, reloadToken: reload)
                    }
                case .image(let img):
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(10)
                case .note(let msg):
                    ScrollView([.vertical, .horizontal]) {
                        Text(msg)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(10)
                    }
                }
            }
            .frame(minHeight: 120)
        }
        .onChange(of: selected) { _, url in preview = Self.read(url) }
        // 채팅 경로 링크가 연 파일을 미리보기로 (탭이 막 열렸으면 처음 뜰 때, 이미 떠 있으면 바뀔 때)
        .onAppear { takeReveal() }
        .onChange(of: store.revealFile) { _, _ in takeReveal() }
    }

    /* 채팅 경로 링크 가져가기 (변경, 2026-11-19)
     * 변경 전 정책: 파일만 미리보기에 띄웠다. 폴더 링크는 애초에 만들어지지 않았다.
     * 변경 후 정책: 폴더면 목록을 새로 만들어 그 폴더까지 펼치고 고른 상태로 둔다(미리보기에는 폴더 안내).
     * 변경 이유: 채팅 답의 폴더 경로를 누르면 탐색기에서 열리게 (사용자 처리메모 10, 2026-11-19).
     * 영향 범위: 탐색기 목록·미리보기. 파일 링크 동작은 그대로. */
    private func takeReveal() {
        guard let url = store.revealFile else { return }
        store.revealFile = nil
        selected = url
        if Self.isDirectory(url) {
            expandTo = url
            reload += 1
            preview = Self.read(url)
        }
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    /// 목록·미리보기·에디터를 함께 다시 읽는다 (그림·안내 미리보기는 고른 파일이 그대로면 다시 안 읽혔다)
    private func refreshTree() {
        reload += 1
        if let s = selected { preview = Self.read(s) }
    }

    /// 그림으로 미리 보는 확장자 — 데몬 /v1/dev/file 과 같은 목록에 NSImage 가 여는 tiff·heic 를 더했다
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico", "avif", "tiff", "tif", "heic"]

    static func read(_ url: URL?) -> FilePreview {
        guard let url else { return .note("") }
        if isDirectory(url) { return .note("폴더입니다 — 목록에서 펼쳤습니다.") }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if imageExtensions.contains(url.pathExtension.lowercased()) {
            if size > 10_000_000 { return .note("파일이 커서(\(size / 1024)KB) 미리 보지 않습니다. 열기를 누르세요.") }
            if let img = NSImage(contentsOf: url) { return .image(img) }
            // NSImage 가 못 여는 그림은 아래 글 미리보기로 떨어진다 (SVG 소스 등)
        }
        if size > 400_000 { return .note("파일이 커서(\(size / 1024)KB) 미리 보지 않습니다. 열기를 누르세요.") }
        guard let data = try? Data(contentsOf: url) else { return .note("") }
        guard let text = String(data: data, encoding: .utf8) else { return .note("글자 파일이 아니라 미리 볼 수 없습니다.") }
        return .text(text)
    }
}

struct FileTreeRow: View {
    let url: URL
    let depth: Int
    @Binding var selected: URL?
    var startExpanded = false
    /// 채팅 폴더 링크가 펼쳐 달라고 한 폴더 — 이 폴더가 그 경로 위에 있으면 펼친다
    var expandTo: URL? = nil
    @State private var expanded = false
    @State private var children: [URL]?

    private var isDir: Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if isDir { toggle() } else { selected = url }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isDir ? (expanded ? "chevron.down" : "chevron.right") : "")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).frame(width: 10)
                    Image(systemName: isDir ? "folder.fill" : "doc.text")
                        .font(.caption).foregroundStyle(isDir ? SwiftUI.Color.accentColor : .secondary)
                    Text(url.lastPathComponent).font(.callout).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, CGFloat(depth) * 14 + 8)
                .padding(.vertical, 3)
                .background(selected == url ? SwiftUI.Color.accentColor.opacity(0.15) : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded, let children {
                ForEach(children, id: \.self) { c in
                    FileTreeRow(url: c, depth: depth + 1, selected: $selected, expandTo: expandTo)
                }
            }
        }
        .onAppear { openIfNeeded() }
        .onChange(of: expandTo) { _, _ in openIfNeeded() }
    }

    /// 처음 뜰 때(루트) 또는 채팅 폴더 링크가 이 폴더 안을 가리킬 때 펼친다
    private func openIfNeeded() {
        guard !expanded else { return }
        if startExpanded { toggle(); return }
        if let t = expandTo, t == url || t.path.hasPrefix(url.path + "/") { toggle() }
    }

    private func toggle() {
        expanded.toggle()
        guard expanded, children == nil else { return }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        children = items
            .filter { !hiddenNames.contains($0.lastPathComponent) }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let db = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return da != db ? da : a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
    }
}

/* 탐색기 코드 에디터 (새, 2026-11-17) — 웹과 같은 에디터 페이지
 * 변경 전 정책: 글 미리보기는 읽기 전용 NSTextView(CodePreview + 줄번호 눈금)였다 — 편집·저장이 안 됐다.
 * 변경 후 정책: 데몬의 에디터 페이지(/app/editor.html — CodeMirror: syntax 색상·줄번호·Home/End 등 표준 단축키·⌘S 저장)를
 *   WKWebView 로 띄운다. 파일 전환은 페이지를 다시 만들지 않고 postMessage {type:'open'} — 저장 안 한 글은 에디터 확인 바가 지킨다.
 *   테마(라이트/다크)와 새로 읽기도 postMessage 로 맞춘다. 웹 탐색기 iframe 과 같은 페이지·같은 규칙.
 * 변경 이유: 탐색기에서 파일 편집·저장, 간이 Zed 수준 코드 에디터 (소유자 2026-11-17).
 * 영향 범위: 탐색기 글 미리보기만. 그림(NSImage)·안내 문구는 네이티브 그대로. */
struct EditorWebView: NSViewRepresentable {
    let fileURL: URL
    /// 탐색기 '새로 읽기' 누를 때마다 늘어난다 — 에디터에 디스크 다시 읽기를 알린다
    let reloadToken: Int

    final class Coordinator {
        var loadedPath: String?
        var loadedTheme: String?
        var loadedReload: Int?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// 지금 앱 모양 — 에디터 페이지 테마 값
    static var currentTheme: String {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
    }

    /// 에디터 페이지 주소 — 프래그먼트에 token·path·theme (웹 iframe 과 같은 형식)
    static func pageURL(path: String, theme: String) -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~/"))
        let p = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        let t = (XitaBridge.token ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        var base = XitaBridge.base.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        return URL(string: base + "app/editor.html#token=\(t)&path=\(p)&theme=\(theme)")!
    }

    /// JS 작은따옴표 문자열 이스케이프 (postMessage 로 경로 전달)
    static func jsString(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let c = context.coordinator
        c.loadedPath = fileURL.path
        c.loadedTheme = Self.currentTheme
        c.loadedReload = reloadToken
        web.load(URLRequest(url: Self.pageURL(path: fileURL.path, theme: Self.currentTheme)))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        let path = fileURL.path
        if c.loadedPath != path {
            c.loadedPath = path
            web.evaluateJavaScript("window.postMessage({type:'open', path:'\(Self.jsString(path))', line:0}, location.origin)")
        }
        let theme = Self.currentTheme
        if c.loadedTheme != theme {
            c.loadedTheme = theme
            web.evaluateJavaScript("window.postMessage({type:'theme', theme:'\(theme)'}, location.origin)")
        }
        if c.loadedReload != reloadToken {
            c.loadedReload = reloadToken
            web.evaluateJavaScript("window.postMessage({type:'reload'}, location.origin)")
        }
    }
}

// ---- Git ------------------------------------------------------------------------

/// git 명령 한 번 (화면을 막지 않게 부르는 쪽이 백그라운드에서)
func runGit(_ dir: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir] + args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

struct GitPane: View {
    let root: String
    let metrics: ProductMetrics?
    @State private var repo = ""
    @State private var branch = ""
    @State private var changes: [(String, String)] = []
    @State private var commits: [String] = []
    @State private var selected: String?
    @State private var diff = ""
    @State private var message = ""
    @State private var confirmCommit = false
    @State private var note: String?

    @State private var repos: [String] = []

    /// 구성마다의 git 저장소 맨 위 (중복 제거). 모노레포면 하나, 여러 저장소 묶음이면 여럿
    private func findRepos() -> [String] {
        let dirs = (metrics?.components ?? []).compactMap(\.path) + [root]
        var seen: [String] = []
        for d in dirs {
            let (code, out) = runGit(d, ["rev-parse", "--show-toplevel"])
            let top = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if code == 0, !top.isEmpty, !seen.contains(top) { seen.append(top) }
        }
        return seen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if repos.count > 1 {
                    Picker("", selection: $repo) {
                        ForEach(repos, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
                    }
                    .labelsHidden().frame(maxWidth: 160)
                }
                Label(branch.isEmpty ? "-" : branch, systemImage: "arrow.triangle.branch").font(.callout.weight(.medium))
                Spacer()
                Button { load() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("새로 읽기")
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .onAppear {
                if repos.isEmpty { repos = findRepos() }
                if repo.isEmpty { repo = repos.first ?? "" }
                load()
            }
            .onChange(of: repo) { _, _ in load() }
            Divider()
            if repo.isEmpty {
                ContentUnavailableView("git 저장소가 아닙니다", systemImage: "arrow.triangle.branch")
            } else {
                VStack(spacing: 0) {
                    changeList.frame(height: 240)
                    Divider()
                    diffPane
                }
            }
        }
        .onChange(of: selected) { _, path in showDiff(path) }
        .confirmationDialog("바뀐 파일 \(changes.count)개를 모두 커밋할까요?", isPresented: $confirmCommit, titleVisibility: .visible) {
            Button("커밋") { commit() }
        } message: {
            Text("\((repo as NSString).lastPathComponent) · \(branch) — 푸시는 하지 않습니다.")
        }
    }

    private var changeList: some View {
                    List(selection: $selected) {
                        Section("변경 \(changes.count)") {
                            if changes.isEmpty { Text("바뀐 파일이 없습니다").foregroundStyle(.secondary) }
                            ForEach(changes, id: \.1) { c in
                                HStack(spacing: 8) {
                                    Text(c.0).font(.caption.monospaced()).foregroundStyle(color(c.0)).frame(width: 22, alignment: .leading)
                                    Text(c.1).font(.callout).lineLimit(1).truncationMode(.head)
                                }
                                .tag(c.1)
                            }
                        }
                        Section("최근 커밋") {
                            ForEach(commits, id: \.self) { Text($0).font(.caption).lineLimit(1) }
                        }
                    }
                    .frame(minHeight: 180)
    }

    private var diffPane: some View {
                    VStack(spacing: 0) {
                        ScrollView([.vertical, .horizontal]) {
                            DiffText(text: diff.isEmpty ? "파일을 고르면 바뀐 부분을 봅니다" : diff)
                                .padding(10)
                        }
                        Divider()
                        HStack(spacing: 8) {
                            TextField("커밋 메시지", text: $message).textFieldStyle(.roundedBorder)
                            Button("모두 커밋") { confirmCommit = true }
                                .disabled(changes.isEmpty || message.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .padding(10)
                        if let note { Text(note).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 8) }
                    }
                    .frame(minHeight: 160)
    }

    private func color(_ code: String) -> SwiftUI.Color {
        if code.contains("?") { return .secondary }
        if code.contains("D") { return .red }
        if code.contains("A") { return .green }
        return .orange
    }

    private func load() {
        guard !repo.isEmpty else { return }
        let r = repo
        Task.detached {
            let b = runGit(r, ["rev-parse", "--abbrev-ref", "HEAD"]).1.trimmingCharacters(in: .whitespacesAndNewlines)
            let st = runGit(r, ["status", "--porcelain"]).1.split(separator: "\n").map { line -> (String, String) in
                let l = String(line)
                return (String(l.prefix(2)).trimmingCharacters(in: .whitespaces), String(l.dropFirst(3)))
            }
            let log = runGit(r, ["log", "-15", "--format=%h  %s  · %cr"]).1.split(separator: "\n").map(String.init)
            await MainActor.run {
                branch = b
                changes = st
                commits = log
            }
        }
    }

    private func showDiff(_ path: String?) {
        guard let path, !repo.isEmpty else { diff = ""; return }
        let r = repo
        let untracked = changes.first { $0.1 == path }?.0.contains("?") ?? false
        Task.detached {
            let text = untracked
                ? (try? String(contentsOfFile: (r as NSString).appendingPathComponent(path), encoding: .utf8)).map { "새 파일\n\n" + $0 } ?? "새 파일"
                : runGit(r, ["diff", "HEAD", "--", path]).1
            await MainActor.run { diff = String(text.prefix(200_000)) }
        }
    }

    private func commit() {
        let (r, msg) = (repo, message)
        Task.detached {
            _ = runGit(r, ["add", "-A"])
            let (code, out) = runGit(r, ["commit", "-m", msg])
            await MainActor.run {
                note = code == 0 ? "커밋했습니다" : "커밋하지 못했습니다 — \(out.prefix(300))"
                if code == 0 { message = "" }
                load()
            }
        }
    }
}

/// diff 를 줄 색으로 (+ 초록, - 빨강, @@ 파랑)
struct DiffText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).prefix(4000).enumerated()), id: \.offset) { _, l in
                let line = String(l)
                Text(line.isEmpty ? " " : line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(line.hasPrefix("+") ? SwiftUI.Color.green : line.hasPrefix("-") ? SwiftUI.Color.red : line.hasPrefix("@@") ? SwiftUI.Color.blue : .primary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// ---- 브라우저 -------------------------------------------------------------------

struct BrowserPane: View {
    let start: String?
    @ObservedObject private var store = WorkspaceStore.shared
    @StateObject private var web = WebState()
    @State private var address = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { web.view.goBack() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).disabled(!web.canGoBack)
                Button { web.view.goForward() } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless).disabled(!web.canGoForward)
                Button { web.view.reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless)
                TextField("주소 (예: localhost:3000)", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { open(address) }
                Button { if let u = web.view.url { NSWorkspace.shared.open(u) } } label: { Image(systemName: "safari") }
                    .buttonStyle(.borderless).help("기본 브라우저에서 열기")
            }
            .padding(8)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            WebHost(view: web.view)
        }
        .onAppear {
            // 채팅 링크가 열어 달라고 한 주소가 있으면 그것부터 (제품 시작 주소보다 먼저)
            if takeRequest() { return }
            guard web.view.url == nil else { return }
            address = (start?.isEmpty == false ? start : nil) ?? "http://localhost:3000"
            open(address)
        }
        .onChange(of: store.browserURL) { _, _ in _ = takeRequest() }
        .onReceive(web.$url) { if let u = $0 { address = u } }
    }

    /// 채팅 링크가 사이드바 브라우저에서 열어 달라고 한 주소를 가져간다 (없으면 false)
    private func takeRequest() -> Bool {
        guard let u = store.browserURL else { return false }
        store.browserURL = nil
        address = u.absoluteString
        web.view.load(URLRequest(url: u))
        return true
    }

    private func open(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        if !s.contains("://") { s = (s.hasPrefix("localhost") || s.hasPrefix("127.") ? "http://" : "https://") + s }
        if let u = URL(string: s) { web.view.load(URLRequest(url: u)) }
    }
}

@MainActor
final class WebState: NSObject, ObservableObject, WKNavigationDelegate {
    let view = WKWebView()
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var url: String?

    override init() {
        super.init()
        view.navigationDelegate = self
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            canGoBack = view.canGoBack
            canGoForward = view.canGoForward
            url = view.url?.absoluteString
        }
    }
}

struct WebHost: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
