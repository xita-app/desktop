import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 질문 카드·승인 범위 (소유자 2026-11-14): 인자 읽기 · 키 규칙 · 답 본문 · 안내 줄 · 세션 흐름 · 실제 창 키
@MainActor
final class QuestionCardTest: XCTestCase {
    nonisolated static let two = #"{"questions":[{"question":"어느 쪽으로 갈까요?","header":"방향","options":[{"label":"A","description":"첫째 길"},{"label":"B"}]},{"question":"무엇을 켤까요?","options":[{"label":"X"},{"label":"Y"},{"label":"Z"}],"multi_select":true}]}"#
    /// 마우스 테스트용 — 하나 고르기 (이름·설명이 길어 끌어 고를 폭이 있다)
    nonisolated static let drag = #"{"questions":[{"question":"어떻게 진행할까요?","header":"방식","options":[{"label":"빠르게 진행","description":"한 번에 끝낸다"},{"label":"천천히 확인","description":"단계마다 점검한다"}]}]}"#
    /// 마우스 테스트용 — 여러 개 고르기 (누르면 켜고 끌 뿐 보내지 않는다)
    nonisolated static let dragMulti = #"{"questions":[{"question":"무엇을 켤까요?","options":[{"label":"알림","description":"띄우기"},{"label":"소리","description":"울리기"}],"multi_select":true}]}"#

    private func ask(_ args: String = two, id: String = "q1") -> AskQuestion {
        AskQuestion.parse(id: id, arguments: args)!
    }

    private func event(_ name: String, _ obj: [String: Any]) -> SSE.Event {
        var o = obj
        o["type"] = name
        return SSE.Event(name: name, data: String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!)
    }

    // MARK: 인자 읽기

