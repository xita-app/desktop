import XCTest
@testable import XitaAgent

/// 데몬에 넘기는 배포 요청 블록은 원문 대신 한 줄로 보인다 (웹 shipLine 과 같은 문구)
final class ShipLineTests: XCTestCase {
    func testShipBlockShowsOneLineInsteadOfJSON() {
        let blocks = Markdown.parse("끝\n\n```ship\n{\"listing\": true, \"deploy\": true, \"notes_ko\": \"새 기능\"}\n```")
        XCTAssertEqual(blocks, [.paragraph("끝"), .paragraph("xita 에 맡긴 것: 스토어 문구 · 푸시·앱 배포")])
        XCTAssertEqual(Markdown.shipLine("{\"push\": true}", closed: true), "xita 에 맡긴 것: 푸시")
        XCTAssertEqual(Markdown.shipLine("{\"deploy\": false}", closed: true), "xita 에 맡긴 배포 없음")
        XCTAssertEqual(Markdown.shipLine("{\"dep", closed: false), "배포 요청을 적는 중…", "응답 중에도 원문이 스치지 않는다")
    }
}
