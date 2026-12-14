import AppKit
import SwiftUI
import XCTest
import XitaCoreBridge
@testable import XitaManage

/// AI 사용량 화면 (소유자 2026-11-26) — 데몬 `GET /v1/usage` 계약 JSON 을 푸는 것과
/// 남은 시간·소진 예상 문구(UsageLogic) 를 확인한다. 실제 데몬 왕복은 UsageBridgeTests.
final class UsageTests: XCTestCase {
    /// 문구 계산의 기준 시각
    private let now = Date(timeIntervalSince1970: 1_000_000)

    /// 브리지(fetch) 가 쓰는 것과 같은 규칙으로 푼다 — snake_case 키를 camelCase 속성에 맞춘다
    private func decode(_ json: String) throws -> UsageReport {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(UsageReport.self, from: Data(json.utf8))
    }

    /// 사용량 추이 계약 JSON 을 푼다 (2026-12-06) — 점은 [Unix 초, 0~100] 쌍, 빈 보고도 에러가 아니다
    func testDecodesUsageTrend() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let trend = try decoder.decode(UsageTrend.self, from: Data(#"""
        { "hours": 24, "from": 1732513600, "to": 1732600000,
          "providers": [ { "id": "gemini-sub", "windows": [
            { "label": "주간", "points": [[1732513600, 4.0], [1732516600, 9.5]] },
            { "label": "5시간", "points": [] } ] } ]
        }
        """#.utf8))
        XCTAssertEqual(trend.points(provider: "gemini-sub", label: "주간").count, 2)
        XCTAssertEqual(trend.points(provider: "gemini-sub", label: "주간").last?[1], 9.5)
        XCTAssertEqual(trend.points(provider: "gemini-sub", label: "5시간").count, 0, "빈 점 목록")
        XCTAssertEqual(trend.points(provider: "없는 제공자", label: "주간").count, 0)
        let empty = try decoder.decode(UsageTrend.self, from: Data(#"{"providers": []}"#.utf8))
        XCTAssertEqual(empty.providers.count, 0)
    }

    /// Path 요소에서 꼭짓점만 뽑는다 (move·line)
    private func vertices(_ p: Path) -> [CGPoint] {
        var out: [CGPoint] = []
        p.forEach { el in
            switch el {
            case .move(to: let v), .line(to: let v): out.append(v)
            default: break
            }
        }
        return out
    }

    /// 스파크라인 좌표 — 시각은 첫 점 기준 0→폭, 사용률은 아래(0%)→위(100%). 꼭짓점 수는 점 수 + 채움 닫기
    func testUsageSparklinePaths() {
        let points: [[Double]] = [[0, 0], [60, 100], [120, 50]]
        let (line, area) = UsageSparkline.paths(points, size: CGSize(width: 120, height: 26))
        let lp = vertices(line)
        XCTAssertEqual(lp.count, 3)
        XCTAssertEqual(lp.first?.x ?? -1, 0, "첫 점은 왼쪽 끝")
        XCTAssertEqual(lp.first?.y ?? -1, 26, "0% 는 아래")
        XCTAssertEqual(lp[1].y ?? -1, 0, "100% 는 위")
        XCTAssertEqual(lp[2].x ?? -1, 120, "마지막 점은 오른쪽 끝")
        let ap = vertices(area)
        XCTAssertTrue(ap.count >= 5, "채움은 아래 두 점을 더해 닫는다")
        // 점이 2개 미만이거나 크기가 0이면 빈 경로
        XCTAssertTrue(UsageSparkline.paths([[0, 10]], size: CGSize(width: 120, height: 26)).line.isEmpty)
        XCTAssertTrue(UsageSparkline.paths(points, size: .zero).line.isEmpty)
        // 범위 밖 사용률은 잘라 낸다 — 150% 는 위(0), -20% 는 아래(26)
        let clipped = UsageSparkline.paths([[0, 150], [60, -20]], size: CGSize(width: 60, height: 26))
        XCTAssertEqual(vertices(clipped.line).first?.y ?? -1, 0)
        XCTAssertEqual(vertices(clipped.line)[1].y ?? -1, 26)
    }

    // ---- 계약 JSON 디코딩 ----------------------------------------------------------------

    func testDecodesContractExample() throws {
        let report = try decode(#"""
        { "fetched_at": 1732600000,
          "providers": [ {
            "id": "zai", "name": "Z.AI Coding Plan",
            "kind": "zai",
            "state": "ok",
            "error": null,
            "updated_at": 1732600000,
            "windows": [ {
              "kind": "session",
              "label": "5시간",
              "used_percent": 61.0, "used": 320, "total": 524,
              "resets_at": 1732620000, "window_minutes": 300,
              "pace": { "expected_percent": 58.0, "eta_at": 1732615000, "lasts_to_reset": true, "stage": "on_track" }
            } ] } ] }
        """#)
        XCTAssertEqual(report.fetchedAt, 1_732_600_000)
        XCTAssertEqual(report.providers.count, 1)
        let p = try XCTUnwrap(report.providers.first)
        XCTAssertEqual(p.id, "zai")
        XCTAssertEqual(p.name, "Z.AI Coding Plan")
        XCTAssertEqual(p.kind, "zai")
        XCTAssertEqual(p.state, "ok")
        XCTAssertNil(p.error)
        XCTAssertEqual(p.updatedAt, 1_732_600_000)
        XCTAssertEqual(p.windows.count, 1)
        let w = try XCTUnwrap(p.windows.first)
        XCTAssertEqual(w.kind, "session")
        XCTAssertEqual(w.label, "5시간")
        XCTAssertEqual(w.usedPercent, 61)
        XCTAssertEqual(w.used, 320)
        XCTAssertEqual(w.total, 524)
        XCTAssertEqual(w.resetsAt, 1_732_620_000)
        XCTAssertEqual(w.windowMinutes, 300)
        let pace = try XCTUnwrap(w.pace)
        XCTAssertEqual(pace.expectedPercent, 58)
        XCTAssertEqual(pace.etaAt, 1_732_615_000)
        XCTAssertEqual(pace.lastsToReset, true)
        XCTAssertEqual(pace.stage, "on_track")
    }

    func testDecodeToleratesMissingAndNullFields() throws {
        // 보고에 아무것도 없거나 모양이 달라도 빈 보고로 끝난다
        for json in ["{}", #"{"fetched_at": null, "providers": null}"#, #"{"providers": "oops"}"#] {
            let report = try decode(json)
            XCTAssertNil(report.fetchedAt, json)
            XCTAssertTrue(report.providers.isEmpty, json)
        }
        let report = try decode(#"""
        { "providers": [
            { "id": "p1", "name": "첫 연결", "kind": "claude", "state": "error", "error": "token expired",
              "updated_at": null, "windows": null },
            { "windows": [ { "kind": "weekly", "label": "주간", "used": "many", "pace": {} } ] }
        ] }
        """#)
        XCTAssertNil(report.fetchedAt)
        XCTAssertEqual(report.providers.count, 2)
        let first = report.providers[0]
        XCTAssertEqual(first.error, "token expired")
        XCTAssertTrue(first.windows.isEmpty, "창이 null 이면 빈 목록")
        let bare = report.providers[1]
        XCTAssertEqual(bare.id, "")
        XCTAssertEqual(bare.name, "")
        XCTAssertEqual(bare.kind, "")
        XCTAssertEqual(bare.state, "error", "상태가 없으면 정상으로 보이지 않는다")
        XCTAssertNil(bare.updatedAt)
        XCTAssertEqual(UsageLogic.state(bare.state), .failed)
        let w = try XCTUnwrap(bare.windows.first)
        XCTAssertEqual(w.label, "주간")
        XCTAssertNil(w.used, "숫자가 아닌 값은 비운다")
        XCTAssertNil(w.usedPercent)
        XCTAssertNil(w.resetsAt)
        XCTAssertNil(w.windowMinutes)
        let pace = try XCTUnwrap(w.pace, "빈 pace 도 객체는 온다")
        XCTAssertNil(pace.expectedPercent)
        XCTAssertNil(pace.etaAt)
        XCTAssertNil(pace.lastsToReset)
        XCTAssertNil(pace.stage)
    }

    func testDecodeAcceptsDecimalNumbers() throws {
        let report = try decode(#"""
        { "fetched_at": 1732600000.5, "providers": [ {
            "id": "zai", "name": "Z", "kind": "zai", "state": "ok",
            "windows": [ { "kind": "session", "label": "5시간", "used_percent": 61.25, "resets_at": 1732620000.0,
                           "window_minutes": 300.0, "pace": { "expected_percent": 58.5 } } ] } ] }
        """#)
        XCTAssertEqual(report.fetchedAt, 1_732_600_000.5)
        let w = try XCTUnwrap(report.providers[0].windows.first)
        XCTAssertEqual(w.usedPercent, 61.25)
        XCTAssertEqual(w.resetsAt, 1_732_620_000)
        XCTAssertEqual(w.windowMinutes, 300)
        XCTAssertEqual(w.pace?.expectedPercent, 58.5)
    }

    func testUnknownKindAndStateAreKeptAndTreatedAsFailure() throws {
        let report = try decode(#"{"providers":[{"id":"x","name":"X","kind":"openai","state":"rate_limited"}]}"#)
        let p = try XCTUnwrap(report.providers.first)
        XCTAssertEqual(p.kind, "openai", "모르는 종류는 값만 보존")
        XCTAssertEqual(p.state, "rate_limited")
        XCTAssertEqual(UsageLogic.state(p.state), .failed, "모르는 상태는 정상으로 보이지 않는다")
    }

    // ---- 남은 시간 · 초기화 · 소진 예상 문구 ------------------------------------------------

    func testDurationUsesTheLargestUnitsAndDropsZeroOnes() {
        XCTAssertNil(UsageLogic.duration(59), "1분 미만은 단위로 못 말한다")
        XCTAssertNil(UsageLogic.duration(-3600))
        XCTAssertNil(UsageLogic.duration(.nan))
        XCTAssertEqual(UsageLogic.duration(60), "1분")
        XCTAssertEqual(UsageLogic.duration(3599), "59분")
        XCTAssertEqual(UsageLogic.duration(3600), "1시간")
        XCTAssertEqual(UsageLogic.duration(2 * 3600 + 13 * 60 + 59), "2시간 13분")
        XCTAssertEqual(UsageLogic.duration(86_400), "1일")
        XCTAssertEqual(UsageLogic.duration(3 * 86_400 + 5 * 3600), "3일 5시간")
        XCTAssertNotNil(UsageLogic.duration(1e18), "비정상적으로 큰 값에도 죽지 않는다")
    }

    func testResetText() {
        let base = now.timeIntervalSince1970
        XCTAssertEqual(UsageLogic.resetText(base + 2 * 3600 + 13 * 60, now: now), "2시간 13분 뒤 초기화")
        XCTAssertEqual(UsageLogic.resetText(base + 86_400 + 3 * 3600, now: now), "1일 3시간 뒤 초기화", "주간 창")
        XCTAssertEqual(UsageLogic.resetText(base + 45, now: now), "곧 초기화", "1분 미만")
        XCTAssertEqual(UsageLogic.resetText(base - 600, now: now), "곧 초기화", "지난 시각")
        XCTAssertNil(UsageLogic.resetText(nil, now: now), "초기화 시각이 없으면 줄을 세우지 않는다")
    }

    func testPaceLines() {
        let base = now.timeIntervalSince1970
        XCTAssertNil(UsageLogic.pace(nil, now: now))
        // 초기화까지 충분
        XCTAssertEqual(UsageLogic.pace(UsagePace(lastsToReset: true, stage: "on_track"), now: now), .enough)
        XCTAssertEqual(UsageLogic.pace(UsagePace(lastsToReset: true, stage: "ahead"), now: now), .enough,
                       "기준선보다 앞서도 초기화까지 충분하면 충분")
        // 기준선보다 느리게
        XCTAssertEqual(UsageLogic.pace(UsagePace(lastsToReset: true, stage: "behind"), now: now), .behind)
        XCTAssertEqual(UsageLogic.pace(UsagePace(stage: "BEHIND_SLOW"), now: now), .behind, "소진 여부를 모르면 단계만으로")
        // 초기화 전에 소진
        XCTAssertEqual(UsageLogic.pace(UsagePace(etaAt: base + 3600 + 20 * 60, lastsToReset: false), now: now), .runsOutIn("1시간 20분"))
        XCTAssertEqual(UsageLogic.pace(UsagePace(etaAt: base + 30, lastsToReset: false), now: now), .runsOut, "소진 시각이 지났다")
        XCTAssertEqual(UsageLogic.pace(UsagePace(lastsToReset: false, stage: "behind"), now: now), .runsOut, "시각을 모르면 사실만")
        // 소진 여부를 모르고 단계도 평범하면 아무 말도 하지 않는다
        XCTAssertNil(UsageLogic.pace(UsagePace(expectedPercent: 58, etaAt: base + 9999, stage: "on_track"), now: now))
        // 문구
        XCTAssertEqual(UsageLogic.PaceLine.enough.text, "지금 페이스면 초기화까지 충분합니다")
        XCTAssertEqual(UsageLogic.PaceLine.behind.text, "여유 있게 쓰고 있습니다 — 지금 페이스면 초기화까지 충분합니다")
        XCTAssertEqual(UsageLogic.PaceLine.runsOutIn("1시간 20분").text, "지금 페이스면 약 1시간 20분 뒤 소진 예상")
        XCTAssertEqual(UsageLogic.PaceLine.runsOut.text, "지금 페이스면 초기화 전에 소진될 예정입니다")
        XCTAssertTrue(UsageLogic.PaceLine.runsOutIn("1분").warns, "소진 예상은 주의 색")
        XCTAssertTrue(UsageLogic.PaceLine.runsOut.warns)
        XCTAssertFalse(UsageLogic.PaceLine.enough.warns)
        XCTAssertFalse(UsageLogic.PaceLine.behind.warns)
    }

    func testUpdatedAgo() {
        let base = now.timeIntervalSince1970
        XCTAssertEqual(UsageLogic.updatedAgo(base, now: now), "방금 업데이트")
        XCTAssertEqual(UsageLogic.updatedAgo(base + 5000, now: now), "방금 업데이트", "시계가 앞서 가도 같다")
        XCTAssertEqual(UsageLogic.updatedAgo(base - 60, now: now), "업데이트 1분 전")
        XCTAssertEqual(UsageLogic.updatedAgo(base - 5 * 60 - 30, now: now), "업데이트 5분 전")
        XCTAssertEqual(UsageLogic.updatedAgo(base - 3 * 3600, now: now), "업데이트 3시간 전")
        XCTAssertEqual(UsageLogic.updatedAgo(base - 2 * 86_400 - 3600, now: now), "업데이트 2일 전")
        XCTAssertNil(UsageLogic.updatedAgo(nil, now: now))
    }

    func testReferenceTimeFallsBackToTheNewestProvider() {
        XCTAssertNil(UsageLogic.referenceTime(nil))
        XCTAssertNil(UsageLogic.referenceTime(UsageReport()))
        let providers = [UsageProvider(id: "a", updatedAt: 100), UsageProvider(id: "b", updatedAt: 300), UsageProvider(id: "c")]
        XCTAssertEqual(UsageLogic.referenceTime(UsageReport(providers: providers)), 300, "보고 시각이 없으면 가장 늦게 받은 제공자")
        XCTAssertEqual(UsageLogic.referenceTime(UsageReport(fetchedAt: 50, providers: providers)), 50, "보고 시각이 있으면 그것")
    }

    // ---- 퍼센트 · 막대 · 상태 · 종류 ------------------------------------------------------

    func testPercentTextBarAndLevels() {
        XCTAssertEqual(UsageLogic.percentText(61.0), "61%")
        XCTAssertEqual(UsageLogic.percentText(61.04), "61%")
        XCTAssertEqual(UsageLogic.percentText(7.5), "7.5%")
        XCTAssertEqual(UsageLogic.percentText(12.34), "12.3%")
        XCTAssertEqual(UsageLogic.percentText(0), "0%")
        XCTAssertNil(UsageLogic.percentText(nil))
        // 사용률이 없으면 사용량/총량으로
        XCTAssertEqual(UsageLogic.usedPercent(UsageWindow(usedPercent: 61, used: 1, total: 2)), 61)
        XCTAssertEqual(UsageLogic.usedPercent(UsageWindow(used: 1, total: 4)), 25)
        XCTAssertEqual(UsageLogic.usedPercent(UsageWindow(usedPercent: .infinity, used: 1, total: 2)), 50, "쓸 수 없는 사용률은 버린다")
        XCTAssertNil(UsageLogic.usedPercent(UsageWindow(used: 1, total: 0)), "총량 0 으로 나누지 않는다")
        XCTAssertEqual(UsageLogic.barValue(nil), 0)
        XCTAssertEqual(UsageLogic.barValue(-5), 0)
        XCTAssertEqual(UsageLogic.barValue(120), 100)
        XCTAssertEqual(UsageLogic.barValue(61.5), 61.5)
        XCTAssertEqual(UsageLogic.level(nil), .normal)
        XCTAssertEqual(UsageLogic.level(69.9), .normal)
        XCTAssertEqual(UsageLogic.level(70), .caution)
        XCTAssertEqual(UsageLogic.level(90), .critical)
    }

    func testStateLabelsAndKindNotes() {
        XCTAssertEqual(UsageLogic.stateLabel("ok"), "정상")
        XCTAssertEqual(UsageLogic.stateLabel("error"), "오류")
        XCTAssertEqual(UsageLogic.stateLabel("unsupported"), "지원 안 함")
        XCTAssertEqual(UsageLogic.stateLabel("login_required"), "로그인 필요")
        XCTAssertEqual(UsageLogic.stateLabel(""), "오류", "상태가 없으면 정상으로 보이지 않는다")
        XCTAssertEqual(UsageLogic.state("unsupported"), .unsupported)
        XCTAssertEqual(UsageLogic.state("login_required"), .loginRequired)
        // 종류 설명은 이름이 이미 그 종류를 말하고 있으면 붙이지 않는다
        XCTAssertEqual(UsageLogic.kindNote("zai", name: "코딩 플랜"), "Z.AI")
        XCTAssertNil(UsageLogic.kindNote("zai", name: "Z.AI Coding Plan"))
        XCTAssertNil(UsageLogic.kindNote("ZAI", name: "glm-4.6"))
        XCTAssertEqual(UsageLogic.kindNote("alibaba", name: "회사 플랜"), "Alibaba Cloud")
        XCTAssertNil(UsageLogic.kindNote("alibaba", name: "Qwen Coding"))
        XCTAssertNil(UsageLogic.kindNote("claude", name: "Claude Pro"))
        XCTAssertNil(UsageLogic.kindNote("unsupported", name: "로컬"), "미지원 종류는 설명을 붙이지 않는다")
        XCTAssertNil(UsageLogic.kindNote("openai", name: "로컬"), "모르는 종류")
    }

    // ---- 사이드바 · 화면 소스 ---------------------------------------------------------------

    func testSidebarListsUsageBelowActivityAndScreenKeepsItsRules() throws {
        let manage = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/XitaManage")
        let sidebar = try String(contentsOf: manage.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        func row(_ title: String) -> Int {
            guard let r = sidebar.range(of: "navRow(\"\(title)\"") else { return -1 }
            return sidebar.distance(from: sidebar.startIndex, to: r.lowerBound)
        }
        XCTAssertGreaterThan(row("활동"), 0)
        XCTAssertGreaterThan(row("AI 사용량"), row("활동"), "'활동' 바로 아래 'AI 사용량'")
        XCTAssertGreaterThan(row("검색"), row("AI 사용량"))
        XCTAssertTrue(sidebar.contains("case .usage?:"), "선택하면 사용량 화면이 열린다")

        let screen = try String(contentsOf: manage.appendingPathComponent("Views/UsageView.swift"), encoding: .utf8)
        XCTAssertFalse(screen.contains("provider.error"), "오류 원문은 화면에 보이지 않는다")
        XCTAssertTrue(screen.contains(".textSelection(.enabled)"), "글은 드래그로 선택할 수 있다")
        XCTAssertTrue(screen.contains("Task.sleep(for: .seconds(60))"), "화면이 보이는 동안 60초마다 다시 읽는다")
    }

    // ---- 화면 (실제 창에서 오류 없이 그려진다) ----------------------------------------------

    /// 고정 보고 — 상태 4가지와 창(5시간·주간·월간·잔액)을 다 넣는다. 시각은 지금을 기준으로 한다
    private func fixture(now: Double) -> UsageReport {
        UsageReport(fetchedAt: now - 180, providers: [
            UsageProvider(id: "zai", name: "Z.AI Coding Plan", kind: "zai", state: "ok", updatedAt: now - 180, windows: [
                UsageWindow(kind: "session", label: "5시간", usedPercent: 61, used: 320, total: 524,
                            resetsAt: now + 2 * 3600 + 13 * 60, windowMinutes: 300,
                            pace: UsagePace(expectedPercent: 58, etaAt: now + 999_999, lastsToReset: true, stage: "on_track")),
                UsageWindow(kind: "weekly", label: "주간", usedPercent: 93.4, resetsAt: now + 2 * 86_400 + 3 * 3600,
                            pace: UsagePace(expectedPercent: 80, etaAt: now + 3600 + 20 * 60, lastsToReset: false, stage: "ahead")),
                UsageWindow(kind: "monthly", label: "월간", usedPercent: 12, resetsAt: now + 5 * 86_400,
                            pace: UsagePace(expectedPercent: 30, lastsToReset: true, stage: "behind")),
                UsageWindow(kind: "balance", label: "잔액"),
            ]),
            UsageProvider(id: "qwen", name: "회사 플랜", kind: "alibaba", state: "error", error: "401 Unauthorized: key sk-test-secret"),
            UsageProvider(id: "claude", name: "Claude", kind: "claude", state: "login_required"),
            UsageProvider(id: "local", name: "로컬 모델", kind: "unsupported", state: "unsupported"),
        ])
    }

    /// 실제 창(NSHostingView)에 올려 `.task` 가 한 번 돌고 나서 PNG 로 그린다 (DeskTests 와 같은 방식).
    /// 모양을 미리 정한다 — 그래야 머리(제목·새로 고침)까지 다시 그려져 그림에 남는다
    @MainActor
    private func render(_ loader: @escaping @Sendable (Bool) throws -> UsageReport, name: String, dark: Bool = false) async throws -> Data {
        let size = NSSize(width: 1180, height: 760)
        let host = NSHostingView(rootView: UsageView(selection: .constant(.usage), fetch: loader)
            .frame(width: size.width, height: size.height))
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        defer { win.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 600_000_000)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "\(name) render failed")
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), "\(name) png failed")
        try png.write(to: URL(fileURLWithPath: "/tmp/xita-usage-\(name).png"))
        return png
    }

    /// 제공자 카드(상태 4가지·창 4개, 밝게·어둡게)·연결 없음·읽기 실패 화면이 오류 없이 그려지고 서로 다르다
    @MainActor
    func testScreenRendersProviderCardsEmptyAndFailedStates() async throws {
        _ = NSApplication.shared
        let report = fixture(now: Date().timeIntervalSince1970)
        let filled = try await render({ _ in report }, name: "screen")
        XCTAssertGreaterThan(filled.count, 20_000, "사용량 화면이 비어 보인다")
        _ = try await render({ _ in report }, name: "screen-dark", dark: true)
        let empty = try await render({ _ in UsageReport() }, name: "empty")
        let failed = try await render({ _ in throw XitaBridgeError.invalidResponse }, name: "failed")
        XCTAssertNotEqual(filled, empty, "연결된 제공자가 없으면 다른 화면이다")
        XCTAssertNotEqual(filled, failed, "읽기에 실패하면 다른 화면이다")
        XCTAssertNotEqual(empty, failed, "연결 없음과 읽기 실패는 다른 화면이다")
    }

    /// 조회할 수 없거나 로그인이 필요할 때의 안내는 제공자 종류대로 — Alibaba 토큰 플랜(bl CLI) 과 Claude 구독은 사정이 다르다
    func testNoticeNamesTheRightLoginOrToolForEachProviderKind() {
        XCTAssertEqual(
            UsageLogic.notice(kind: "alibaba", state: .loginRequired),
            "bl CLI 로그인이 필요합니다 (bl auth login --console)"
        )
        XCTAssertEqual(UsageLogic.notice(kind: "claude", state: .loginRequired), "Claude Code 로그인이 필요합니다")
        XCTAssertTrue(UsageLogic.notice(kind: "alibaba", state: .unsupported).contains("bl CLI"))
        XCTAssertEqual(
            UsageLogic.notice(kind: "opencode-free", state: .unsupported),
            "이 모델 연결은 사용량 조회를 지원하지 않습니다"
        )
        XCTAssertEqual(UsageLogic.notice(kind: "zai", state: .ok), "")
    }
}
