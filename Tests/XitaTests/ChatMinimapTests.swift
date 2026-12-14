import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 미니맵이 대화 영역 높이를 넘지 않는지 (사용자 처리메모 13, 2026-11-19)
final class ChatMinimapTests: XCTestCase {
    /// 표시 줄이 실제로 차지하는 높이 (위아래 여백 5+5 포함)
    private func height(_ fit: (limit: Int, rowH: CGFloat, gap: CGFloat, scale: CGFloat)) -> CGFloat {
        guard fit.limit > 0 else { return 10 }
        return CGFloat(fit.limit) * fit.rowH + CGFloat(fit.limit - 1) * fit.gap + 10
    }

    func testMinimapFitsAvailableHeight() {
        for avail in [CGFloat(120), 200, 320, 480, 700, 1200] {
            let fit = ChatMinimap.layout(count: 200, available: avail)
            XCTAssertLessThanOrEqual(height(fit), avail + 0.5, "높이 \(avail) 에서 미니맵 \(height(fit))")
            XCTAssertGreaterThanOrEqual(fit.limit, 1, "표시는 적어도 하나")
            XCTAssertLessThanOrEqual(fit.limit, 40, "최대 40개 규칙은 그대로")
            XCTAssertGreaterThanOrEqual(fit.rowH + fit.gap, 6.9, "누를 수 있는 자리(7pt)는 남는다")
        }
    }

    func testShortConversationKeepsFullSizeRows() {
        let fit = ChatMinimap.layout(count: 6, available: 400)
        XCTAssertEqual(fit.limit, 6)
        XCTAssertEqual(fit.rowH, 16, "들어갈 때는 원래 크기")
        XCTAssertEqual(fit.gap, 3)
        XCTAssertEqual(fit.scale, 1)
    }

    func testUnknownHeightKeepsOldBehaviour() {
        let fit = ChatMinimap.layout(count: 200, available: .infinity)
        XCTAssertEqual(fit.limit, 40)
        XCTAssertEqual(fit.rowH, 16)
        XCTAssertEqual(fit.scale, 1)
    }

    /// 실제로 그려서 높이를 확인 — 긴 대화가 좁은 영역에서 잘리지 않는다
    @MainActor
    func testMinimapRendersWithinGivenHeight() {
        let items = (0..<120).map { ChatItem(.assistant, "답 \($0)") }
        for avail in [CGFloat(160), 300, 600] {
            let v = NSHostingView(rootView: ScrollViewReader { proxy in
                ChatMinimap(items: items, proxy: proxy, available: avail)
            }
            .frame(width: 40, height: avail))
            v.layout()
            XCTAssertLessThanOrEqual(v.fittingSize.height, avail + 0.5, "영역 \(avail) 에서 \(v.fittingSize)")
        }
    }
}