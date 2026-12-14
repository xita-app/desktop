import Foundation
import XCTest
@testable import XitaManage

/// 작업 실행 제한 안내를 우리 말로 바꾸는지 (C6, 2026-11-19)
/// 옛 동작: 데몬이 준 영어 문장을 화면마다 제각각 붙였고, 위임 화면은 409 에도 "경로와 쓰기 권한"을 확인하라고 했다.
@MainActor
final class RunLimitNoteTests: XCTestCase {

    private func err(_ msg: String) -> Error {
        NSError(domain: "xita-test", code: 409, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    func testFolderConflictSaysWhichWorkIsRunning() {
        let note = AppModel.runLimitNote(err("HTTP 409: another work session is already running in this folder (iso-a)"))
        XCTAssertEqual(note, "이 폴더에서는 이미 다른 작업이 돌고 있습니다 (iso-a) — 그 작업이 끝나면 다시 시작하세요")
        // 하이픈이 든 실제 할 일 id 도 그대로 보인다
        let hyphen = AppModel.runLimitNote(
            err("HTTP 409: another work session is already running in this folder (c8-d2)"))
        XCTAssertEqual(hyphen, "이 폴더에서는 이미 다른 작업이 돌고 있습니다 (c8-d2) — 그 작업이 끝나면 다시 시작하세요")
    }

    func testOverallLimitAndOtherErrors() {
        XCTAssertEqual(
            AppModel.runLimitNote(err("HTTP 429: too many running work sessions")),
            "동시에 돌릴 수 있는 작업 수를 넘었습니다 — 하나를 끝내고 다시 시작하세요")
        // 그 밖 오류는 화면이 자기 문구를 쓰도록 nil
        XCTAssertNil(AppModel.runLimitNote(err("HTTP 400: /nope: not a directory")))
        XCTAssertNil(AppModel.runLimitNote(err("")))
        XCTAssertNil(AppModel.runLimitNote(NSError(domain: "x", code: 1)))
    }
}