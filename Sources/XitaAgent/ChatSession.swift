import AppKit
import Foundation
import SwiftUI
import UserNotifications

/* 대화 세션 하나 (xitad 세션에 붙는 화면 상태)
 * 변경 전 정책: 대화 상태·전송·스트림·승인·명령은 앱 진입점(Xita AppModel)에 들어 있어 '에이전트 대화' 창 하나만 쓸 수 있었다.
 * 변경 후 정책: 같은 로직을 이 클래스로 떼어 내 창마다·제품마다 따로 만든다. `cwd` 를 주면 그 폴더에서 세션을 열고
 *   (xita cli 를 그 폴더에서 연 것과 같다) 세션 목록도 그 폴더 것만 본다.
 * 변경 이유: 제품 화면 안에서 그 제품 저장소를 대상으로 대화하기 위해 (사용자 요청).
 * 영향 범위: 에이전트 대화 창과 제품 화면 채팅. 데몬 API·세션 형식은 그대로. */
@MainActor
public final class ChatSession: ObservableObject {
    @Published public var sessions: [SessionRow] = []
    /* 목록·내역을 읽어 오는 중 (새, 2026-11-30)
     * 변경 전 정책: 대화 목록과 내역을 데몬에서 받는 동안 아무 표시가 없었다. 내역이 비어 있으면 안내 문구만 보여
     *   멈춘 것처럼 보였고, 목록 메뉴는 빈 칸이었다.
     * 변경 후 정책: 읽는 동안 loadingSessions·loadingTranscript 를 켜고, 화면은 머리줄·목록 메뉴·내역에 진행 표시를 보인다.
     * 변경 이유: 앱·웹 채팅 로딩이 멈춘 것처럼 보임 (소유자 2026-11-30).
     * 영향 범위: 채팅 화면 표시만. 읽기 요청·데이터는 그대로. */
    @Published public private(set) var loadingSessions = false
    @Published public private(set) var loadingTranscript = false
    @Published public var sessionID: String? {
        didSet { if sessionID != oldValue { watch(sessionID) } }
    }
    @Published public var items: [ChatItem] = []
    @Published public var status = Status()
    @Published public var models: [String] = []
    @Published public var busy = false
    @Published public var pick: Pick?
    /// 명령이 입력창에 채워 달라고 한 글 (화면이 가져가고 비운다)
    @Published public var draft: String?
    /// 답을 기다리는 도구 실행 확인 (맨 앞 것을 띄운다)
    @Published public var approvals: [Approval] = []
    /// 답을 기다리는 에이전트 질문 (`ask_user` 도구 호출, 맨 앞 것을 띄운다)
    @Published public var questions: [AskQuestion] = []
    /// 확인·질문 카드에 매기는 받은 순서
    private var cardSeq = 0
    /// 다음 메시지에 붙일 그림
    @Published public var attachments: [ImagePart] = []
    @Published public var lastError: String?
    /// 마지막 응답 뒤의 "다음 말" 제안 (CLI 와 같은 것). 입력창 위 카드로 보인다 — 눌러 입력창에만 넣는다
    @Published public var suggestion: String?
    /* 대기열은 데몬이 가진다 (변경, 2026-12-21)
     * 변경 전 정책: 응답 중에 보낸 말을 `queued` 에 화면 메모리로 쌓아 두고, 턴이 끝나면(`afterTurn`) 차례로 보냈다. 창이 닫히거나
     *   숨으면 끝을 못 받아 대기열이 실행되지 않았다.
     * 변경 후 정책: 응답 중에 보낸 말은 바로 데몬에 넣는다(`POST /turn` 이 202 로 대기열에 받는다). `queued` 는 데몬 대기열의 거울로
     *   `queue` 지켜보기 이벤트로 맞춘다 — 턴이 끝나면 데몬이 순서대로 돌린다. 빼기·고치기·지금 반영·계속·비우기는 `POST /queue` 로 한다.
     *   취소·오류로 턴이 끝나면 데몬이 대기열을 멈추고(`queueHeld`) 알린다 — '계속'을 눌러야 진행한다. steer 는 그대로.
     * 변경 이유: 화면이 숨어도 작업이 끝나면 다음 메시지가 자동으로 실행되게 (소유자 2026-12-21).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 대기열. */
    /// 데몬 대기열의 거울 (queue)
    @Published public var queued: [Queued] = []
    /// 데몬이 대기열을 멈춰 둔 상태(앞 턴이 취소·오류로 끝남) — '계속'을 눌러야 진행한다
    @Published public var queueHeld = false
    /// 응답 중에 지금 턴으로 보낸 말 (steer). 데몬이 반영(`steered`)하면 뺀다
    private var steering: [String] = []
    /// 마지막 턴이 끝난 이유 (`Cancelled` 면 queue 를 보내지 않는다)
    private var lastReason = ""
    /// 이 화면 id. 턴에 실어 보내 지켜보기 스트림에서 자기 턴을 거른다
    public let origin = UUID().uuidString
    /// 다른 화면(xita cli·xita 웹·다른 창)이 보낸 턴을 지켜보는 중
    @Published public private(set) var watching = false
    /* 끊긴 내 턴 이어 받기·도는 턴에 붙기·다시 맞추기 (새, 2026-12-05 — adopt·join·reload 주석 참고)
     * adoptOwn: 내 턴 스트림이 끊겨 지켜보기로 내 턴(같은 origin)을 받는 중. 다음 내 턴을 시작할 때까지 둔다
     *   (재시작 복구 턴이 늦게 시작해도 받게).
     * joinPending: 보내기가 다른 화면의 턴과 겹쳐 그 턴에 붙었다 — 다음 watch/turn 의 사용자 말을 그린다.
     * watchedOwn: 지금 지켜보는 턴이 이 화면이 보낸 턴이다 (알림을 내 턴처럼 보낸다).
     * resyncing: 놓친 이벤트가 있어 대화를 다시 맞추는 중 (채팅 위 작은 표시). 대화를 다시 읽으면 내린다. */
    private var adoptOwn = false
    private var watchedOwn = false
    private var joinPending = false
    /* 앞 턴 정리 중에 온 다음 턴 (새, 2026-12-22 — xita 웹 nextTurn 과 같다)
     * 변경 전 정책: 내 턴이 아직 정리 중(busy)일 때 온 다음 턴 시작은 버렸다. 대기열은 데몬이 앞 턴이 끝나자마자 다음 말을 돌리므로
     *   카드는 지워졌는데 내 말과 답은 그려지지 않았다.
     * 변경 후 정책: 그 턴의 이벤트를 모아 두었다가 내 턴 정리가 끝나면 순서대로 그린다(playNext).
     * 변경 이유: 대기열에 넣어 보낸 말이 화면에 안 보임 (사용자 2026-12-22).
     * 영향 범위: 내 턴 바로 뒤에 이어지는 다른 턴(대기열·다른 화면)의 표시. */
    private var nextTurn: [SSE.Event]?
    @Published public private(set) var resyncing = false
    /// 마지막(또는 지금) 턴의 메트릭
    @Published public var turn: TurnMetrics?
    private var watchTask: Task<Void, Never>?
    /// 이 채팅의 제품 (있으면 그 제품의 소유자 승인 요청을 입력창 위에 보인다)
    public let product: String?
    /// 이 제품의 기다리는 소유자 승인 요청 (출시·출시 완료·배포)
    @Published public var ownerPending: [OwnerRequest] = []
    /// 승인돼 실행 중인 요청과 마지막 배포 로그 줄
    @Published public var ownerRunning: [(request: OwnerRequest, last: String)] = []
    private var runningIDs: Set<String> = []
    /// 데몬 연결이 끊겼다 (턴·지켜보기 스트림이 실패하고 데몬이 응답하지 않음). 다시 붙으면 false
    @Published public private(set) var disconnected = false
    /// / 자동완성 후보 (세션 화면의 사용자 정의 명령 + 기본 명령)
    @Published public private(set) var commandHints: [ChatRules.CommandHint] = []
    /// 사람이 직접 열거나 닫은 턴 과정 (열쇠: 그 턴의 내 말 id) — 없으면 기본 규칙(ChatRules.turnPlan)
    @Published public var turnOpen: [UUID: Bool] = [:]
    /// 입력창 끝에 인용으로 붙여 달라는 글 (화면이 가져가고 비운다)
    @Published public var inputAppend: String?
    /// 초안을 두는 곳 (테스트가 바꿔 끼운다)
    var defaults = UserDefaults.standard
    /// 알림을 보내는 곳 — 기본은 시스템 알림(앱이 활성이 아닐 때만). 테스트가 바꿔 끼워 보낸 알림을 기록한다
    var alertSender: ((ChatRules.Alert, String) -> Void)?
    /// 지금 턴의 끝(응답 마침·오류) 알림을 이미 보냈나
    private var alertedEnd = false
    /// 지금 이어지는 추론이 시작된 때 (추론이 아닌 다음 이벤트에 그 추론의 생각 시간을 적는다)
    private var reasoningSince: Date?
    private var activeObserver: NSObjectProtocol?

    public struct Queued: Identifiable, Equatable {
        public let id = UUID()
        public let input: String
        public let images: [ImagePart]
        /// 대화에 사용자 말로 이미 그렸나 (반영 못 한 steer)
        public let shown: Bool
        /// 데몬 대기열이 매긴 번호 — 있으면 이 말은 데몬이 가지고 있고 여기는 거울이다 (그림은 개수만 안다)
        public var serverID: Int? = nil
    }

    /// 세션을 열 폴더 (nil = 데몬 기본 폴더)
    public let cwd: String?
    /// 턴·되돌리기가 끝난 뒤 (다른 화면을 새로 읽게)
    public var onTurnEnd: (() async -> Void)?

    private let daemon: () -> Daemon?
    private var turnTask: Task<Void, Never>?
    private var started = false

    /// 채팅의 추론 목록 — 공용 목록 + 세션 기본으로 돌리는 `default` (2026-12-24, 목록은 한 곳에서만)
    public static let efforts = ModelChoices.efforts + ["default"]

    private var quitObserver: NSObjectProtocol?

