import XCTest
import XitaCoreBridge
@testable import XitaManage

/// 활동·검색 화면의 브리지 왕복 (소유자 2026-11-16) — 실제 xitad(DaemonFixture)에 붙어
/// 전체 검색(제목·본문)·변경내역·전체 동기화 작업표를 확인한다. 저장소가 없는 빈 workspace 라 동기화는 '건너뜀'으로 끝난다.
@MainActor
final class ActivityBridgeTests: DaemonCase {
    func testSearchChangelogAndSyncRoundTrip() async throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo() // 제품 novel
        try model.capture(title: "배포 노트", content: "업로드 키는 Secrets 폴더에 둔다")
        let bridge = XitaBridge()

        // 본문 검색 — 메모 본문의 말이 걸리고 조각(snippet)에 그 말이 보인다
        let bodyHits = try await Task.detached { try bridge.portfolioSearch("Secrets") }.value
        XCTAssertEqual(bodyHits.filter { $0.kind == "workbench" && $0.name == "배포 노트" }.count, 1, "\(bodyHits)")
        XCTAssertTrue(bodyHits[0].snippet.contains("Secrets"), "\(bodyHits)")
        // 제목(제품 이름) 검색
        let nameHits = try await Task.detached { try bridge.portfolioSearch("novel") }.value
        XCTAssertTrue(nameHits.contains { $0.kind == "product" }, "\(nameHits)")

        // 변경내역 — 저장소 없는 workspace 라 빈 목록이 에러 없이
        let log = try await Task.detached { try bridge.portfolioChangelog(product: nil) }.value
        XCTAssertTrue(log.entries.isEmpty)
        XCTAssertNil(log.syncJob, "아직 동기화를 돌린 적 없다")

        // 전체 동기화 — 작업표가 돌고 끝난다 (폴더 없음 스킵 후 수집)
        let jobId = try await Task.detached { try bridge.startPortfolioSync() }.value
        XCTAssertFalse(jobId.isEmpty)
        var job: DeployJob?
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(500))
            job = await Task.detached { bridge.deployJob(id: jobId) }.value
            if let job, !job.running { break }
        }
        guard let done = job, !done.running else { return XCTFail("동기화 작업이 끝나지 않았다: \(String(describing: job))") }
        XCTAssertEqual(done.track, "sync")
        XCTAssertTrue(done.log.contains { $0.contains("건너뜀") }, "저장소 없는 제품은 건너뛴다: \(done.log)")
        // 다시 읽으면 마지막 작업이 따라 온다
        let again = try await Task.detached { try bridge.portfolioChangelog(product: nil) }.value
        XCTAssertEqual(again.syncJob?.id, jobId)
    }
}
