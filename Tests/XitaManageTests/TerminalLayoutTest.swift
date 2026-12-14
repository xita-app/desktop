import XCTest
import SwiftUI
import AppKit
import SwiftTerm
@testable import XitaManage

/// 채팅 탭 레이아웃 스모크: 현황 ↔ 채팅을 창 크기를 바꿔 가며 오가도 죽지 않는다 (옛 `.inspector` 배치는 실제 앱에서 AppKit 예외로 죽었다)
@MainActor
final class TerminalLayoutTest: XCTestCase {
}

extension TerminalLayoutTest {
    /// 실제 채팅 화면 (ChatView + 오른쪽 사이드바 + 셸이 도는 터미널)
    func testRealProductChatPane() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xita-chat-\(UUID().uuidString.prefix(6))").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = AppModel(workspaceDir: dir)
        let item = AppModel.Item(id: "p1", type: "products", revision: 1, name: "P", status: "DEVELOPMENT", product: "p1", kind: "", updatedAt: nil)
        let sw = Switcher()
        let root = NavigationSplitView { List { Text("a") } } detail: {
            RealSwitch(sw: sw, item: item, root: dir)
        }
        .environmentObject(model)
        let host = NSHostingView(rootView: root)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        for (i, w) in [1200.0, 760, 600, 1000, 700, 1300].enumerated() {
            win.setContentSize(NSSize(width: w, height: 700))
            sw.chat = i % 2 == 0
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            sw.chat = true
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        }
        win.orderOut(nil)
    }
}

struct RealSwitch: View {
    @ObservedObject var sw: Switcher
    let item: AppModel.Item
    let root: String
    var body: some View {
        Group {
            if sw.chat { ProductChatPane(product: item, root: root) } else { Text("overview") }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("", selection: $sw.chat) { Text("현황").tag(false); Text("채팅").tag(true) }.pickerStyle(.segmented)
            }
        }
    }
}

@MainActor final class Switcher: ObservableObject { @Published var chat = false }
