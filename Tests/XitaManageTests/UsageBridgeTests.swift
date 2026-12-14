import XCTest
import XitaCoreBridge

/// AI 사용량 브리지 왕복 (소유자 2026-11-26) — 실제 xitad(DaemonFixture)에 `GET /v1/usage` 를 물어
/// 모아 둔 보고와 새로 고침(refresh=1)이 같은 계약으로 돌아오는지 본다.
/// 데몬에 아직 사용량 API 가 없으면(404) 건너뛴다. 홈·workspace 는 테스트마다 만드는 빈 임시 폴더다.
@MainActor
final class UsageBridgeTests: DaemonCase {
    func testUsageRoundTrip() async throws {
        let bridge = XitaBridge()
        let cached = try await report(bridge, refresh: false)
        let fresh = try await report(bridge, refresh: true)
        XCTAssertEqual(cached.providers.map(\.id), fresh.providers.map(\.id), "새로 고침 전후의 모델 제공자 목록은 같다")
        XCTAssertEqual(cached.providers.map(\.windows.count), fresh.providers.map(\.windows.count), "창 목록도 같다")
    }

    private func report(_ bridge: XitaBridge, refresh: Bool) async throws -> UsageReport {
        do {
            return try await Task.detached { try bridge.usage(refresh: refresh) }.value
        } catch XitaBridgeError.daemon(let message) where message.hasPrefix("HTTP 404") {
            throw XCTSkip("데몬에 사용량 API 가 없다 (\(message.prefix(40)))")
        }
    }
}
