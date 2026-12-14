import AppKit
import QuartzCore
import SwiftTerm
import SwiftUI
import XCTest
@testable import XitaAgent
@testable import XitaManage

/// 구분선을 끄는 동안 무거운 판(긴 답이 있는 채팅·출력이 쌓인 터미널)을 묶으면 프레임마다 드는 시간이 크게 준다 (2026-11-13)
/// 컴퓨터마다 절대값이 달라 비율로 본다. 측정값은 로그(PERF)에 남긴다.
@MainActor
final class PaneDragPerformanceTests: XCTestCase {
    final class W: ObservableObject { @Published var width: CGFloat = 420 }

    struct Term: View {
        @ObservedObject var w: W
        let term: TerminalView
        let freeze: Bool
        var body: some View {
            HStack(spacing: 0) {
                Color.clear
                Group {
                    if freeze {
                        TerminalHost(view: term).freezeWidthWhileDragging(fill: .black)
                    } else {
                        TerminalHost(view: term)
                    }
                }
                .frame(width: w.width)
            }
        }
    }

    struct Chat: View {
        @ObservedObject var w: W
        let session: ChatSession
        let freeze: Bool
        var body: some View {
            HStack(spacing: 0) {
                if freeze {
                    ChatView().environmentObject(session).freezeWidthWhileDragging(fill: .white)
                } else {
                    ChatView().environmentObject(session)
                }
                Color.gray.frame(width: w.width)
            }
        }
    }

    /// 폭을 60번 바꾸며 한 번 배치·그리기에 든 평균 시간(ms)
    private func dragCost<V: View>(_ name: String, _ root: V, _ w: W, drag: Bool) async throws -> Double {
        let host = NSHostingView(rootView: root)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(1500))
        if drag {
            PaneDrag.shared.begin()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        defer { PaneDrag.shared.end() }
        var times: [Double] = []
        for i in 0..<60 {
            let t0 = CACurrentMediaTime()
            w.width = 420 + CGFloat(i < 30 ? i : 60 - i) * 8
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            times.append((CACurrentMediaTime() - t0) * 1000)
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        }
        let avg = times.reduce(0, +) / Double(times.count)
        print(String(format: "PERF %@ avg %.1fms worst %.1fms", name, avg, times.max() ?? 0))
        return avg
    }

    func testFreezingChatCutsDragCost() async throws {
        _ = NSApplication.shared
        let session = ChatSession(cwd: "/tmp/repo") { nil }
        let answer = (0..<6).map { "## 제목 \($0)\n\n" + String(repeating: "본문 문장이 이어지며 줄을 채운다. **굵게** `code` ", count: 10)
            + "\n\n- 항목 하나\n- 항목 둘\n\n```swift\nlet x = \($0)\n```" }.joined(separator: "\n\n")
        session.items = (0..<40).map { ChatItem($0 % 2 == 0 ? .user : .assistant, $0 % 2 == 0 ? "질문 \($0)" : answer) }
        let w1 = W(), w2 = W()
        let live = try await dragCost("chat live", Chat(w: w1, session: session, freeze: false), w1, drag: false)
        let frozen = try await dragCost("chat frozen", Chat(w: w2, session: session, freeze: true), w2, drag: true)
        XCTAssertLessThan(frozen, live * 0.6, "끄는 동안 채팅을 묶으면 프레임 비용이 크게 준다 (live \(live)ms · frozen \(frozen)ms)")
    }

    func testFreezingTerminalCutsDragCost() async throws {
        _ = NSApplication.shared
        let term = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 420, height: 700))
        term.startProcess(executable: "/bin/sh", args: ["-c", "i=0; while [ $i -lt 3000 ]; do echo \"line $i lorem ipsum dolor sit amet consectetur adipiscing elit sed do\"; i=$((i+1)); done; sleep 100"])
        defer { term.process?.terminate() }
        try await Task.sleep(for: .milliseconds(800))
        let w1 = W(), w2 = W()
        let live = try await dragCost("terminal live", Term(w: w1, term: term, freeze: false), w1, drag: false)
        let frozen = try await dragCost("terminal frozen", Term(w: w2, term: term, freeze: true), w2, drag: true)
        XCTAssertLessThan(frozen, live * 0.5, "끄는 동안 터미널을 묶으면 프레임 비용이 크게 준다 (live \(live)ms · frozen \(frozen)ms)")
    }
}
