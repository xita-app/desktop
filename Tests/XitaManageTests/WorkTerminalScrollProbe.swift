import XCTest
import SwiftUI
import AppKit
import SwiftTerm
@testable import XitaManage
import XitaCoreBridge

/// 회귀: '만드는 중' 터미널(DaemonTerminal)에서 휠 스크롤이 데몬 PTY 안의 TUI 까지 전달되는지 (2026-11-06 검증 당시 정상 동작함).
/// 가짜 TUI(대체 화면 + SGR 마우스 캡처)를 데몬 run 으로 띄우고 스크롤 휠 이벤트를 보내
/// TUI 의 stdin 기록에 휠 이벤트(ESC[<64/65)가 남는지 본다. 입력 묶음 전송(12ms 배칭)도 같이 견고한지 확인한다.
@MainActor
final class WorkTerminalScrollProbe: DaemonCase {
    func testWheelReachesPtyTui() throws {
        // 1) 가짜 TUI: 대체 화면 + 마우스 캡처를 켜고 줄을 그린 뒤 stdin 과 크기 변화(SIGWINCH)를 기록한다
        let root = (dir as NSString).deletingLastPathComponent
        let log = root + "/tui-input.log"
        let script = root + "/fake-tui.py"
        try """
        import sys, os, tty, shutil, signal
        log = open(os.environ["FAKE_TUI_LOG"], "ab", buffering=0)
        sz = shutil.get_terminal_size()
        log.write(f"\\n[SIZE at start: {sz.columns}x{sz.lines}]\\n".encode())
        def on_winch(s, f):
            c = shutil.get_terminal_size()
            log.write(f"[SIGWINCH -> {c.columns}x{c.lines}]\\n".encode())
        signal.signal(signal.SIGWINCH, on_winch)
        out = sys.stdout
        out.write("\\x1b[?1049h\\x1b[?1000h\\x1b[?1002h\\x1b[?1003h\\x1b[?1006h")
        for i in range(200):
            out.write(f"\\r\\nline {i:03d}")
        out.flush()
        fd = sys.stdin.fileno()
        tty.setraw(fd)
        try:
            while True:
                b = os.read(fd, 64)
                if not b:
                    break
                log.write(b)
                if b"q" in b:
                    break
        finally:
            out.write("\\x1b[?1006l\\x1b[?1003l\\x1b[?1002l\\x1b[?1000l\\x1b[?1049l")
            out.flush()
        """.write(toFile: script, atomically: true, encoding: .utf8)

        // 2) 데몬 run 으로 띄운다
        let bridge = XitaBridge()
        let run = try bridge.startRun(change: "repro-2", product: "p1", cwd: dir,
                                      provider: "", model: "", effort: "",
                                      command: "FAKE_TUI_LOG=\(log) python3 \(script)")
        try? FileManager.default.removeItem(atPath: log)

        // 3) 앱과 같은 방식(TerminalHost)으로 창에 붙인다
        let term = DaemonTerminal(runId: run.id)
        let host = NSHostingView(rootView: TerminalHost(view: term).padding().frame(width: 640, height: 420))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 460), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.contentView = host
        win.makeKeyAndOrderFront(nil)

        // 4) 출력이 그려질 때까지 기다린다 (버퍼에 줄이 보이면)
        var drawn = false
        for _ in 0..<60 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let t = term.getTerminal()
            if (0..<t.rows).contains(where: { t.getLine(row: $0)?.translateToString().contains("line 1") == true }) {
                drawn = true
                break
            }
        }
        XCTAssertTrue(drawn, "터미널에 TUI 출력이 그려지지 않았다")

        // 5) 휠 업/다운 이벤트를 보낸다 (터미널 뷰에 직접; NSApp.sendEvent 는 창 없는 합성 이벤트를 못 찾는다)
        /* 합성 휠은 물리 키보드 상태를 물려받지 않는다 (변경, 2026-12-01)
         * 변경 전 정책: `CGEvent(scrollWheelEvent2Source: nil, …)` 로 만들었다. nil 소스는 맥의 현재 HID 상태를 쓰므로
         *   그 순간 Control 이 눌려 있으면 이벤트에 Control 이 실린다. SwiftTerm 은 수식키를 xterm 버튼값에 더하므로
         *   (Control +16 → 휠 4가 80, 5가 81) `<64`/`<65` 단언이 실패했다 — 같은 코드가 어떤 때는 통과, 어떤 때는 실패.
         * 변경 후 정책: 독립 상태(.privateState) 소스로 만들고 수식키를 비운다. 이 테스트는 순수 휠만 본다.
         *   섞이면 단언 메시지가 바로 그 사실을 말하게 한다(원인을 '휠이 안 닿았다'로 오해하지 않게).
         * 변경 이유: 간헐 실패로 릴리스 게이트(swift test)가 흔들렸다 (소유자 2026-12-01).
         * 영향 범위: 이 테스트의 이벤트 생성만. 제품의 Control+휠 인코딩은 표준이라 그대로 두는 게 맞다. */
        func wheel(_ dy: Int32) {
            let source = CGEventSource(stateID: .privateState)
            let cg = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)
            cg?.flags = []
            let ev = cg.flatMap { NSEvent(cgEvent: $0) }
            XCTAssertNotNil(ev)
            let mods = ev!.modifierFlags.intersection([.shift, .control, .option, .command])
            XCTAssertTrue(mods.isEmpty, "합성 휠에 수식키가 섞였다(\(mods.rawValue)) — 버튼값이 64/65 가 아니게 된다")
            term.scrollWheel(with: ev!)
        }
        wheel(3); wheel(3); wheel(-3)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        // 6) TUI stdin 기록에 SGR 휠(64=up, 65=down)이 남았는가
        let data = (try? Data(contentsOf: URL(fileURLWithPath: log))) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        print("TUI stdin: \(text.prefix(400).debugDescription)")
        XCTAssertTrue(text.contains("\u{1b}[<64"), "휠 업 이벤트가 TUI 에 안 닿았다")
        XCTAssertTrue(text.contains("\u{1b}[<65"), "휠 다운 이벤트가 TUI 에 안 닿았다")

        win.orderOut(nil)
    }
}
