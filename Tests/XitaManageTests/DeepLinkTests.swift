import XCTest
@testable import XitaManage

/* xita:// deep link 파싱·id 검증 단위 테스트 (새, 2026-12-07)
 * 확인하는 것: notify 는 전과 같은 모양으로 나오고, terminal·session·run 은 id 규칙([A-Za-z0-9_-] 1~128자)을
 *   넘기면 그 대상으로도, 못 넘기면 nil 로 거절한다. 터미널 탭 id 정규화(WorkspaceStore.terminalID)도 같은 규칙
 *   안에 있어야 한다 — 셸 env 에 넣은 id 로 온 URL 이 같은 탭을 가리켜야 하니까. */
final class DeepLinkTests: XCTestCase {
    func testNotifyUnchanged() {
        let link = TerminalNotifier.parse("xita://notify?title=%EB%81%9D&message=%EB%81%97&run=abc-123")
        guard case .notify(let q)? = link else { return XCTFail("notify 가 아니면 실패: \(String(describing: link))") }
        XCTAssertEqual(q["title"], "끝")
        XCTAssertEqual(q["message"], "끗")
        XCTAssertEqual(q["run"], "abc-123")
    }

    func testTerminalSessionRunParse() {
        XCTAssertEqual(TerminalNotifier.parse("xita://terminal?id=sample-app"), .terminal("sample-app"))
        XCTAssertEqual(TerminalNotifier.parse("xita://session?id=s_1-2"), .session("s_1-2"))
        XCTAssertEqual(TerminalNotifier.parse("xita://run?id=r3"), .run("r3"))
    }

    func testBadIdOrHostIsNil() {
        // id 없음·빈 id·공백·한글·128자 너머는 전부 거절
        XCTAssertNil(TerminalNotifier.parse("xita://terminal"))
        XCTAssertNil(TerminalNotifier.parse("xita://terminal?id="))
        XCTAssertNil(TerminalNotifier.parse("xita://session?id=a%20b"))
        XCTAssertNil(TerminalNotifier.parse("xita://session?id=%EA%B0%80%EB%82%98%EB%8B%A4"))
        XCTAssertNil(TerminalNotifier.parse("xita://run?id=\(String(repeating: "x", count: 129))"))
        // xita scheme 이 아니거나 아는 host 가 아니면 nil 이다
        XCTAssertNil(TerminalNotifier.parse("https://example.com/xita://terminal?id=a"))
        XCTAssertNil(TerminalNotifier.parse("xita://anything?id=a"))
        XCTAssertNil(TerminalNotifier.parse("not a url"))
    }

    func testValidIDBounds() {
        XCTAssertTrue(TerminalNotifier.validID("a"))
        XCTAssertTrue(TerminalNotifier.validID("A9-_"))
        XCTAssertTrue(TerminalNotifier.validID(String(repeating: "z", count: 128)))
        XCTAssertFalse(TerminalNotifier.validID(""))
        XCTAssertFalse(TerminalNotifier.validID(String(repeating: "z", count: 129)))
        XCTAssertFalse(TerminalNotifier.validID("a b"))
        XCTAssertFalse(TerminalNotifier.validID("a.b"))
        XCTAssertFalse(TerminalNotifier.validID("한글"))
    }

    @MainActor
    func testTerminalIDSanitizesIntoValidID() {
        // 제품 id 는 보통 이미 안전한 모양 — 그대로 통과
        XCTAssertEqual(WorkspaceStore.terminalID("sample-app"), "sample-app")
        // 그 밖의 문자는 '-' 로, 128자 이상은 잘라서, 빈 값은 "tab"
        let messy = WorkspaceStore.terminalID("a b.c/한글")
        XCTAssertTrue(TerminalNotifier.validID(messy), "\(messy)")
        XCTAssertEqual(messy, "a-b-c---")
        let long = WorkspaceStore.terminalID(String(repeating: "q", count: 200))
        XCTAssertEqual(long.count, 128)
        XCTAssertEqual(WorkspaceStore.terminalID(""), "tab")
        // 정규화된 id 는 parse 가 같은 탭으로 되돌려 받는 모양이어야 한다
        XCTAssertEqual(TerminalNotifier.parse("xita://terminal?id=\(WorkspaceStore.terminalID("sample-app"))"),
                       .terminal("sample-app"))
    }
}