    public init(cwd: String? = nil, product: String? = nil, daemon: @escaping () -> Daemon?) {
        self.cwd = cwd
        self.product = product
        self.daemon = daemon
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeForQuit() }
        }
        // 앱이 활성화되면 승인 대기 Dock 배지를 지운다
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if ChatSession.isAppBundle, let app = NSApp { app.dockTile.badgeLabel = nil }
            }
        }
    }

    /// 다이어그램 라이브러리 원문 (데몬이 내장한 mermaid 자산). 데몬이 없거나 못 받으면 nil
    public func diagramLibrary() async -> String? {
        guard let d = daemon() else { return nil }
        return try? await d.assetText("app/vendor/mermaid.min.js")
    }

    private func run<T>(_ f: (Daemon) async throws -> T) async -> T? {
        guard let d = daemon() else {
            lastError = "xitad 에 연결되지 않았습니다"
            return nil
        }
        do {
            let v = try await f(d)
            lastError = nil
            return v
        } catch {
            lastError = error.localizedDescription
            Log.info("chat error: \(error.localizedDescription)")
            return nil
        }
    }

    /* 처음 한 번: 이 폴더의 가장 최근 대화를 이어 열고, 없으면 새 대화 (보고함이 열라고 한 대화가 있으면 그것 — reveal 참고)
     * 변경 전 정책: 저장소 폴더가 없는 에이전트 대화 창은 무조건 새 대화를 열었다. 앱을 껐다 켜면 질문·승인을 기다리던
     *   대화를 다시 열지 않아 카드가 사라지고 이어 작업이 불가했다.
     * 변경 후 정책: 사람을 기다리는 대화(질문·승인 카드, 턴 도는 중)가 있으면 그것부터 연다. 없으면 폴더의 최근 대화,
     *   폴더가 없으면 가장 최근의 빈 대화 아닌 것을 연다. 데몬이 살아 있으면 붙는 순간 카드를 다시 받는다(replay).
     * 변경 이유: 앱 재시작 후 질문·중간 작업 상태 복원 (사용자 처리메모 8, 2026-11-19).
     * 영향 범위: 채팅을 처음 여는 흐름만. 대화 고르기·reveal·제품 채팅의 최근 대화 규칙은 그대로. */
    public func start() async {
        guard !started else { return }
        started = true
        await refreshSessions()
        await openSession(Self.firstToOpen(sessions, cwd: cwd, revealed: revealed))
    }

    /// 처음 열 대화 고르기 — 보고함이 지정한 것 → 사람을 기다리는 대화 → 폴더의 최근(폴더 없으면 빈 대화 아닌 최근)
    nonisolated static func firstToOpen(_ sessions: [SessionRow], cwd: String?, revealed: String?) -> String? {
        if let revealed { return revealed }
        if let waiting = sessions.first(where: \.needsOwner) { return waiting.id }
        return cwd == nil ? sessions.first(where: { $0.empty != true })?.id : sessions.first?.id
    }

    public func refreshSessions() async {
        loadingSessions = true
        defer { loadingSessions = false }
        var path = "/v1/sessions"
        if let cwd, let q = cwd.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "?dir=\(q)"
        }
        if let list = await run({ try await $0.get(path, as: SessionList.self) }) {
            sessions = list.sessions
        }
    }

    /* `id` 가 없으면 새 대화
     * 변경 전 정책: 다른 대화를 열어도 이전 데몬 세션을 닫지 않아, 그 세션과 백그라운드 job 이 데몬이 끝날 때까지 남았다.
     *   지금 대화를 다시 눌러도 세션을 다시 열었다(`POST /v1/sessions`).
     * 변경 후 정책: 다른 대화를 연 뒤 이전 세션에 close 를 보낸다. 응답 중이면 보내지 않는다(턴을 끊지 않게).
     *   지금 대화를 다시 누르면 다시 열지 않고 화면만 새로 읽는다(`/view`).
     * 변경 이유: 세션 정리 누락 (AGENTS.md 남은 일). 데몬은 같은 세션을 연 화면이 모두 닫을 때만 거둔다.
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 대화 전환. 같은 세션을 xita cli 가 열고 있으면 데몬이 그대로 둔다. */
    public func openSession(_ id: String?) async {
        loadingTranscript = true
        defer { loadingTranscript = false }
        struct Open: Encodable {
            let id: String?
            let cwd: String?
        }
        if let id, id == sessionID {
            if let view = await run({ try await $0.get("/v1/sessions/\(id)/view", as: SessionView.self) }) {
                apply(view, transcript: true)
            }
            return
        }
        guard let opened = await run({ try await $0.post("/v1/sessions", Open(id: id, cwd: cwd), as: Opened.self) })
        else { return }
        let previous = sessionID
        sessionID = opened.id
        apply(opened.view, transcript: true)
        if let previous, previous != opened.id, !busy {
            Task { _ = await run { try await $0.post("/v1/sessions/\(previous)/close", as: Closed.self) } }
        }
    }

    /* 정해진 대화 열기 (새)
     * 변경 전 정책: 화면이 처음 뜰 때 start() 가 이 폴더의 가장 최근 대화(저장소 폴더가 없으면 새 대화)를 열었다. 다른 화면이 특정
     *   대화를 열라고 해도 그 앞에 최근·새 대화를 한 번 더 열었다(빈 새 대화가 생길 수 있었다).
     * 변경 후 정책: reveal(id) 는 시작 전이면 start() 가 다시 열지 않게 표시하고, 대화 목록을 새로 읽은 뒤 그 대화만 연다
     *   (이미 연 대화면 화면만 새로 읽는다 — openSession 규칙 그대로).
     * 변경 이유: 보고함에서 제안 대화를 열면 곧장 그 대화로 가게 (소유자 2026-11-13).
     * 영향 범위: 보고함의 대화 열기·대화 보기·이어가기. 사람이 채팅을 처음 여는 흐름(start)·대화 고르기는 그대로. */
    public func reveal(_ id: String) async {
        revealed = id
        started = true
        await refreshSessions()
        await openSession(id)
    }

    /// 마지막으로 reveal 이 열라고 한 대화 (같이 돌던 start() 가 최근 대화로 덮지 않게)
    private var revealed: String?

    /// 앱이 끝날 때: 응답 중이 아니면 이 세션을 닫는다 (짧게 기다리고 실패는 무시)
    public func closeForQuit() {
        guard let sid = sessionID, !busy, let d = daemon() else { return }
        d.closeBlocking(session: sid)
    }

    /* 저장소 폴더가 바뀌어 이 대화를 버릴 때 (새, 2026-11-28)
     * 변경 전 정책: 세션을 닫는 경로는 앱 종료(closeForQuit)뿐이라, 제품 저장소 경로가 바뀌어도
     *   캐시된 옛 세션이 살아 있어 새 폴더로 갈아탈 수 없었다.
     * 변경 후 정책: 응답 중이 아니면 지켜보기·알림 관찰을 멈추고 데몬에 닫기를 보낸다(비동기, 실패 무시).
     *   호출한 쪽(WorkspaceStore.chat)이 새 폴더로 새 세션을 만든다.
     * 변경 이유: 제품 작업 폴더 이동 뒤 앱 채팅이 새 폴더를 따라가지 않음 (2026-11-28).
     * 영향 범위: 제품 화면 채팅의 세션 교체 경로. 응답 중에는 호출하지 않는다(턴을 끊지 않게). */
    public func closeForFolderChange() {
        guard !busy else { return }
        watchTask?.cancel()
        watchTask = nil
        if let o = quitObserver { NotificationCenter.default.removeObserver(o); quitObserver = nil }
        if let o = activeObserver { NotificationCenter.default.removeObserver(o); activeObserver = nil }
        guard let sid = sessionID else { return }
        Task { _ = await run { try await $0.post("/v1/sessions/\(sid)/close", as: Closed.self) } }
    }

    private func apply(_ view: SessionView, transcript: Bool) {
        status = view.status
        models = view.models
        if commandHints != view.commandHints { commandHints = view.commandHints }
        if transcript {
            // 다시 읽은 대화가 이미 담고 있으니 모아 둔 글은 버린다
            pendingDelta = nil
            reasoningSince = nil
            // 대화를 열어 바꾸면 지난 제안·턴 접힘 선택은 잊는다 (줄 id 가 새로 생긴다)
            suggestion = nil
            turnOpen = [:]
            /* 도구 줄 접기 (이식): 이어가기 transcript 의 연속된 tool 줄도 실시간처럼 "도구 N개" 묶음으로 접는다 */
            items = ChatItem.foldToolLines(view.transcript.map(ChatItem.init(line:)))
        }
    }

    /* 변경 전 정책: 응답 중에는 보내기 대신 멈춤만 있어 추가 메시지를 보낼 수 없었다.
     * 변경 후 정책: 응답 중 보내기(↩·⌘↩)는 steer — `/v1/sessions/{id}/steer` 로 지금 턴의 다음 단계에 끼워 넣는다.
     *   대기열(⇧⌘↩)은 queue — 응답이 끝나면 새 턴으로 차례로 보낸다. 반영 못 한 steer 는 queue 맨 앞으로 옮기고,
     *   멈추면 queue 는 보내지 않고 입력창으로 돌려놓는다. 명령(/·!)은 응답 중에 보내지 않고 그림이 붙은 말은 queue 로만 간다.
     * 변경 이유: xita cli 와 같게 대화 중 추가 메시지를 steer·queue 중에서 골라 보내게 (사용자 요청).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 입력 (응답 중). 응답 중이 아니면 전과 같다. */
    /* 연결 끊김·턴 시계 (변경, 2026-11-14)
     * 변경 전 정책: 데몬 연결이 끊겨도 보내기를 받아 턴을 시작했다가 오류 줄만 남겼다. 내 말에는 시각이 없었다.
     * 변경 후 정책: 연결이 끊긴 동안(disconnected)은 보내지 않는다(화면은 입력 글을 지우기 전에 막는다). 응답 중 steer 로 낀
     *   내 말에는 그 구간 시작 시각을 단다(앞 구간의 시계는 닫는다) — 턴 과정 머리의 "작업 중 · {dur}" 가 쓴다.
     * 변경 이유: 연결 끊김 시 입력 유실 방지 및 턴 소요 시간 표시 지원 (소유자 2026-11-14).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 보내기. 연결이 살아 있으면 보내는 동작은 그대로. */
    public func send(_ text: String) {
        var input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !disconnected else { return }
        // 사람이 말을 보내면 지난 제안은 끝난다 (CLI 와 같은 규칙)
        suggestion = nil
        let images = attachments
        guard !input.isEmpty || !images.isEmpty, let sid = sessionID else { return }
        if busy {
            if !images.isEmpty {
                enqueue(text)
                return
            }
            if input.hasPrefix("/") || input.hasPrefix("!") {
                items.append(ChatItem(.notice, "응답 중에는 명령을 보낼 수 없습니다 · 멈춘 뒤 보내 주세요"))
                return
            }
            steering.append(input)
            items.append(ChatItem(.user, input))
            beginTurnClock()
            struct Body: Encodable { let text: String }
            Task { _ = await run { try await $0.post("/v1/sessions/\(sid)/steer", Body(text: input), as: [String: Bool].self) } }
            return
        }
        if (input.hasPrefix("/") || input.hasPrefix("!")) && images.isEmpty {
            Task { await command(input) }
            return
        }
        if input.isEmpty { input = "(image)" }
        attachments = []
        let shown = images.isEmpty ? input : "\(input)\n[그림 \(images.count)장]"
        items.append(ChatItem(.user, shown))
        startTurn(session: sid, input: input, images: images)
    }

    /// 응답 중일 때 보낼 말로 넣는다 — 데몬 대기열에 바로 넣는다(202). 응답 중이 아니면 바로 보낸다
    public func enqueue(_ text: String) {
        var input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        suggestion = nil
        let images = attachments
        guard !input.isEmpty || !images.isEmpty else { return }
        guard busy else { return send(text) }
        if input.hasPrefix("/") || input.hasPrefix("!") {
            items.append(ChatItem(.notice, "응답 중에는 명령을 보낼 수 없습니다 · 멈춘 뒤 보내 주세요"))
            return
        }
        attachments = []
        if input.isEmpty { input = "(image)" }
        guard let sid = sessionID, let d = daemon() else {
            queued.append(Queued(input: input, images: images, shown: false))
            return
        }
        let text = input
        Task {
            do {
                _ = try await d.enqueueTurn(session: sid, input: text, images: images)
            } catch {
                // 넣지 못했다 — 글과 그림을 칸에 되돌려 잃지 않게. 409 는 데몬이 아는 도는 턴이 없는데 세션이 잠긴 때(멈춘 워커)
                draft = [text == "(image)" ? "" : text, draft ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
                attachments.append(contentsOf: images)
                if case Daemon.Failure.http(409, _) = error {
                    items.append(ChatItem(.notice, "이 대화에서 응답이 이미 진행 중입니다 · 멈춤 뒤 다시 보내 주세요"))
                } else {
                    lastError = "대기열에 넣지 못했습니다 — \(error.localizedDescription)"
                }
            }
        }
    }

    /// 데몬 대기열 상태(`queue` 지켜보기 이벤트)를 거울에 넣는다. 멈춤으로 바뀌면 알린다
    func setQueue(_ v: [String: Any]) {
        queued = (v["queue"] as? [[String: Any]] ?? []).map { m in
            Queued(
                input: m["input"] as? String ?? "",
                images: Array(repeating: ImagePart(media_type: "image/png", data: ""), count: (m["images"] as? Int) ?? 0),
                shown: false,
                serverID: m["id"] as? Int)
        }
        let held = (v["held"] as? Bool) ?? false
        if held && !queueHeld {
            items.append(ChatItem(.notice, "앞 작업이 멈춰서(취소·오류·재시작) 남은 대기열이 멈춰 있습니다 · 대기열의 '계속'을 누르면 이어서 보냅니다"))
        }
        queueHeld = held
    }

    /// 멈춘 대기열을 푼다 — 데몬이 다음 말을 돌린다
    public func continueQueue() {
        guard let sid = sessionID else { return }
        Task { _ = await run { try await $0.queueAction(session: sid, "continue") } }
    }

    /// 대기열을 모두 비운다
    public func clearQueue() {
        guard let sid = sessionID else { return }
        Task { _ = await run { try await $0.queueAction(session: sid, "clear") } }
    }

    /// 데몬 대기열에서 한 말을 뺀다 (실패해도 거울은 다음 `queue` 이벤트로 맞는다)
    private func removeServer(_ m: Queued) {
        guard let qid = m.serverID, let sid = sessionID else { return }
        Task { _ = await run { try await $0.queueAction(session: sid, "remove", id: qid) } }
    }

    /* 대기열 한 줄 다루기 (새)
     * 변경 전 정책: 대기열은 입력창 위 한 줄 글자로만 보였고, 넣은 말을 고치거나 빼거나 먼저 보낼 수 없었다 (멈추면 입력창으로 돌아올 뿐).
     * 변경 후 정책: 줄마다 즉시 전송(steer — 지금 응답의 다음 단계에 끼워 넣기)·수정(입력창으로 되돌리기)·삭제가 있다.
     *   즉시 전송은 응답 중이고 그림이 없을 때만 (steer 는 글만 받는다). xita 웹 대기열과 같다.
     * 변경 이유: 쌓아 둔 말을 고치거나 지우거나 바로 반영하게 (소유자 2026-11-05).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 대기열. 응답이 끝난 뒤 차례로 보내는 동작은 그대로. */
    /// 대기열의 말을 지금 턴에 끼워 넣는다 (그림이 붙었거나 응답 중이 아니면 그대로 둔다).
    /// 데몬이 가진 말은 먼저 대기열에서 뺀 뒤 끼워 넣는다 — 끼우지 못하면(턴이 막 끝남) 안내만 남긴다
    public func steerQueued(_ id: UUID) {
        guard busy, let i = queued.firstIndex(where: { $0.id == id }), queued[i].images.isEmpty else { return }
        suggestion = nil
        let m = queued.remove(at: i)
        steering.append(m.input)
        if !m.shown {
            items.append(ChatItem(.user, m.input))
            beginTurnClock()
        }
        struct Body: Encodable { let text: String }
        guard let sid = sessionID, let d = daemon() else { return }
        Task {
            do {
                if m.serverID != nil { _ = try await d.queueAction(session: sid, "remove", id: m.serverID) }
                _ = try await d.post("/v1/sessions/\(sid)/steer", Body(text: m.input), as: [String: Bool].self)
            } catch {
                steering.removeAll { $0 == m.input }
                items.append(ChatItem(.notice, "지금 반영하지 못했습니다 · 턴이 끝난 뒤 다시 보내 주세요: \(m.input)"))
            }
        }
    }

    /// 대기열에서 뺀다. `restore` 면 글을 돌려주고 그림은 첨부로 되돌린다 (수정) — 데몬이 가진 말은 그림을 되돌리지 못한다
    @discardableResult
    public func takeQueued(_ id: UUID, restore: Bool) -> String? {
        guard let i = queued.firstIndex(where: { $0.id == id }) else { return nil }
        let m = queued.remove(at: i)
        if m.serverID != nil {
            removeServer(m)
            guard restore else { return nil }
            if !m.images.isEmpty { items.append(ChatItem(.notice, "그림 \(m.images.count)장은 대기열에서 빠졌습니다 · 다시 붙여 주세요")) }
            return m.input == "(image)" ? "" : m.input
        }
        guard restore else { return nil }
        attachments.append(contentsOf: m.images)
        return m.input == "(image)" ? "" : m.input
    }

    /* 내 턴 시작·끝 (변경, 2026-12-05)
     * 변경 전 정책: 턴 스트림이 끝나면(정상·실패 모두) 곧바로 대기열을 보내고 다음 말 제안을 물었다.
     * 변경 후 정책: 스트림 끝을 셋으로 나눈다. 정상이면 전과 같다. 연결이 끊겼으면(lost) adopt 로 데몬에서 계속 도는 턴을
     *   이어 받고, 보내기가 다른 턴과 겹쳤으면(conflict) join 으로 보낸 말을 대기열에 두고 그 턴에 붙는다. 이어 받거나 붙어서
     *   응답 중이면 대기열·제안은 그 턴이 끝날 때(endWatched) 처리한다. 새 내 턴을 시작하면 이어 받기 표시(adoptOwn)를 내린다.
     * 변경 이유: 사용자 2026-12-05 데몬 재시작마다 채팅 끊김 근본 점검.
     * 영향 범위: 이 화면이 보낸 턴의 끝 처리. 정상으로 끝난 턴은 그대로. */
    private func startTurn(session: String, input: String, images: [ImagePart]) {
        busy = true
        adoptOwn = false
        lastReason = ""
        pendingTurn = nil
        reasoningSince = nil
        alertedEnd = false
        beginTurnClock()
        turn = TurnMetrics()
        turnTask = Task {
            let end = await stream(session: session, input: input, images: images)
            playNext()
            switch end {
            case .done: break
            // 턴 중에 세션이 넘어갔으면(handoff) 지금 세션에서 이어 받는다
            case .lost: await adopt(sessionID ?? session)
            case .conflict: await join(session, input: input, images: images)
            }
            await afterTurn()
            /* 다음 말 제안 (새) — 턴이 끝나고 남은 대기열이 없을 때(응답 중 아님) 데몬에 물어 온다.
             * 대기열이 남아 다음 턴을 이미 돌기 시작했으면 busy 로 건너뛴다. */
            await refreshSuggestion()
        }
    }

    /// 응답이 끝난 뒤: 반영 못 한 steer 는 다시 보낸다 — 세션이 쉬고 있으면 바로 돌고, 다음 대기열 턴이 이미 도는 중이면 데몬 대기열에 쌓인다.
    /// 대기열 자체는 데몬이 가지고 이어 보내므로(2026-12-21) 여기서 보내지 않는다
    private func afterTurn() async {
        // 끊긴 턴을 이어 받았거나 다른 턴에 붙어 아직 응답 중이면 그 턴이 끝날 때(endWatched) 다시 부른다
        guard !busy else { return }
        let leftover = steering
        steering = []
        for text in leftover { enqueue(text) }
    }

    /// ⌘V·끌어 놓기·클립 버튼으로 붙인 그림을 PNG 로 바꿔 다음 메시지와 함께 보낸다 (큰 그림은 데몬이 줄인다)
    public func attach(_ data: Data) {
        guard let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) else {
            lastError = "그림을 읽지 못했습니다"
            return
        }
        attachments.append(ImagePart(media_type: "image/png", data: png.base64EncodedString()))
    }

    /// 도구 실행 확인의 답 (`POST /v1/sessions/{id}/approve` 본문). note 는 거절할 때 '다르게 하라는 말' — 없으면 보내지 않는다
    struct ApprovalAnswer: Encodable, Equatable {
        let id: String
        let decision: String
        var note: String?
    }

    /// 답을 못 보낸 확인 요청과 그 오류 (카드에 보인다)
    public struct ApprovalFailure: Equatable {
        public let id: String
        public let message: String
    }

    /// 답을 보내는 중인 확인 요청 id (그동안 카드는 다시 답하지 않는다)
    @Published public private(set) var answering: String?
    /// 마지막으로 답을 못 보낸 확인 요청 (그 요청 카드에만 보인다)
    @Published public var approvalFailure: ApprovalFailure?
    /// 답을 데몬에 보낸다 — 기본은 데몬. 테스트가 바꿔 끼워 보낸 답을 기록한다. 데몬이 기다리는 요청이 아니었으면 false
    var approvalSender: ((_ session: String, _ answer: ApprovalAnswer) async throws -> Bool)?

    private struct Offline: LocalizedError {
        var errorDescription: String? { "xitad 에 연결되지 않았습니다" }
    }

    /* 도구 실행 확인에 답하기 (변경)
     * 변경 전 정책: 허용·이 세션 동안·항상·거절 네 가지만 보냈다. 누르는 순간 카드를 지우고 안내 줄을 남긴 뒤 보냈고,
     *   보내기가 실패해도 오류가 카드에 안 보여 요청이 답 없이 남았다.
     * 변경 후 정책: 거절할 때 '다르게 하라는 말'(note)을 함께 보낼 수 있다(목록 5번). 답이 데몬에 닿은 뒤에 카드를 지우고
     *   고른 것에 맞는 안내 줄(이번만·이 세션 동안·앞으로 항상·거절, 5번이면 메모 앞 60자)을 남긴다. 보내기가 실패하면
     *   카드를 그대로 두고 카드에 오류를 보인다. 보내는 동안엔 다시 답하지 않는다. 데몬이 이미 끝난 요청이라고 하면 카드를 지우고 그렇게 남긴다.
     * 변경 이유: 도구 허용을 목록 카드로 고르고, 거절 시 대안 지시도 함께 남길 수 있게 (소유자 2026-11-13). xita cli 와 같은 안내 줄.
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 도구 실행 확인(ask 모드·심각한 작업 재확인). 소유자 승인(decide)은 그대로. */
    public func answer(_ a: Approval, _ decision: String, note: String? = nil) {
        guard answering == nil else { return }
        guard let sid = sessionID else {
            approvals.removeAll { $0.id == a.id }
            return
        }
        // 메모는 한 줄로, 거절일 때만 싣는다 (데몬도 다른 결정의 메모는 버린다)
        let memo = note.map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
        let body = ApprovalAnswer(id: a.id, decision: decision, note: decision == "deny" && memo?.isEmpty == false ? memo : nil)
        answering = a.id
        approvalFailure = nil
        Task {
            defer { answering = nil }
            do {
                let answered = try await sendApproval(sid, body)
                approvals.removeAll { $0.id == a.id }
                let mark = answered ? Self.approvalMark(decision, note: body.note) : "이미 끝난 요청이라 답이 반영되지 않았습니다"
                items.append(ChatItem(.notice, "? \(a.name) · \(mark)"))
            } catch {
                approvalFailure = ApprovalFailure(id: a.id, message: "답을 보내지 못했습니다 — \(error.localizedDescription)")
            }
        }
    }

    private func sendApproval(_ sid: String, _ body: ApprovalAnswer) async throws -> Bool {
        if let approvalSender { return try await approvalSender(sid, body) }
        guard let d = daemon() else { throw Offline() }
        let r = try await d.post("/v1/sessions/\(sid)/approve", body, as: [String: Bool].self)
        return r["answered"] ?? true
    }

    /// 답한 뒤 대화에 남길 말 (xita cli 와 같은 문구)
    static func approvalMark(_ decision: String, note: String?) -> String {
        switch decision {
        case "allow": return "허용 (이번만)"
        case "always": return "이 세션 동안 같은 종류 허용"
        case "remember": return "앞으로 항상 허용 (/permissions 로 해제)"
        case "deny":
            guard let note, !note.isEmpty else { return "거절" }
            return "거절 · 다르게: " + (note.count > 60 ? String(note.prefix(60)) + "…" : note)
        default: return decision
        }
    }

    // MARK: - 질문 카드

    /// 질문의 답 (`POST /v1/sessions/{id}/answer` 본문). 답이면 answers(질문 순서대로), 닫기면 dismiss — 없는 쪽은 보내지 않는다
    public struct QuestionAnswer: Encodable, Equatable {
        public let id: String
        public var answers: [Item]?
        public var dismiss: Bool?

        /// 질문 하나의 답: 고른 선택지 이름들, 직접 쓴 말(직접 입력일 때만 — 그때 selected 는 비운다)
        public struct Item: Encodable, Equatable {
            public var selected: [String]
            public var text: String?
        }
    }

    /// 답을 보내는 중인 질문 id (그동안 카드는 다시 답하지 않는다)
    @Published public private(set) var answeringQuestion: String?
    /// 마지막으로 답을 못 보낸 질문 (그 질문 카드에만 보인다)
    @Published public var questionFailure: ApprovalFailure?
    /// 질문 답을 데몬에 보낸다 — 기본은 데몬. 테스트가 바꿔 끼워 보낸 답을 기록한다. 이미 끝난 질문이었으면 false
    var questionSender: ((_ session: String, _ answer: QuestionAnswer) async throws -> Bool)?

    /// 입력창 자리에 띄울 카드: 확인·질문 중 먼저 온 것
    public enum PendingCard: Equatable {
        case approval(Approval)
        case question(AskQuestion)
    }

    public var frontCard: PendingCard? {
        switch (approvals.first, questions.first) {
        case let (a?, q?): return a.seq <= q.seq ? .approval(a) : .question(q)
        case let (a?, nil): return .approval(a)
        case let (nil, q?): return .question(q)
        case (nil, nil): return nil
        }
    }

    /* 질문에 답하기 (새, 2026-11-14)
     * 변경 전 정책: 에이전트가 소유자에게 물을 도구가 없었다.
     * 변경 후 정책: 카드에서 마지막 질문까지 확정하면 답(answers)을, Esc 면 닫기(dismiss)를 보낸다. 답이 데몬에 닿은 뒤에 카드를 지우고
     *   안내 줄 "? 질문 · {답}" / "? 질문 · 답하지 않음" 을 남긴다(이미 끝난 질문이면 그렇게 남긴다). 보내기가 실패하면 카드를 두고
     *   카드 안에 오류를 보인다. 보내는 동안엔 다시 답하지 않는다. 턴이 끝나면(응답 마침·오류·취소) 남은 질문 카드도 닫는다.
     * 변경 이유: 질문 카드 응답 흐름을 승인 카드(answer)와 같은 규칙으로 제공 (소유자 2026-11-14).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 질문 카드. 도구 실행 확인은 그대로. */
    public func answerQuestion(_ q: AskQuestion, _ answers: [QuestionAnswer.Item]?) {
        guard answeringQuestion == nil else { return }
        guard let sid = sessionID else {
            questions.removeAll { $0.id == q.id }
            return
        }
        let body = answers.map { QuestionAnswer(id: q.id, answers: $0) } ?? QuestionAnswer(id: q.id, dismiss: true)
        answeringQuestion = q.id
        questionFailure = nil
        Task {
            defer { answeringQuestion = nil }
            do {
                let answered = try await sendQuestion(sid, body)
                questions.removeAll { $0.id == q.id }
                items.append(ChatItem(.notice, Self.questionMark(answers, answered: answered)))
            } catch {
                // 기다리는 사이 카드가 닫혔으면(다른 화면이 먼저 답함·턴 끝) 오류를 남기지 않는다
                if questions.contains(where: { $0.id == q.id }) {
                    questionFailure = ApprovalFailure(id: q.id, message: "답을 보내지 못했습니다 — \(error.localizedDescription)")
                }
            }
        }
    }

    private func sendQuestion(_ sid: String, _ body: QuestionAnswer) async throws -> Bool {
        if let questionSender { return try await questionSender(sid, body) }
        guard let d = daemon() else { throw Offline() }
        let r = try await d.post("/v1/sessions/\(sid)/answer", body, as: [String: Bool].self)
        return r["answered"] ?? true
    }

    /// 답한 뒤 대화에 남길 말 (xita cli·웹과 같은 문구). answers 가 nil 이면 닫음. 답은 질문마다 ' / ' 로 잇고 60자까지
    static func questionMark(_ answers: [QuestionAnswer.Item]?, answered: Bool) -> String {
        guard answered else { return "? 질문 · 이미 끝난 질문이라 답이 반영되지 않았습니다" }
        guard let answers else { return "? 질문 · 답하지 않음" }
        let joined = answers.map { a -> String in
            if let t = a.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
            return a.selected.joined(separator: ", ")
        }.joined(separator: " / ")
        return "? 질문 · " + (joined.count > 60 ? String(joined.prefix(60)) + "…" : joined)
    }

    /* 이전에 보낸 내 말 (입력창 ↑↓ 로 불러오기, 새)
     * 지금 대화의 내 말을 보낸 순서대로 — 대화를 열면 transcript 로 다시 만들어지므로 지난 기록도 들어 있다.
     * 그림 꼬리(\n[그림 N장])는 떼고, 바로 앞과 같은 말은 하나로, 빈 말은 뺀다 (소유자 2026-11-13). */
    public var sentHistory: [String] {
        InputRecall.entries(items.lazy.filter { $0.kind == .user }.map(\.text))
    }

    /* 턴 스트림 (변경, 2026-11-14)
     * 변경 전 정책: 스트림이 실패하면 오류 줄만 남겼다. 턴이 끝나도 도구 묶음 머리·내 말에 끝난 표시가 없었다.
     * 변경 후 정책: 실패하면 오류 줄 + (앱이 활성이 아니면) "오류로 멈췄습니다" 알림, 데몬이 응답하지 않으면 연결 끊김으로 올린다
     *   (지켜보기 쪽이 1→2→4…30초 간격으로 다시 붙으며 내린다). 끝나면 추론·턴 시계를 닫고 도구 묶음 머리를 완료형으로 바꾼다.
     * 변경 이유: 턴 종료 시 오류 알림·연결 끊김 감지·시계 마무리를 일관되게 처리 (소유자 2026-11-14).
     * 영향 범위: 이 화면이 보낸 턴의 끝 처리. 이벤트 처리·대기열은 그대로. */
    /* 끊김·겹침은 오류로 끝내지 않는다 (변경, 2026-12-05)
     * 변경 전 정책: 스트림이 어떤 이유로든 실패하면 오류 줄·실패 알림을 남기고 응답 중 표시를 풀었다. 데몬 재시작으로 연결만
     *   끊기고 턴은 데몬에서 계속 돌아도 오류로 끝났고, 다른 화면의 턴과 겹친 보내기(HTTP 409)도 오류 줄이었다.
     * 변경 후 정책: 끝을 셋으로 돌려준다. summary·error 를 받고 끝나면 done(전과 같다). HTTP 응답 없이 끊겼거나 끝 이벤트 없이
     *   스트림이 닫히면 lost — 오류 줄·알림 없이 끝내고 호출한 쪽이 adopt 로 이어 받는다. 409 면 conflict — 호출한 쪽이 join 으로
     *   보낸 말을 살린다. 데몬이 돌려준 다른 HTTP 오류는 전처럼 오류 줄. 끝날 때 놓친 이벤트가 있었으면(resyncing) 대화를 다시 읽는다.
     * 변경 이유: 사용자 2026-12-05 데몬 재시작마다 채팅 끊김 근본 점검.
     * 영향 범위: 이 화면이 보낸 턴 스트림의 실패 처리. 정상으로 끝난 턴의 표시는 그대로. */
    enum TurnEnd { case done, lost, conflict }

    private func stream(session: String, input: String, images: [ImagePart]) async -> TurnEnd {
        defer {
            busy = false
            turnTask = nil
            approvals = []
            questions = []
        }
        guard let d = daemon() else { return .done }
        do {
            var ended = false
            for try await e in d.turn(session: session, input: input, images: images, origin: origin) {
                handle(e)
                if e.name == "summary" || e.name == "error" { ended = true }
            }
            flush()
            if !ended { return .lost }
        } catch is CancellationError {
            flush()
            lastReason = "Cancelled"
            items.append(ChatItem(.notice, "취소함"))
        } catch Daemon.Failure.http(409, _) {
            flush()
            return .conflict
        } catch let error as Daemon.Failure {
            flush()
            items.append(ChatItem(.error, error.localizedDescription))
            alert(.failed)
        } catch {
            // HTTP 응답이 아닌 실패(연결 끊김) — 데몬에서 턴이 아직 돌 수 있다
            flush()
            return .lost
        }
        closeTurn()
        if resyncing, let view = await run({ try await $0.get("/v1/sessions/\(session)/view", as: SessionView.self) }),
           sessionID == session {
            apply(view, transcript: true)
            resyncing = false
        }
        await refreshSessions()
        await onTurnEnd?()
        return .done
    }

    /// 409 로 거절된 내 말을 데몬 대기열에 넣는다 — 못 넣으면(데몬이 아는 도는 턴이 없다) 입력창에 되돌린다
    private func requeue(_ sid: String, input: String, images: [ImagePart]) async {
        if let d = daemon(), (try? await d.enqueueTurn(session: sid, input: input, images: images)) != nil { return }
        draft = [input == "(image)" ? "" : input, draft ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        attachments.append(contentsOf: images)
        items.append(ChatItem(.notice, "다른 화면에서 응답 중이라 보낸 말은 입력창에 되돌렸습니다 · 멈춤 뒤 다시 보내 주세요"))
    }

    /* 끊긴 내 턴 이어 받기 (새, 2026-12-05 — xita 웹 adopt 와 같다)
     * 변경 전 정책: 내 턴 스트림이 끊기면 오류 줄을 남기고 응답 중 표시를 풀었다. 지켜보기는 같은 origin 이벤트를 늘 걸러,
     *   데몬에서 계속 도는 내 턴의 나머지 출력·응답 중 표시·다시 보낸 확인·질문 카드가 보이지 않아 턴이 멈춘 것처럼 보였다.
     * 변경 후 정책: 데몬이 살아날 때까지(/health, 1→2→4…30초) 기다린다(그동안 연결 끊김 표시). 살아나면 `GET /v1/sessions/{id}`
     *   의 busy 를 본다. 도는 중이면 origin 거르기를 풀고(adoptOwn) 지켜보기를 새로 붙여 도는 턴의 시작·기다리는 카드를 다시 받고
     *   (replay), 응답 중 표시·출력·카드·끝(summary 뒤 /view)을 지켜보기로 처리한다. 끝났으면 /view 로 대화를 다시 읽고,
     *   데몬이 복구 턴을 늦게 시작해도 받도록 다음 내 턴까지 같은 origin 을 거르지 않는다. 그동안 오류 줄·실패 알림은 없다.
     * 변경 이유: 사용자 2026-12-05 데몬 재시작마다 채팅 끊김 근본 점검.
     * 영향 범위: 이 화면이 보낸 턴의 스트림이 HTTP 응답 없이 끊겼을 때만. 다른 화면의 턴 지켜보기는 그대로. */
    private func adopt(_ sid: String) async {
        guard let d = daemon() else { return }
        resyncing = true
        var delay = 1.0
        while !(await d.health()) {
            linkDown()
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            delay = Self.nextBackoff(delay)
            guard !Task.isCancelled, sessionID == sid else { resyncing = false; return }
        }
        linkUp()
        guard sessionID == sid, !busy else { resyncing = false; return }
        if await sessionBusy(sid) == true, sessionID == sid, !busy {
            watch(sid, resync: true)
            adoptOwn = true
            watching = true
            watchedOwn = true
            busy = true
            resyncing = true
            if turn == nil { turn = TurnMetrics() }
            return
        }
        guard sessionID == sid, !busy else { return }
        // 다시 뜬 데몬이 복구 턴을 아직 시작하지 않았을 수 있다 — 늦게 오는 내 턴도 지켜보기로 받는다 (다음 내 턴까지)
        adoptOwn = true
        if let view = await run({ try await $0.get("/v1/sessions/\(sid)/view", as: SessionView.self) }),
           sessionID == sid, !busy {
            apply(view, transcript: true)
        }
        resyncing = false
        closeTurn()
        await refreshSessions()
        await onTurnEnd?()
    }

    /* 다른 턴과 겹친 보내기 (새, 2026-12-05)
     * 변경 전 정책: 다른 화면의 턴이 도는 중에 보내면(데몬 409) 오류 줄만 남고 보낸 말은 대화에 그려진 채 버려졌다.
     * 변경 후 정책: 방금 그린 내 말을 지우고 대기열 맨 앞에 둔다. 데몬에서 턴이 도는 중이면 지켜보기를 새로 붙여 그 턴에 붙고
     *   (지켜보기가 이미 그리고 있으면 그대로), 그 턴이 끝나면 대기열로 보낸다. 이미 끝났으면 입력창으로 돌려놓는다(같은 말을
     *   자동으로 또 보내다 다시 겹치지 않게).
     * 변경 이유: 사용자 2026-12-05 데몬 재시작마다 채팅 끊김 근본 점검.
     * 영향 범위: 이 화면이 보낸 턴이 409 로 거절됐을 때만. */
    private func join(_ sid: String, input: String, images: [ImagePart]) async {
        // 방금 그린 내 말만 지운다 (지켜보기가 그 뒤에 다른 화면의 말을 그렸을 수 있다)
        let shown = images.isEmpty ? input : "\(input)\n[그림 \(images.count)장]"
        if let i = items.lastIndex(where: { $0.kind == .user && $0.text == shown }) { items.remove(at: i) }
        guard sessionID == sid else { return }
        if busy {
            // 지켜보기가 이미 그 턴을 그리고 있다 — 데몬 대기열에 넣는다 (끝나면 데몬이 보낸다)
            await requeue(sid, input: input, images: images)
            return
        }
        if await sessionBusy(sid) == true, sessionID == sid {
            await requeue(sid, input: input, images: images)
            guard !busy else { return }
            watch(sid, resync: true)
            joinPending = true
            watching = true
            busy = true
            lastReason = ""
            pendingTurn = nil
            turn = TurnMetrics()
            return
        }
        draft = input == "(image)" ? "" : input
        attachments.append(contentsOf: images)
        items.append(ChatItem(.notice, "보내는 순간 다른 응답과 겹쳤습니다 · 보낸 말을 입력창에 돌려놓았습니다"))
    }

    /// 데몬에서 이 세션의 턴이 도는 중인가 (`GET /v1/sessions/{id}` 의 busy). 못 읽으면 nil
    private func sessionBusy(_ sid: String) async -> Bool? {
        struct Live: Decodable { let busy: Bool? }
        guard let r = await run({ try await $0.get("/v1/sessions/\(sid)", as: Live.self) }) else { return nil }
        return r.busy ?? false
    }

    /* 턴 시계 (새, 2026-11-14)
     * 턴(또는 steer 로 낀 구간)을 시작하면 마지막 내 말에 시작 시각을 달고, 앞에서 열린 시계는 닫는다. 턴이 끝나면 열린 시계를
     *   모두 닫아 걸린 시간을 적는다 — 턴 과정 머리 "작업 중 · {dur}" / "{dur} 작업함" 이 쓴다. 이어가기 기록엔 없다("작업 과정"). */
    private func beginTurnClock(_ now: Date = Date()) {
        closeTurnClocks(now)
        guard let i = items.lastIndex(where: { $0.kind == .user }) else { return }
        items[i].startedAt = now
        if items[i].at == nil { items[i].at = now }
        items[i].durationMs = nil
    }

    private func closeTurnClocks(_ now: Date) {
        for i in items.indices where items[i].kind == .user && items[i].durationMs == nil {
            guard let s = items[i].startedAt else { continue }
            items[i].durationMs = max(0, Int(now.timeIntervalSince(s) * 1000))
            items[i].endedAt = now
        }
    }

    /// 추론이 끝났다 (추론이 아닌 이벤트가 왔다): 모아 둔 추론을 반영하고 그 추론의 생각 시간을 적는다
    private func closeReasoning(_ now: Date = Date()) {
        guard let since = reasoningSince else { return }
        reasoningSince = nil
        flush()
        guard let i = items.lastIndex(where: { $0.kind == .reasoning }), items[i].durationMs == nil else { return }
        items[i].durationMs = max(0, Int(now.timeIntervalSince(since) * 1000))
    }

    /// 턴이 끝났다: 추론·턴 시계를 닫고 도구 묶음 머리를 완료형으로
    private func closeTurn() {
        let now = Date()
        closeReasoning(now)
        closeTurnClocks(now)
        for i in items.indices where !items[i].children.isEmpty {
            let h = ChatItem.toolGroupHeader(items[i].children, busy: false)
            if items[i].text != h { items[i].text = h }
        }
    }

    /* 응답 글 몰아 그리기 (새)
     * 변경 전 정책: 응답 글·추론 조각(토큰)과 턴 메트릭이 이벤트마다 바로 `items`·`turn`(@Published)을 바꿨다.
     *   바뀔 때마다 채팅 화면 전체(대화 목록·입력창 높이 계산·스크롤 비교)를 다시 그려, 응답 중에는 메인 스레드가 99% 바빠 UI 가 멈췄다
     *   (2026-11-04 다른 맥 sample: 메인 스레드 샘플 1641 중 1631 이 SwiftUI 갱신, ChatView.body·ChatInput.sizeThatFits).
     * 변경 후 정책: 글·추론 조각과 메트릭은 모아 두었다가 60ms 마다 한 번 화면에 반영한다. 다른 이벤트(도구·오류·요약 등)는
     *   모아 둔 것을 먼저 반영한 뒤 처리해 순서는 그대로다. 턴이 끝나면 남은 것을 바로 반영한다. 메트릭 값(시간 재기)은 이벤트마다 잰다.
     * 변경 이유: 채팅에서 응답을 보는 동안 앱이 잠긴다 (소유자 2026-11-04).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 스트리밍 표시 (최대 60ms 늦게 보인다). 대화 내용·저장은 그대로. */
    private var pendingDelta: (kind: ChatItem.Kind, text: String)?
    private var pendingTurn: TurnMetrics?
    private var flushTask: Task<Void, Never>?

    private func buffer(_ kind: ChatItem.Kind, _ delta: String) {
        if let p = pendingDelta, p.kind != kind { flush() }
        pendingDelta = (kind, (pendingDelta?.text ?? "") + delta)
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            self?.flush()
        }
    }

    /// 모아 둔 글·메트릭을 화면에 반영
    func flush() {
        flushTask?.cancel()
        flushTask = nil
        if let p = pendingDelta {
            pendingDelta = nil
            append(p.kind, p.text)
        }
        if let t = pendingTurn {
            pendingTurn = nil
            turn = t
        }
    }

    /* 도구 묶음 (이식, CLI tui.rs push_tool 과 같은 규칙)
     * 변경 전 정책: 도구 호출·결과를 낱줄 ChatItem 으로 쌓아 대화를 채웠다.
     * 변경 후 정책: 연속된 도구 줄은 마지막 묶음에 children 으로 쌓고 머리(text)를 "도구 N개 · M개 실패" 로 갱신한다.
     *   답·추론·안내 같은 다른 항목이 오면 묶음이 끊긴다(다음 도구줄이 새 묶음을 연다). todo_write 결과가 오면 진행을 보라고 펼쳐 둔다.
     * 변경 이유: CLI 와 같은 도구 표시를 앱에도 (소유자 요청 2026-11-12).
     * 영향 범위: 대화 화면의 도구 줄 배치만. */
    /* 묶음 머리 진행형 (변경, 2026-11-14) — 머리는 응답 중이고 결과 없는 호출이 있으면 진행형("… 탐색 중"), 턴이 끝나면
     *   closeTurn 이 완료형으로 다시 쓴다. 줄에는 도구 이름·인자 path·결과 원문 일부·변경 파일을 같이 담는다(도구별 표시).
     *   변경 이유: 도구 실행 진행 상태와 결과를 묶음 머리에서 바로 파악할 수 있게 (소유자 2026-11-14). 영향 범위: 도구 묶음 머리 글자·묶음 안 줄 표시. */
    private func pushTool(_ child: ChatItem) {
        let opens = child.text.hasPrefix("← todo_write") || child.tool == "subagent"
        if let last = items.last, !last.children.isEmpty {
            items[items.count - 1].children.append(child)
            if opens { items[items.count - 1].open = true }
            items[items.count - 1].text = ChatItem.toolGroupHeader(items[items.count - 1].children, busy: busy)
        } else {
            var group = ChatItem(.tool, "")
            group.children = [child]
            group.open = opens
            group.text = ChatItem.toolGroupHeader(group.children, busy: busy)
            items.append(group)
        }
    }

    /// SSE 이벤트 하나를 화면에 반영 (글은 이어 붙인다)
    public func handle(_ e: SSE.Event) {
        let v = (try? JSONSerialization.jsonObject(with: Data(e.data.utf8))) as? [String: Any] ?? [:]
        let str = { (k: String) in v[k] as? String ?? "" }
        if var t = pendingTurn ?? turn {
            t.on(e.name, v)
            pendingTurn = t
        }
        /* 추론 시간·도구 줄·알림 (변경, 2026-11-14)
         * 변경 전 정책: 추론은 글만 모았다. 도구 호출 줄은 인자 원문 앞 160자, 결과 줄은 미리보기만 담았다. 알림은 없었다.
         * 변경 후 정책: 첫 추론 조각 시각을 적고 추론이 아닌 다음 이벤트에 그 추론의 생각 시간을 남긴다. 호출 줄 인자는 비밀 키 값을
         *   [redacted], 긴 본문을 [N자] 로 가린 뒤 160자로 자른다. 결과 줄에 도구별 표시용 원문 일부와 변경 파일을 담는다.
         *   턴 끝(summary)·오류(error)·승인 요청(approval/request)이면 앱이 활성이 아닐 때 시스템 알림(승인은 Dock 배지 "!").
         * 변경 이유: 도구 호출 요약·민감정보 가리기·비활성 시스템 알림 지원 (소유자 2026-11-14).
         * 영향 범위: 이 화면이 보낸 턴과 지켜보는 턴의 표시(알림은 이 화면이 보낸 턴만). 이벤트 순서·몰아 그리기는 그대로. */
        /* 질문 카드·승인 범위 (변경, 2026-11-14)
         * 변경 전 정책: `tool/call` 은 도구 줄로만 그렸다. 승인 요청은 id·도구 이름·요약만 읽었다.
         * 변경 후 정책: 이름이 `ask_user` 이고 인자를 읽을 수 있는 `tool/call` 은 도구 줄과 함께 질문 카드(questions)로도 쌓는다
         *   (같은 id 는 한 번, 알림은 승인 대기와 같은 규칙). 같은 id 의 `tool/result` 가 오면 그 카드를 닫는다 — 다른 화면이 먼저 답해도
         *   닫힌다. 승인 요청은 `scope`(2·3번이 덮는 범위)도 읽는다. 확인·질문 카드에는 받은 순서를 매겨 먼저 온 것부터 띄운다.
         * 변경 이유: 질문 도구 카드 표시 및 승인 범위 안내 지원 (소유자 2026-11-14).
         * 영향 범위: 이 화면이 보낸 턴과 지켜보는 턴의 질문 도구·승인 요청. 다른 도구 줄 표시는 그대로. */
        switch e.name {
        case "text":
            closeReasoning()
            buffer(.assistant, str("text"))
            return
        case "reasoning":
            if reasoningSince == nil { reasoningSince = Date() }
            buffer(.reasoning, str("text"))
            return
        default:
            closeReasoning()
            flush()
        }
        switch e.name {
        case "tool/call":
            // 인자는 가린 뒤 앞 160자까지 (CLI tui.rs 와 같은 잘라내기)
            let name = str("name")
            let raw = str("arguments")
            let args = String(ChatRules.redactArguments(raw).prefix(160))
            var child = ChatItem(.tool, args.isEmpty ? "→ \(name)" : "→ \(name) \(args)")
            child.tool = name
            child.path = ChatRules.argumentPath(raw)
            /* 다시 받은 카드 (2026-11-16)
             * 변경 전 정책: 호출 이벤트마다 도구 줄을 썼다.
             * 변경 후 정책: 데몬이 늦게 붙은 지켜보기에 다시 보낸 질문(`replay: true`)은 대화에 이미 있는 호출이라 줄을 또 쓰지 않고 카드만 띄운다.
             * 변경 이유: 다시 열거나 늦게 붙은 화면에 기다리는 질문 카드가 뜨지 않아 턴이 멈춘 것처럼 보였다 (소유자 2026-11-16).
             * 영향 범위: 지켜보기의 replay 이벤트만. 실시간 호출은 그대로. */
            if (v["replay"] as? Bool) != true { pushTool(child) }
            let id = str("id")
            if name == AskQuestion.tool, !questions.contains(where: { $0.id == id }),
               var q = AskQuestion.parse(id: id, arguments: raw) {
                cardSeq += 1
                q.seq = cardSeq
                questions.append(q)
                alert(.question)
            }
        case "tool/result":
            let outcome = v["outcome"].map { "\($0)" } ?? ""
            let content = str("content")
            let name = str("name")
            let lines = content.isEmpty ? 0 : content.split(separator: "\n", omittingEmptySubsequences: false).count
            let head = "← \(name) \(outcome) · \(lines)줄 \(content.count)자"
            let ok = outcome == "OK"
            var child = ChatItem(ok ? .tool : .error, head, detail: ChatItem.toolPreview(content))
            child.tool = name
            child.output = ChatRules.toolOutput(name: name, content: content, failed: !ok)
            child.change = ok ? ChatRules.fileChange(content) : nil
            pushTool(child)
            let id = str("id")
            questions.removeAll { $0.id == id }
            if questionFailure?.id == id { questionFailure = nil }
        case "subagent/start":
            /* 서브에이전트 실시간 진행 (새)
             * 변경 전 정책: 데스크탑 채팅은 subagent/start·subagent/progress 이벤트를 무시해 서브에이전트 진행을 볼 수 없었다.
             * 변경 후 정책: subagent/start 시 도구 묶음을 자동으로 열어 "▸ 설명 · 시작" 줄을 넣고, subagent/progress 가
             *   올 때마다 단계·도구 수·마지막 도구와 작업 대상 요약(detail)을 실시간 갱신한다.
             * 변경 이유: 데스크탑 앱에서도 CLI·웹과 동일하게 서브에이전트 진행 내역을 바로 볼 수 있게.
             * 영향 범위: 데스크탑 채팅 도구 묶음 펼침 및 서브에이전트 진행 줄. */
            let label = str("description").isEmpty ? (str("kind").isEmpty ? "subagent" : str("kind")) : str("description")
            var child = ChatItem(.tool, "▸ \(label) · 시작")
            child.tool = "subagent"
            child.subagentSession = str("session")
            child.subagentLabel = label
            pushTool(child)
        case "subagent/progress":
            let sid = str("session")
            let steps = (v["steps"] as? NSNumber)?.uint64Value ?? 0
            let calls = (v["tool_calls"] as? NSNumber)?.uint64Value ?? 0
            let lastTool = str("last_tool")
            let detail = str("detail")
            let toolText = lastTool.isEmpty ? "" : (detail.isEmpty ? lastTool : "\(lastTool) \(detail)")
            if let gi = items.lastIndex(where: { $0.children.contains(where: { $0.subagentSession == sid }) }),
               let ci = items[gi].children.firstIndex(where: { $0.subagentSession == sid }) {
                let label = items[gi].children[ci].subagentLabel ?? "subagent"
                items[gi].children[ci].text = "▸ \(label) · \(steps)단계 · \(calls)도구" + (toolText.isEmpty ? "" : " · \(toolText)")
            }
        case "request/retry":
            items.append(ChatItem(.notice, "다시 시도 \(v["attempt"] ?? "")"))
        case "notice":
            items.append(ChatItem(.notice, str("text")))
        case "request/error":
            items.append(ChatItem(.error, str("message")))
        case "request/fallback":
            items.append(ChatItem(.notice, "\(str("from")) 실패 · \(str("to")) 로 이어서"))
            // 폴백 턴 동안 모델 표시도 넘어간 모델로 (턴 끝 summary 가 다시 맞춘다) — 웹과 같다
            let to = str("to")
            if let slash = to.firstIndex(of: "/"), slash != to.startIndex {
                status.provider = String(to[..<slash])
                status.model = String(to[to.index(after: slash)...])
            }
        case "stop/blocked":
            items.append(ChatItem(.notice, "멈춤 막힘: \(str("reason"))"))
        case "steered":
            if let i = steering.firstIndex(of: str("text")) { steering.remove(at: i) }
        case "card/closed":
            /* 답이 와서 닫힌 카드 (새, 2026-11-16)
             * 변경 전 정책: 다른 화면이 질문·승인에 먼저 답해도 이 화면의 카드는 도구 결과(승인은 도구가 끝날 때)까지 남았다.
             * 변경 후 정책: 데몬이 보내는 `card/closed {id, kind}` 를 받으면 그 id 의 확인·질문 카드와 그 카드의 오류 표시를 지운다.
             * 변경 이유: 남은 리스크 정리 — 답이 끝난 카드가 다른 화면에 남지 않게 (소유자 2026-11-16).
             * 영향 범위: 이 화면이 보낸 턴과 지켜보는 턴의 확인·질문 카드. 웹·cli 와 같다. */
            let id = str("id")
            approvals.removeAll { $0.id == id }
            questions.removeAll { $0.id == id }
            if approvalFailure?.id == id { approvalFailure = nil }
            if questionFailure?.id == id { questionFailure = nil }
        case "approval/request":
            // 다시 붙은 지켜보기가 같은 요청을 또 보내도 한 번만 (id 로 거른다 — 웹과 같다)
            if approvals.contains(where: { $0.id == str("id") }) { break }
            cardSeq += 1
            let scope = str("scope").trimmingCharacters(in: .whitespacesAndNewlines)
            approvals.append(Approval(id: str("id"), name: str("name"), summary: str("summary"),
                                      scope: scope.isEmpty ? nil : scope, seq: cardSeq))
            alert(.approval)
        case "session/handoff":
            /* 자동 handoff (새, 2026-11-20) — 웹과 같다.
             * 변경 전 정책: 턴이 세션을 바꾸는 경로가 없어 화면 sid 가 고정이었다.
             * 변경 후 정책: session/handoff 이벤트로 sessionID 를 바꾸고 새 세션에서 턴을 이어간다 (watch 도 새 id 로 붙는다).
             * 변경 이유: 브리프 ④ — 압축으로도 안 되면 새 세션으로 자동 이어가기 (소유자 요청 2026-11-20).
             * 영향 범위: 이 화면의 세션 연결·표시. 도는 턴의 스트림은 유지된다. */
            let to = str("to")
            if !to.isEmpty {
                sessionID = to
                status.session = to
                items.append(ChatItem(.notice, "컨텍스트 한도 — 새 세션에서 이어갑니다 (\(str("from")) → \(to))"))
            }
        case "step/end":
            /* 컨텍스트 미터 스텝별 갱신 (새, 2026-11-20) — 웹과 같다.
             * 변경 전 정책: 턴 종료 summary에서만 갱신 — 긴 턴 도중엔 옛 값, 압축 실패 턴은 summary가 없어 미터 동결.
             * 변경 후 정책: 매 스텝 오는 step/end 의 실측 usage로 갱신 (CLI TUI 와 같은 방식).
             * 변경 이유: 보이는 사용량이 낮은데 ContextOverflow 로 중단되는 문제 (소유자 보고 2026-11-20).
             * 영향 범위: 이 화면의 컨텍스트 링·메트릭. summary 갱신은 그대로. */
            if let u = v["usage"] as? [String: Any],
               let n = (u["input_tokens"] as? NSNumber)?.uint64Value, n > 0, status.ctx_window > 0 {
                status.ctx_used = n
                status.ctx_estimated = false
            }
        case "summary":
            alert(.finished)
            if let s = try? JSONDecoder().decode(Summary.self, from: Data(e.data.utf8)) {
                lastReason = s.reason
                status.provider = s.provider
                status.model = s.model
                status.effort = s.effort ?? "default"
                status.ctx_used = s.context_used
                status.ctx_window = s.context_window
                if s.reason == "MaxSteps" {
                    items.append(ChatItem(.notice, "step 한도(\(s.steps))에 걸려 멈춤 · \"계속\" 이라고 보내면 이어서 한다"))
                } else if s.reason == "Repeating" {
                    items.append(ChatItem(.notice, "같은 호출을 같은 결과로 반복해서 멈춤 · \"계속\" 이라고 보내면 이어서 한다"))
                } else if s.reason != "Completed" {
                    items.append(ChatItem(.notice, "끝남: \(s.reason)"))
                }
            }
        case "error":
            items.append(ChatItem(.error, str("error")))
            alert(.failed)
        default:
            break
        }
    }

    /// 앱 꾸러미(.app)로 떠 있나 — 시스템 알림·Dock 배지는 꾸러미가 있어야 쓸 수 있다 (swift test·디버그 실행 파일에서는 끈다)
    nonisolated static let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"

    /* 시스템 알림 (새, 2026-11-14)
     * 이 화면이 보낸 턴만(지켜보는 다른 화면의 턴은 그 화면이 알린다), 앱이 활성이 아닐 때만 제목 "xita" 로 알린다.
     * 턴의 끝(응답 마침·오류)은 한 턴에 한 번. 승인 요청이면 Dock 배지 "!" 를 달고, 앱이 활성화되면 지운다(init).
     * 알림 권한은 처음 보낼 때 묻는다(시스템이 한 번만 묻는다). */
    /* 질문 알림 (변경, 2026-11-14)
     * 변경 전 정책: 턴 끝이 아닌 알림은 승인 요청뿐이었고 Dock 배지 "!" 도 승인 요청에만 달았다.
     * 변경 후 정책: 질문 카드(.question)도 승인 요청처럼 턴 끝 1회 규칙과 상관없이 알리고 Dock 배지 "!" 를 단다.
     * 변경 이유: 질문 카드가 떴을 때 승인 요청과 동일하게 알림과 Dock 배지로 안내 (소유자 2026-11-14).
     * 영향 범위: 이 화면이 보낸 턴의 질문 도구 호출. 다른 알림은 그대로. */
    private func alert(_ kind: ChatRules.Alert) {
        // 이어 받은 내 턴(watchedOwn)은 내 턴처럼 알린다 (2026-12-05)
        guard !watching || watchedOwn else { return }
        let waiting = kind == .approval || kind == .question
        if !waiting {
            guard !alertedEnd else { return }
            alertedEnd = true
        }
        let body = ChatRules.alertBody(conversationTitle, kind)
        if let alertSender { return alertSender(kind, body) }
        guard Self.isAppBundle, let app = NSApp, !app.isActive else { return }
        if waiting { app.dockTile.badgeLabel = "!" }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = "xita"
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// 지금 대화 제목 (첫 줄, 없으면 "새 대화") — 머리줄과 알림이 쓴다
    public var conversationTitle: String {
        guard let id = sessionID else { return "대화" }
        let t = sessions.first { $0.id == id }?.title ?? ""
        let first = t.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? t
        return first.isEmpty ? "새 대화" : first
    }

    private func append(_ kind: ChatItem.Kind, _ delta: String) {
        if let last = items.indices.last, items[last].kind == kind {
            items[last].text += delta
        } else {
            var it = ChatItem(kind, delta)
            if kind == .user || kind == .assistant { it.at = Date() }
            items.append(it)
        }
    }

    /* 다른 화면이 보낸 턴 지켜보기 (새)
     * 변경 전 정책: 채팅은 자기가 보낸 턴만 실시간으로 그렸다. 같은 세션을 xita cli·xita 웹에서 돌리면 이 화면은 대화를 다시 열 때까지 그대로였다.
     * 변경 후 정책: 대화를 열면 `/v1/sessions/{id}/events` 를 구독한다. 다른 화면의 턴이 시작되면 그 사용자 말과 응답을 실시간으로 그리고,
     *   응답 중 표시·멈춤·steer·queue 를 내 턴처럼 쓴다. 턴이 끝나면 `/view` 로 대화를 다시 읽어 맞추고, 쌓인 queue 를 보낸다.
     *   내 턴(`origin` 이 같음)은 거른다. 끊기면 2초 뒤 다시 붙는다.
     * 변경 이유: xita cli 로 하는 대화가 xita 데스크탑 채팅에 실시간으로 안 보였다 (소유자 2026-11-03).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅. 다른 화면이 없으면 전과 같다. */
    /* 연결 끊김 표시·다시 붙기 (변경, 2026-11-14)
     * 변경 전 정책: 지켜보기 스트림이 끊기면 조용히 2초마다 다시 붙었다. 데몬이 죽어도 화면에 아무 표시가 없었다.
     * 변경 후 정책: 끊기면 데몬 상태(/health)를 본다. 살아 있으면 2초 뒤 다시 붙는다(전과 같다). 응답이 없으면 disconnected 를
     *   올리고(채팅 위 작은 표시, 보내기 막음) 1→2→4…최대 30초 간격으로 다시 보다가 살아나면 내리고 다시 붙는다.
     * 변경 이유: 연결 끊김 상태를 알리고 입력을 잃지 않게 (소유자 2026-11-14).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 지켜보기 연결. 이벤트 처리는 그대로. */
    /* 다시 붙으면 대화 맞추기 (변경, 2026-12-05)
     * 변경 전 정책: 지켜보기가 끊겼다 다시 붙어도 대화를 다시 읽지 않았다. 끊긴 동안 끝난 턴의 나머지가 비어 있거나, 끝을 놓친
     *   지켜보던 턴은 응답 중으로 남았다.
     * 변경 후 정책: 다시 붙을 때마다(그리고 adopt·join 이 새로 붙일 때) 붙고 0.5초 뒤 reload 로 데몬 상태를 본다 — 도는 턴이
     *   있으면 그대로 두고(지켜보기가 받아 끝에 다시 읽는다), 지켜보던 턴이 끝났으면 끝 처리를 하고, 응답 중이 아니면 /view 를
     *   다시 읽는다. 그 전에 스트림이 다시 끊기면 건너뛴다. 처음 대화를 열 때는 openSession 이 읽었으니 하지 않는다.
     * 변경 이유: 사용자 2026-12-05 데몬 재시작마다 채팅 끊김 근본 점검 (xita 웹 watch 의 reload 와 같다).
     * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 지켜보기 재연결. 붙어 있는 동안의 이벤트 처리는 그대로. */
    private func watch(_ sid: String?, resync: Bool = false) {
        watchTask?.cancel()
        watchTask = nil
        adoptOwn = false
        watchedOwn = false
        joinPending = false
        nextTurn = nil // 새로 붙으면 도는 턴의 머리를 다시 받는다
        resyncing = false
        if watching {
            watching = false
            busy = false
            approvals = []
            questions = []
        }
        guard let sid else { return }
        watchTask = Task { [weak self] in
            var reconnect = resync
            while !Task.isCancelled {
                guard let d = self?.daemon() else { return }
                let check: Task<Void, Never>? = reconnect ? Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if !Task.isCancelled { await self?.reload(sid) }
                } : nil
                reconnect = true
                do {
                    for try await e in d.watch(session: sid) {
                        guard let self, self.sessionID == sid else { return }
                        self.linkUp()
                        self.observe(e)
                    }
                } catch {}
                check?.cancel()
                if Task.isCancelled { return }
                if await d.health() {
                    self?.linkUp()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                self?.linkDown()
                var delay = 1.0
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    delay = ChatSession.nextBackoff(delay)
                    guard let again = self?.daemon() else { return }
                    if await again.health() {
                        self?.linkUp()
                        break
                    }
                }
            }
        }
    }

    /// 다시 볼 간격: 두 배씩, 최대 30초 (1→2→4…30)
    nonisolated static func nextBackoff(_ seconds: Double) -> Double {
        min(seconds * 2, 30)
    }

    private func linkUp() {
        if disconnected { disconnected = false }
    }

    private func linkDown() {
        if !disconnected { disconnected = true }
    }

    /* 다시 붙은 뒤·놓친 뒤 대화 맞추기 (새, 2026-12-05 — xita 웹 reload 와 같다, watch 주석 참고)
     * 데몬에서 턴이 도는 중이면 그대로 둔다(지켜보기가 받아 끝에 다시 읽는다). 끝을 놓친 지켜보던 턴은 끝 처리를 하고,
     * 이 화면이 응답 중이 아니면 /view 를 다시 읽는다. 데몬 상태를 못 읽으면 다음 기회(다시 붙을 때)로 미룬다. */
    private func reload(_ sid: String) async {
        guard sessionID == sid, let live = await sessionBusy(sid), sessionID == sid, !live else { return }
        if watching { return endWatched() }
        guard !busy else { return }
        if let view = await run({ try await $0.get("/v1/sessions/\(sid)/view", as: SessionView.self) }),
           sessionID == sid, !busy {
            apply(view, transcript: true)
            resyncing = false
        }
        await refreshSessions()
    }

    /* 테스트에서 SSE 이벤트를 직접 흘려 넣을 수 있게 internal (2026-11-16 — watch/turn 서버 시각 테스트) */
    /* 내 턴 거르기·놓침 신호 (변경, 2026-12-05)
     * 변경 전 정책: 같은 origin(이 화면이 보낸 턴) 이벤트는 늘 걸렀다. watch/lagged(놓친 이벤트가 있음)는 무시했다.
     * 변경 후 정책: 내 턴 스트림이 끊겨 이어 받는 중(adoptOwn)이면 같은 origin 도 받는다 — 재시작 복구 턴도 원래 origin 을 싣는다.
     *   다른 턴에 붙는 중(joinPending)이면 다시 온 watch/turn 의 사용자 말을 그린다. watch/lagged 를 받으면 '다시 맞추는 중'
     *   (resyncing)으로 두고, 응답 중이 아니면 바로, 응답 중이면 턴이 끝날 때 /view 로 다시 읽는다.
     * 변경 이유: 사용자 2026-12-05 데몬 재시작마다 채팅 끊김 근본 점검 (xita 웹 observe 의 adoptOwn 과 같다).
     * 영향 범위: 지켜보기 이벤트 처리. 내 턴 스트림이 살아 있을 때 같은 origin 을 거르는 것은 그대로. */
    func observe(_ e: SSE.Event) {
        let v = (try? JSONSerialization.jsonObject(with: Data(e.data.utf8))) as? [String: Any] ?? [:]
        if e.name == "watch/lagged" {
            resyncing = true
            if !busy, let sid = sessionID { Task { await reload(sid) } }
            return
        }
        // 데몬 대기열 상태 (2026-12-21) — 쌓인 말과 멈춤 여부를 거울에 넣는다
        if e.name == "queue" { setQueue(v); return }
        if let o = v["origin"] as? String, o == origin, !adoptOwn { return }
        switch e.name {
        case "watch/turn":
            /* 다시 붙은 턴의 시계는 서버 시작 시각부터 (변경, 2026-11-16)
             * 변경 전 정책: watch/turn 을 받은 지금(beginTurnClock() 의 Date())부터 "작업 중" 경과를 셌다. 앱을 다시 띄우거나
             *   다른 화면이 돌리는 턴에 늦게 붙으면 경과가 0부터 다시 시작해, 턴을 시작한 화면과 표시가 어긋났다.
             * 변경 후 정책: 이벤트가 주는 서버 시작 시각 t(epoch ms)로 시계를 맞춘다. 옛 데몬은 t 가 없으니 종전대로 지금부터.
             * 변경 이유: 작업 중 새로고침한 웹과 앱의 작업 중 시간이 다르게 표시됐다 (소유자 2026-11-16).
             * 영향 범위: 지켜보는 턴의 경과 표시 기준만. 내가 보낸 턴은 종전대로 보낸 지금부터. */
            if joinPending {
                // join 이 응답 중 표시를 먼저 켰다 — 붙은 턴의 사용자 말·시계만 그린다
                joinPending = false
            } else {
                guard !watching else { return }
                if busy { nextTurn = [e]; return }
                watching = true
                watchedOwn = (v["origin"] as? String) == origin
                busy = true
                lastReason = ""
                pendingTurn = nil
                turn = TurnMetrics()
            }
            let input = v["input"] as? String ?? ""
            let n = v["images"] as? Int ?? 0
            let shown = n == 0 ? input : "\(input)\n[그림 \(n)장]"
            /* 이미 그린 이 턴의 사용자 말 (변경, 2026-12-19)
             * 변경 전 정책: 마지막 줄이 같은 사용자 말이 아니면 사용자 말을 붙였다.
             * 변경 후 정책: 턴 도중 열면 데몬이 그 턴의 지금까지 기록(사용자 말·답·도구)을 준다 — 기록에서 온 사용자 줄 중
             *   이 턴 시작(t) 이후 시각인 것이 있으면 붙이지 않는다. 옛 데몬(t 없음)·기록에 없을 때는 전과 같다.
             * 변경 이유: 긴 작업 도중 다시 열면 이전 대화가 안 보이던 것을 고치면서(데몬 view_now), 사용자 말이 끝에 한 번 더 붙지 않게.
             * 영향 범위: 지켜보기로 붙은 턴의 사용자 말 표시 하나. xita 웹 observe 와 같다. */
            let serverStart = (v["t"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            let drawn = serverStart.map { t in items.contains { $0.kind == .user && $0.logged && ($0.at ?? .distantPast) >= t } } ?? false
            if !drawn, items.last?.kind != .user || items.last?.text != shown { items.append(ChatItem(.user, shown)) }
            let start = serverStart ?? Date()
            beginTurnClock(start)
            return
        default:
            break
        }
        guard watching else { nextTurn?.append(e); return }
        if e.name == "steered", let t = v["text"] as? String, !steering.contains(t) {
            items.append(ChatItem(.user, t))
            beginTurnClock()
        }
        handle(e)
        guard e.name == "summary" || e.name == "error" else { return }
        endWatched()
    }

    /// 앞 턴을 정리하는 동안 모아 둔 다음 턴을 그린다 (nextTurn 주석)
    private func playNext() {
        let held = nextTurn ?? []
        nextTurn = nil
        for e in held { observe(e) }
    }

    /// 지켜보던(또는 이어 받은) 턴이 끝났다: 응답 중 표시를 풀고 /view 로 대화를 다시 맞춘 뒤 대기열·제안을 이어간다
    private func endWatched() {
        closeTurn()
        watching = false
        watchedOwn = false
        joinPending = false
        busy = false
        approvals = []
        questions = []
        Task {
            // 읽는 사이 대기열의 다음 턴이 시작했으면 대화는 그대로 둔다 — 실시간으로 그리는 줄을 지우지 않게 (끝나면 다시 맞춘다)
            if let sid = sessionID,
               let view = await run({ try await $0.get("/v1/sessions/\(sid)/view", as: SessionView.self) }), !busy {
                apply(view, transcript: true)
                resyncing = false
            }
            await refreshSessions()
            await onTurnEnd?()
            await afterTurn()
            // 다른 화면이 보낸 턴이 끝나도 다음 말 제안을 물어 온다
            await refreshSuggestion()
        }
    }

    /* 채팅 안 소유자 승인 (새)
     * 변경 전 정책: 에이전트가 남긴 출시·배포 승인 요청은 xita 데스크탑 '승인' 화면에서만 보였다. 채팅에는 없었다.
     * 변경 후 정책: 제품 채팅이 떠 있는 동안 4초마다 `/v1/approvals` 를 읽어 이 제품의 기다리는 요청을 입력창 위에 보이고,
     *   거절·승인하고 실행을 바로 누른다 (승인 화면과 같은 API). 승인된 배포는 실행 중 줄과 마지막 배포 로그를 보이고,
     *   끝나면 대화에 결과 한 줄을 남긴다. xita 웹 채팅과 같다.
     * 변경 이유: 데스크탑 채팅에 승인이 안 보였다 (소유자 2026-11-03).
     * 영향 범위: 제품 화면 채팅 (`product` 가 있을 때). 화면이 사라지면 읽지 않는다. */
    public func followOwner() async {
        guard let product else { return }
        while !Task.isCancelled {
            await refreshOwner(product)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
        }
    }

    private func refreshOwner(_ product: String) async {
        guard let d = daemon(), let list = try? await d.get("/v1/approvals", as: OwnerList.self) else { return }
        let mine = { (a: OwnerRequest) in a.product == product }
        ownerPending = list.pending.filter(mine)
        var running: [(request: OwnerRequest, last: String)] = []
        for a in list.recent.filter(mine) {
            if a.status == "running" {
                var last = "시작하는 중…"
                if let job = a.job, let j = try? await d.get("/v1/deploy/jobs/\(job)", as: JobReply.self),
                   let l = j.job?.log.last {
                    last = l
                }
                running.append((a, last))
                runningIDs.insert(a.id)
            } else if runningIDs.remove(a.id) != nil {
                let ok = a.status == "applied"
                let line = "\(ok ? "끝남" : "실패") · \(a.label)" + (a.result.map { " — \($0)" } ?? "")
                items.append(ChatItem(ok ? .notice : .error, line))
            }
        }
        ownerRunning = running
    }

    /// 소유자 승인 요청에 답한다 (승인하면 데몬이 바로 실행)
    public func decide(_ a: OwnerRequest, approve: Bool) async {
        struct Body: Encodable { let decision: String }
        struct Reply: Decodable {
            let ok: Bool?
            let message: String?
            let approval: OwnerRequest?
        }
        guard let r = await run({ try await $0.post("/v1/approvals/\(a.id)", Body(decision: approve ? "approve" : "reject"), as: Reply.self) })
        else { return }
        if r.ok == false {
            items.append(ChatItem(.error, "승인 실패: \(r.message ?? "")"))
        } else if !approve {
            items.append(ChatItem(.notice, "거절함 · \(a.label)"))
        } else if r.approval?.status == "failed" {
            items.append(ChatItem(.error, "실행 실패 · \(a.label) — \(r.approval?.result ?? "")"))
        } else {
            items.append(ChatItem(.notice, "승인함 · \(a.label)"))
        }
        if let product { await refreshOwner(product) }
        await onTurnEnd?()
    }

    public func cancel() {
        guard let sid = sessionID else { return }
        Task { _ = await run { try await $0.post("/v1/sessions/\(sid)/cancel", as: [String: Bool].self) } }
    }

    /// 슬래시 명령. 선택지가 오면 시트로 띄우고, 고르면 `"{command} {value}"` 를 다시 보낸다.
    public func command(_ line: String) async {
        struct Req: Encodable { let line: String }
        guard let sid = sessionID,
              let res = await run({ try await $0.post("/v1/sessions/\(sid)/command", Req(line: line), as: CommandResponse.self) })
        else { return }
        if res.result.session_changed, let new = res.result.session {
            sessionID = new
            apply(res.view, transcript: true)
            await refreshSessions()
        } else {
            apply(res.view, transcript: false)
        }
        if let p = res.result.pick {
            pick = p
        } else if !res.result.lines.isEmpty {
            items.append(ChatItem(.notice, res.result.lines.joined(separator: "\n")))
        }
        if let fill = res.result.fill { draft = fill }
        // 사용자 정의 명령·`/go`·`/work`: 친 명령을 남기고 펼친 글을 보낸다
        if let text = res.result.submit, let sid = sessionID, !busy {
            items.append(ChatItem(.user, line))
            startTurn(session: sid, input: text, images: [])
        }
    }

    public func choose(_ item: PickItem, in p: Pick) {
        pick = nil
        Task { await command("\(p.command) \(item.value)") }
    }

    /// 대화에 안내 한 줄 (되돌리기 결과 등)
    public func note(_ text: String) {
        items.append(ChatItem(.notice, text))
    }

    /* 다음 말 제안 (새) — CLI(tui) 에 있던 제안을 앱·웹에도.
     * 변경 전 정책: 다음 말 제안은 xita cli 에만 있었다 (응답이 끝나면 → 로 살짝 보여 줌).
     * 변경 후 정책: 턴이 끝나고 응답 중이 아닐 때 데몬 `/v1/sessions/{id}/suggest` 에 물어 입력창 위 카드에 보인다.
     *   카드를 누르면 입력창에만 채워진다(보내지는 않고), 말을 보내거나 대기열에 넣으면 지운다. 대화를 바꾸면 잊는다.
     * 변경 이유: 마지막 응답 후 요청 메시지 제안을 웹·앱에도 (소유자 2026-11-12).
     * 영향 범위: 채팅 화면의 제안 카드. 제안을 만드는 밑단(데몬 suggest)·CLI 동작은 그대로. */
    public func refreshSuggestion() async {
        guard let sid = sessionID, !busy else { return }
        struct Reply: Decodable { let suggestion: String? }
        guard let r = await run({ try await $0.post("/v1/sessions/\(sid)/suggest", nil, as: Reply.self) }) else { return }
        suggestion = r.suggestion
    }

    /* 응답 안 명령 직접 실행 (새)
     * 변경 전 정책: 응답의 터미널 명령은 사람이 터미널로 옮겨 쳐야 했다.
     * 변경 후 정책: 답의 셸 코드블록에 "실행" 단추를 단다. 누르면 이 대화의 작업 폴더에서 `/bin/zsh -lc` 로 돌리고,
     *   출력을 대화에 안내 줄로 보여 주며, 같은 내용을 에이전트에게 보내 결과를 보고받아 응답하게 한다(클로드 방식).
     *   60초를 너기면 끊고 그때까지의 출력으로 답한다. 실행은 오직 사람이 단추를 누를 때만 — 에이전트가 마음대로 돌리지 않는다.
     * 변경 이유: 채팅 응답의 터미널 명령을 직접 실행해서 결과를 보고 응답하게 (소유자 2026-11-12).
     * 영향 범위: 응답의 셸 코드블록 실행. 도구 권한(자동/묻기) 규칙과 무관하게 사람 누름으로만 돈다. */
    public static func shell(_ cmd: String, cwd: String?) async -> (out: String, code: Int32) {
        await Task.detached { () -> (String, Int32) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", cmd]
            if let cwd, !cwd.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return ("실행하지 못했습니다 — \(error.localizedDescription)", -1) }
            // 60초 너기면 끊는다 (무한 대기 명령 방지)
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                if p.isRunning { p.terminate() }
            }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            var s = String(decoding: data, as: UTF8.self)
            if s.count > 8000 { s = String(s.prefix(8000)) + "\n… (길어서 잘랐습니다)" }
            if p.terminationStatus != 0, p.terminationReason == .uncaughtSignal { s += "\n(60초를 너겨 끊었습니다)" }
            return (s, p.terminationStatus)
        }.value
    }

    /// 응답의 셸 명령을 돌리고 결과를 대화에 보이며 에이전트에게 보낸다
    public func runCommandAndReport(_ cmd: String) async {
        let dir = cwd ?? (status.cwd.isEmpty ? nil : status.cwd)
        items.append(ChatItem(.notice, "실행합니다 · $ \(cmd)"))
        let (out, code) = await Self.shell(cmd, cwd: dir)
        let shown = out.isEmpty ? "(출력 없음)" : out
        items.append(ChatItem(.notice, "$ \(cmd)\n\(shown)" + (code == 0 ? "" : "\n(exit \(code))")))
        send("터미널에서 다음 명령을 실행한 결과입니다:\n\n$ \(cmd)\n\(shown)\nexit \(code)")
    }

    /* 대화 전체 복사용 텍스트 (새)
     * 변경 전 정책: 마우스로 대화를 긁어 복사하는 방법뿐이었다. 마크다운 렌더링 때문에 단락 단위로만 선택돼 전체를 한 번에 복사할 수 없었다.
     * 변경 후 정책: 사용자 말은 "나: ", 답은 "xita: " 를 붙이고 도구·안내 줄은 그대로, 줄 사이를 비워 이어 붙인다.
     * 변경 이유: 대화 내역 전체를 통째로 복사할 일이 있는데 마우스 긁기로는 안 됐다 (소유자 2026-11-09).
     * 영향 범위: 복사로 만드는 텍스트뿐. 화면 표시·세션 기록은 그대로. */
    public func transcriptText() -> String {
        items.map { item -> String in
            switch item.kind {
            case .user: return "나: \(item.text)"
            case .assistant: return "xita: \(item.text)"
            case .reasoning, .tool, .notice, .error: return item.text
            }
        }.joined(separator: "\n\n")
    }

    /* 턴 단위 동작 (새, 2026-11-14)
     * 변경 전 정책: 답은 한 개씩만 복사됐고, 오류로 끝난 턴은 같은 말을 다시 쳐야 했다. 갈라치기·이름 바꾸기는 명령(/fork·/rename)을
     *   직접 쳐야 했다.
     * 변경 후 정책: 턴 복사 = 그 답이 든 턴(내 말 다음 ~ 다음 내 말 전)의 답 글들을 빈 줄로 잇는다. 다시 시도 = 마지막 턴이 오류로
     *   끝났으면 그 턴의 내 말(그림 꼬리 뗌)을 첨부 없이 다시 보낸다(명령이면 명령으로). 갈라치기·이름 바꾸기는 /fork · /rename <제목>
     *   을 명령 API 로 보낸다 — 새 세션이 열리는 처리는 명령을 친 것과 같다(command). 응답 중이거나 연결이 끊겼으면 하지 않는다.
     * 변경 이유: 턴 단위 복사·다시 시도·대화 갈라치기·이름 바꾸기를 UI에서 바로 쓸 수 있게 (소유자 2026-11-14).
     * 영향 범위: 답 줄 단추·오류 카드 단추·머리줄 대화 메뉴. 세션 기록 형식은 그대로. */
    public func turnAnswers(of id: UUID) -> String {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return "" }
        let start = items[..<i].lastIndex { $0.kind == .user }.map { $0 + 1 } ?? 0
        let end = items[(i + 1)...].firstIndex { $0.kind == .user } ?? items.count
        return items[start..<end].filter { $0.kind == .assistant }.map(\.text).joined(separator: "\n\n")
    }

    public func retryLast() {
        guard !busy, !disconnected, let sid = sessionID, items.last?.kind == .error,
              let u = items.lastIndex(where: { $0.kind == .user }) else { return }
        let text = ChatRules.stripImageTail(items[u].text)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        suggestion = nil
        if text.hasPrefix("/") || text.hasPrefix("!") {
            Task { await command(text) }
            return
        }
        items.append(ChatItem(.user, text))
        startTurn(session: sid, input: text, images: [])
    }

    public func fork() {
        guard !busy, !disconnected else { return }
        Task { await command("/fork") }
    }

    public func rename(_ title: String) async {
        let t = title.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !busy, !disconnected else { return }
        await command("/rename \(t)")
        await refreshSessions()
    }

    /// 고른 글을 입력창 끝에 "> " 인용으로 붙여 달라고 한다 (화면이 inputAppend 를 가져간다)
    public func quote(_ text: String) {
        inputAppend = text
    }

    /* 입력 초안 보존 (새, 2026-11-14)
     * 변경 전 정책: 입력창 글은 화면 상태라 대화를 바꾸거나 앱을 다시 켜면 사라졌다.
     * 변경 후 정책: 세션마다 UserDefaults(xita.chat.draft.<세션 id>)에 두고, 대화를 열면 되살린다. 비우면(보내면) 지운다.
     * 변경 이유: 대화를 전환하거나 앱을 다시 켜도 작성 중인 입력 초안을 잃지 않게 (소유자 2026-11-14).
     * 영향 범위: 입력창 글만. 붙여넣기 토큰의 원문은 두지 않는다(토큰 글자만 남는다). */
    public static func draftKey(_ session: String) -> String { "xita.chat.draft.\(session)" }

    public func saveDraft(_ text: String) {
        guard let id = sessionID else { return }
        let key = Self.draftKey(id)
        if text.isEmpty {
            if defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
        } else if defaults.string(forKey: key) != text {
            defaults.set(text, forKey: key)
        }
    }

    public func loadDraft() -> String {
        guard let id = sessionID else { return "" }
        return defaults.string(forKey: Self.draftKey(id)) ?? ""
    }
}
