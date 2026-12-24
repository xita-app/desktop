import XCTest
import XitaCoreBridge

/// 마케팅 탭이 쓰는 브리지 ↔ xitad `/v1/marketing/…` 왕복 (응답 모양이 바뀌면 화면이 조용히 비지 않게)
@MainActor
final class MarketingTests: DaemonCase {
    private func seed() throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(atPath: dir + "/products", withIntermediateDirectories: true)
        try "---\nid: app\ntype: product\nname: Sample App\n---\n".write(toFile: dir + "/products/app.md", atomically: true, encoding: .utf8)
        let id = "app-mk-20261224-test"
        try fm.createDirectory(atPath: dir + "/artifacts", withIntermediateDirectories: true)
        let doc = """
        ---
        id: \(id)
        type: artifact
        product: app
        kind: marketing
        channel: instagram
        status: DRAFT
        name: 카드뉴스 6장
        angle: 출근길 독자
        created_at: 2026-12-24T00:00:00.000Z
        ---

        ## 캡션
        첫 줄

        ## 해시태그
        #앱

        """
        try doc.write(toFile: dir + "/artifacts/\(id).md", atomically: true, encoding: .utf8)
        try fm.createDirectory(atPath: dir + "/assets/\(id)", withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: URL(fileURLWithPath: dir + "/assets/\(id)/card-01.png"))
        return id
    }

    func testMarketingRoundTrip() throws {
        let id = try seed()
        let b = XitaBridge()
        let v = try b.marketing("app")
        XCTAssertEqual(v.name, "Sample App")
        XCTAssertEqual(v.channels.count, 8)
        XCTAssertEqual(v.model?.section, "marketing", "모델 선택기 기본값(섹션별 모델)을 함께 준다")
        XCTAssertEqual(v.model?.value, "")
        XCTAssertFalse(v.model?.efforts.isEmpty ?? true)
        XCTAssertNil(v.brief)
        XCTAssertEqual(v.items.count, 1)
        let it = try XCTUnwrap(v.items.first)
        XCTAssertEqual(it.channelLabel, "인스타그램")
        XCTAssertEqual(it.sections.map(\.title), ["캡션", "해시태그"])
        XCTAssertEqual(it.files.first?.mime, "image/png")
        XCTAssertEqual(try b.marketingFileData(XCTUnwrap(it.files.first?.url)).count, 4)

        let used = try b.editMarketingItem("app", id: id, status: "USED")
        XCTAssertEqual(used.status, "USED")
        XCTAssertNotNil(used.usedAt)

        let briefed = try b.saveMarketingBrief("app", body: "## 타깃\n직장인")
        XCTAssertEqual(briefed.brief?.body, "## 타깃\n직장인")

        XCTAssertThrowsError(try b.generateMarketing("app", channels: [], count: 1, note: ""), "채널 없이 만들기는 거절")
        XCTAssertThrowsError(try b.generateMarketing("app", channels: ["tiktok"], count: 1, note: ""), "모르는 채널은 거절")
        XCTAssertThrowsError(
            try b.generateMarketing("app", channels: ["blog"], count: 1, note: "", model: "ghost/none"),
            "연결 안 된 모델이면 만들기를 시작하지 않는다")
        XCTAssertThrowsError(
            try b.generateMarketing("app", channels: ["blog"], count: 1, note: "", effort: "turbo"), "모르는 추론은 거절")

        try b.deleteMarketingItem("app", id: id)
        XCTAssertTrue(try b.marketing("app").items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/assets/\(id)"), "첨부도 지운다")
    }
}
