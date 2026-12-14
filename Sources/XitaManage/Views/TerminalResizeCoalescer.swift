import AppKit
import SwiftTerm

/* 제품 터미널 — 끄는 동안 셸에 보내는 크기 변경 묶기 (새, 2026-11-13)
 * 변경 전 정책: 오른쪽 패널 폭을 끄는 동안 터미널 크기가 프레임마다 바뀌고, 바뀔 때마다 셸(PTY)에 새 크기(SIGWINCH)가 나갔다.
 *   셸이 신호마다 프롬프트를 다시 그려 출력이 한 줄씩 아래로 밀렸다 (11-11 증상, 548d1db 라이브 리사이즈 뒤 재발).
 * 변경 후 정책: 화면(글자 칸 배치)은 그대로 실시간으로 따라가고, 셸에 보내는 크기만 마지막 변경 뒤 120ms 동안 조용하면 한 번 보낸다 —
 *   끄는 동안 신호가 몰리지 않는다. 작업 터미널(DaemonTerminal)의 크기 묶기(80ms)와 같은 방식.
 *   SwiftTerm 의 LocalProcessTerminalView.sizeChanged 는 재정의할 수 없어(public), 터미널의 알림 대리(terminalDelegate)를 이 객체로
 *   바꿔 크기 변경만 미루고 나머지 알림은 원래 터미널에 그대로 넘긴다.
 * 변경 이유: 터미널 폭을 끌 때 출력이 밀린다 (소유자 2026-11-13).
 * 영향 범위: 제품 화면 오른쪽 패널 터미널의 셸 크기 전달 시점만. 최종 크기·키 입력·출력·제목·링크·복사는 그대로. */
final class TerminalResizeCoalescer: TerminalViewDelegate {
    /// 마지막 크기 변경 뒤 이만큼 조용하면 셸에 보낸다 (앱 기본값)
    static let quiet: TimeInterval = 0.12

    private weak var host: LocalProcessTerminalView?
    private let delay: TimeInterval
    private var flush: DispatchWorkItem?
    private var pendingSize: (cols: Int, rows: Int)?

    private init(host: LocalProcessTerminalView, delay: TimeInterval) {
        self.host = host
        self.delay = delay
    }

    /// 터미널에 붙인다. 돌려받은 값을 붙잡아 둬야 한다 (터미널은 대리를 약하게 잡는다).
    /// quiet 은 앱에선 기본값 그대로 — 시험은 타이머 지연(App Nap)에 흔들리지 않게 길게 준다
    static func attach(to terminal: LocalProcessTerminalView, quiet: TimeInterval = quiet) -> TerminalResizeCoalescer {
        let c = TerminalResizeCoalescer(host: terminal, delay: quiet)
        terminal.terminalDelegate = c
        return c
    }

    // ---- 크기 변경: 마지막 값만, 조용해진 뒤 한 번

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        pendingSize = (newCols, newRows)
        // 터미널 알림은 메인 스레드에서 온다 — 미룬 전달도 메인 큐에서 (마지막 것만 살아남는다)
        flush?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.deliver() }
        flush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func deliver() {
        flush = nil
        guard let host, let size = pendingSize else { return }
        pendingSize = nil
        // 원래 터미널이 셸(PTY)에 지금 크기를 알린다 (실제 칸 수는 터미널이 들고 있는 현재 값)
        host.sizeChanged(source: host, newCols: size.cols, newRows: size.rows)
    }

    // ---- 나머지 알림은 원래 터미널에 그대로

    func setTerminalTitle(source: TerminalView, title: String) {
        host?.setTerminalTitle(source: source, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        host?.hostCurrentDirectoryUpdate(source: source, directory: directory)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        host?.send(source: source, data: data)
    }

    func scrolled(source: TerminalView, position: Double) {
        host?.scrolled(source: source, position: position)
    }

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        host?.rangeChanged(source: source, startY: startY, endY: endY)
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        host?.requestOpenLink(source: source, link: link, params: params)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        host?.clipboardCopy(source: source, content: content)
    }

    func clipboardRead(source: TerminalView) -> Data? {
        host?.clipboardRead(source: source)
    }
}
