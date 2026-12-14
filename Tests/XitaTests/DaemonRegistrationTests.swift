import XCTest
@testable import Xita

/// 앱 번들이 데몬을 등록하는 방식 (SMAppService) — 번들 리소스와 판정만 본다.
/// 실제 등록(SMAppService.register)·launchctl·~/Library/LaunchAgents 는 건드리지 않는다.
final class DaemonRegistrationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("xita-registration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var bundledPlist: URL? {
        Bundle.module.url(forResource: Setup.label, withExtension: "plist", subdirectory: "Library/LaunchAgents")
    }

    func testBundledAgentPlistKeepsTheOldLaunchAgentSettings() throws {
        let url = try XCTUnwrap(bundledPlist, "Xita 타입의 리소스 번들에 등록용 plist 가 들어 있어야 한다")
        XCTAssertEqual(url.lastPathComponent, "app.xita.xitad.plist", "이름이 그대로 등록 이름이 된다")
        let p = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        XCTAssertEqual(p["Label"] as? String, "app.xita.xitad")
        XCTAssertEqual(p["BundleProgram"] as? String, "Contents/Helpers/xitad", "번들 상대경로 — 앱을 옮겨도 따라간다")
        XCTAssertNil(p["Program"], "절대경로는 쓰지 않는다")
        XCTAssertEqual(p["ProgramArguments"] as? [String], ["xitad", "serve"])
        XCTAssertEqual(p["KeepAlive"] as? Bool, true)
        XCTAssertEqual(p["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(p["ThrottleInterval"] as? Int, 10)
        XCTAssertNil(p["EnablePressuredExit"])
        let env = try XCTUnwrap(p["EnvironmentVariables"] as? [String: String])
        XCTAssertEqual(env["XITA_BUNDLED_AGENT"], "1", "데몬이 로그인 셸 PATH·로그 파일을 스스로 정하는 신호")
        XCTAssertTrue(env["PATH"]?.contains("/usr/bin:/bin:/usr/sbin:/sbin") ?? false, "로그인 셸 PATH 를 못 얻어도 기본 명령은 찾는다")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("/Users/"), "정적 plist 에 사용자 경로를 두지 않는다 (앱이 옮기거나 다른 사람이 써도 같다)")
        XCTAssertFalse(text.contains(".xita/"), "홈 아래 경로도 두지 않는다")
    }

    /// 번들 빌드는 bundle.sh 가 plist 를 Contents/Library/LaunchAgents 에 복제한다 — SMAppService 가 읽는 자리다
    func testBundleScriptCopiesThePlistBeforeSigningTheApp() throws {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("scripts/bundle.sh"), encoding: .utf8)
        let copy = try XCTUnwrap(text.range(of: "$APP/Contents/Library/LaunchAgents/app.xita.xitad.plist\""))
        let sign = try XCTUnwrap(text.range(of: "codesign --force \"${SIGN[@]}\" -i app.xita.desktop"))
        XCTAssertLessThan(copy.lowerBound, sign.lowerBound, "앱 서명 전에 들어가야 앱 서명에 봉인된다")
        XCTAssertNotNil(
            text.range(of: "plutil -lint \"$APP/Contents/Library/LaunchAgents/app.xita.xitad.plist\""),
            "복제한 뒤 plist 형식을 검사한다")
    }

    func testServiceNeedsThePlistInsideTheBundle() {
        XCTAssertNil(Setup.service(bundle: root), "plist 가 없는 번들(옛 구성)은 예전 `xitad install` 길")
    }

    func testServiceFindsThePlistInLibraryLaunchAgents() {
        // SMAppService plist 는 Contents/Library/LaunchAgents 에 있다 — Resources 가 아니라 그 자리를 봐야 등록 경로가 열린다 (2026-12-03)
        let dir = root.appendingPathComponent("Contents/Library/LaunchAgents")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("app.xita.xitad.plist").path, contents: Data("{}".utf8))
        XCTAssertNotNil(Setup.service(bundle: root), "Contents/Library/LaunchAgents plist → SMAppService 등록 경로")
    }

    func testRegistrationStatusMapsToFourStates() {
        XCTAssertEqual(Setup.state(.enabled), .enabled)
        XCTAssertEqual(Setup.state(.notRegistered), .off)
        XCTAssertEqual(Setup.state(.requiresApproval), .needsApproval)
        XCTAssertEqual(Setup.state(.notFound), .notFound)
    }

    func testLegacyKindFollowsWhatTheOldPlistPointsAt() throws {
        let mine = "/Applications/Xita.app/Contents/Helpers/xitad"
        XCTAssertEqual(Setup.legacyKind(fileExists: false, program: nil, bundled: mine), .none)
        XCTAssertEqual(Setup.legacyKind(fileExists: true, program: mine, bundled: mine), .app)
        XCTAssertEqual(Setup.legacyKind(fileExists: true, program: "/Users/x/Downloads/Xita.app/Contents/Helpers/xitad", bundled: mine),
                       .app, "다른 Xita.app 의 xitad")
        XCTAssertEqual(Setup.legacyKind(fileExists: true, program: "/opt/homebrew/Caskroom/xita/latest/xitad", bundled: mine),
                       .app, "지워진 경로")
        XCTAssertEqual(Setup.legacyKind(fileExists: true, program: nil, bundled: mine), .app, "깨진 plist 도 거둔다")
        // 실행 파일이 실제로 있고 앱 밖이면 소스 빌드 — 그대로 둔다
        let foreign = root.appendingPathComponent("xitad")
        try FileManager.default.createSymbolicLink(at: foreign, withDestinationURL: URL(fileURLWithPath: "/bin/ls"))
        XCTAssertEqual(Setup.legacyKind(fileExists: true, program: foreign.path, bundled: mine), .foreign)
    }

    /// 예전 plist 있음/없음 × 등록 상태 조합 전부
    func testDecisionCoversEveryLegacyAndRegistrationCombination() {
        func decide(_ legacy: Setup.LegacyAgent, _ state: Setup.ServiceState, stale: Bool = false) -> Setup.DaemonAction {
            Setup.decide(legacy: legacy, state: state, stale: stale)
        }
        XCTAssertEqual(decide(.none, .off), .register, "처음 등록")
        XCTAssertEqual(decide(.none, .enabled), .keep, "등록돼 있고 멀쩡하면 건드리지 않는다")
        XCTAssertEqual(decide(.none, .enabled, stale: true), .reregister, "앱 업데이트 뒤 — 끊고 다시 등록")
        XCTAssertEqual(decide(.app, .off), .migrate, "예전 방식으로 설치한 사용자")
        XCTAssertEqual(decide(.app, .enabled), .migrate, "예전 plist 만 남아 있어도 거둔다")
        XCTAssertEqual(decide(.app, .enabled, stale: true), .migrate)
        XCTAssertEqual(decide(.none, .needsApproval), .needsApproval, "사람이 꺼 둔 것은 앱이 켜지 않는다")
        XCTAssertEqual(decide(.app, .needsApproval), .needsApproval)
        XCTAssertEqual(decide(.foreign, .off), .keep, "소스 빌드 데몬은 건드리지 않는다")
        XCTAssertEqual(decide(.foreign, .enabled), .keep)
        XCTAssertEqual(decide(.none, .notFound), .register, "번들 plist 는 있는데 미등록 → 등록 (2026-12-03)")
        XCTAssertEqual(decide(.app, .notFound), .migrate)
    }

    /// 앱이 열릴 때는 옛 등록을 옮기지 않는다 — 그대로 두거나(버전 같음), 데몬 버전이 다르면 옛 job 만 다시 띄운다 (소유자 2026-11-26 "자동전환하지마")
    func testLaunchingTheAppNeverMigratesALegacyAgent() {
        XCTAssertEqual(Setup.atLaunch(.migrate, force: false, stale: false), .keep)
        XCTAssertEqual(Setup.atLaunch(.migrate, force: false, stale: true), .restartLegacy, "앱 업데이트 뒤 — 옛 등록 그대로 데몬만 다시")
        XCTAssertEqual(Setup.atLaunch(.migrate, force: true, stale: false), .migrate, "연결 화면 단추는 옮긴다")
        XCTAssertEqual(Setup.atLaunch(.reregister, force: false, stale: true), .reregister, "다른 작업은 그대로")
        XCTAssertEqual(Setup.atLaunch(.keep, force: false, stale: true), .keep)
    }

    func testRestartWaitsOnlyForTurnsThatWouldDrop() {
        XCTAssertEqual(Setup.restartBlockers(["busy_turns": 2, "fragile_turns": 0]), 0, "워커 턴만 돌면 바로 다시 띄운다")
        XCTAssertEqual(Setup.restartBlockers(["busy_turns": 2, "fragile_turns": 1]), 1, "데몬 안 턴이 있으면 미룬다")
        XCTAssertEqual(Setup.restartBlockers(["busy_turns": 3]), 3, "fragile_turns 를 모르는 옛 데몬은 busy_turns 로")
        XCTAssertEqual(Setup.restartBlockers([:]), 0)
    }

    func testStaleMeansMissingOrDifferentDaemon() {
        XCTAssertFalse(Setup.isStale(health: .init(ok: true, release: "1.2.0", full_disk_access: true), bundledRelease: "1.2.0"))
        XCTAssertTrue(Setup.isStale(health: .init(ok: true, release: "1.1.0", full_disk_access: true), bundledRelease: "1.2.0"))
        XCTAssertFalse(
            Setup.isStale(health: .init(ok: true, release: nil, full_disk_access: nil), bundledRelease: nil),
            "로컬 빌드 앱은 버전을 비교하지 않는다")
        XCTAssertTrue(Setup.isStale(health: nil, bundledRelease: nil), "응답이 없으면 다시 등록한다")
    }

    /// 연결 화면 문구: 경로·오류 코드 없이 사람이 할 일만
    func testConnectScreenMessageNamesWhatToDoWithoutPathsOrCodes() throws {
        XCTAssertNil(Setup.installError(["daemon registered", "daemon up: release=1 full_disk_access=true"]))
        XCTAssertNil(Setup.installError([]))
        let failed = try XCTUnwrap(
            Setup.installError(["daemon register failed: Operation not permitted [code 1] (/Users/x/a/b)"]))
        XCTAssertTrue(failed.hasPrefix("데몬을 띄우지 못했습니다"))
        XCTAssertFalse(failed.contains("/") || failed.contains("[code"), "경로·코드는 보이지 않는다")
        XCTAssertFalse(failed.contains(".xita") || failed.contains("§"))
        let off = try XCTUnwrap(Setup.installError(["daemon needs approval: System Settings > General > Login Items"]))
        XCTAssertTrue(off.hasPrefix("데몬이 꺼져 있습니다"))
    }
}
