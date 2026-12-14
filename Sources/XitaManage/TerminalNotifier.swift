import AppKit
import UserNotifications
import XitaCoreBridge

/* xita cli 알림을 Xita 이름으로 띄우기 (새)
 * 변경 전 정책: xita cli(TUI)는 턴이 끝나거나 승인을 기다릴 때 `osascript` 로 알림을 띄웠다. macOS 는 그 알림을 '스크립트 편집기' 것으로 보아
 *   누르면 스크립트 편집기가 열렸다.
 * 변경 후 정책: xita cli 가 `xita://notify?title&message&run&app&tty` 를 Xita.app 에 넘기면 여기서 알림을 띄운다. 누르면
 *   - `run`(작업 터미널 id)이 있으면 xita 데스크탑을 앞으로 하고 그 제품 '만드는 중'의 그 작업 터미널을 연다.
 *   - 아니면 그 터미널 앱(`app` 번들 id)을 앞으로 하고, Terminal·iTerm 이면 그 탭(`tty`)을 고른다 (처음 한 번 자동화 허용을 묻는다).
 * 변경 이유: 알림을 누르면 응답이 끝난 그 터미널로 가야 한다 (소유자 2026-11-03).
 * 영향 범위: xita cli 알림만. Xita.app 이 없는 기기의 xita cli 는 전처럼 osascript 로 띄운다. */
/* deep link 라우팅 (확장, 2026-12-07)
 * 변경 전 정책: handleURL 은 `xita://notify` host 만 받았다 — 그 외 host 는 조용히 버렸다.
 * 변경 후 정책: `xita://terminal?id=`, `xita://session?id=`, `xita://run?id=` 도 받는다.
 *   - terminal: 앱 안 터미널 탭(셸 env `XITA_TERMINAL_ID`, 제품 id 를 정규화한 것) 그 탭으로 간다.
 *   - session: 데몬 채팅 세션 id — 에이전트 대화 창을 열고 그 세션을 보여 준다.
 *   - run: 작업 터미널 id — 기존 notify 의 `run` 처리와 같다 (그 작업의 제품 '만드는 중' 터미널).
 *   id 는 [A-Za-z0-9_-] 1~128자만 인정하고, 형식이 잘못됐거나 대상이 없으면 앱만 앞으로 가져온다. `xita://notify` 는 그대로.
 * 변경 이유: 외부 앱이 xita 데스크탑의 특정 터미널 탭·세션·작업으로 바로 오게 (2026-12-07).
 * 영향 범위: URL 핸들러와 그 아래 열기 동작. 알림(post·didReceive) 경로는 그대로. */
@MainActor
public final class TerminalNotifier: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = TerminalNotifier()

    /* deep link 하나 (새, 2026-12-07): URL 문자열에서:host 와 id 만 떼어 낸 것. parse 로 분리해 단위 테스트가 문장 하나로 볼 수 있게 한다. */
    public enum DeepLink: Equatable {
        case notify([String: String])
        case terminal(String)
        case session(String)
        case run(String)
    }

    /// id 규칙 ([A-Za-z0-9_-], 1~128자) — XITA_TERMINAL_ID·세션 id·작업 id 가 모두 이 모양이다
    public nonisolated static func validID(_ s: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return !s.isEmpty && s.count <= 128 && s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// `xita://…` 문자열 하나를 DeepLink 로. scheme·host·id 가 잘못됐으면 nil (호출부는 앱만 앞으로 가져온다).
    public nonisolated static func parse(_ url: String) -> DeepLink? {
        guard let c = URLComponents(string: url), c.scheme == "xita", let host = c.host else { return nil }
        var q: [String: String] = [:]
        for i in c.queryItems ?? [] { q[i.name] = i.value ?? "" }
        switch host {
        case "notify":
            return .notify(q)
        case "terminal", "session", "run":
            guard let id = q["id"], validID(id) else { return nil }
            switch host {
            case "terminal": return .terminal(id)
            case "session": return .session(id)
            default: return .run(id)
            }
        default:
            return nil
        }
    }

    /// 앱이 뜨기 전에 불러 URL 과 알림 누름을 받는다
    public func install() {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        UNUserNotificationCenter.current().delegate = self
    }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let c = URLComponents(string: s), c.scheme == "xita" else { return }
        /* xita:// 인데 id 가 규칙에 안 맞으면(형식 오류·id 없음) 앱만 앞으로 가져온다 (요구: 대상 없으면 앱만). */
        guard let link = Self.parse(s) else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        switch link {
        case .notify(let q):
            post(title: q["title"] ?? "", message: q["message"] ?? "", info: q)
        case .terminal(let id):
            NSApp.activate(ignoringOtherApps: true)
            WorkspaceStore.shared.openTerminal(id: id)
        case .run(let id):
            open(run: id, app: nil, tty: nil)
        case .session:
            /* 세션 열기: 본 창을 앞으로 하고 에이전트 대화 창을 열어 그 세션으로.
             * 창 열기는 View 의 openWindow 환경이 필요해 본 창(ContentView)에 알리고, 세션 표시는
             * 기존 .xitaOpenAgentSession 경로(공유 대화 모델)에 맡긴다. */
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: .xitaOpenDeepLink, object: link)
        }
    }

    private func post(title: String, message: String, info: [String: String]) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = title.isEmpty ? "xita" : title
            content.body = message
            content.sound = .default
            content.userInfo = info.filter { ["run", "app", "tty"].contains($0.key) }
            // 알림 센터는 붙잡지 않고 그때 다시 얻는다 (Sendable 아닌 값을 다른 스레드 클로저로 넘기지 않게)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let s = { (k: String) in (info[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let run = s("run"), app = s("app"), tty = s("tty")
        await MainActor.run { self.open(run: run, app: app, tty: tty) }
    }

    private func open(run: String?, app: String?, tty: String?) {
        if let run {
            NSApp.activate(ignoringOtherApps: true)
            Task {
                let store = RunStore.shared
                await store.refresh()
                if let r = store.runs.first(where: { $0.id == run }), let product = r.product {
                    store.show(r, product: product)
                }
            }
            return
        }
        guard let app, app != Bundle.main.bundleIdentifier else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let tty, let script = Self.selectTab(app: app, tty: tty) {
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
            if error == nil { return }
        }
        NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.activate()
    }

    /// 이 tty 의 탭을 고르고 앞으로 가져오는 AppleScript (아는 터미널만)
    static func selectTab(app: String, tty: String) -> String? {
        guard tty.hasPrefix("/dev/"), tty.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "/" }) else { return nil }
        switch app {
        case "com.apple.Terminal":
            return """
            tell application "Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "\(tty)" then
                    set selected of t to true
                    set index of w to 1
                    activate
                    return
                  end if
                end repeat
              end repeat
            end tell
            """
        case "com.googlecode.iterm2":
            return """
            tell application "iTerm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "\(tty)" then
                      select w
                      select t
                      select s
                      activate
                      return
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            """
        default:
            return nil
        }
    }
}
