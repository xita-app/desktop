import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/* 스트리밍 중 UI 블로킹 회귀 가드 (새)
 * 변경 전 정책: 스트리밍 중 UI 가 메인 스레드를 붙잡는지 재는 검증이 없었다. 프리징(100% CPU)은 실사용 sample 로만
 *   발견해, 고친 뒤에도 다시 들어오는지 알 수 없었다.
 * 변경 후 정책: ChatView 를 NSHostingView 로 띄워 두고 가짜 스트리밍(text 이벤트 수천 개)을 60ms flush 간격으로
 *   밀어 넣는다. 그때마다 layout 을 돌려 한 번의 갱신이 메인 스레드를 붙잡는 시간을 잰다. 100ms 넘으면 실패.
 * 변경 이유: 소유자 요청 — 프리징 수정을 실측으로 증명하게 (2026-11-10).
 * 영향 범위: 테스트뿐. 앱 동작은 그대로. */
@MainActor
final class ChatStreamingPerfTests: XCTestCase {
    func testStreamingUpdatesDoNotBlockMainThread() async throws {
        let session = ChatSession(daemon: { nil })
        session.items.append(ChatItem(.user, "긴 답 부탁"))
        session.busy = true
        let host = NSHostingView(rootView: ChatView().environmentObject(session))
        host.frame.size = NSSize(width: 800, height: 600)

        var worst = 0.0
        var rounds = 0
        var total = 0.0
        var log: [String] = []
        // 답변 수십 KB 상태에서 갱신 한 번(파싱·블록 뷰·레이아웃)의 비용을 잰다.
        // 첫 갱신(뷰 첫 생성·폰트)은 웜업이라 재지 않는다 — 실사용 프리징은 지속 갱신에서 난다.
        for i in 0..<3_000 {
            session.handle(SSE.Event(name: "text", data: "{\"text\":\"줄 \\(i) · 답변 조각이 이어집니다. 조금씩 자라는 글.\\n\"}"))
            if i % 100 == 99 {
                try? await Task.sleep(nanoseconds: 120_000_000) // 60ms 몰아 그리기 flush 를 기다린다
                let t0 = Date()
                host.layoutSubtreeIfNeeded()
                let dt = Date().timeIntervalSince(t0)
                if rounds == 0 {
                    log.append("웜업(첫 갱신, 재지 않음): \(Int(dt * 1000))ms")
                } else {
                    if dt > 0.03 { log.append("round \(rounds) (조각 \(i + 1)개): \(Int(dt * 1000))ms") }
                    worst = max(worst, dt)
                    total += dt
                }
                rounds += 1
            }
        }
        XCTAssertLessThan(worst, 0.1, "스트리밍 갱신이 100ms 넘게 메인 스레드를 붙잡으면 안 된다 (최대 \(worst))\n\(log.joined(separator: "\n"))")
        print("streaming \(rounds - 1) rounds · worst \(worst * 1000)ms · avg \(total / Double(max(rounds - 1, 1)) * 1000)ms\n\(log.joined(separator: "\n"))")
    }
}
