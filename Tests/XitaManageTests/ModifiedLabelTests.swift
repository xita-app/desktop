import Foundation
import XCTest
@testable import XitaManage

/// 목록 행의 최근 수정일시 표기 (사용자 처리메모 2, 2026-11-19)
final class ModifiedLabelTests: XCTestCase {
    /// 지역 시간대 기준으로 만든 시각을 ISO 로 (테스트 맥의 시간대와 무관하게 같은 날이 되게)
    private func iso(year: Int, month: Int, day: Int, hour: Int = 5, minute: Int = 6) -> String {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        let d = Calendar.current.date(from: c)!
        return ISO8601DateFormatter().string(from: d)
    }

    func testRecentIsRelativeAndOlderIsDate() {
        let justNow = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120))
        let rel = XUI.modified(justNow)
        XCTAssertNotNil(rel)
        XCTAssertTrue(rel?.contains("분") == true, "하루 안은 상대 시각: \(rel ?? "-")")

        let old = XUI.modified(iso(year: 2020, month: 3, day: 4))
        XCTAssertEqual(old, "2020년 3월 4일", "해가 다르면 해까지")

        let thisYear = Calendar.current.component(.year, from: Date())
        let past = Calendar.current.date(byAdding: .day, value: -40, to: Date())!
        let m = Calendar.current.component(.month, from: past)
        let d = Calendar.current.component(.day, from: past)
        let label = XUI.modified(iso(year: thisYear, month: m, day: d))
        XCTAssertEqual(label, "\(m)월 \(d)일", "같은 해는 월일만")
    }

    func testStampIsExactAndLabelHasPrefix() {
        let s = iso(year: 2020, month: 3, day: 4, hour: 5, minute: 6)
        XCTAssertEqual(XUI.stamp(s), "2020-03-04 05:06")
        XCTAssertEqual(XUI.modifiedLabel(s), "수정 2020년 3월 4일")
    }

    func testMissingOrUnreadableIsNil() {
        XCTAssertNil(XUI.modified(nil))
        XCTAssertNil(XUI.modified(""))
        XCTAssertNil(XUI.modified("어제"))
        XCTAssertNil(XUI.stamp(nil))
        XCTAssertNil(XUI.modifiedLabel(nil))
    }

    /// 밀리초 ISO(xita-domain 이 쓰는 모양)도 읽는다 — 목록 정렬·표시가 nil 로 빠지지 않게
    func testFractionalSecondsAreParsed() {
        let s = "2026-11-19T05:43:22.613Z"
        XCTAssertNotNil(AppModel.parseDateLoose(s))
        XCTAssertNotNil(XUI.stamp(s))
    }
}