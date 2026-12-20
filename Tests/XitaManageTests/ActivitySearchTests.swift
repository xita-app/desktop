import XCTest
import XitaCoreBridge
@testable import XitaManage

/// 활동·검색 화면 (소유자 2026-11-16) — 웹 #/activity·#/search 를 앱에 이식하며 만든 순수 계산을 확인한다.
/// 데몬 API 왕복은 웹·데몬 쪽 테스트가 이미 같은 스펙(`/v1/portfolio/search`·`changelog`·`sync`)을 검사한다.
final class ActivitySearchTests: XCTestCase {
    // ---- 검색: 종류 라벨 · 결과 → 화면 (웹 searchHref 와 같은 규칙) --------------------

    func testKindLabelsMatchWeb() {
        XCTAssertEqual(SearchLogic.kindLabel("product"), "제품")
        XCTAssertEqual(SearchLogic.kindLabel("change"), "할 일")
        XCTAssertEqual(SearchLogic.kindLabel("artifact"), "문서")
        XCTAssertEqual(SearchLogic.kindLabel("workbench"), "메모")
        XCTAssertEqual(SearchLogic.kindLabel("decision"), "결정")
        XCTAssertEqual(SearchLogic.kindLabel("reference"), "참고 자료")
        XCTAssertEqual(SearchLogic.kindLabel("unknown_kind"), "unknown_kind", "모르는 종류는 그대로")
    }

    func testSearchTargetMatchesWebRules() {
        func hit(_ kind: String, id: String = "x", product: String? = nil, portfolio: Bool = false) -> SearchHit {
            SearchHit(kind: kind, id: id, name: "이름", product: product, portfolio: portfolio, snippet: "조각")
        }
        // 제품은 그 제품 화면으로
        XCTAssertEqual(SearchLogic.target(hit("product", id: "novel")), .product("novel"))
        // 메모·할 일은 웹보다 바로 그 항목을 연다
        XCTAssertEqual(SearchLogic.target(hit("workbench", id: "m1")), .workbench("m1"))
        XCTAssertEqual(SearchLogic.target(hit("change", id: "c1")), .change("c1"))
        // 포트폴리오 문서는 문서 화면에서 본문을 연다 (제품에 딸린 artifact 는 제품으로)
        XCTAssertEqual(SearchLogic.target(hit("artifact", id: "runbook", portfolio: true)), .doc("runbook"))
        XCTAssertEqual(SearchLogic.target(hit("artifact", id: "spec", product: "novel")), .product("novel"))
        // 제품에 딸린 결정·출시·마일스톤은 제품 화면으로, 제품 없는 기록은 문서 목록으로
        XCTAssertEqual(SearchLogic.target(hit("decision", product: "novel")), .product("novel"))
        XCTAssertEqual(SearchLogic.target(hit("milestone", product: "novel")), .product("novel"))
        XCTAssertEqual(SearchLogic.target(hit("release", product: "novel")), .product("novel"))
        XCTAssertEqual(SearchLogic.target(hit("insight", product: "" )), .docs)
        XCTAssertEqual(SearchLogic.target(hit("capability", product: nil)), .docs)
    }

    // ---- 활동: 날짜 묶음 · 이벤트 라벨 --------------------------------------------------

    private func commit(_ date: String, product: String, hash: String) -> ChangelogEntry {
        ChangelogEntry(product: product, app: product, hash: hash, when: "\(date) 10:0\(hash.last!)", date: date, author: "t", title: "커밋 \(hash)")
    }

    func testChangelogGroupsByDateNewestFirstKeepsOrder() {
        let entries = [
            commit("2026-11-15", product: "a", hash: "1"),
            commit("2026-11-16", product: "a", hash: "2"),
            commit("2026-11-15", product: "b", hash: "3"),
            commit("2026-11-16", product: "b", hash: "4"),
        ]
        let days = ActivityLogic.grouped(entries)
        XCTAssertEqual(days.map(\.date), ["2026-11-16", "2026-11-15"], "최근 날짜 먼저")
        XCTAssertEqual(days[0].rows.map(\.rowId), ["a/2", "b/4"], "데몬이 준 시각 역순 그대로")
        XCTAssertEqual(days[1].rows.count, 2)
        XCTAssertTrue(ActivityLogic.grouped([]).isEmpty)
    }

    func testChangelogGroupsByDateThenProjectPreservingRecencyOrder() {
        let entries = [
            commit("2026-11-16", product: "b", hash: "4"),
            commit("2026-11-16", product: "a", hash: "3"),
            commit("2026-11-16", product: "b", hash: "2"),
            commit("2026-11-15", product: "a", hash: "1"),
        ]
        let days = ActivityLogic.groupedByProject(entries)
        XCTAssertEqual(days.map(\.date), ["2026-11-16", "2026-11-15"])
        XCTAssertEqual(days[0].count, 3)
        XCTAssertEqual(days[0].projects.map(\.product), ["b", "a"], "같은 날짜 안에서 최근 커밋 프로젝트 먼저")
        XCTAssertEqual(days[0].projects[0].rows.map(\.rowId), ["b/4", "b/2"], "프로젝트 안 커밋 순서 유지")
        XCTAssertEqual(days[0].projects[1].rows.map(\.rowId), ["a/3"])
        XCTAssertEqual(days[1].projects.map(\.product), ["a"])
        XCTAssertTrue(ActivityLogic.groupedByProject([]).isEmpty)
    }

    func testEventLabelsMatchWeb() {
        XCTAssertEqual(ActivityLogic.label("CHANGE_CREATED"), "할 일 생성")
        XCTAssertEqual(ActivityLogic.label("MAJOR_DECISION"), "결정")
        XCTAssertEqual(ActivityLogic.label("RELEASED"), "출시")
        XCTAssertEqual(ActivityLogic.label("PORTFOLIO_SYNCED"), "전체 동기화", "웹에는 없는 전체 동기화 이벤트도 앱은 라벨로 보여 준다")
        XCTAssertEqual(ActivityLogic.label("SOMETHING_NEW"), "SOMETHING_NEW")
    }

    // ---- 작업표 해석 -------------------------------------------------------------------

    func testDeployJobParseAndRunning() {
        let job = DeployJob.parse([
            "id": "deploy-1", "product": "portfolio-sync", "track": "sync",
            "status": "running", "log": ["✓ xita: Already up to date."],
        ])
        XCTAssertTrue(job.running)
        XCTAssertEqual(job.log, ["✓ xita: Already up to date."])
        XCTAssertFalse(DeployJob.parse(["id": "d2", "status": "done"]).running)
        // 필드가 빠져도 깨지지 않는다
        XCTAssertEqual(DeployJob.parse([:]).id, "")
    }
}
