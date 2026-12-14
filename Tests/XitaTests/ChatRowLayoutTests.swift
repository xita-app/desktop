import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 대화 줄 모양 — 종류별 줄이 실제로 그려지고, 답(서식 글) 높이가 폭을 따르는지 (2026-11-13)
@MainActor
final class ChatRowLayoutTests: XCTestCase {
    private func size(_ item: ChatItem, width: CGFloat) -> CGSize {
        let v = NSHostingView(rootView: ChatRow(item: .constant(item)).frame(width: width))
        v.layout()
        return v.fittingSize
    }

    func testEveryKindRenders() {
        let samples: [(ChatItem.Kind, String)] = [
            (.user, "해줘"),
            (.assistant, "# 제목\n\n본문 **굵게** `code`\n\n- a\n- b\n\n| x | y |\n|---|---|\n| 1 | 2 |"),
            (.reasoning, "생각"),
            (.notice, "안내"),
            (.error, "실패"),
        ]
        for (kind, text) in samples {
            let h = size(ChatItem(kind, text), width: 600).height
            XCTAssertGreaterThan(h, 10, "\(kind) 줄이 그려진다")
        }
    }

    func testRichTextHeightFollowsWidth() {
        let long = String(repeating: "긴 문장을 여러 줄로 감싸 본다. ", count: 40)
        let item = ChatItem(.assistant, long)
        let narrow = size(item, width: 360).height
        let wide = size(item, width: 900).height
        XCTAssertGreaterThan(narrow, wide, "좁으면 줄이 늘어 높아진다 (서식 글 높이를 폭에 맞춰 잰다)")
    }
}
