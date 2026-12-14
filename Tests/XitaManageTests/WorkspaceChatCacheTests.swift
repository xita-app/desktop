import XCTest
import SwiftUI
@testable import XitaManage
import XitaAgent

/// 제품 채팅 캐시가 저장소 폴더를 따라간다 (사용자 2026-11-28): 같은 폴더면 같은 대화, 폴더가 바뀌면 새 대화, 응답 중이면 유지
@MainActor
final class WorkspaceChatCacheTests: XCTestCase {
    func testSameFolderKeepsSession() {
        let store = WorkspaceStore.shared
        let a = store.chat(product: "chat-cache-same", root: "/tmp/chat-cache-a")
        let b = store.chat(product: "chat-cache-same", root: "/tmp/chat-cache-a")
        XCTAssertTrue(a === b, "같은 폴더면 같은 대화를 유지한다")
    }

    func testRootChangeReplacesSession() {
        let store = WorkspaceStore.shared
        let a = store.chat(product: "chat-cache-move", root: "/tmp/chat-cache-a")
        let b = store.chat(product: "chat-cache-move", root: "/tmp/chat-cache-b")
        XCTAssertFalse(a === b, "폴더가 바뀌면 새 대화로 갈아탄다")
        XCTAssertEqual(b.cwd, "/tmp/chat-cache-b")
        let c = store.chat(product: "chat-cache-move", root: nil)
        XCTAssertFalse(b === c, "폴더가 없어져도 갈아탄다")
        XCTAssertNil(c.cwd)
    }

    func testBusyTurnKeepsSession() {
        let store = WorkspaceStore.shared
        let a = store.chat(product: "chat-cache-busy", root: "/tmp/chat-cache-a")
        a.busy = true
        let b = store.chat(product: "chat-cache-busy", root: "/tmp/chat-cache-b")
        XCTAssertTrue(a === b, "응답 중에는 턴을 끊지 않게 유지한다")
        a.busy = false
        let c = store.chat(product: "chat-cache-busy", root: "/tmp/chat-cache-b")
        XCTAssertFalse(a === c, "응답이 끝나면 새 폴더로 갈아탄다")
        XCTAssertEqual(c.cwd, "/tmp/chat-cache-b")
    }
}