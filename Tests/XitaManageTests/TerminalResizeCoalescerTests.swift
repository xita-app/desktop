import AppKit
import SwiftTerm
import XCTest
@testable import XitaManage

/// 제품 터미널 폭을 끄는 동안 셸에는 크기 변경(SIGWINCH)이 마지막 한 번만 간다 — 신호마다 프롬프트를 다시 그려 출력이 밀리던 문제 (2026-11-13)
///
/// 시계에 기대지 않는다: 시험 프로세스는 앞에 있는 앱이 아니라 macOS 가 타이머를 몰아(App Nap) 16ms 대기가 70~144ms 로 늘었다
/// (측정, 2026-11-13). 그래서 묶는 시간을 1초로 길게 주고 '끄는 동안 신호 없음 → 멈춘 뒤 마지막 크기 한 번' 이라는 규칙만 본다.
@MainActor
final class TerminalResizeCoalescerTests: XCTestCase {
    /// 폭을 20번 바꾸며 끌었을 때 셸이 받은 크기 신호들 ("rows cols" 한 줄씩)과 끝난 뒤 터미널 칸 수
    private func signalsWhileDragging(coalesce: Bool) async throws -> (sizes: [String], cols: Int, rows: Int) {
        _ = NSApplication.shared
        let log = NSTemporaryDirectory() + "xita-winch-\(UUID().uuidString).log"
        defer { try? FileManager.default.removeItem(atPath: log) }
        let t = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = t
        defer { win.close() }
        let keep = coalesce ? TerminalResizeCoalescer.attach(to: t, quiet: 1.0) : nil
        // 크기 신호를 받을 때마다 셸이 본 크기("rows cols")를 파일에 한 줄씩 남긴다
        t.startProcess(executable: "/bin/sh", args: ["-c", "trap 'stty size >> \(log)' WINCH; while :; do sleep 0.05; done"])
        defer { t.process?.terminate() }
        try await Task.sleep(for: .milliseconds(500))
        // 패널 폭을 끄는 것처럼 프레임마다 폭이 바뀐다
        for w in stride(from: 600, through: 372, by: -12) {
            t.setFrameSize(NSSize(width: CGFloat(w), height: 300))
            try await Task.sleep(for: .milliseconds(16))
        }
        // 묶는 시간(1초)이 지나 마지막 크기가 전달되고 셸이 적을 때까지
        try await Task.sleep(for: .milliseconds(1800))
        _ = keep
        let sizes = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        let term = t.getTerminal()
        return (sizes, term.cols, term.rows)
    }

    func testDragDeliversOneWindowSizeChange() async throws {
        let r = try await signalsWhileDragging(coalesce: true)
        XCTAssertEqual(r.sizes.count, 1, "끄는 동안 셸 크기 신호는 멈춘 뒤 한 번만 (받은 신호 \(r.sizes))")
        XCTAssertEqual(r.sizes.last, "\(r.rows) \(r.cols)", "셸이 받은 크기는 마지막 폭의 크기")
    }

    /// 비교군 — 묶지 않으면 끄는 동안 신호가 여러 번 간다 (위 시험이 실제 차이를 잡는지 확인)
    func testWithoutCoalescingShellGetsManySignals() async throws {
        let r = try await signalsWhileDragging(coalesce: false)
        XCTAssertGreaterThan(r.sizes.count, 1, "묶지 않으면 여러 번 (받은 신호 \(r.sizes.count)번)")
    }
}
