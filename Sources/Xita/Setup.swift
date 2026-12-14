import Foundation
import ServiceManagement
import XitaAgent

/*
 * 변경 전 정책: 앱은 xitad 에 붙기만 했다. xita·xitad 는 brew cask(core 릴리스)나 install-macos.sh 로 따로 깔고,
 *   데몬은 `xitad install`(또는 연결 화면 버튼)로 등록했다.
 * 변경 후 정책: 앱에 xita·xitad 가 들어 있다 (Contents/Helpers). 앱을 열 때마다
 *   1) Helpers 의 격리 표시를 지우고
 *   2) xita·xitad 가 PATH 폴더(/opt/homebrew/bin, /usr/local/bin, ~/.local/bin)에 없으면 링크를 만들고
 *      (다른 Xita.app 을 가리키는 옛 링크는 이 앱으로 바꾸고, 사람이 깐 파일·다른 링크는 건드리지 않는다)
 *   3) 데몬 LaunchAgent 가 없거나, 이 앱의 xitad 인데 응답이 없거나 버전이 다르거나, 사라진·다른 Xita.app 의 xitad 를
 *      가리키면 이 앱의 `xitad install` 로 등록·재시작했다. 앱 밖 xitad(소스 빌드)를 가리키면 그대로 뒀다.
 * 변경 후 정책: 1)·2) 는 같고, 3) 은 앱 번들 안 plist(Contents/Library/LaunchAgents)로 SMAppService 에 등록한다 (`DaemonService`).
 *   예전 방식 plist 가 남아 있으면 한 번 옮기고, 등록이 없으면 등록하고, 꺼 둔 것은 건드리지 않고,
 *   응답이 없거나 버전이 다르면 끊고 다시 등록한다 (판정은 `decide`). 턴이 도는 중이면 미룬다.
 *   번들에 plist 가 없는 옛 구성은 예전 `xitad install` 길을 쓴다.
 * 변경 이유: 앱 하나만 설치하면 CLI·데몬까지 쓰게 (헬퍼 바이너리를 앱 번들에 넣는다). SMAppService 로 옮긴 것은
 *   macOS 권한(전체 디스크 접근 등)의 주체를 데몬이 아니라 Xita 앱 하나로 만들려고 (소유자 2026-11-26).
 * 영향 범위: PATH 폴더의 xita·xitad 링크, 데몬 등록 (번들 plist 를 SMAppService 에, 또는 ~/Library/LaunchAgents/app.xita.xitad.plist 와 그 job).
 */
enum Setup {
    static let label = "app.xita.xitad"

