import XCTest
import XitaCoreBridge
import SwiftUI
@testable import XitaManage

/// 테마 매핑 · store_tracks 파싱 · 포트폴리오 그룹핑 · xita 웹 주소 (planner 흡수, 2026-10)
@MainActor
final class PortfolioTests: XCTestCase {

    // ---- 화면 테마 ----

    func testAppearanceMapping() {
        XCTAssertNil(AppAppearance.system.colorScheme, "시스템은 nil 이어야 OS 설정을 따른다")
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
        XCTAssertNil(AppAppearance.system.nsAppearanceName)
        XCTAssertEqual(AppAppearance.light.nsAppearanceName, .aqua)
        XCTAssertEqual(AppAppearance.dark.nsAppearanceName, .darkAqua)
        XCTAssertEqual(AppAppearance.allCases.map(\.label), ["시스템", "라이트", "다크"])
        XCTAssertEqual(AppAppearance.storageKey, "xita.appearance")
    }

    func testAppearanceFromUnknownFallsBackToSystem() {
        XCTAssertEqual(AppAppearance.from("dark"), .dark)
        XCTAssertEqual(AppAppearance.from(""), .system)
        XCTAssertEqual(AppAppearance.from("sepia"), .system)
    }

    // ---- store_tracks ----

    func testStoreTracksParsing() {
        XCTAssertEqual(PortfolioCard.parseStoreTracks(#"{"production":104,"internal":2}"#), ["production": 104, "internal": 2])
        // frontmatter 에 따옴표로 감싸 저장된 경우(Rust scalar 는 따옴표를 벗기지 않음)
        XCTAssertEqual(PortfolioCard.parseStoreTracks(#"'{"production":104}'"#), ["production": 104])
        XCTAssertEqual(PortfolioCard.parseStoreTracks(#""{\"beta\":7}""#), ["beta": 7])
        // 문자열 숫자 허용, 비숫자/불리언 무시
        XCTAssertEqual(PortfolioCard.parseStoreTracks(#"{"production":"12","alpha":null,"x":true}"#), ["production": 12])
        // 비었거나 깨진 값 → 빈 맵(카드가 깨지지 않음)
        XCTAssertEqual(PortfolioCard.parseStoreTracks(nil), [:])
        XCTAssertEqual(PortfolioCard.parseStoreTracks(""), [:])
        XCTAssertEqual(PortfolioCard.parseStoreTracks("{broken"), [:])
        XCTAssertEqual(PortfolioCard.parseStoreTracks("null"), [:])
    }

    func testCardFieldsCleanAndArchived() {
        let c = PortfolioCard(id: "lumen", name: "Lumen", fields: [
            "codename": "Lumen", "portfolio": "side-projects", "version": "1.2.0",
            "production_status": "PRODUCTION", "monetization": "\"ads\"", "repo_path": "null",
            "archived": "true", "store_tracks": #"{"production":104}"#,
        ], activeChanges: 3, repoExists: false)
        XCTAssertEqual(c.monetization, "ads", "감싼 따옴표 제거")
        XCTAssertEqual(c.repoPath, "", "null 은 빈 값")
        XCTAssertTrue(c.archived)
        XCTAssertEqual(c.storeProduction, 104)
        XCTAssertEqual(c.activeChanges, 3)
        let none = PortfolioCard(id: "x", name: "X", fields: [:], activeChanges: 0, repoExists: false)
        XCTAssertFalse(none.archived)
        XCTAssertNil(none.storeProduction)
    }

    // ---- 그룹핑 ----

    private func card(_ id: String, portfolio: String = "", archived: Bool = false) -> PortfolioCard {
        PortfolioCard(id: id, name: id, fields: ["portfolio": portfolio, "archived": archived ? "true" : "false"],
                      activeChanges: 0, repoExists: false)
    }

    func testPortfolioGroupingOrder() {
        let groups = PortfolioLogic.groups([
            card("a", portfolio: "zeta"), card("b"), card("c", portfolio: "side-projects"),
            card("d", portfolio: "side-projects", archived: true), card("e", portfolio: "zeta"),
        ])
        XCTAssertEqual(groups.map(\.name), ["side-projects", "zeta", "기타", "보관됨"], "이름순 → 기타 → 보관됨")
        XCTAssertEqual(groups[0].cards.map(\.id), ["c"], "보관된 d 는 portfolio 그룹에서 빠진다")
        XCTAssertEqual(groups[1].cards.map(\.id), ["a", "e"])
        XCTAssertEqual(groups[2].cards.map(\.id), ["b"])
        XCTAssertEqual(groups[3].cards.map(\.id), ["d"])
    }

    func testPortfolioGroupingWithoutPortfolioIsSingleOtherGroup() {
        let groups = PortfolioLogic.groups([card("a"), card("b")])
        XCTAssertEqual(groups.map(\.name), ["기타"], "포트폴리오 필드가 없으면 사이드바는 평면 목록")
        XCTAssertTrue(PortfolioLogic.groups([]).isEmpty)
    }

    // ---- xita 웹 주소 (데몬이 서빙, 토큰은 주소 조각) ----

    func testWebConsoleURLCarriesTokenInFragment() {
        let (base, token) = (XitaBridge.base, XitaBridge.token)
        defer { XitaBridge.base = base; XitaBridge.token = token }
        XitaBridge.base = URL(string: "http://127.0.0.1:4317")!
        XitaBridge.token = "abc"
        XCTAssertEqual(XitaBridge.webConsoleURL()?.absoluteString, "http://127.0.0.1:4317/app/#token=abc")
    }

    // ---- 포트폴리오 응답 해석 (core docs/PORTFOLIO.md 계약) ----

    func testOverviewDecodesContractShape() throws {
        let json = #"""
        {"ok":true,"collected_at":"2026-10-28T09:00:00.120Z","refreshing":false,
         "connections":{"play":true,"admob":true,"admob_client":true},
         "totals":{"products":2,"live":1,"revenue_7d":0.42,"revenue_prev_7d":0.31,"unreleased":1,"in_progress":3,"needs_you":2},
         "products":[{"id":"sample-app","name":"샘플 앱","status":"PRODUCTION","app_type":"ANDROID","app_type_source":"detected",
           "package":"com.x.y","local":{"version_name":"1.4.0","version_code":105,"branch":"main","dirty":0,"last_commit":null},
           "store":{"source":"play","tracks":{"production":104,"internal":105},"version":null,"checked_at":"x","error":null},
           "unreleased":{"builds_ahead":1,"basis":"version_code","since":"104","commits":[{"hash":"a1b2c3d","date":"2026-10-27","title":"fix"}],"count":1,"ready_changes":[]},
           "revenue":{"d7":0.12,"prev7":0.08,"d30":0.4,"impressions7":140,"daily":[0.01,0.02]},
           "vitals":{"crash_rate":0.012,"anr_rate":0.003,"users":230,"issues":[{"cause":"NPE","location":"Main.kt","reports":12,"users":5}]},
           "reviews":{"recent":[{"stars":2,"text":"별로","date":"2026-10-25","lang":"ko"}],"avg_recent":3.8},
           "work":{"idea":3,"plan":1,"build":2,"review":1,"ship_ready":0,"paused":0,"doing":["a"]},
           "milestone":null},
          {"id":"bare","name":"빈 제품"}]}
        """#
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: obj)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let o = try d.decode(PortfolioOverview.self, from: data)
        XCTAssertEqual(o.totals?.revenue7d, 0.42, "숫자로 끝나는 키도 읽혀야 한다")
        XCTAssertEqual(o.totals?.revenuePrev7d, 0.31)
        XCTAssertEqual(o.totals?.needsYou, 2)
        let p = try XCTUnwrap(o.product("sample-app"))
        XCTAssertEqual(p.store?.production, 104)
        XCTAssertEqual(p.local?.versionCode, 105)
        XCTAssertEqual(p.unreleased?.buildsAhead, 1)
        XCTAssertTrue(p.unreleased?.pending ?? false)
        XCTAssertEqual(p.vitals?.crashRate, 0.012)
        XCTAssertEqual(p.reviews?.avgRecent, 3.8)
        XCTAssertEqual(p.work?.inProgress, 3)
        XCTAssertEqual(ProductAttention.of(p)?.color, .red, "크래시율 1% 이상이 가장 급하다")
        XCTAssertNil(o.product("bare")?.store, "모르는 값은 비어 있어도 해석된다")
    }

    func testMoneyAndDeltaWording() {
        XCTAssertEqual(XUI.money(0.004), "$0.004")
        XCTAssertEqual(XUI.money(1.234), "$1.23")
        XCTAssertEqual(XUI.delta(1.5, 1.0)?.0, "지난주보다 ▲ 50%")
        XCTAssertEqual(XUI.delta(0.5, 1.0, than: "이전 30일")?.0, "이전 30일보다 ▼ 50%")
        XCTAssertEqual(XUI.delta(0.2, 0)?.0, "새로 발생")
        XCTAssertEqual(XUI.percent(0.012), "1.20%")
    }

    func testHomeSelectionIsDistinct() {
        XCTAssertNotEqual(AppModel.Selection.home, AppModel.Selection.settings)
        XCTAssertNotEqual(AppModel.Selection?.some(.home), nil)
    }

    // ---- 외부 서비스 응답 해석 (core docs/PORTFOLIO.md 계약) ----

    func testGitHubStatusAndIssuesDecodeContractShape() throws {
        let status = #"""
        {"ok":true,"service":"github","target":"octo/app",
         "prs":[{"key":"#12","title":"Fix login","url":"https://github.com/o/r/pull/12","author":"wj",
                 "branch":"fix/login","draft":false,"updated_at":"2026-11-20",
                 "checks":{"state":"failure","count":3}},
                {"key":"#13","title":"WIP","url":"u2","author":null,"branch":null,"draft":true,
                 "updated_at":null,"checks":null}],
         "runs":[{"key":"9876","name":"CI","status":"completed","conclusion":"success","branch":"main","sha":"a1b2c3d",
                  "url":"u","date":"2026-11-20","actor":"wj"},
                 {"name":"Release","status":"in_progress","conclusion":null,"branch":null,"sha":null,
                  "url":null,"date":null,"actor":null}]}
        """#
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let s = try d.decode(GitHubStatus.self, from: Data(status.utf8))
        XCTAssertEqual(s.target, "octo/app")
        XCTAssertEqual(s.prs?.count, 2)
        XCTAssertEqual(s.prs?.first?.checks?.state, "failure")
        XCTAssertNil(s.prs?.last?.checks, "검사를 읽지 못한 PR 은 칸이 비 있다")
        XCTAssertEqual(s.runs?.first?.sha, "a1b2c3d")
        XCTAssertEqual(s.runs?.first?.id, "9876", "실행 id 로 목록을 그린다")
        XCTAssertNil(s.runs?.last?.conclusion)

        let issues = #"""
        [{"key":"#7","title":"버그","url":"https://github.com/o/r/issues/7","labels":["bug"],
          "created_at":"2026-11-01","state":"open","body":"본문","imported":true,"change":"app-c-abc"},
         {"key":"ENG-3","title":"기능","url":"https://linear.app/t/issue/ENG-3","labels":[],
          "created_at":null,"state":"시작 전","body":null,"imported":false}]
        """#
        let list = try d.decode([ExternalIssue].self, from: Data(issues.utf8))
        XCTAssertEqual(list.first?.change, "app-c-abc", "가져온 이슈는 그 할 일 id 를 싣는다")
        XCTAssertEqual(list.last?.imported, false)
        XCTAssertNil(list.last?.change)
    }

    /// 분리 폴더의 상태 글자와 버튼 조건, 검수 섹션의 말 (데몬 `/v1/worktrees`·`/v1/portfolio/models` 계약, 2026-12-28)
    func testWorktreesAndReviewSectionDecode() throws {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        [{"id":"a","title":"새 기능","product":"app","branch":"xita/a","into":"main","path":"/x","created_ms":1,"commits":2,"dirty":1,"error":"","merging":false,"working":false},
         {"id":"b","title":"","branch":"xita/b","into":"main","commits":0,"dirty":0,"merging":false,"working":false},
         {"id":"c","branch":"xita/c","into":"main","commits":1,"dirty":0,"merging":true,"working":true}]
        """
        let list = try d.decode([Worktree].self, from: Data(json.utf8))
        XCTAssertEqual(list.map(\.stateLabel), ["커밋 2개 · 커밋 전 파일 1개", "바뀐 것 없음", "검증하고 합치는 중…"])
        XCTAssertEqual(list.map(\.name), ["새 기능", "b", "c"])
        XCTAssertEqual(list.map { $0.busy || $0.empty }, [false, true, true], "합치기 버튼이 꺼지는 조건")
        let sections = """
        {"sections":[{"id":"review","label":"검수","follow":"자동 (만든 모델과 다른 계열)"},{"id":"judge","label":"정리","follow":null,"effort":"","default_effort":"low"}]}
        """
        let s = try d.decode(SectionModels.self, from: Data(sections.utf8)).sections
        XCTAssertEqual(s.map(\.defaultEffort), [nil, "low"], "옛 데몬은 섹션 기본 생각 깊이를 주지 않는다")
        XCTAssertEqual(s.map(\.follow), ["자동 (만든 모델과 다른 계열)", nil])
        // 옛 데몬의 실행 줄에는 split 이 없다
        let old = try d.decode([WorkRun].self, from: Data(#"[{"id":"r1","change":"c"}]"#.utf8))
        XCTAssertNil(old[0].split)
    }

    /// 작업 실행이 실패로 끝났음을 화면이 구분한다 (데몬 `/v1/runs` 계약)
    func testWorkRunTellsFailureFromCompletion() throws {
        let json = #"""
        [{"id":"r1-1","change":"c-1","exited":true,"state":"failed","exit_code":3,"exit_signal":null},
         {"id":"r1-2","change":"c-2","exited":true,"state":"completed","exit_code":0,"exit_signal":null},
         {"id":"r1-3","change":"c-3","exited":true,"state":"failed","exit_code":null,"exit_signal":15},
         {"id":"r1-4","change":"c-4","exited":true,"state":"failed","exit_code":null,"exit_signal":null},
         {"id":"r1-5","change":"c-5","exited":false,"state":"running","exit_code":null,"exit_signal":null},
         {"id":"r1-6","change":"c-6","exited":true}]
        """#
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let runs = try d.decode([WorkRun].self, from: Data(json.utf8))

        XCTAssertEqual(runs[0].exitCode, 3, "snake_case 종료 코드가 읽힌다")
        XCTAssertTrue(runs[0].failed)
        XCTAssertEqual(runs[0].endLabel, "실패 (코드 3)")
        XCTAssertFalse(runs[0].running)

        XCTAssertTrue(runs[1].exited ?? false)
        XCTAssertFalse(runs[1].failed, "코드 0 은 실패가 아니다")
        XCTAssertEqual(runs[1].endLabel, "끝남")

        XCTAssertEqual(runs[2].exitSignal, 15)
        XCTAssertEqual(runs[2].endLabel, "실패 (신호 15)", "신호로 죽으면 신호를 보인다")
        XCTAssertEqual(runs[3].endLabel, "실패", "이유를 모르면 실패라고만")

        XCTAssertTrue(runs[4].running)
        XCTAssertFalse(runs[4].failed)

        // state 를 주지 않는 옛 데몬 — 지금과 똑같이 보여야 한다
        XCTAssertNil(runs[5].state)
        XCTAssertFalse(runs[5].failed, "옛 데몬 응답을 실패로 오해하지 않는다")
        XCTAssertEqual(runs[5].endLabel, "끝남")
        XCTAssertFalse(runs[5].running)
    }
}

@MainActor
final class PortfolioModelTests: DaemonCase {
    // ---- 모델 통합: refresh 캐시 ----

    func testRefreshCachesPortfolioCards() throws {
        let model = AppModel(workspaceDir: dir)
        try model.bootstrapDemo()
        try model.updateProduct(id: "novel", fields: [
            .init("portfolio", "side-projects"), .init("codename", "Novel"),
            .init("repo_path", dir), .init("monetization", "ads"),
            .init("production_status", "BETA"),
            .init("store_tracks", #"{"production":104,"internal":2}"#),
        ])
        let c = try XCTUnwrap(model.portfolioCard("novel"))
        XCTAssertEqual(c.portfolio, "side-projects")
        XCTAssertEqual(c.monetization, "ads")
        XCTAssertEqual(c.productionStatus, "BETA")
        XCTAssertEqual(c.storeProduction, 104, "store_tracks JSON 이 정본 왕복 후에도 파싱돼야 한다")
        XCTAssertTrue(c.repoExists, "실제 존재하는 폴더")
        XCTAssertEqual(c.activeChanges, 1, "데모 할 일(IDEA) 1건")
        XCTAssertFalse(c.archived)

        try model.updateProduct(id: "novel", fields: [.init("archived", "true")])
        XCTAssertTrue(try XCTUnwrap(model.portfolioCard("novel")).archived)
        XCTAssertEqual(PortfolioLogic.groups(model.portfolioCards).map(\.name), ["보관됨"])
    }
}
