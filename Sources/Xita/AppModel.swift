import Foundation
import SwiftUI
import XitaAgent

/// 화면 상태 전부. 데이터는 모두 xitad 에서 받고, 바꾸는 일은 대화(자연어·슬래시 명령)와 되돌리기로만 한다.
@MainActor
final class AppModel: ObservableObject {
    enum Section: Hashable {
        case chat
        case projects
        case activity
    }

    enum Connection: Equatable {
        case checking
        case ok
        /// 데몬이 없거나 응답하지 않음
        case down
        /// 토큰 파일이 없음 (데몬을 한 번도 띄우지 않음)
        case noToken
    }

    @Published var section: Section = .chat
    @Published var connection: Connection = .checking
    @Published var lastError: String?

    /// 대화 (에이전트 대화 창). 로직은 XitaAgent.ChatSession
    lazy var chat: ChatSession = {
        let c = ChatSession { [weak self] in self?.daemon }
        c.onTurnEnd = { [weak self] in await self?.refreshActivity() }
        return c
    }()

    // 현황
    @Published var projects: [Project] = []
    @Published var projectID: String?
    @Published var board: Board?
    @Published var activity: [Activity] = []

    @AppStorage("daemonURL") var daemonURL = Daemon.defaultURL.absoluteString

    /* `-daemonURL` 실행 인자 (새)
     * 변경 전 정책: 데몬 주소는 설정 화면의 저장값(UserDefaults)만 읽었고, 실행 인자는 무시됐다 (AGENTS.md 안내와 달랐다).
     * 변경 후 정책: `-daemonURL http://…` 를 주면 저장값보다 우선하고 저장하지 않는다. 디버그 빌드를 임시 데몬에 붙일 때 쓴다.
     * 변경 이유: 저장값을 덮쓰지 않고 임시 데몬으로 띄운 디버그 앱을 확인하게 (AGENTS.md 화면 확인 절차).
     * 영향 범위: 앱 연결 주소 선택만. 설정 화면·저장값은 그대로. */
    static let cliURL: String? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "-daemonURL"), a.indices.contains(i + 1) else { return nil }
        return a[i + 1]
    }()

    var connectURL: String { Self.cliURL ?? daemonURL }

    private var daemon: Daemon?
    /// 앱 안 xita·xitad 링크·데몬 등록은 앱을 열 때 한 번
    private var prepared = false
    /// 데몬이 죽었을 때 자동 복구(force 등록)는 한 번만 — 무한 반복 방지
    private var recovered = false

    // MARK: 연결

    func connect() async {
        connection = .checking
        if !prepared {
            prepared = true
            for line in await Setup.prepare() { Log.info(line) }
        }
        Log.info("connect \(connectURL) home=\(Daemon.home().path)")
        guard let token = Daemon.readToken() else {
            Log.info("no token file")
            connection = .noToken
            return
        }
        let d = Daemon(base: URL(string: connectURL) ?? Daemon.defaultURL, token: token)
        guard await d.health() else {
            Log.info("health check failed")
            connection = .down
            /* 데몬 자동 복구 (새, 2026-12-03)
             * 변경 전 정책: 앱 시작 때 prepare() 가 한 번 돌고, 데몬이 죽었으면 연결 화면의 '등록' 버튼을 사람이 눌러야 다시 등록됐다.
             *   brew 등으로 앱 번들이 교체돼 SMAppService 등록이 풀리면 앱이 재등록을 안 해 데몬이 계속 죽어 있었다.
             * 변경 후 정책: 데몬에 붙지 못했고 번들에 등록용 plist 가 있으면 시작 때 한 번 자동으로 force 등록(재등록)을 시도한다.
             *   사람이 꺼 둔 경우(needsApproval)는 prepare 가 건드리지 않는다. 한 번만 시도해 무한 반복을 막는다.
             * 변경 이유: brew reinstall 뒤 데몬 등록이 풀려 웹이 죽고 사람이 버튼을 눌러야 했음 (소유자 2026-12-03).
             * 영향 범위: 앱 시작 시 데몬이 죽었을 때의 자동 복구만. 정상 연결·레거시 이전(자동전환 금지)은 그대로. */
            if !recovered, Setup.service() != nil, Setup.helpers() != nil {
                recovered = true
                await installDaemon()
            }
            return
        }
        daemon = d
        connection = .ok
        Log.info("connected")
        await chat.start()
        await refreshProjects()
        await refreshActivity()
    }

    /// 바이너리 위치: 앱 안 Helpers 가 먼저, 없으면 (swift run 등) brew·install-macos.sh·직접 빌드 자리
    static func xitadPath() -> String? {
        if let h = Setup.helpers() { return h.appendingPathComponent("xitad").path }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/xitad", "/usr/local/bin/xitad", "\(home)/.local/bin/xitad"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /*
     * 변경 전 정책: 데몬 등록은 터미널에서 `xitad install`(또는 install-macos.sh)로만 했다.
     * 변경 후 정책: 앱이 데몬에 붙지 못하면 연결 화면에서 바로 등록할 수 있다. 앱 번들에 등록용 plist 가 있으면
     *   앱이 SMAppService 로 등록·재등록·옮기기를 한다 (`Setup.prepare(_:bundled:force:)`, 도는 턴이 있어도 바로).
     *   번들 밖에서 실행 중이면(xitad 만 깔린 맥) 예전처럼 `xitad install` 을 부른다.
     * 변경 이유: 앱만 여는 사람도 데몬을 등록할 수 있게. 앱 번들이 등록하면 macOS 권한의 주체가 Xita 하나가 된다 (소유자 2026-11-26).
     * 영향 범위: 연결 화면의 등록 버튼. 등록 방식은 `Setup` 참고.
     */
    func installDaemon() async {
        if let svc = Setup.service(), let bundled = Setup.helpers()?.appendingPathComponent("xitad").path {
            connection = .checking
            let log = await Setup.prepare(svc, bundled: bundled, force: true)
            for line in log { Log.info(line) }
            lastError = Setup.installError(log)
            await connect()
            return
        }
        guard let path = Self.xitadPath() else {
            lastError = "xitad 를 찾지 못했다. brew install --cask xita-app/core/xita 로 설치한다."
            return
        }
        connection = .checking
        let result = await Setup.run(path, ["install"])
        Log.info("xitad install -> \(result.0): \(result.1)")
        if result.0 != 0 {
            lastError = result.1
        }
        await connect()
    }

    private func run<T>(_ f: (Daemon) async throws -> T) async -> T? {
        guard let d = daemon else { return nil }
        do {
            return try await f(d)
        } catch {
            if !(await d.health()) { connection = .down }
            lastError = error.localizedDescription
            Log.info("error: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: 현황

    func refreshProjects() async {
        if let list = await run({ try await $0.get("/v1/projects", as: ProjectList.self) }) {
            projects = list.projects.sorted { ($0.updated_at ?? "") > ($1.updated_at ?? "") }
        }
        if let id = projectID { await loadBoard(id) }
    }

    func loadBoard(_ id: String) async {
        projectID = id
        board = await run { try await $0.get("/v1/projects/\(id)/work", as: Board.self) }
    }

    func refreshActivity() async {
        if let list = await run({ try await $0.get("/v1/events?limit=200", as: ActivityList.self) }) {
            activity = list.events
        }
    }

    /// 마지막 작업 되돌리기
    func undo() async {
        if let u = await run({ try await $0.post("/v1/undo", as: Undone.self) }) {
            lastError = nil
            chat.note("되돌림: \(u.undone)")
            await refreshProjects()
            await refreshActivity()
        }
    }
}
