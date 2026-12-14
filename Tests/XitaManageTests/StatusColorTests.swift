import SwiftUI
import XCTest
@testable import XitaManage

/// 제품 상태 색과 문서 종류 표시 (사용자 처리메모 3·5, 2026-11-19)
final class StatusColorTests: XCTestCase {
    func testProductStatusHasItsOwnColor() {
        XCTAssertEqual(XUI.statusColor("PRODUCTION"), .green, "운영 중")
        XCTAssertEqual(XUI.statusColor("BETA"), .orange, "베타")
        XCTAssertEqual(XUI.statusColor("DEVELOPMENT"), .blue, "개발 중")
        XCTAssertEqual(XUI.statusColor("MAINTENANCE"), .teal, "관리 모드")
        XCTAssertEqual(XUI.statusColor("RETIRED"), .gray, "은퇴")
        XCTAssertEqual(XUI.statusColor("production"), .green, "대소문자 무관")
    }

    func testWorkStatusColorsAreUnchanged() {
        XCTAssertEqual(XUI.statusColor("BUILD"), .blue)
        XCTAssertEqual(XUI.statusColor("REVIEW"), .orange)
        XCTAssertEqual(XUI.statusColor("SHIPPED"), .green)
        XCTAssertEqual(XUI.statusColor("PLAN"), .purple)
        XCTAssertEqual(XUI.statusColor("CANCELLED"), .gray)
        XCTAssertEqual(XUI.statusColor("FAILED"), .red)
    }

    func testDocKindsHaveIconsAndColors() {
        XCTAssertEqual(DocsView.kindIcon("runbook"), "book.closed")
        XCTAssertEqual(DocsView.kindIcon("spec"), "doc.richtext")
        XCTAssertEqual(DocsView.kindIcon("review"), "eye")
        XCTAssertEqual(DocsView.kindIcon("없는종류"), "doc.text", "모르는 종류는 기본 문서 아이콘")
        XCTAssertEqual(DocsView.kindColor("policy"), .blue)
        XCTAssertEqual(DocsView.kindColor("review"), .green)
        XCTAssertEqual(DocsView.kindColor("없는종류"), .secondary)
    }
}