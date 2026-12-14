import AppKit
import SwiftUI
import XitaCoreBridge
import XitaManage
import XitaAgent

/*
 * 변경 전 정책: 앱을 열면 에이전트 대화 화면(대화 목록·프로젝트·활동)이 본 창이었다.
 * 변경 후 정책: 본 창은 제품 생애관리 화면(옛 macOS 앱을 옮긴 XitaManage)이고 데이터는 xitad `/v1/ws/…` 로 받는다.
 *   에이전트 대화는 지우지 않고 "에이전트" 메뉴의 별도 창으로 둔다.
 * 변경 이유: xita 데스크탑은 원래 프로젝트 진행·생애관리 툴이다. 사용자가 던지는 것은 xita cli가 정리해
 *   같은 workspace 에 쌓고, xita 데스크탑은 그걸 보고 관리한다. 대화 창을 어디에 붙일지는 아직 정하지 않았다.
 * 영향 범위: 앱 창 구성·메뉴. 데몬 연결·설치(ConnectView)와 대화 기능은 그대로다. 옛 앱의 빈 workspace
 *   데모 데이터(Novel) 생성은 실제 workspace 를 쓰므로 하지 않는다.
 */
/// xita cli 알림(`xita://notify`)을 앱이 뜨기 전부터 받는다
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        /* 스크롤바 — mac glass 느낌
         * 변경 전 정책: 시스템 설정("스크롤 막대 보기")을 그대로 따라, "항상"이면 두꺼운 막대가 자리를 차지했다.
         * 변경 후 정책: 앱에서는 얇은 겹치기(overlay) 막대로 통일 — 스크롤할 때만 잠깐 나타난다.
         * 변경 이유: 스크롤바를 예쁘게 (소유자 2026-11-06).
         * 영향 범위: 이 앱의 모든 스크롤 막대(목록·대화·미리보기). 다른 앱에는 영향 없다. */
        UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling"])
        MainActor.assumeIsolated { TerminalNotifier.shared.install() }
    }
}

@main
struct XitaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// 데몬 연결·설치와 에이전트 대화
    @StateObject private var model = AppModel()
    /// 제품 생애관리 (workspace 경로는 데몬에 붙은 뒤 받는다)
    @StateObject private var manage = XitaManage.AppModel(workspaceDir: "")

    var body: some Scene {
        WindowGroup("Xita", id: "main") {
            Group {
                if model.connection == .ok {
                    XitaManage.ContentView()
                        .environmentObject(manage)
                } else {
                    ConnectView()
                        .environmentObject(model)
                }
            }
            .frame(minWidth: 980, minHeight: 640)
            .xitaAppearance()
            .task { await model.connect() }
            .onChange(of: model.connection) { _, c in
                if c == .ok { startManage() }
            }
            // xita cli가 workspace 를 바꾸므로 앱으로 돌아올 때와 30초마다 다시 읽는다
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshManage()
            }
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
                refreshManage()
            }
            /* 보고함이 제품 없는 제안 대화를 열라고 하면 에이전트 대화 창의 대화를 그 세션으로 (창은 보고함이 연다)
             * 변경 전 정책: 에이전트 대화 창은 사람이 고른 대화만 열었다.
             * 변경 후 정책: 알림(xitaOpenAgentSession, 세션 id)을 받으면 대화 칸으로 바꾸고 그 세션을 연다.
             * 변경 이유: 보고함 물어보기·대화 보기 (소유자 2026-11-13). 영향 범위: 에이전트 대화 창의 지금 대화. */
            .onReceive(NotificationCenter.default.publisher(for: .xitaOpenAgentSession)) { note in
                guard let id = note.object as? String else { return }
                model.section = .chat
                Task { await model.chat.reveal(id) }
            }
        }
        .defaultPosition(.center)
        .commands {
            CommandMenu("에이전트") {
                OpenAgentButton()
                Button("새 대화") { Task { await model.chat.openSession(nil) } }
                Divider()
                Button("마지막 에이전트 작업 되돌리기") { Task { await model.undo() } }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
                Button("새로 고침") { refreshManage() }
                    .keyboardShortcut("r")
            }
        }

        Window("에이전트 대화", id: "agent") {
            ContentView()
                .environmentObject(model)
                // 보고함 제안 세션이면 머리줄 아래 제안 막대 (막대가 관리 화면 모델로 보고함을 읽고 동작한다 — 소유자 2026-11-13)
                .environmentObject(manage)
                .environment(\.chatTopBar, .desk)
                .frame(minWidth: 760, minHeight: 520)
        }

        Settings {
            TabView {
                XitaManage.SettingsView()
                    .environmentObject(manage)
                    .tabItem { Label("일반", systemImage: "gearshape") }
                SettingsView()
                    .environmentObject(model)
                    .tabItem { Label("데몬", systemImage: "server.rack") }
            }
            .frame(width: 720, height: 640)
            .xitaAppearance()
        }

        MenuBarExtra {
            MenuBarContent(model: manage)
                .xitaAppearance()
        } label: {
            // 보고함 숫자(결정할 것 + 확인할 보고)와 맞춘다 (소유자 2026-11-13)
            Image(systemName: manage.deskBadge > 0 ? "bell.badge.fill" : "bell")
        }
        .menuBarExtraStyle(.window)
    }

    /// 관리 화면이 데몬에 붙는다 (대화와 같은 주소·토큰)
    private func startManage() {
        XitaBridge.base = URL(string: model.connectURL) ?? Daemon.defaultURL
        XitaBridge.token = Daemon.readToken()
        do {
            try manage.ensureWorkspace()
            try manage.refresh()
            manage.loadPortfolio()
        } catch {
            manage.lastError = "\(error)"
        }
    }

    private func refreshManage() {
        guard model.connection == .ok else { return }
        manage.refreshInBackground()
        manage.loadPortfolio()
    }
}

private struct OpenAgentButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("에이전트 대화 열기") { openWindow(id: "agent") }
            .keyboardShortcut("a", modifiers: [.command, .shift])
    }
}
