import XCTest
import XitaCoreBridge

/// 포트폴리오 문서: 제품 없는 운영 문서까지 목록으로 받고, 하나는 본문까지 읽는다 (2026-11-06)
@MainActor
final class PortfolioDocsTests: DaemonCase {
    private func write(_ id: String, _ meta: String, _ body: String) throws {
        let folder = dir + "/artifacts"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try "---\nid: \(id)\ntype: artifact\n\(meta)\n---\n\n\(body)\n".write(toFile: "\(folder)/\(id).md", atomically: true, encoding: .utf8)
    }

    func testListsPortfolioDocsAndReadsOne() throws {
        try write("planner-doc-ad-ids", "name: 광고 ID\nproduct: null\nkind: runbook\nportfolio: my-apps", "# 광고 ID\n\n본문")
        try write("planner-spec-sample", "name: 샘플 앱\nproduct: sample-app\nkind: spec\nimported_from: planner", "# 샘플 앱")
        try write("sample-app-store-listing", "name: 스토어 등록정보\nproduct: sample-app\nkind: store-listing\nportfolio: my-apps", "문구")
        try write("other", "name: 포트폴리오 밖\nproduct: sample-app\nkind: plan", "기획")

        let bridge = XitaBridge()
        let docs = try bridge.portfolioDocs()
        XCTAssertEqual(docs.map(\.id), ["planner-doc-ad-ids", "planner-spec-sample"])
        XCTAssertNil(docs[0].product, "제품 없는 운영 문서")
        XCTAssertEqual(docs[1].product, "sample-app")
        XCTAssertNil(docs[0].body, "목록에는 본문을 싣지 않는다")

        let one = try bridge.portfolioDoc("planner-doc-ad-ids")
        XCTAssertEqual(one.name, "광고 ID")
        XCTAssertTrue(one.body?.contains("본문") == true, one.body ?? "")
        XCTAssertThrowsError(try bridge.portfolioDoc("ghost"))
    }
}
