import Foundation
import XCTest
@testable import XitaAgent

/// 앱을 다시 열 때 어느 대화를 여는가 — 질문·승인 대기를 이어가게 (사용자 처리메모 8, 2026-11-19)
final class ChatRestoreTests: XCTestCase {
    private func row(_ id: String, waiting: Int? = nil, busy: Bool? = nil, empty: Bool? = nil) -> SessionRow {
        var r = SessionRow(id: id, title: id)
        r.waiting = waiting
        r.busy = busy
        r.empty = empty
        return r
    }

    func testWaitingConversationWinsOverRecent() {
        let list = [row("new"), row("ask", waiting: 1), row("old")]
        XCTAssertEqual(ChatSession.firstToOpen(list, cwd: nil, revealed: nil), "ask")
        XCTAssertEqual(ChatSession.firstToOpen(list, cwd: "/tmp/app", revealed: nil), "ask")
    }

    func testBusyConversationIsResumed() {
        let list = [row("new"), row("running", busy: true)]
        XCTAssertEqual(ChatSession.firstToOpen(list, cwd: nil, revealed: nil), "running")
    }

    func testRevealedWins() {
        let list = [row("ask", waiting: 1)]
        XCTAssertEqual(ChatSession.firstToOpen(list, cwd: nil, revealed: "desk"), "desk")
    }

    func testWithoutFolderSkipsEmptyConversations() {
        let list = [row("blank", empty: true), row("real")]
        XCTAssertEqual(ChatSession.firstToOpen(list, cwd: nil, revealed: nil), "real")
        // 폴더가 있으면 전처럼 그 폴더의 최근 대화
        XCTAssertEqual(ChatSession.firstToOpen(list, cwd: "/tmp/app", revealed: nil), "blank")
    }

    func testNoSessionsMeansNewConversation() {
        XCTAssertNil(ChatSession.firstToOpen([], cwd: nil, revealed: nil))
        XCTAssertNil(ChatSession.firstToOpen([row("blank", empty: true)], cwd: nil, revealed: nil))
    }

    func testSessionRowDecodesWaitingFields() throws {
        let json = #"{"sessions":[{"id":"s1","title":"t","waiting":2,"waiting_kind":"question","busy":true,"empty":false},{"id":"s2","title":"u"}]}"#
        let list = try JSONDecoder().decode(SessionList.self, from: Data(json.utf8))
        XCTAssertEqual(list.sessions[0].waiting, 2)
        XCTAssertEqual(list.sessions[0].waitingKind, "question")
        XCTAssertEqual(list.sessions[0].busy, true)
        XCTAssertTrue(list.sessions[0].needsOwner)
        XCTAssertNil(list.sessions[1].waiting, "옛 데몬은 키가 없다")
        XCTAssertFalse(list.sessions[1].needsOwner)
    }
}