    /// 앱 안 Helpers (swift run 처럼 앱 밖에서 돌면 nil)
    static func helpers(bundle: URL = Bundle.main.bundleURL) -> URL? {
        let dir = bundle.appendingPathComponent("Contents/Helpers")
        return FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("xitad").path) ? dir : nil
    }

    /// 앱에 든 core 릴리스 버전 (release.sh 가 넣는다. 로컬 빌드는 nil)
    static var bundledRelease: String? {
        Bundle.main.object(forInfoDictionaryKey: "XitaCoreRelease") as? String
    }

    static func home() -> URL { FileManager.default.homeDirectoryForCurrentUser }

    static var linkDirs: [URL] {
        ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) }
            + [home().appendingPathComponent(".local/bin")]
    }

    // MARK: CLI 링크

    enum LinkAction: Equatable {
        case keep
        /// 이 경로에 새로 링크 (없는 폴더면 만든다)
        case link(URL)
        /// 다른 Xita.app 을 가리키는 링크를 이 앱으로
        case relink(URL)
    }

    /// `dirs` 를 앞에서부터 본다. 이미 있으면 그대로 두거나(사람이 깐 것·이 앱) 옛 앱 링크만 바꾼다. 없으면 쓸 수 있는 첫 폴더에.
    static func linkAction(name: String, target: URL, dirs: [URL], fm: FileManager = .default) -> LinkAction {
        let resolvedTarget = target.resolvingSymlinksInPath().path
        for dir in dirs {
            let path = dir.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: path.path) else { continue }
            guard attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                  let dest = try? fm.destinationOfSymbolicLink(atPath: path.path)
            else { return .keep }
            let abs = URL(fileURLWithPath: dest, relativeTo: dir).standardizedFileURL
            if abs.resolvingSymlinksInPath().path == resolvedTarget { return .keep }
            let isApp = abs.path.contains(".app/Contents/Helpers/")
            return isApp ? .relink(path) : .keep
        }
        for dir in dirs.dropLast() where fm.isWritableFile(atPath: dir.path) {
            return .link(dir.appendingPathComponent(name))
        }
        guard let last = dirs.last else { return .keep }
        return .link(last.appendingPathComponent(name))
    }

    static func linkCLI(helpers: URL) -> [String] {
        let fm = FileManager.default
        var log: [String] = []
        for name in ["xita", "xitad"] {
            let target = helpers.appendingPathComponent(name)
            switch linkAction(name: name, target: target, dirs: linkDirs) {
            case .keep:
                continue
            case let .link(path), let .relink(path):
                do {
                    try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: path)
                    try fm.createSymbolicLink(at: path, withDestinationURL: target)
                    log.append("link \(path.path) -> \(target.path)")
                } catch {
                    log.append("link \(path.path) failed: \(error.localizedDescription)")
                }
            }
        }
        return log
    }

    // MARK: 데몬

    struct Health: Decodable {
        let ok: Bool
        let release: String?
        /// 데몬 프로세스에 macOS 전체 디스크 접근 권한이 있는지 (옛 데몬은 보내지 않는다 → nil)
        let full_disk_access: Bool?
    }

    /// 지금 LaunchAgent 가 띄우는 실행 파일
    static func plistProgram(home: URL = home()) -> String? {
        let url = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
        guard let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (dict["ProgramArguments"] as? [String])?.first ?? dict["Program"] as? String
    }

    // MARK: 데몬 — 앱 번들이 등록 (SMAppService)

    /// 번들 안 등록용 plist (Xita.app/Contents/Library/LaunchAgents/)
    static let agentPlist = "\(label).plist"

    /// 등록 상태
    enum ServiceState: Equatable {
        /// 등록 안 됨
        case off
        case enabled
        /// 사람이 시스템 설정에서 꺼 두었다 — 앱이 다시 켜지 않는다
        case needsApproval
        /// 번들에 등록용 plist 가 없다 (옛 구성)
        case notFound
    }

    /// 앱 시작 때 데몬 등록으로 할 일 (`decide`)
    enum DaemonAction: Equatable {
        /// 그대로
        case keep
        case register
        /// 끊고 다시 등록 — 실행 파일이 바뀌었다 (앱 업데이트 뒤. 실행 파일이 바뀌면 재등록해야 띄워진다)
        case reregister
        /// 예전 방식 plist 를 거둬 와 이 앱의 등록으로 바꾼다
        case migrate
        /// 예전 방식 등록은 그대로 두고 데몬만 다시 띄운다 — 앱이 열릴 때 버전이 달라진 경우 (`atLaunch`)
        case restartLegacy
        /// 시스템 설정에서 사람이 허용해야 한다
        case needsApproval
    }

    /// 예전 방식 plist (~/Library/LaunchAgents) 가 무엇을 띄우는지
    enum LegacyAgent: Equatable {
        case none
        /// 이 앱·다른 Xita.app 의 xitad, 지워진 경로 → 이 앱의 등록으로 옮긴다
        case app
        /// 앱 밖 xitad (소스 빌드) → 그대로 둔다
        case foreign
    }

    /// 등록기 (실제는 SMAppService, 테스트는 가짜)
    protocol DaemonService: AnyObject {
        var status: SMAppService.Status { get }
        func register() throws
        func unregister() throws
    }

    /// 번들에 등록용 plist 가 있을 때만 (swift run 처럼 번들 밖이거나 옛 구성이면 nil → 예전 길).
    /// 데몬은 로그인한 사람 세션에서 도는 LaunchAgent 라 `agent(plistName:)` 다 (`daemon(plistName:)` 은 root 용 LaunchDaemon).
    /* plist 위치 수정 (2026-12-03)
     * 변경 전 정책: Bundle 리소스 조회(Resources/Library/LaunchAgents)로 plist 를 찾았다. 실제 plist 는 Contents/Library/LaunchAgents
     *   (SMAppService 가 보는 자리)에 있어 늘 nil → SMAppService 등록이 한 번도 동작하지 않고 옛 `xitad install` 길로 빠졌다.
     * 변경 후 정책: Contents/Library/LaunchAgents 의 plist 파일을 직접 확인한다(리소스 조회도 폴백으로 유지).
     * 변경 이유: brew 번들 교체 뒤 데몬 등록이 풀렸는데 service() 가 nil 이라 앱이 재등록을 못 해 웹이 죽었다 (소유자 2026-12-03).
     * 영향 범위: 번들 plist 가 있는 앱의 데몬 등록 경로만. plist 없는 옛 구성은 전처럼 예전 길. */
    static func service(bundle: URL = Bundle.main.bundleURL) -> DaemonService? {
        let plist = bundle.appendingPathComponent("Contents/Library/LaunchAgents/\(agentPlist)")
        let inResources = Bundle(url: bundle)?.url(forResource: label, withExtension: "plist", subdirectory: "Library/LaunchAgents") != nil
        guard FileManager.default.fileExists(atPath: plist.path) || inResources else { return nil }
        return SMAppService.agent(plistName: agentPlist)
    }

    static func state(_ status: SMAppService.Status) -> ServiceState {
        switch status {
        case .enabled: return .enabled
        case .requiresApproval: return .needsApproval
        case .notFound: return .notFound
        default: return .off
        }
    }

    static func legacyPlistURL(home: URL = home()) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(agentPlist)")
    }

    static func legacyKind(fileExists: Bool, program: String?, bundled: String, fm: FileManager = .default) -> LegacyAgent {
        guard fileExists else { return .none }
        // 깨진 plist·지워진 경로도 이 앱의 등록으로 바꾼다
        guard let program, fm.isExecutableFile(atPath: program) else { return .app }
        return program == bundled || program.contains(".app/Contents/Helpers/") ? .app : .foreign
    }

    /// 등록돼 있는 데몬을 바꿔야 하나: 응답이 없거나, 앱에 든 것과 버전이 다르다 (앱 업데이트 뒤)
    static func isStale(health: Health?, bundledRelease: String?) -> Bool {
        guard let health, health.ok else { return true }
        if let want = bundledRelease { return health.release != want }
        return false
    }

    /* 마이그레이션·재등록 판정 (새, 2026-11-26)
     * 변경 전 정책: plist 파일과 health 만으로 `xitad install` 여부를 정했다 (앱 밖 xitad 는 그대로).
     * 변경 후 정책: 예전 plist 의 종류·SMAppService 등록 상태·데몬 상태(오래됐나) 셋으로 정한다.
     *   예전 plist 없음 + 등록 없음 → 등록. 등록됨 + 응답 없음·버전 다름 → 끊고 다시 등록.
     *   예전 plist 가 앱 계열 xitad 를 가리키면 → 옮긴다. 앱 밖 xitad 나 꺼 둔 등록·없는 plist → 그대로.
     * 변경 이유: 데몬을 앱 번들 plist 로 등록하게 바꿨다 — 권한의 주체를 Xita 앱 하나로 (소유자 2026-11-26).
     * 영향 범위: 앱 시작 때와 연결 화면 버튼의 데몬 등록 판단만. 실행(smAppService·launchctl)은 `prepare(_:bundled:)` 가 한다.
     */
    static func decide(legacy: LegacyAgent, state: ServiceState, stale: Bool) -> DaemonAction {
        if legacy == .foreign { return .keep }
        if state == .needsApproval { return .needsApproval }
        if legacy == .app { return .migrate }
        if state == .enabled { return stale ? .reregister : .keep }
        // .off(미등록)·.notFound: service() 가 번들 plist 존재를 확인한 뒤라 .notFound 는 "아직 등록 안 됨"이다 → 등록한다.
        // (예전엔 .notFound 를 "plist 없음"으로 보고 keep 해, 번들 교체 뒤 등록이 풀려도 앱이 다시 등록하지 못했다 — 2026-12-03)
        return .register
    }

    /* 앱이 열릴 때는 옛 등록을 옮기지 않는다 (변경, 2026-11-26)
     * 변경 전 정책: 앱이 열릴 때 옛 방식 plist 가 이 앱의 xitad 를 가리키면 바로 새 방식으로 옮겼다.
     * 변경 후 정책: 앱이 열릴 때는 옛 등록 그대로 둔다. 데몬 버전이 앱과 다르면(앱 업데이트 뒤) 옛 job 만 다시 띄운다.
     *   옮기기는 연결 화면의 단추(`force`)로만 한다.
     * 변경 이유: 소유자 2026-11-26 "자동전환하지마" — 이 기기는 전체 디스크 접근 권한이 이미 데몬에 붙어 있고, 새 방식의 실제 등록은
     *   아직 검증하지 않았다. 전환 순간 데몬이 한 번 내려가는 것도 피한다.
     * 영향 범위: 앱이 열릴 때의 판단만. 연결 화면 단추와 `decide` 가 돌려주는 "필요한 작업"은 그대로다. */
    static func atLaunch(_ action: DaemonAction, force: Bool, stale: Bool) -> DaemonAction {
        guard action == .migrate, !force else { return action }
        return stale ? .restartLegacy : .keep
    }

    /* 앱이 데몬을 등록·갱신한다 (새, 2026-11-26)
     * 변경 전 정책: 앱 시작 때 `xitad install` 이 plist 를 쓰고 job 을 내렸다가 다시 올렸다 (busy_turns 가 0 일 때만).
     * 변경 후 정책: 앱 번들 plist 로 SMAppService 에 등록한다. 순서는
     *   옮기기: 예전 plist 를 `$XITA_HOME/backup/` 에 복사 → 예전 job 내리기(끝날 때까지 대기) → plist 지우기 → 등록.
     *     등록이 실패하면 백업을 제자리에 돌리고 예전 job 을 다시 올린다.
     *   다시 등록: unregister → 도는 데몬이 응답을 멈출 때까지 기다리기 → register (끊고 다시 띄운다).
     *   등록만: register (바로 띄워진다).
     *   앱이 열릴 때는 옛 등록을 옮기지 않는다 — 그대로 두고, 데몬 버전이 앱과 다르면 옛 job 만 다시 띄운다 (`atLaunch`).
     *   턴이 도는 중이면(busy_turns > 0) 미룬다. 연결 화면 버튼(`force`)은 예전 `xitad install` 처럼 바로 한다(옮기기도 여기서만).
     * 변경 이유: macOS 권한의 주체를 Xita 앱 하나로 — SMAppService 가 등록한 LaunchAgent 는 책임 프로세스가 앱이다 (소유자 2026-11-26).
     * 영향 범위: 번들에 등록용 plist 가 있는 Xita.app 의 데몬 등록. 예전 plist 가 앱 밖 xitad 를 가리키면 건드리지 않는다.
     */
    static func prepare(_ svc: DaemonService, bundled: String, force: Bool = false) async -> [String] {
        var log: [String] = []
        let fm = FileManager.default
        let file = legacyPlistURL()
        let legacy = legacyKind(fileExists: fm.fileExists(atPath: file.path), program: plistProgram(), bundled: bundled)
        let h = await healthWithRetry()
        let state = svc.status.state
        let stale = isStale(health: h, bundledRelease: bundledRelease)
        var action = decide(legacy: legacy, state: state, stale: stale)
        action = atLaunch(action, force: force, stale: stale)
        log.append("daemon service=\(state) legacy=\(legacy) stale=\(stale) -> \(action)")
        switch action {
        case .keep:
            log.append("daemon ok: release=\(h?.release ?? "-") full_disk_access=\(h?.full_disk_access.map(String.init) ?? "-")")
            return log
        case .needsApproval:
            log.append("daemon needs approval: System Settings > General > Login Items")
            return log
        case .register, .reregister, .migrate, .restartLegacy:
            break
        }
        // 재시작에 같이 끊기는 턴(데몬 안 턴)·질문 대기를 지키려고, 있으면 미룬다 (처리메모 8)
        if !force, await busyTurns() > 0 {
            log.append("daemon busy — \(action) 미룸 (질문·승인 대기를 지키려고)")
            return log
        }
        /* 살아 있는 옛 데몬은 끊지 않고 다시 띄운다 (새, 2026-12-04)
         * 변경 전 정책: 등록된 데몬이 앱과 버전이 다르면 unregister → 내려가기 기다림 → register 로 바꿨다.
         * 변경 후 정책: 데몬이 응답하는데 버전만 다르면(앱 업데이트 뒤) 같은 job 을 `launchctl kickstart -k` 로 다시 띄운다 —
         *   새 번들의 xitad 로 뜨고, 데몬 밖 워커 턴은 살아 새 데몬이 다시 붙는다. 응답이 없거나 연결 화면 단추(force)면 전과 같다.
         * 변경 이유: 워커 턴 때문에 재시작을 미루면 옛 번들로 도는 데몬이 전체 디스크 접근을 잃는다. kickstart 는 워커 턴이 살아남는 것을
         *   확인한 경로다 (사용자 2026-12-04).
         * 영향 범위: 앱이 열릴 때 등록된 데몬의 버전이 앱과 다른 경우만. */
        if action == .reregister, !force, h != nil {
            let (code, out) = await run("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/\(label)"])
            log.append(code == 0 ? "daemon restarted (kickstart -k, was release=\(h?.release ?? "-"))" : "daemon restart failed -> \(code): \(out)")
            if let up = await waitDaemonUp() {
                log.append("daemon up: release=\(up.release ?? "-") full_disk_access=\(up.full_disk_access.map(String.init) ?? "-")")
            } else {
                log.append("daemon did not come up")
            }
            return log
        }
        switch action {
        case .migrate:
            await migrateLegacy(svc, file: file, log: &log)
        case .restartLegacy:
            await restartLegacy(log: &log)
        case .register:
            do {
                try svc.register()
                log.append("daemon registered")
            } catch {
                log.append("daemon register failed: \(describe(error))")
            }
        case .reregister:
            do { try svc.unregister() } catch { log.append("daemon unregister: \(describe(error))") }
            // 등록 해제는 프로세스가 끝나기를 기다리지 않는다 — 포트가 비기를 기다렸다가 다시 등록한다
            if h != nil { _ = await waitDaemonDown() }
            do {
                try svc.register()
                log.append("daemon re-registered (was release=\(h?.release ?? "-"))")
            } catch {
                log.append("daemon register failed: \(describe(error))")
            }
        default:
            break
        }
        if let up = await waitDaemonUp() {
            log.append("daemon up: release=\(up.release ?? "-") full_disk_access=\(up.full_disk_access.map(String.init) ?? "-")")
        } else {
            log.append("daemon did not come up")
        }
        return log
    }

    /* 예전 job 을 다시 띄운다 (새, 2026-11-26)
     * 변경 전 정책: 새 방식 전환 전에는 앱이 열릴 때 `xitad install` 이 plist 를 다시 쓰고 job 을 내렸다가 올렸다.
     * 변경 후 정책: 같은 job 을 `launchctl kickstart -k` 로 끊고 다시 띄운다 — plist 는 그대로다.
     * 변경 이유: 자동 전환을 끈 뒤에도 예전 등록으로 쓰는 사람의 데몬이 앱 업데이트를 따라오게 (소유자 2026-11-26).
     * 영향 범위: 예전 plist 가 이 앱의 xitad 를 가리키고 데몬 버전이 앱과 다를 때, 턴이 없을 때만 (`atLaunch`). */
    static func restartLegacy(log: inout [String]) async {
        let target = "gui/\(getuid())/\(label)"
        let (code, out) = await run("/bin/launchctl", ["kickstart", "-k", target])
        log.append(code == 0 ? "legacy LaunchAgent restarted (kickstart -k)" : "legacy LaunchAgent restart failed -> \(code): \(out)")
    }

    /// 예전 방식 plist 를 거둬 와 앱의 등록으로 바꾼다. 실패하면 원래대로 돌린다.
    static func migrateLegacy(_ svc: DaemonService, file: URL, log: inout [String]) async {
        let fm = FileManager.default
        var backup: URL?
        if fm.fileExists(atPath: file.path) {
            let b = Daemon.home().appendingPathComponent("backup/\(agentPlist)")
            do {
                try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: b)
                try fm.copyItem(at: file, to: b)
                backup = b
            } catch {
                // 백업 없이는 지우지 않는다
                log.append("legacy LaunchAgent backup failed — left as is: \(error.localizedDescription)")
                return
            }
        }
        await unloadLegacy(log: &log)
        try? fm.removeItem(at: file)
        // 이미 등록돼 있으면(같은 Label 이 양쪽에) 끊고 다시 한다 — 이미 해제된 상태의 오류는 무시한다
        try? svc.unregister()
        do {
            try svc.register()
            log.append("legacy LaunchAgent moved to the app's registration (backup: \(backup?.path ?? "-"))")
        } catch {
            log.append("daemon register failed: \(describe(error)) — restoring the legacy LaunchAgent")
            if let backup, !fm.fileExists(atPath: file.path) {
                try? fm.copyItem(at: backup, to: file)
            }
            await bootstrapLegacy(file, log: &log)
        }
    }

    /// 예전 job (gui/<uid>/app.xita.xitad) 을 내리고 다 내려갈 때까지 기다린다 (내려가기 전에 등록하면 포트가 아직 쓰인다)
    static func unloadLegacy(log: inout [String]) async {
        let target = "gui/\(getuid())/\(label)"
        guard await run("/bin/launchctl", ["print", target]).0 == 0 else { return }
        let (code, out) = await run("/bin/launchctl", ["bootout", target])
        for _ in 0..<20 {
            if await run("/bin/launchctl", ["print", target]).0 != 0 { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
        log.append("legacy LaunchAgent did not unload -> \(code): \(out)")
    }

    /// 등록에 실패해 예전 job 을 되살릴 때
    static func bootstrapLegacy(_ file: URL, log: inout [String]) async {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let (code, out) = await run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", file.path])
        log.append("legacy LaunchAgent restored -> \(code): \(out)")
    }

    /// 등록 해제는 프로세스가 끝나기를 기다리지 않는다 — 응답이 멈추기를 기다린다 (최대 6초)
    static func waitDaemonDown(_ base: URL = Daemon.defaultURL) async -> Bool {
        for _ in 0..<30 {
            if await health(base) == nil { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// 등록하면 바로 띄워진다. KeepAlive 의 10초 간격만큼 기다려 본다 (최대 15초)
    static func waitDaemonUp(_ base: URL = Daemon.defaultURL) async -> Health? {
        for _ in 0..<50 {
            if let h = await health(base) { return h }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return nil
    }

    static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.localizedDescription) [code \(e.code)]"
    }

    /// 등록 뒤 연결 화면에 보일 문제 (없으면 nil). 로그의 경로·오류 코드는 보이지 않고 문장으로만.
    static func installError(_ log: [String]) -> String? {
        if log.contains(where: { $0.hasPrefix("daemon needs approval") }) {
            return "데몬이 꺼져 있습니다. 시스템 설정의 일반 > 로그인 항목에서 Xita 를 켜 주세요."
        }
        if log.contains(where: { $0.hasPrefix("daemon did not come up") || $0.hasPrefix("daemon register failed") }) {
            return "데몬을 띄우지 못했습니다. 시스템 설정의 일반 > 로그인 항목에서 Xita 가 켜져 있는지 확인한 뒤 다시 시도하세요."
        }
        return nil
    }

    /// `xitad install` 을 할지 (true) 그대로 둘지
    static func needsInstall(program: String?, programExists: Bool, bundled: String,
                             health: Health?, bundledRelease: String?) -> Bool {
        guard let program else { return true }
        if program == bundled {
            guard let health, health.ok else { return true }
            if let want = bundledRelease { return health.release != want }
            return false
        }
        // 지워진 경로나 다른(옛) Xita.app 의 xitad
        return !programExists || program.contains(".app/Contents/Helpers/")
    }

    static func health(_ base: URL = Daemon.defaultURL) async -> Health? {
        var req = URLRequest(url: URL(string: "/health", relativeTo: base)!)
        // 1초는 데몬이 바쁠 때(세션 목록·턴) 모자라, 멀쩡한 데몬을 죽은 것으로 보고 다시 띄웠다 (처리메모 8)
        req.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return try? JSONDecoder().decode(Health.self, from: data)
    }

    /* 턴이 도는 중이면 데몬을 다시 띄우지 않는다 (새, 2026-11-19)
     * 변경 전 정책: 앱을 열 때 health 가 한 번 실패하거나 버전이 다르면 `xitad install` 로 데몬을 껐다 켰다.
     *   그 순간 돌던 턴과 질문·승인 대기 카드가 사라져, 앱을 다시 열어도 답하던 자리가 없어졌다.
     * 변경 후 정책: health 를 여러 번 확인하고, 그래도 재등록이 필요하면 busy_turns 가 0 일 때만 한다.
     * 변경 이유: 앱 껐다 켜면 질문·중간 작업 상태를 이어가지 못한다 (사용자 처리메모 8, 2026-11-19).
     * 영향 범위: 앱 시작 때 데몬 재등록 판단만. `xita update` 의 가드와 같은 규칙.
     *
     * 변경 전 정책 (2): 도는 턴이 하나라도 있으면(busy_turns) 미뤘다.
     * 변경 후 정책 (2): 재시작에 같이 끊기는 턴(fragile_turns — 데몬 안 턴)만 센다. 모르는 옛 데몬이면 busy_turns.
     * 변경 이유 (2): 워커 턴은 재시작을 건너 산다. 미루면 옛 번들 데몬이 전체 디스크 접근을 잃는다 (사용자 2026-12-04).
     * 영향 범위 (2): 앱 시작 때 데몬 재등록·재시작을 미룰지 판단. */
    /// 데몬을 다시 띄우면 같이 끊기는 턴 수 (못 물으면 0 — 데몬이 없는 것과 같다)
    static func busyTurns(_ base: URL = Daemon.defaultURL) async -> Int {
        guard let token = Daemon.readToken() else { return 0 }
        var req = URLRequest(url: URL(string: "/v1/status", relativeTo: base)!)
        req.timeoutInterval = 3
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return 0 }
        return restartBlockers(obj)
    }

    /// `/v1/status` 에서 재시작에 같이 끊기는 턴 수 (fragile_turns, 없으면 busy_turns)
    static func restartBlockers(_ status: [String: Any]) -> Int {
        (status["fragile_turns"] as? Int) ?? (status["busy_turns"] as? Int) ?? 0
    }

    /// health 를 여러 번 확인한다 (한 번 늦었다고 죽은 것이 아니다)
    static func healthWithRetry(_ base: URL = Daemon.defaultURL, tries: Int = 3) async -> Health? {
        for i in 0..<max(1, tries) {
            if let h = await health(base) { return h }
            if i + 1 < tries { try? await Task.sleep(for: .milliseconds(700)) }
        }
        return nil
    }

    /// 실행하고 (종료 코드, 출력)
    static func run(_ path: String, _ args: [String]) async -> (Int32, String) {
        await Task.detached { () -> (Int32, String) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do {
                try p.run()
            } catch {
                return (-1, error.localizedDescription)
            }
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }

    /// 앱을 열 때 한 번. 기록할 줄을 돌려준다.
    static func prepare() async -> [String] {
        guard let helpers = helpers() else { return ["setup: not running from Xita.app"] }
        var log: [String] = []
        _ = await run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", helpers.path])
        log += linkCLI(helpers: helpers)
        let xitad = helpers.appendingPathComponent("xitad").path
        // 번들에 등록용 plist 가 있으면 앱이 직접 등록한다 (SMAppService). 없으면 예전 `xitad install`
        if let svc = service() {
            log += await prepare(svc, bundled: xitad)
            return log
        }
        let program = plistProgram()
        let exists = program.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false
        let h = await healthWithRetry()
        guard needsInstall(program: program, programExists: exists, bundled: xitad, health: h,
                           bundledRelease: bundledRelease)
        else {
            log.append("daemon ok: \(program ?? "-") release=\(h?.release ?? "-")")
            return log
        }
        // 돌던 턴·질문 대기를 지키려고, 바쁘면 재등록을 미룬다 (처리메모 8)
        let busy = await busyTurns()
        if busy > 0 {
            log.append("daemon busy (\(busy) turns) — install 미룸 (질문·승인 대기를 지키려고)")
            return log
        }
        let (code, out) = await run(xitad, ["install"])
        log.append("xitad install (was \(program ?? "none")) -> \(code): \(out)")
        return log
    }
}

extension SMAppService.Status {
    var state: Setup.ServiceState { Setup.state(self) }
}

extension SMAppService: Setup.DaemonService {}
