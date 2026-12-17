import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/* 도구 묶음 표시 (이식) 회귀 가드
 * 변경 전 정책: 도구 호출·결과가 낱줄로 쌓였다(테스트도 없었다).
 * 변경 후 정책: 연속된 도구 줄이 묶음 하나로 접히고, 답이 오면 끊기고, todo_write 는 펼쳐 둔다.
 *   이어가기(transcript) 낱줄도 foldToolLines 로 같은 모양으로 접힌다. CLI(tui.rs) 와 같은 규칙.
 *   (2026-11-14) 머리는 종류별 문구 "1건 탐색함 · 명령 1개 실행함 · 1개 실패" (ChatRules.toolGroupHeader — xita 웹·xita cli 와 같다).
 * 변경 이유: CLI 의 도구 표시를 앱·웹에 이식 (소유자 요청 2026-11-12). 머리 문구는 종류별 요약 형식으로 개선 (소유자 2026-11-14).
 * 영향 범위: 테스트뿐. */
@MainActor
final class ToolGroupTests: XCTestCase {
    private func tool(_ name: String, _ args: String = "") -> String {
        "{\"name\":\"\(name)\",\"arguments\":\"\(args.replacingOccurrences(of: "\"", with: "\\\""))\"}"
    }

    func testConsecutiveToolsCollapseIntoOneGroup() {
        let s = ChatSession(daemon: { nil })
        s.handle(SSE.Event(name: "tool/call", data: tool("read_file", #"{"path":"src/a.rs"}"#)))
        s.handle(SSE.Event(name: "tool/result", data: #"{"name":"read_file","outcome":"OK","content":"fn main() {}\nprintln"}"#))
        s.handle(SSE.Event(name: "tool/call", data: tool("shell", "ls")))
        s.handle(SSE.Event(name: "tool/result", data: #"{"name":"shell","outcome":"ERROR","content":"boom"}"#))

        XCTAssertEqual(s.items.count, 1, "연속 도구는 묶음 하나")
        let g = s.items[0]
        XCTAssertTrue(g.children.count == 4, "호출 2 + 결과 2")
        XCTAssertEqual(g.text, "1건 탐색함 · 명령 1개 실행함 · 1개 실패")
        XCTAssertFalse(g.open, "기본은 접혀 있다")
        XCTAssertTrue(g.children[0].text.hasPrefix("→ read_file {\"path\""), "호출 줄에 인자가 보인다")
        XCTAssertEqual(g.children[1].text, "← read_file OK · 2줄 20자")
        XCTAssertEqual(g.children[1].detail, "fn main() {}\nprintln", "결과 미리보기")
        XCTAssertEqual(g.children[3].kind, .error, "실패한 결과는 실패 줄")
    }

    func testAssistantBreaksTheGroupAndTodoOpensIt() {
        let s = ChatSession(daemon: { nil })
        s.handle(SSE.Event(name: "tool/call", data: tool("shell", "ls")))
        s.handle(SSE.Event(name: "text", data: "{\"text\":\"중간 답\"}"))
        s.handle(SSE.Event(name: "tool/call", data: tool("todo_write", "[]")))
        s.handle(SSE.Event(name: "tool/result", data: #"{"name":"todo_write","outcome":"OK","content":"- [x] 시작"}"#))

        XCTAssertEqual(s.items.count, 3, "묶음 · 답 · 새 묶음")
        XCTAssertEqual(s.items[0].children.count, 1, "답이 오면 묶음이 끊긴다")
        XCTAssertEqual(s.items[1].kind, .assistant)
        XCTAssertTrue(s.items[2].open, "todo_write 결과가 오면 묶음을 펼쳐 둔다")
        XCTAssertEqual(s.items[2].text, "도구 1개 씀", "todo_write 는 기타")
    }

    func testFoldToolLinesForTranscriptReplay() {
        let line = { ChatItem(line: Line(kind: $0, text: $1)) }
        let folded = ChatItem.foldToolLines([
            line("user", "해줘"),
            line("tool", "← read_file Ok · 120자"),
            line("tool", "← shell Error · 40자"),
            line("assistant", "답"),
            line("tool", "← grep Ok · 3자"),
        ])
        XCTAssertEqual(folded.map(\.kind), [.user, .tool, .assistant, .tool], "tool 줄만 묶인다")
        XCTAssertEqual(folded[1].text, "1건 탐색함 · 명령 1개 실행함 · 1개 실패", "이어가기는 결과(←) 수로 센다")
        XCTAssertEqual(folded[1].children.filter { $0.kind == .error }.count, 1, "Debug 표기 Ok/Error 도 실패로 센다")
        XCTAssertEqual(folded[3].text, "1건 탐색함")
    }

    func testToolPreviewCapsLongOutput() {
        let long = (0..<45).map { String(repeating: "a", count: 500) + "\($0)" }.joined(separator: "\n")
        let p = ChatItem.toolPreview(long)!
        let rows = p.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(rows.count, 41, "40줄 + 남은 줄 수")
        XCTAssertEqual(rows[0].count, 401, "줄마다 400자 + …")
        XCTAssertEqual(rows.last!, "… +5줄")
        XCTAssertNil(ChatItem.toolPreview(""), "빈 결과는 미리보기가 없다")
    }

    /// 묶음 뷰(접힘·펼침·미리보기 줄)가 실제로 그려지는지
    func testGroupRowsRender() {
        let s = ChatSession(daemon: { nil })
        s.handle(SSE.Event(name: "tool/call", data: tool("read_file", #"{"path":"a"}"#)))
        s.handle(SSE.Event(name: "tool/result", data: #"{"name":"read_file","outcome":"OK","content":"내용"}"#))
        s.items[0].open = true
        s.items[0].children[1].open = true
        let host = NSHostingView(rootView: ChatView().environmentObject(s))
        host.frame.size = NSSize(width: 700, height: 500)
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.intrinsicContentSize.width > 0)
    }

    func testSubagentOpensGroupAndUpdatesProgress() {
        let s = ChatSession(daemon: { nil })
        s.handle(SSE.Event(name: "tool/call", data: tool("agent", #"{"description":"코드 조사"}"#)))
        s.handle(SSE.Event(name: "subagent/start", data: #"{"session":"sub-1","kind":"explore","description":"코드 조사"}"#))
        XCTAssertEqual(s.items.count, 1)
        XCTAssertTrue(s.items[0].open, "서브에이전트가 시작되면 묶음을 자동으로 펼쳐 둔다")
        XCTAssertEqual(s.items[0].children.last?.text, "▸ 코드 조사 · 시작")

        s.handle(SSE.Event(name: "subagent/progress", data: #"{"session":"sub-1","steps":2,"tool_calls":3,"last_tool":"read_file","detail":"src/lib.rs"}"#))
        XCTAssertEqual(s.items[0].children.last?.text, "▸ 코드 조사 · 2단계 · 3도구 · read_file src/lib.rs")
    }
}