    func testParseReadsQuestions() {
        let q = ask()
        XCTAssertEqual(q.id, "q1")
        XCTAssertEqual(q.items.count, 2)
        XCTAssertEqual(q.items[0], AskQuestion.Item(
            question: "어느 쪽으로 갈까요?", header: "방향",
            options: [AskQuestion.Option(label: "A", description: "첫째 길"), AskQuestion.Option(label: "B", description: nil)],
            multiSelect: false))
        XCTAssertNil(q.items[1].header)
        XCTAssertTrue(q.items[1].multiSelect)
        let blank = AskQuestion.parse(id: "q", arguments: #"{"questions":[{"question":"Q","header":"  ","options":[{"label":"A","description":""},{"label":"B"}]}]}"#)
        XCTAssertNil(blank?.items[0].header, "빈 header 는 없음")
        XCTAssertNil(blank?.items[0].options[0].description, "빈 설명은 없음")
    }

    func testParseRejectsOutOfContract() {
        let two = #"[{"label":"A"},{"label":"B"}]"#
        let one = #"{"question":"Q","options":"# + two + "}"
        let bad = [
            "",
            "not json",
            #"{"questions":[]}"#,
            #"{"questions":["# + Array(repeating: one, count: 5).joined(separator: ",") + "]}",
            #"{"questions":[{"question":"Q","options":[{"label":"A"}]}]}"#,
            #"{"questions":[{"question":"Q","options":[{"label":"A"},{"label":"B"},{"label":"C"},{"label":"D"},{"label":"E"}]}]}"#,
            #"{"questions":[{"question":" ","options":"# + two + "}]}",
            #"{"questions":[{"options":"# + two + "}]}",
            #"{"questions":[{"question":"Q","options":[{"label":"A"},{"label":" "}]}]}"#,
            #"{"questions":[{"question":"Q","options":[{"label":"A"},{"label":"A "}]}]}"#,
        ]
        for args in bad {
            XCTAssertNil(AskQuestion.parse(id: "q", arguments: args), "카드를 띄우면 안 되는 인자: \(args)")
        }
        XCTAssertNotNil(AskQuestion.parse(id: "q", arguments: #"{"questions":["# + Array(repeating: one, count: 4).joined(separator: ",") + "]}"))
    }

    // MARK: 머리 · 안내 줄

    func testTitleAndHint() {
        XCTAssertEqual(QuestionPicker.title(index: 0, count: 1), "질문")
        XCTAssertEqual(QuestionPicker.title(index: 1, count: 3), "질문 2/3")
        XCTAssertEqual(QuestionPicker.hint(multi: false, typing: false, sending: false), "↑↓ 고르기 · ↩ 확정 · 숫자 · Esc 답하지 않기")
        XCTAssertEqual(QuestionPicker.hint(multi: true, typing: false, sending: false), "↑↓ 고르기 · Space 켜고 끄기 · ↩ 확정 · 숫자 · Esc 답하지 않기")
        XCTAssertEqual(QuestionPicker.hint(multi: true, typing: true, sending: false), "↩ 확정 · Esc 목록으로")
        XCTAssertEqual(QuestionPicker.hint(multi: false, typing: false, sending: true), "보내는 중…")
    }

    // MARK: 키 규칙

    /// 하나 고르기 → 다음 질문 · ← 로 돌아가 다시 채움 · 직접 입력(빈 칸은 목록으로) · 여러 개 고르기는 하나 이상 켜야 ↩ 확정
    func testPickerFlow() {
        let q = ask()
        var p = QuestionPicker()
        XCTAssertEqual(p.press(.digit(2), in: q), .move, "숫자는 바로 확정 → 다음 질문")
        XCTAssertEqual(p.index, 1)
        XCTAssertEqual(p.press(.left, in: q), .move)
        XCTAssertEqual(p.index, 0)
        XCTAssertEqual(p.pick, 2, "전에 고른 줄을 다시 채운다")
        XCTAssertEqual(p.press(.left, in: q), .ignore, "첫 질문에서 ← 는 무시")
        XCTAssertEqual(p.press(.digit(4), in: q), .ignore, "선택지 2개 + 직접 입력 = 3번까지")
        XCTAssertEqual(p.press(.space, in: q), .ignore, "하나 고르기에서 Space 는 무시")
        XCTAssertEqual(p.press(.up, in: q), .move)
        XCTAssertEqual(p.press(.up, in: q), .move)
        XCTAssertEqual(p.pick, 3, "맨 위에서 ↑ 는 맨 아래(직접 입력)로")
        XCTAssertEqual(p.press(.enter, in: q), .move)
        XCTAssertEqual(p.custom, "", "직접 입력 줄에서 ↩ 는 칸을 연다")
        XCTAssertEqual(p.submit("   ", in: q), .move)
        XCTAssertNil(p.custom, "빈 칸에서 ↩ 는 목록으로")
        XCTAssertEqual(p.index, 0)
        XCTAssertEqual(p.press(.digit(3), in: q), .move)
        XCTAssertEqual(p.custom, "", "숫자 k+1 도 직접 입력")
        XCTAssertEqual(p.submit(" 둘 다 아님 ", in: q), .move)
        XCTAssertEqual(p.index, 1)
        XCTAssertNil(p.custom)

        // 여러 개 고르기: 하나도 안 켰으면 ↩ 무시, 숫자·Space 로 켜고 끈다
        XCTAssertEqual(p.press(.enter, in: q), .ignore, "하나도 안 골랐으면 확정하지 않는다")
        XCTAssertEqual(p.press(.digit(3), in: q), .move)
        XCTAssertEqual(p.press(.digit(1), in: q), .move)
        XCTAssertEqual(p.press(.digit(1), in: q), .move)
        XCTAssertEqual(p.checked, Set([3]), "다시 누르면 끈다")
        XCTAssertEqual(p.press(.down, in: q), .move)
        XCTAssertEqual(p.pick, 2)
        XCTAssertEqual(p.press(.space, in: q), .move)
        XCTAssertEqual(p.checked, Set([2, 3]))
        XCTAssertEqual(p.press(.enter, in: q), .send([
            .init(selected: [], text: "둘 다 아님"),
            .init(selected: ["Y", "Z"]),
        ]), "마지막 질문을 확정하면 질문 순서대로 보낸다 (켠 것은 선택지 순서대로)")

        // 보낸 뒤(실패해 다시 할 때) ← 로 돌아가면 직접 쓴 말이 칸에 다시 채워지고, 앞으로 가면 켠 것도 그대로
        XCTAssertEqual(p.press(.left, in: q), .move)
        XCTAssertEqual(p.pick, 3)
        XCTAssertEqual(p.choose(3, in: q), .move)
        XCTAssertEqual(p.custom, "둘 다 아님")
        XCTAssertEqual(p.choose(1, in: q), .move, "목록 줄을 누르면 칸을 닫고 그 줄로 확정")
        XCTAssertNil(p.custom)
        XCTAssertEqual(p.index, 1)
        XCTAssertEqual(p.checked, Set([2, 3]))
        XCTAssertEqual(p.press(.escape, in: q), .dismiss, "Esc 는 답하지 않기")
    }

    /// 카드 단추: [확정] 은 ↩ 와 같고, 여러 개 고르기는 하나 이상·직접 입력은 글이 있어야 누를 수 있다 (키보드 없이도 답하게)
    func testConfirmButton() {
        let q = ask()
        var p = QuestionPicker()
        XCTAssertTrue(p.canConfirm(in: q), "하나 고르기는 강조된 줄로 확정할 수 있다")
        XCTAssertEqual(p.confirm(in: q), .move, "강조된 1번으로 확정 → 다음 질문")
        XCTAssertEqual(p.index, 1)
        XCTAssertFalse(p.canConfirm(in: q), "여러 개 고르기는 하나도 안 켰으면 누를 수 없다")
        XCTAssertEqual(p.confirm(in: q), .ignore)
        XCTAssertEqual(p.choose(2, in: q), .move)
        XCTAssertTrue(p.canConfirm(in: q))
        XCTAssertEqual(p.confirm(in: q), .send([.init(selected: ["A"]), .init(selected: ["Y"])]))

        var t = QuestionPicker()
        XCTAssertEqual(t.choose(3, in: q), .move)
        XCTAssertEqual(t.custom, "")
        XCTAssertFalse(t.canConfirm(in: q), "빈 직접 입력은 누를 수 없다")
        t.custom = " 둘 다 "
        XCTAssertEqual(t.confirm(in: q), .move)
        XCTAssertEqual(t.answers[0], .init(selected: [], text: "둘 다"))
        XCTAssertEqual(t.index, 1)
    }

    // MARK: 답 본문 · 안내 줄

    func testAnswerBodyShape() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let answer = ChatSession.QuestionAnswer(id: "q1", answers: [.init(selected: ["A", "B"]), .init(selected: [], text: "직접")])
        XCTAssertEqual(String(data: try enc.encode(answer), encoding: .utf8),
                       #"{"answers":[{"selected":["A","B"]},{"selected":[],"text":"직접"}],"id":"q1"}"#)
        XCTAssertEqual(String(data: try enc.encode(ChatSession.QuestionAnswer(id: "q1", dismiss: true)), encoding: .utf8),
                       #"{"dismiss":true,"id":"q1"}"#)
    }

    func testQuestionMarks() {
        XCTAssertEqual(ChatSession.questionMark([.init(selected: ["B"]), .init(selected: ["X", "Z"]), .init(selected: [], text: "직접 쓴 말")], answered: true),
                       "? 질문 · B / X, Z / 직접 쓴 말")
        XCTAssertEqual(ChatSession.questionMark(nil, answered: true), "? 질문 · 답하지 않음")
        XCTAssertEqual(ChatSession.questionMark(nil, answered: false), "? 질문 · 이미 끝난 질문이라 답이 반영되지 않았습니다")
        XCTAssertEqual(ChatSession.questionMark([.init(selected: ["A"])], answered: false), "? 질문 · 이미 끝난 질문이라 답이 반영되지 않았습니다")
        XCTAssertEqual(ChatSession.questionMark([.init(selected: [], text: String(repeating: "가", count: 70))], answered: true),
                       "? 질문 · " + String(repeating: "가", count: 60) + "…")
        XCTAssertEqual(ChatSession.questionMark([.init(selected: [], text: String(repeating: "나", count: 60))], answered: true),
                       "? 질문 · " + String(repeating: "나", count: 60))
        XCTAssertEqual(ChatRules.alertBody("빌드 고치기", .question), "빌드 고치기: 질문에 답해 주세요")
    }

    // MARK: 승인 범위

    func testApprovalScopeLabels() {
        let scope = "`cargo` 로 시작하는 명령"
        XCTAssertEqual(ApprovalChoice.choices(for: "$ cargo test").map { $0.label(scope: scope) }, [
            "예, 이번만",
            "예, 이 세션 동안 같은 종류는 묻지 않기 · `cargo` 로 시작하는 명령",
            "예, 앞으로 항상 묻지 않기 · `cargo` 로 시작하는 명령",
            "아니요",
            "아니요, 다르게 하라고 말하기",
        ])
        for none: String? in [nil, "", "  "] {
            XCTAssertEqual(ApprovalChoice.choices(for: "$ ls").map { $0.label(scope: none) }, ApprovalChoice.all.map(\.label), "범위가 없으면 그대로")
        }
        let severe = "⚠ 다시 확인: 폴더 통째 삭제: src\n$ rm -rf src"
        XCTAssertEqual(ApprovalChoice.choices(for: severe).map { $0.label(scope: "폴더 통째 삭제") }, [
            "예, 이번만",
            "예, 이 세션 동안 같은 종류는 묻지 않기 · 폴더 통째 삭제",
            "아니요",
            "아니요, 다르게 하라고 말하기",
        ], "심각한 작업은 3번을 숨긴 채로 2번에만 범위")
        XCTAssertEqual(ApprovalChoice.spans("예 · `cargo` 로 시작"),
                       [.init(text: "예 · "), .init(text: "cargo", code: true), .init(text: " 로 시작")])
        XCTAssertEqual(ApprovalChoice.spans("파일 수정 전부"), [.init(text: "파일 수정 전부")])
        XCTAssertEqual(ApprovalChoice.spans("짝 `안 맞음"), [.init(text: "짝 `안 맞음")])
        var picker = ApprovalPicker()
        XCTAssertEqual(picker.press(.left, among: [1, 2, 3, 4, 5]), .ignore, "확인 카드는 ← 를 쓰지 않는다")
        XCTAssertEqual(picker.press(.space, among: [1, 2, 3, 4, 5]), .ignore, "확인 카드는 Space 를 쓰지 않는다")
        XCTAssertEqual(picker.pick, 1)
    }

    // MARK: 세션 흐름

    /// 다시 붙은 지켜보기 (소유자 2026-11-16): 데몬이 다시 보낸 질문은 도구 줄 없이 카드만, 같은 승인 요청은 한 번만
    func testReplayedCardsDoNotRepeatToolLinesOrApprovals() {
        let s = ChatSession(daemon: { nil })
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two, "replay": true]))
        XCTAssertEqual(s.questions.map(\.id), ["q1"], "다시 받은 질문도 카드는 뜬다")
        XCTAssertTrue(s.items.isEmpty, "대화에 도구 줄을 또 쓰지 않는다")
        s.handle(event("tool/call", ["id": "c1", "name": "shell", "arguments": #"{"command":"ls"}"#]))
        XCTAssertFalse(s.items.isEmpty, "실시간 호출은 전처럼 줄을 쓴다")
        s.handle(event("approval/request", ["id": "c1", "name": "shell", "summary": "$ ls"]))
        s.handle(event("approval/request", ["id": "c1", "name": "shell", "summary": "$ ls", "replay": true]))
        XCTAssertEqual(s.approvals.map(\.id), ["c1"], "같은 승인 요청은 한 번만")
    }

    /// 다른 화면이 먼저 답한 카드 (소유자 2026-11-16): card/closed 가 오면 그 id 의 질문·승인 카드만 닫는다
    func testCardClosedFromAnotherScreen() {
        let s = ChatSession(daemon: { nil })
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two]))
        s.handle(event("approval/request", ["id": "c1", "name": "shell", "summary": "$ ls"]))
        s.handle(event("card/closed", ["id": "q1", "kind": "question"]))
        XCTAssertTrue(s.questions.isEmpty, "그 질문 카드가 닫힌다")
        XCTAssertEqual(s.approvals.map(\.id), ["c1"], "다른 id 는 그대로")
        s.handle(event("card/closed", ["id": "c1", "kind": "approval"]))
        XCTAssertTrue(s.approvals.isEmpty)
        XCTAssertNil(s.frontCard)
    }

    func testToolCallOpensCardAndResultClosesIt() {
        let s = ChatSession(daemon: { nil })
        var sent: [(ChatRules.Alert, String)] = []
        s.alertSender = { sent.append(($0, $1)) }
        s.sessions = [SessionRow(id: "s1", title: "빌드 고치기")]
        s.sessionID = "s1"
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two]))
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two]))
        s.handle(event("tool/call", ["id": "q2", "name": "ask_user", "arguments": #"{"questions":[]}"#]))
        s.handle(event("tool/call", ["id": "c3", "name": "shell", "arguments": Self.two]))
        XCTAssertEqual(s.questions.map(\.id), ["q1"], "같은 id 는 한 번, 못 읽는 인자·다른 도구는 카드 없음")
        XCTAssertEqual(sent.map { $0.1 }, ["빌드 고치기: 질문에 답해 주세요"])
        XCTAssertEqual(s.frontCard, .question(s.questions[0]))
        s.handle(event("tool/result", ["id": "q1", "name": "ask_user", "outcome": "OK", "content": "The owner answered:"]))
        XCTAssertTrue(s.questions.isEmpty, "같은 id 의 결과가 오면 닫는다 (다른 화면이 먼저 답해도)")
        XCTAssertNil(s.frontCard)
    }

    func testOlderCardFirstAndApprovalScope() {
        let s = ChatSession(daemon: { nil })
        s.alertSender = { _, _ in }
        s.handle(event("approval/request", ["id": "c1", "name": "shell", "summary": "$ cargo test", "scope": "`cargo` 로 시작하는 명령"]))
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two]))
        XCTAssertEqual(s.approvals.first?.scope, "`cargo` 로 시작하는 명령")
        guard case let .approval(a)? = s.frontCard else { return XCTFail("먼저 온 확인 카드가 앞") }
        XCTAssertEqual(a.id, "c1")
        s.approvals.removeAll()
        guard case let .question(q)? = s.frontCard else { return XCTFail("그다음은 질문 카드") }
        XCTAssertEqual(q.id, "q1")
        s.handle(event("approval/request", ["id": "c2", "name": "shell", "summary": "$ ls", "scope": NSNull()]))
        XCTAssertNil(s.approvals.first?.scope, "scope 가 null 이면 없음")
        guard case .question? = s.frontCard else { return XCTFail("질문이 먼저 왔으므로 질문 카드가 앞") }
    }

    final class Sent {
        var answers: [ChatSession.QuestionAnswer] = []
        var fail = false
        var answered = true
    }

    private func waitFor(_ what: String, _ ok: () -> Bool) async throws {
        for _ in 0..<40 where !ok() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(ok(), what)
    }

    func testAnswerSendsBodyAndLeavesNotice() async throws {
        let s = ChatSession(daemon: { nil })
        s.alertSender = { _, _ in }
        let sent = Sent()
        s.questionSender = { _, a in
            if sent.fail { throw URLError(.cannotConnectToHost) }
            sent.answers.append(a)
            return sent.answered
        }
        s.sessionID = "s1"
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two]))

        // 못 보내면 카드를 두고 카드 안에 오류
        sent.fail = true
        s.answerQuestion(s.questions[0], nil)
        try await waitFor("실패 표시") { s.questionFailure?.id == "q1" && s.answeringQuestion == nil }
        XCTAssertEqual(s.questions.map(\.id), ["q1"])

        // 답 → 본문 · 안내 줄 · 카드 닫힘
        sent.fail = false
        s.answerQuestion(s.questions[0], [.init(selected: ["B"]), .init(selected: ["X", "Z"])])
        try await waitFor("답 보냄") { s.questions.isEmpty && s.answeringQuestion == nil }
        XCTAssertEqual(sent.answers, [ChatSession.QuestionAnswer(id: "q1", answers: [.init(selected: ["B"]), .init(selected: ["X", "Z"])])])
        XCTAssertEqual(s.items.last?.text, "? 질문 · B / X, Z")
        XCTAssertNil(s.questionFailure)

        // 닫기 · 이미 끝난 질문
        s.handle(event("tool/call", ["id": "q2", "name": "ask_user", "arguments": Self.two]))
        sent.answered = false
        s.answerQuestion(s.questions[0], nil)
        try await waitFor("닫기 보냄") { s.questions.isEmpty && s.answeringQuestion == nil }
        XCTAssertEqual(sent.answers.last, ChatSession.QuestionAnswer(id: "q2", dismiss: true))
        XCTAssertEqual(s.items.last?.text, "? 질문 · 이미 끝난 질문이라 답이 반영되지 않았습니다")
    }

    // MARK: 실제 창

    private func send(_ win: NSWindow, _ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: win.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                isARepeat: false, keyCode: code)!
            NSApp.sendEvent(e)
        }
    }

    // MARK: 실제 창 — 마우스

    /// 창에 마우스 이벤트를 보낸다 (드래그: 누름 → 이동 → 놓음, 클릭: 같은 자리 누름·놓음). 커서는 움직이지 않는다.
    /// 키 테스트와 같은 길(`NSApp.sendEvent`) — 앱 이벤트 감시(선택지 누름 판정)는 이 길로만 지나간다
    private func mouse(_ win: NSWindow, _ type: NSEvent.EventType, at p: NSPoint) {
        NSApp.sendEvent(Self.mouseEvent(win, type, at: p))
    }

    private static func mouseEvent(_ win: NSWindow, _ type: NSEvent.EventType, at p: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    /// 창 안의 선택 가능한 글 뷰 — SwiftUI 의 `textSelection` 은 macOS 에서 `AppKitTextInteractionView` 로 그린다 (NSTextView 가 아니다).
    /// 위→아래·왼쪽→오른쪽 순. 글 뷰가 아닌 자리(단추 안 글)는 여기에 없다
    private func selectableTexts(_ v: NSView) -> [(view: NSView, frame: NSRect)] {
        typealias Item = (view: NSView, frame: NSRect)
        var out: [Item] = []
        func walk(_ v: NSView) {
            if type(of: v).description().contains("TextInteraction") {
                out.append((v, v.convert(v.bounds, to: nil)))
                return
            }
            for c in v.subviews { walk(c) }
        }
        walk(v)
        let sorted: [Item] = out.sorted(by: { (a: Item, b: Item) -> Bool in
            let dy = abs(a.frame.minY - b.frame.minY)
            if dy > 3 { return a.frame.minY > b.frame.minY }
            return a.frame.minX < b.frame.minX
        })
        return sorted
    }

    /// 선택지 줄의 글 — 이름·설명·"직접 입력" (질문 글 아래·왼쪽 여백 오른쪽에 그려진다). 위에서부터 [1번 이름, 1번 설명, 2번 이름, 2번 설명, 직접 입력]
    private func optionTexts(_ v: NSView) -> [NSView] {
        let all = selectableTexts(v)
        guard let question = all.filter({ $0.frame.minX < 30 }).max(by: { $0.frame.minY < $1.frame.minY }) else { return [] }
        return all.filter { $0.frame.minY < question.frame.minY - 2 && $0.frame.minX > 60 }.map(\.view)
    }

    /// 질문 카드가 뜬 창 — 카드 키 받개가 첫 응답자인 때까지 기다린다
    private func cardWindow(_ args: String) async throws -> (window: NSWindow, sent: Sent) {
        _ = NSApplication.shared
        let s = ChatSession(cwd: "/tmp/repo") { nil }
        s.alertSender = { _, _ in }
        let sent = Sent()
        s.questionSender = { _, a in
            sent.answers.append(a)
            return true
        }
        let host = NSHostingView(rootView: AnyView(ChatView().environmentObject(s)))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        s.sessionID = "s1"
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": args]))
        try await waitFor("질문 카드가 뜨면 카드 키 받개가 첫 응답자") { win.firstResponder is ApprovalKeyView }
        try await Task.sleep(for: .milliseconds(200))
        return (win, sent)
    }

    /// 선택지 이름·설명은 마우스로 끌어 고를 수 있고(단추 안이라 막혔던 것), 그냥 누르면 여전히 고른다 (소유자 2026-11-25)
    func testOptionTextIsDragSelectableAndAClickStillChooses() async throws {
        let (win, sent) = try await cardWindow(Self.drag)
        defer { win.close() }
        let texts = optionTexts(win.contentView!)
        guard texts.count == 5 else { return XCTFail("선택지 이름·설명·직접 입력이 선택 가능한 글로 그려지지 않았다 (\(texts.count)개)") }
        let card = selectableTexts(win.contentView!)
        XCTAssertGreaterThanOrEqual(card.count, 8, "제목·질문·선택지 글·안내문이 선택 가능하다 (\(card.count)개)")
        let label = texts[0].convert(texts[0].bounds, to: nil)
        let a = NSPoint(x: label.minX + 1, y: label.midY)
        let b = NSPoint(x: label.maxX - 1, y: label.midY)

        // 드래그: 이름 글을 끈다 — 끌기는 누름이 아니므로 답이 가지 않는다 (글 선택 자체는 질문 글과 같은 선택 가능한 Text 의 기능)
        mouse(win, .leftMouseDown, at: a)
        try await Task.sleep(for: .milliseconds(40))
        mouse(win, .leftMouseDragged, at: NSPoint(x: a.x + 4, y: a.y))
        mouse(win, .leftMouseDragged, at: NSPoint(x: label.midX, y: a.y))
        mouse(win, .leftMouseDragged, at: b)
        try await Task.sleep(for: .milliseconds(40))
        mouse(win, .leftMouseUp, at: b)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(sent.answers.isEmpty, "글을 끌면 답이 가지 않는다")

        // 클릭: 움직임 없이 글 위에서 누르면 그 줄을 고른다 — 글 뷰가 마우스를 받아도 누름 감시가 본다
        mouse(win, .leftMouseDown, at: a)
        try await Task.sleep(for: .milliseconds(30))
        mouse(win, .leftMouseUp, at: a)
        try await waitFor("글 위를 그냥 누르면 고른다") { sent.answers.count == 1 }
        XCTAssertEqual(sent.answers.first, ChatSession.QuestionAnswer(id: "q1", answers: [.init(selected: ["빠르게 진행"])]))
    }

    /// 여러 개 고르기: 글 위·글자 아닌 부분(번호)으로 누르면 켜지고, 누른 뒤에도 ↑↓·↩ 은 카드가 계속 받는다
    func testKeysStayWithTheCardAfterClickingAnOption() async throws {
        let (win, sent) = try await cardWindow(Self.dragMulti)
        defer { win.close() }
        let texts = optionTexts(win.contentView!)
        guard texts.count == 5 else { return XCTFail("선택지 이름·설명·직접 입력이 선택 가능한 글로 그려지지 않았다 (\(texts.count)개)") }
        let first = texts[0].convert(texts[0].bounds, to: nil)
        let a = NSPoint(x: first.minX + 3, y: first.midY)
        mouse(win, .leftMouseDown, at: a)
        try await Task.sleep(for: .milliseconds(30))
        mouse(win, .leftMouseUp, at: a)
        try await waitFor("누르면 켜진다 — 아직 보내지 않는다") { win.firstResponder is ApprovalKeyView && sent.answers.isEmpty }
        // 2번 줄의 글자 아닌 부분(번호 자리)
        let second = texts[2].convert(texts[2].bounds, to: nil)
        let n = NSPoint(x: second.minX - 40, y: second.midY)
        mouse(win, .leftMouseDown, at: n)
        try await Task.sleep(for: .milliseconds(30))
        mouse(win, .leftMouseUp, at: n)
        try await Task.sleep(for: .milliseconds(150))
        send(win, "\r", code: 36)
        try await waitFor("↩ 로 보낸다") { sent.answers.count == 1 }
        XCTAssertEqual(sent.answers.first, ChatSession.QuestionAnswer(id: "q1", answers: [.init(selected: ["알림", "소리"])]))
    }

    /// 질문 카드가 입력창 자리에 뜨고 키를 받는다: 숫자로 1번 질문 확정 → 2번 질문에서 숫자·↓·Space 로 켜고 ↩ 로 보내고, 끝나면 입력창이 돌아온다
    func testQuestionCardTakesKeysInWindow() async throws {
        _ = NSApplication.shared
        let s = ChatSession(cwd: "/tmp/repo") { nil }
        s.alertSender = { _, _ in }
        let sent = Sent()
        s.questionSender = { _, a in
            sent.answers.append(a)
            return true
        }
        let host = NSHostingView(rootView: ChatView().environmentObject(s))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(400))
        s.sessionID = "s1"
        XCTAssertNotNil(host.chatInput())
        s.handle(event("tool/call", ["id": "q1", "name": "ask_user", "arguments": Self.two]))
        try await waitFor("질문 카드가 뜨면 카드 키 받개가 첫 응답자") { win.firstResponder is ApprovalKeyView }
        XCTAssertNil(host.chatInput(), "입력창 자리에 카드가 뜬다")

        send(win, "2", code: 19)
        send(win, "3", code: 20)
        send(win, "1", code: 18)
        send(win, String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, flags: [.function, .numericPad])
        send(win, " ", code: 49)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(sent.answers.isEmpty, "켜고 끄기만으로는 보내지 않는다")
        send(win, "\r", code: 36)
        try await waitFor("답 보냄") { sent.answers.count == 1 }
        XCTAssertEqual(sent.answers.first, ChatSession.QuestionAnswer(id: "q1", answers: [.init(selected: ["B"]), .init(selected: ["X", "Y", "Z"])]))
        try await waitFor("카드가 끝나면 입력창이 돌아온다") { host.chatInput() != nil && s.questions.isEmpty }
        XCTAssertEqual(s.items.last?.text, "? 질문 · B / X, Y, Z")
    }
}

private extension NSView {
    /// 채팅 입력창(InputTextView)을 찾는다 (ChatInputTests 의 같은 도우미는 그 파일 안에서만 보인다)
    func chatInput() -> InputTextView? {
        if let t = self as? InputTextView { return t }
        for v in subviews { if let t = v.chatInput() { return t } }
        return nil
    }
}
