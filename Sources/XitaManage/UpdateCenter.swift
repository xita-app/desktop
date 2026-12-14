import SwiftUI
import AppKit

/* 업데이트 알림·실행 (새)
 * 변경 전 정책: 새 버전 확인·실행은 설정 화면에만 있었다 — 설정에 들어가 확인을 누르기 전까지 새 버전이 있는지 알 수 없었다.
 * 변경 후 정책: 앱이 뜨고 나서(20초 뒤)와 그 후 4시간마다 스스로 확인해 새 버전이 있으면 사이드바 설정 줄 오른쪽 끝에
 *   알림 단추를 띄운다. 누르면 받아 설치하고, 앱을 바꾸는 업데이트면 앱이 스스로 새 버전으로 다시 뜬다.
 *   설정 화면의 확인·실행 단추도 같은 곳을 쓴다(한 곳에서 상태를 가진다).
 * 변경 이유: 새 업데이트가 있으면 설정 오른쪽 끝 알림 단추로 바로 자동 업데이트·재시작하게 (소유자 2026-11-12).
 * 영향 범위: 업데이트 확인·실행 경로와 사이드바 설정 줄 표시. 받아 오는 릴리스·채널 규칙(xita update)은 그대로. */
@MainActor
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()

    struct Status: Equatable {
        var appLatest: String?
        var appUpdatable: Bool?
        var cliLatest: String?
        var cliUpdatable: Bool?
        var error: String?
    }

    @Published private(set) var status: Status?
    @Published private(set) var checking = false
    @Published private(set) var updating = false
    @Published private(set) var lastError: String?

    /// 새 버전이 있는가 (앱 또는 cli·데몬)
    var updatable: Bool { status?.appUpdatable == true || status?.cliUpdatable == true }

    /// 알림 단추에 보일 새 버전 (앱이 우선)
    var latestLabel: String? {
        if status?.appUpdatable == true { return status?.appLatest }
        if status?.cliUpdatable == true { return status?.cliLatest }
        return nil
    }

    private var polling = false

    func startPolling() {
        guard !polling else { return }
        polling = true
        Task { await poll() }
    }

    private func poll() async {
        // 앱이 다 뜨고 데몬 연결이 끝난 뒤에 (시작 직후엔 네트워크·gh 가 아직 준비 안 됐을 수 있다)
        try? await Task.sleep(for: .seconds(20))
        while !Task.isCancelled {
            await check(manual: false)
            try? await Task.sleep(for: .seconds(4 * 60 * 60))
        }
    }

    /// 헬퍼 `xita update --check --json` — 깔린 버전이 최신인지. `manual` 이면 실패 이유를 상태에 보인다
    /// (폴링 실패는 이미 떠 있던 알림을 지우지 않고 조용히 넘어간다)
    func check(manual: Bool = true) async {
        checking = true
        lastError = nil
        let (out, err, code) = await Self.helper(["update", "--check", "--json"])
        checking = false
        guard code == 0, let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any] else {
            let message = err.isEmpty ? "결과를 읽지 못했습니다 (gh 로그인이 필요할 수 있습니다)" : err
            if !manual, status?.appUpdatable == true || status?.cliUpdatable == true { return }
            status = Status(error: message)
            return
        }
        let app = obj["app"] as? [String: Any]
        let cli = obj["cli"] as? [String: Any]
        status = Status(
            appLatest: app?["latest"] as? String,
            appUpdatable: app?["updatable"] as? Bool,
            cliLatest: cli?["latest"] as? String,
            cliUpdatable: cli?["updatable"] as? Bool,
            error: obj["error"] as? String
        )
    }

    /* 업데이트 실행 + 앱 재실행 (이식): 성공하면 앱이 스스로 재실행한다 — 헬퍼의 osascript 종료 요청이 macOS 자동화
     * 승인에 막히는 경우가 있어, 앱을 바꾼 뒤엔 앱이 직접 마친다 (SettingsView 에서 옮겨 옴). */
    func runUpdate() {
        updating = true
        let appWasUpdatable = status?.appUpdatable == true
        Task {
            let (_, err, code) = await Self.helper(["update"])
            updating = false
            if code != 0 {
                lastError = "업데이트하지 못했습니다 — \(err.isEmpty ? "자세한 이유는 터미널에서 xita update 로 확인하세요" : err)"
                return
            }
            status = nil
            await check(manual: false)
            if appWasUpdatable { relaunchSelf() }
        }
    }

    private func relaunchSelf() {
        let app = Bundle.main.bundleURL.path
        let quoted = "'" + app.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; open " + quoted]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        NSApp.terminate(nil)
    }

    /// 앱에 묻은 헬퍼 `xita` 를 밑단에서 돌린다 (화면이 멈추지 않게)
    private static func helper(_ args: [String]) async -> (String, String, Int32) {
        await Task.detached { () -> (String, String, Int32) in
            let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/xita").path
            guard FileManager.default.isExecutableFile(atPath: cli) else {
                return ("", "앱 안 xita 를 찾지 못했습니다", -1)
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = args
            /* 헬퍼 PATH (변경)
             * 변경 전 정책: 앱 환경 PATH 를 그대로 물려받았다 — 앱이 띄운 프로세스는 /usr/bin:/bin 뿐이라 헬퍼가
             *   쓰는 도구(gh 등)를 못 찾아 업데이트가 시작도 못 하고 실패했다 (단추가 반응 없어 보인 원인).
             * 변경 후 정책: homebrew·local 경로를 PATH 앞에 붙여 물려준다.
             * 변경 이유: 알림 단추를 눌러도 아무 일이 없었다 (소유자 2026-11-12).
             * 영향 범위: 앱이 띄우는 헬퍼 프로세스 환경만. */
            var env = ProcessInfo.processInfo.environment
            let cur = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            let have = Set(cur.split(separator: ":").map(String.init))
            let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
                .filter { !have.contains($0) }
            env["PATH"] = (extra + [cur]).joined(separator: ":")
            p.environment = env
            let out = Pipe()
            let err = Pipe()
            p.standardOutput = out
            p.standardError = err
            do { try p.run() } catch { return ("", error.localizedDescription, -1) }
            let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return (o, e, p.terminationStatus)
        }.value
    }
}
