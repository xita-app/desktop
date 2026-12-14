import Foundation
import XCTest
@testable import XitaManage

/// review 문서 목록 필드 파싱(ReviewFields.stringList). 결과 요약(해낸 것·못 한 것·검증)이 쓴다.
/// diff 본문 보기는 뺐다(플래너 인박스, 2026-11-20) — 할 일 상세에는 결과 요약·승인/재작업만 남긴다.
final class ReviewFieldsTests: XCTestCase {

    func testReadsTheFieldsTheGeneratorWrites() {
        // 데몬은 YAML 따옴표를 벗기지 않는다 — 실제 응답 모양(홑따옴표째)으로 확인한다
        XCTAssertEqual(ReviewFields.stringList("'[\"a.swift\",\"Added.swift (new)\"]'"),
                       ["a.swift", "Added.swift (new)"], "홑따옴표로 감싸 온 값")
        XCTAssertEqual(ReviewFields.stringList("[\"a.swift\"]"), ["a.swift"], "따옴표 없는 옛 값도 그대로")
        XCTAssertEqual(ReviewFields.stringList("\"[\\\"a.swift\\\"]\""), ["a.swift"], "겹따옴표 + 이스케이프")
        XCTAssertEqual(ReviewFields.stringList("'[]'"), [], "빈 목록")
        XCTAssertEqual(ReviewFields.stringList(nil), [], "필드 없음")
        XCTAssertEqual(ReviewFields.stringList("그냥 문장"), [], "목록이 아닌 값은 빈 목록")
        XCTAssertEqual(ReviewFields.stringList("'[\"한 줄 · 통과\",\"둘\"]'"), ["한 줄 · 통과", "둘"], "한글·가운뎃점")
    }
}