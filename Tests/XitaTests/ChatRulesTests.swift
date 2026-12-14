import AppKit
import XCTest
@testable import XitaAgent

/* 채팅 표시 규칙 회귀 가드 (새, 2026-11-14)
 * xita 웹·xita cli 와 글자 그대로 같아야 하는 문구·기준(ChatRules)과, 그 규칙을 쓰는 세션 동작을 화면 없이 확인한다.
 * 변경 이유: 채팅 표시·입력 규칙 회귀 검증 (소유자 2026-11-14). 영향 범위: 테스트뿐. */
@MainActor
final class ChatRulesTests: XCTestCase {
    private func call(_ name: String, path: String? = nil) -> ChatItem {
        var c = ChatItem(.tool, "→ \(name)")
        c.tool = name
        c.path = path
        return c
    }

    private func result(_ name: String, ok: Bool = true) -> ChatItem {
        var c = ChatItem(ok ? .tool : .error, "← \(name) \(ok ? "OK" : "ERROR") · 1줄 2자")
        c.tool = name
        return c
    }

    // MARK: 시간 글자 · 진행 줄

    func testDurationAndClock() {
        XCTAssertEqual(ChatRules.duration(ms: 0), "1초", "최소 1초")
        XCTAssertEqual(ChatRules.duration(ms: 1499), "1초")
        XCTAssertEqual(ChatRules.duration(ms: 1500), "2초", "반올림")
        XCTAssertEqual(ChatRules.duration(ms: 59_400), "59초")
        XCTAssertEqual(ChatRules.duration(ms: 59_500), "1분", "나머지 초가 없으면 분만")
        XCTAssertEqual(ChatRules.duration(ms: 61_000), "1분 1초")
        XCTAssertEqual(ChatRules.duration(ms: 3_599_000), "59분 59초")
        XCTAssertEqual(ChatRules.duration(ms: 3_600_000), "1시간")
        XCTAssertEqual(ChatRules.duration(ms: 3_660_000), "1시간 1분")
        XCTAssertEqual(ChatRules.duration(ms: 7_230_000), "2시간", "시간 위에서는 초를 쓰지 않는다")
        XCTAssertEqual(ChatRules.clock(0), "0:00")
        XCTAssertEqual(ChatRules.clock(75.9), "1:15", "초는 내림")
        XCTAssertEqual(ChatRules.clock(3725), "62:05")
        XCTAssertEqual(ChatRules.workingLine(5), "작업 중 · 0:05")
    }

    // MARK: 도구 묶음 머리

    func testToolGroupHeaderKindsOrderAndEditPaths() {
        let children = [
            call("agent"), call("read_file"), call("grep"), call("shell"),
            call("edit_file", path: "a.swift"), call("edit_file", path: "a.swift"), call("write_file", path: "b.swift"),
            call("mcp__aside__exec"), call("job_kill"), call("xita_work"),
        ]
        XCTAssertEqual(ChatRules.toolGroupHeader(children, busy: false),
                       "3건 탐색함 · 명령 2개 실행함 · 파일 2개 수정함 · 하위 작업 1개 마침 · 도구 1개 씀",
                       "종류 차례 고정 · 수정은 서로 다른 path 수")
        XCTAssertEqual(ChatRules.toolGroupHeader([call("edit_file"), call("edit_file")], busy: false), "파일 2개 수정함",
                       "path 를 못 읽은 호출은 하나씩 센다")
        XCTAssertEqual(ChatRules.toolGroupHeader([], busy: false), "도구 1개 씀", "아무 것도 못 세면")
    }

    func testToolGroupHeaderRunningFailedAndResultsOnly() {
        let pending = [call("read_file"), call("shell"), result("read_file")]
        XCTAssertEqual(ChatRules.toolGroupHeader(pending, busy: true), "1건 탐색 중 · 명령 1개 실행 중", "결과 없는 호출 + 응답 중 = 진행형")
        XCTAssertEqual(ChatRules.toolGroupHeader(pending, busy: false), "1건 탐색함 · 명령 1개 실행함", "응답이 끝났으면 완료형")
        let done = [call("shell"), result("shell", ok: false), call("agent"), result("agent")]
        XCTAssertEqual(ChatRules.toolGroupHeader(done, busy: true), "명령 1개 실행함 · 하위 작업 1개 마침 · 1개 실패", "결과가 다 왔으면 완료형")
        XCTAssertEqual(ChatRules.toolGroupHeader([call("web_fetch")], busy: true), "1건 탐색 중")
        XCTAssertEqual(ChatRules.toolGroupHeader([call("agent")], busy: true), "하위 작업 1개 진행 중")
        XCTAssertEqual(ChatRules.toolGroupHeader([call("edit_file", path: "x")], busy: true), "파일 1개 수정 중")
        XCTAssertEqual(ChatRules.toolGroupHeader([call("todo_write")], busy: true), "도구 1개 쓰는 중")
        // 이어가기 transcript: 결과(←) 줄만 — 도구 이름은 줄 글에서 읽는다
        let replay = ChatItem.foldToolLines([
            ChatItem(line: Line(kind: "tool", text: "← edit_file Ok · 30자")),
            ChatItem(line: Line(kind: "tool", text: "← edit_file Ok · 20자")),
            ChatItem(line: Line(kind: "tool", text: "← glob Error · 3자")),
        ])
        XCTAssertEqual(replay[0].text, "1건 탐색함 · 파일 2개 수정함 · 1개 실패", "결과 수로 센다")
    }

    /// 응답 중에 들어온 묶음은 진행형이다가 결과가 오면 완료형, 턴이 끝나면(closeTurn) 남은 진행형도 완료형으로
    func testSessionGroupHeaderFollowsBusy() {
        let s = ChatSession(daemon: { nil })
        s.busy = true
        s.handle(SSE.Event(name: "tool/call", data: #"{"name":"grep","arguments":"{\"pattern\":\"x\"}"}"#))
        XCTAssertEqual(s.items.last?.text, "1건 탐색 중")
        s.handle(SSE.Event(name: "tool/result", data: #"{"name":"grep","outcome":"OK","content":"a"}"#))
        XCTAssertEqual(s.items.last?.text, "1건 탐색함")
        XCTAssertEqual(s.items.last?.children.first?.tool, "grep", "줄에 도구 이름을 담는다")
    }

    // MARK: 도구 인자 가리기

    func testRedactArguments() {
        XCTAssertEqual(ChatRules.redactArguments(#"{"path": "a"}"#), #"{"path": "a"}"#, "바꿀 것이 없으면 원문 그대로")
        XCTAssertEqual(ChatRules.redactArguments(#"{"path":"a","Api_Key":"sk-1","opts":{"github_token":"t","n":3}}"#),
                       #"{"path":"a","Api_Key":"[redacted]","opts":{"github_token":"[redacted]","n":3}}"#,
                       "비밀 키는 대소문자 무시·`_이름` 으로 끝남, 안쪽 객체도, 키 차례는 그대로")
        XCTAssertEqual(ChatRules.redactArguments(#"{"X-Api-Key":"k","max_tokens":64}"#),
                       #"{"X-Api-Key":"[redacted]","max_tokens":64}"#, "`-` 는 `_` 로 맞춰 보고, 이름이 낱말 안에 든 것은 두기")
        XCTAssertEqual(ChatRules.redactArguments(#"{"cookie":["a","b"],"authorization":null}"#),
                       #"{"cookie":"[redacted]","authorization":"[redacted]"}"#, "값 모양과 관계없이 가린다")
        let long = String(repeating: "가", count: 81)
        let exact = String(repeating: "a", count: 80)
        XCTAssertEqual(ChatRules.redactArguments(#"{"path":"f","content":"\#(long)","old_string":"\#(exact)"}"#),
                       #"{"path":"f","content":"[81자]","old_string":"\#(exact)"}"#, "80자를 넘을 때만 [N자]")
        XCTAssertEqual(ChatRules.redactArguments(#"{"new_string":"a\nb\"\#(String(repeating: "c", count: 80))"}"#), #"{"new_string":"[84자]"}"#,
                       "이스케이프를 푼 글자 수")
        XCTAssertEqual(ChatRules.redactArguments("ls -la"), "ls -la", "JSON 이 아니면 그대로")
        XCTAssertEqual(ChatRules.redactArguments(#"{"token":"x""#), #"{"token":"x""#, "깨진 JSON 도 그대로")

        let s = ChatSession(daemon: { nil })
        let args = #"{"path":"a.txt","content":"\#(String(repeating: "z", count: 100))","password":"p"}"#
        let payload = try! JSONSerialization.data(withJSONObject: ["name": "write_file", "arguments": args])
        s.handle(SSE.Event(name: "tool/call", data: String(decoding: payload, as: UTF8.self)))
        XCTAssertEqual(s.items.last?.children.first?.text, #"→ write_file {"path":"a.txt","content":"[100자]","password":"[redacted]"}"#)
        XCTAssertEqual(s.items.last?.children.first?.path, "a.txt", "수정 개수용 path")
    }

    // MARK: 변경 파일 · 도구 결과

    func testFileChangeParseMergeAndText() throws {
        let edited = try XCTUnwrap(ChatRules.fileChange("edited /r/src/a.swift (+3 -1) · 2 replacements\n@@ -1 +1 @@\n-a\n+b"))
        XCTAssertEqual(edited, ChatRules.FileChange(path: "/r/src/a.swift", added: 3, deleted: 1))
        XCTAssertEqual(ChatRules.fileChange("created /r/new file.md (+10 -0)")?.path, "/r/new file.md", "경로에 빈칸이 있어도")
        XCTAssertEqual(ChatRules.fileChange("overwrote b (+1 -2)")?.deleted, 2)
        XCTAssertNil(ChatRules.fileChange("read 3 lines\nedited x (+1 -1)"), "첫 줄만 본다")
        let merged = ChatRules.mergeChanges([
            .init(path: "a", added: 1, deleted: 2), .init(path: "b", added: 5, deleted: 0), .init(path: "a", added: 3, deleted: 1),
        ])
        XCTAssertEqual(merged.map(\.path), ["a", "b"], "처음 나온 차례")
        XCTAssertEqual(ChatRules.changeHeader(merged), "파일 2개 변경 · +9 \u{2212}3")
        XCTAssertEqual(ChatRules.changeRow(merged[0]), "a +4 \u{2212}3")
    }

    func testToolOutputAndDiffTone() {
        let many = (1...250).map { "줄 \($0)" }.joined(separator: "\n")
        let tail = ChatRules.toolOutput(name: "shell", content: many, failed: false)
        XCTAssertEqual(tail?.split(separator: "\n").count, 200, "shell 은 끝 200줄")
        XCTAssertTrue(tail?.hasSuffix("줄 250") == true)
        XCTAssertEqual(ChatRules.toolOutput(name: "edit_file", content: "edited a (+1 -0)\n+x", failed: false), "edited a (+1 -0)\n+x")
        XCTAssertEqual(ChatRules.toolOutput(name: "grep", content: "boom", failed: true), "boom", "실패는 복사용으로 담는다")
        XCTAssertNil(ChatRules.toolOutput(name: "grep", content: "a", failed: false), "그 밖은 담지 않는다")
        XCTAssertEqual(ChatRules.diffTone("+added"), .added)
        XCTAssertEqual(ChatRules.diffTone("-gone"), .removed)
        XCTAssertEqual(ChatRules.diffTone("+++ b/x"), .context, "머리는 빼고")
        XCTAssertEqual(ChatRules.diffTone("--- a/x"), .context)
        XCTAssertEqual(ChatRules.diffTone("@@ -1 +1 @@"), .context)

        let s = ChatSession(daemon: { nil })
        s.handle(SSE.Event(name: "tool/result", data: #"{"name":"edit_file","outcome":"OK","content":"edited /r/a.swift (+2 -1)\n@@"}"#))
        XCTAssertEqual(s.items.last?.children.first?.change, ChatRules.FileChange(path: "/r/a.swift", added: 2, deleted: 1), "결과에서 변경 파일을 읽는다")
    }

    // MARK: 턴 과정 접기

    private func tools(_ names: String...) -> ChatItem {
        var g = ChatItem(.tool, "")
        g.children = names.map { call($0) }
        g.text = ChatRules.toolGroupHeader(g.children, busy: false)
        return g
    }

    func testTurnPlanFoldsProcessAndKeepsErrorsOutside() {
        let user = ChatItem(.user, "해줘")
        let think = ChatItem(.reasoning, "생각")
        let group = tools("read_file")
        let mid = ChatItem(.assistant, "중간 답")
        let err = ChatItem(.error, "한 번 실패")
        let note = ChatItem(.notice, "다시 시도 1")
        let final = ChatItem(.assistant, "마지막 답")
        let items = [user, think, group, mid, err, note, final]

        let done = ChatRules.turnPlan(items, busy: false, overrides: [:])
        XCTAssertEqual(done.headers[think.id]?.key, user.id, "머리는 첫 과정 항목 앞")
        XCTAssertEqual(done.headers[think.id]?.open, false, "마지막 답으로 끝나면 접는다")
        XCTAssertEqual(done.hidden, [think.id, group.id, mid.id, note.id], "추론·도구·중간 답·안내를 숨긴다")
        XCTAssertFalse(done.hidden.contains(err.id), "오류 줄은 머리 밖")
        XCTAssertFalse(done.hidden.contains(final.id), "마지막 답은 보인다")
        XCTAssertEqual(done.turnCopy, [final.id], "답이 둘 이상인 턴의 마지막 답에 턴 복사")
        XCTAssertEqual(done.fork, final.id, "대화의 마지막 답에 갈라치기")
        XCTAssertNil(done.retry)

        let running = ChatRules.turnPlan(items, busy: true, overrides: [:])
        XCTAssertEqual(running.headers[think.id]?.open, true, "응답 중에는 펼쳐 둔다")
        XCTAssertEqual(running.headers[think.id]?.running, true)
        XCTAssertTrue(running.hidden.isEmpty)
        XCTAssertNil(running.fork, "응답 중에는 갈라치기 없음")

        let opened = ChatRules.turnPlan(items, busy: false, overrides: [user.id: true])
        XCTAssertEqual(opened.headers[think.id]?.open, true, "사람이 연 턴은 그대로 둔다")
        XCTAssertTrue(opened.hidden.isEmpty)
    }

    func testTurnPlanErrorEndNoProcessAndTwoTurns() {
        let u1 = ChatItem(.user, "첫 말")
        let a1 = ChatItem(.assistant, "바로 답")
        let u2 = ChatItem(.user, "둘째 말")
        let g2 = tools("shell")
        let e2 = ChatItem(.error, "연결 실패")
        let plan = ChatRules.turnPlan([u1, a1, u2, g2, e2], busy: false, overrides: [:])
        XCTAssertNil(plan.headers[a1.id], "과정이 없으면 머리가 없다")
        XCTAssertEqual(plan.headers[g2.id]?.open, true, "오류로 끝난 턴은 접지 않는다")
        XCTAssertEqual(plan.retry, e2.id, "마지막 턴이 오류로 끝나면 다시 시도")
        XCTAssertNil(plan.fork, "마지막 턴에 답이 없으면 갈라치기 없음")
        XCTAssertTrue(plan.turnCopy.isEmpty)
    }

    func testTurnPlanChangedFilesUnderLastAnswerOnlyWhenDone() {
        let u = ChatItem(.user, "고쳐")
        var g = ChatItem(.tool, "")
        var r1 = result("edit_file")
        r1.change = ChatRules.FileChange(path: "/r/a", added: 2, deleted: 1)
        var r2 = result("write_file")
        r2.change = ChatRules.FileChange(path: "/r/a", added: 1, deleted: 0)
        g.children = [call("edit_file", path: "/r/a"), r1, call("write_file", path: "/r/a"), r2]
        let a = ChatItem(.assistant, "고쳤다")
        let plan = ChatRules.turnPlan([u, g, a], busy: false, overrides: [:])
        XCTAssertEqual(plan.changes[a.id] ?? [], [ChatRules.FileChange(path: "/r/a", added: 3, deleted: 1)], "경로별로 더해 마지막 답 아래")
        XCTAssertTrue(ChatRules.turnPlan([u, g, a], busy: true, overrides: [:]).changes.isEmpty, "응답 중에는 두지 않는다")
    }

    /// 시각은 늘 풀포맷(YYYY-MM-DD HH:mm) — 상대 표기는 스크롤 버퍼에서 날이 바뀌면 틀려진다
    func testWhenStampIsFullFormat() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let now = Date()
        XCTAssertEqual(ChatRules.when(now, now: now), f.string(from: now))
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        XCTAssertEqual(ChatRules.when(yesterday, now: now), f.string(from: yesterday))
        XCTAssertFalse(ChatRules.when(yesterday, now: now).contains("어제"))
    }

    /// 이어가기 기록 턴: 멤버 줄의 로그 시각으로 끝·소요를 내 머리에 시작–끝을 그린다 (업데이트 전 세션도 리로드하면 보인다)
    func testReplayTurnTitleFromLogTimes() {
        let t0 = Date(timeIntervalSince1970: 1_796_000_000)
        var u = ChatItem(.user, "질문")
        u.at = t0
        u.startedAt = t0
        var a = ChatItem(.assistant, "답")
        a.at = t0.addingTimeInterval(61)
        let plan = ChatRules.turnPlan([u, a], busy: false, overrides: [:])
        guard let h = plan.headers.values.first else { return XCTFail("과정 머리 없음") }
        XCTAssertEqual(h.durationMs, 61_000)
        XCTAssertEqual(h.endedAt, t0.addingTimeInterval(61))
        let title = ChatRules.turnTitle(h, now: t0)
        XCTAssertTrue(title.contains("1분 1초 작업함") && title.contains(" – "), title)
    }

    func testTurnAndReasoningTitles() {
        let start = Date(timeIntervalSince1970: 1_000)
        let running = ChatRules.TurnHeader(key: UUID(), open: true, running: true, startedAt: start, endedAt: nil, durationMs: nil)
        XCTAssertEqual(ChatRules.turnTitle(running, now: start.addingTimeInterval(65)), "작업 중 · 1분 5초")
        let done = ChatRules.TurnHeader(key: UUID(), open: false, running: false, startedAt: start, endedAt: start.addingTimeInterval(12), durationMs: 12_000)
        XCTAssertEqual(ChatRules.turnTitle(done, now: start),
                       "\(ChatRules.when(start, now: start)) – \(ChatRules.when(start.addingTimeInterval(12), now: start)) · 12초 작업함")
        let noEnd = ChatRules.TurnHeader(key: UUID(), open: false, running: false, startedAt: start, endedAt: nil, durationMs: 12_000)
        XCTAssertEqual(ChatRules.turnTitle(noEnd, now: start), "12초 작업함", "끝 시각을 모르면 종전 문구")
        let replay = ChatRules.TurnHeader(key: UUID(), open: false, running: false, startedAt: nil, endedAt: nil, durationMs: nil)
        XCTAssertEqual(ChatRules.turnTitle(replay, now: start), "작업 과정", "시간을 모르면(이어가기)")

        XCTAssertEqual(ChatRules.reasoningTitle("첫 줄\n  둘째 줄  \n\n ", live: true, durationMs: nil), "생각 중 — 둘째 줄")
        XCTAssertEqual(ChatRules.reasoningTitle(String(repeating: "가", count: 70), live: true, durationMs: nil),
                       "생각 중 — " + String(repeating: "가", count: 60), "앞 60자")
        XCTAssertEqual(ChatRules.reasoningTitle("", live: true, durationMs: nil), "생각 중")
        XCTAssertEqual(ChatRules.reasoningTitle("x", live: false, durationMs: 3_200), "3초 생각함")
        XCTAssertEqual(ChatRules.reasoningTitle("x", live: false, durationMs: nil), "생각")
    }

    /// 세션: 추론은 추론이 아닌 다음 이벤트에 생각 시간을 남기고, 턴을 시작하면 내 말에 시작 시각이 붙는다
    func testSessionRecordsReasoningDurationAndTurnStart() {
        let s = ChatSession(daemon: { nil })
        s.handle(SSE.Event(name: "reasoning", data: #"{"text":"생각한다"}"#))
        XCTAssertNil(s.items.first?.durationMs)
        s.handle(SSE.Event(name: "text", data: #"{"text":"답"}"#))
        XCTAssertEqual(s.items.first?.kind, .reasoning)
        XCTAssertNotNil(s.items.first?.durationMs, "추론이 아닌 다음 이벤트에 생각 시간")

        let t = ChatSession(daemon: { nil })
        t.items = [ChatItem(.user, "해줘\n[그림 1장]"), ChatItem(.error, "boom")]
        t.sessionID = "s-retry"
        t.retryLast()
        XCTAssertEqual(t.items.last?.text, "해줘", "다시 시도는 그림 꼬리 없이 같은 말")
        XCTAssertNotNil(t.items.last?.startedAt, "턴을 시작하면 내 말에 시작 시각")
        XCTAssertTrue(t.busy)
    }

    func testTurnAnswersJoinsAssistantTextsOfThatTurn() {
        let s = ChatSession(daemon: { nil })
        let a1 = ChatItem(.assistant, "하나")
        let a2 = ChatItem(.assistant, "둘")
        s.items = [ChatItem(.user, "q1"), a1, ChatItem(.tool, "묶음"), a2, ChatItem(.user, "q2"), ChatItem(.assistant, "셋")]
        XCTAssertEqual(s.turnAnswers(of: a2.id), "하나\n\n둘")
        XCTAssertEqual(s.turnAnswers(of: a1.id), "하나\n\n둘")
    }

    // MARK: 알림 · 초안 · 다시 붙기

    func testAlertsOncePerTurnEndAndApproval() {
        let s = ChatSession(daemon: { nil })
        var sent: [(ChatRules.Alert, String)] = []
        s.alertSender = { sent.append(($0, $1)) }
        s.sessions = [SessionRow(id: "s1", title: "빌드 고치기\n둘째 줄")]
        s.sessionID = "s1"
        s.handle(SSE.Event(name: "approval/request", data: #"{"id":"c1","name":"shell","summary":"$ ls"}"#))
        s.handle(SSE.Event(name: "summary", data: #"{"session":"s1","provider":"p","model":"m","reason":"Completed","steps":1,"context_used":1,"context_window":2}"#))
        s.handle(SSE.Event(name: "error", data: #"{"error":"늦은 오류"}"#))
        XCTAssertEqual(sent.map { $0.1 }, ["빌드 고치기: 승인을 기다립니다", "빌드 고치기: 응답을 마쳤습니다"], "턴의 끝은 한 번만")
        XCTAssertEqual(s.approvals.count, 1)
        XCTAssertEqual(ChatRules.alertBody("새 대화", .failed), "새 대화: 오류로 멈췄습니다")
    }

    func testDraftSavedPerSessionAndRemovedWhenEmpty() throws {
        let suite = "xita.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = ChatSession(daemon: { nil })
        s.defaults = defaults
        s.saveDraft("세션 없음")
        XCTAssertNil(defaults.persistentDomain(forName: suite)?.keys.first { $0.hasPrefix("xita.chat.draft.") }, "세션이 없으면 두지 않는다")
        s.sessionID = "abc"
        s.saveDraft("쓰던 글")
        XCTAssertEqual(defaults.string(forKey: "xita.chat.draft.abc"), "쓰던 글")
        s.sessionID = "def"
        XCTAssertEqual(s.loadDraft(), "", "대화마다 따로")
        s.sessionID = "abc"
        XCTAssertEqual(s.loadDraft(), "쓰던 글", "대화를 다시 열면 되살린다")
        s.saveDraft("")
        XCTAssertNil(defaults.object(forKey: "xita.chat.draft.abc"), "보내서 비면 지운다")
    }

    func testBackoffDoublesUpToThirtySeconds() {
        var d = 1.0
        var seen: [Double] = []
        for _ in 0..<7 {
            seen.append(d)
            d = ChatSession.nextBackoff(d)
        }
        XCTAssertEqual(seen, [1, 2, 4, 8, 16, 30, 30])
    }

    // MARK: 붙여넣기 · 인용

    func testPasteTokensExpandOnlyKeptOnes() {
        XCTAssertEqual(ChatRules.lineCount("a\nb\n"), 2, "끝 줄바꿈은 빈 줄로 치지 않는다")
        XCTAssertEqual(ChatRules.lineCount("a"), 1)
        XCTAssertFalse(ChatRules.isLongPaste((1...19).map(String.init).joined(separator: "\n")))
        XCTAssertTrue(ChatRules.isLongPaste((1...20).map(String.init).joined(separator: "\n")), "20줄 이상")
        XCTAssertTrue(ChatRules.isLongPaste(String(repeating: "a", count: 15_000)), "15,000자 이상")
        XCTAssertFalse(ChatRules.isLongPaste(String(repeating: "a", count: 14_999)))
        XCTAssertEqual(ChatRules.pasteToken(3, lines: 42), "[Paste #3 +42 lines]")
        let p1 = ChatRules.Pasted(n: 1, token: "[Paste #1 +20 lines]", body: "원문1")
        let p2 = ChatRules.Pasted(n: 2, token: "[Paste #2 +30 lines]", body: "원문2")
        XCTAssertEqual(ChatRules.expandPastes("봐 [Paste #2 +30 lines] 와 [Paste #1 +20 lines]", [p2, p1]),
                       "봐 [Paste #2 +30 lines] 와 [Paste #1 +20 lines]\n\n<pasted #1>\n원문1\n</pasted>\n\n<pasted #2>\n원문2\n</pasted>",
                       "남은 것만 번호 차례로 끝에 붙인다")
        XCTAssertEqual(ChatRules.expandPastes("봐 [Paste #2 +30 lines]", [p1, p2]), "봐 [Paste #2 +30 lines]\n\n<pasted #2>\n원문2\n</pasted>",
                       "지운 토큰의 원문은 버린다")
        XCTAssertEqual(ChatRules.expandPastes("그냥 말", [p1]), "그냥 말")
    }

    func testAppendingQuote() {
        XCTAssertEqual(ChatRules.appendingQuote("a\nb", to: ""), "> a\n> b\n")
        XCTAssertEqual(ChatRules.appendingQuote("고른 글", to: "앞 글"), "앞 글\n> 고른 글\n")
        XCTAssertEqual(ChatRules.appendingQuote("x\u{2028}y", to: "앞\n"), "앞\n> x\n> y\n", "문단 안 줄바꿈도 줄로")
        XCTAssertEqual(ChatRules.appendingQuote("  \n", to: "그대로"), "그대로", "빈 선택은 무시")
    }

    // MARK: 자동완성

    func testCommandCompletionsAndSessionViewDecoding() throws {
        let json = #"""
        {"status":{},"transcript":[],"status_line":"","models":[],
         "commands":[["/deploy","배포 절차"],["/fork","겹침"]],
         "builtin_commands":[{"name":"/fork","args":"","about":"새 세션으로 복사"},{"name":"/rename","args":"<title>","about":"이름"}]}
        """#
        let view = try JSONDecoder().decode(SessionView.self, from: Data(json.utf8))
        XCTAssertEqual(view.commandHints.map(\.name), ["/deploy", "/fork", "/fork", "/rename"], "사용자 정의 먼저")
        let old = try JSONDecoder().decode(SessionView.self, from: Data(#"{"status":{},"transcript":[],"status_line":"","models":[],"commands":"x"}"#.utf8))
        XCTAssertTrue(old.commandHints.isEmpty, "필드가 없거나 모양이 달라도 화면은 읽는다")

        let all = try XCTUnwrap(ChatRules.commandCompletions("/", view.commandHints))
        XCTAssertEqual(all.map(\.replacement), ["/deploy ", "/fork ", "/rename "], "같은 이름은 하나")
        XCTAssertEqual(ChatRules.commandCompletions("/RE", view.commandHints)?.first?.label, "/rename <title>", "대소문자 무시 · 인자 표시")
        XCTAssertNil(ChatRules.commandCompletions("/fork now", view.commandHints), "빈칸이 생기면 닫는다")
        XCTAssertNil(ChatRules.commandCompletions("fork", view.commandHints))
        XCTAssertEqual(ChatRules.commandCompletions("/zz", view.commandHints), [])
    }

    func testFileCompletionsFromWorkingFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xita-complete-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("src/components"), withIntermediateDirectories: true)
        for p in ["node_modules", ".git", "target"] { try fm.createDirectory(at: dir.appendingPathComponent(p), withIntermediateDirectories: true) }
        for f in ["src/app.ts", "src/App2.ts", "src/base.ts", "README.md", ".env"] { try "x".write(to: dir.appendingPathComponent(f), atomically: true, encoding: .utf8) }
        defer { try? fm.removeItem(at: dir) }

        XCTAssertNil(ChatRules.fileCompletions("그냥 말", cwd: dir.path))
        let top = try XCTUnwrap(ChatRules.fileCompletions("이거 봐 @", cwd: dir.path))
        XCTAssertEqual(top.map(\.label), ["README.md", "src/"], "숨김·.git·node_modules·target 제외, 디렉터리는 /")
        XCTAssertEqual(top.last?.replacement, "이거 봐 @src/", "디렉터리는 이어서 고르게 빈칸 없이")
        let src = try XCTUnwrap(ChatRules.fileCompletions("@src/a", cwd: dir.path))
        XCTAssertEqual(Set(src.map(\.label)), ["app.ts", "App2.ts"], "이름 앞부분(대소문자 무시)")
        XCTAssertEqual(src.first { $0.label == "app.ts" }?.replacement, "@src/app.ts ", "파일은 빈칸까지")
        XCTAssertEqual(ChatRules.atFragment("a @src/x"), "src/x")
        XCTAssertNil(ChatRules.atFragment("a @src/x "), "빈칸 뒤면 끝난 낱말")
        let many = try XCTUnwrap(ChatRules.fileCompletions("@", cwd: "/", listing: { _ in (0..<30).map { "f\($0)" } }, isDirectory: { _ in false }))
        XCTAssertEqual(many.count, 20, "최대 20개")
    }

    // MARK: 답 속 파일 경로

    func testFileLinksResolveAgainstWorkingFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xita-links-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("src/app.ts"), atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: dir) }
        let base = dir.path

        let link = try XCTUnwrap(ChatRules.fileLink("src/app.ts:42", base: base))
        XCTAssertTrue(link.isFileURL)
        XCTAssertEqual(link.path, (dir.appendingPathComponent("src/app.ts").path as NSString).standardizingPath)
        XCTAssertEqual(ChatRules.linkLine(link), 42)
        XCTAssertNotNil(ChatRules.fileLink(dir.appendingPathComponent("src/app.ts").path, base: "/"), "절대 경로")
        XCTAssertNil(ChatRules.fileLink("src/none.ts", base: base), "없는 파일")
        // 폴더도 링크한다 — 누르면 탐색기에서 그 폴더까지 펼친다 (처리메모 10, 2026-11-19)
        let folder = try XCTUnwrap(ChatRules.fileLink("src", base: base), "폴더 경로도 링크한다")
        XCTAssertTrue(folder.isFileURL)
        XCTAssertEqual(folder.path, (dir.appendingPathComponent("src").path as NSString).standardizingPath)
        XCTAssertNil(ChatRules.linkLine(folder), "폴더에는 줄 번호가 없다")
        XCTAssertNil(ChatRules.fileLink("src/none", base: base), "없는 폴더")
        XCTAssertNil(ChatRules.fileLink("2026/11/19", base: base), "날짜는 경로가 아니다")
        XCTAssertNil(ChatRules.fileLink("https://example.com/a.ts", base: base))

        let ranges = ChatRules.pathCandidates("보세요: src/app.ts:3 과 v0.2.0, https://x.io/a.html")
        let words = ranges.map { ("보세요: src/app.ts:3 과 v0.2.0, https://x.io/a.html" as NSString).substring(with: $0) }
        XCTAssertTrue(words.contains("src/app.ts:3"), "\(words)")
        XCTAssertFalse(words.contains { $0.contains("x.io") }, "주소 안은 후보가 아니다: \(words)")

        // 확장자 없는 폴더 경로도 후보다 (끝 슬래시 포함)
        let folderText = "폴더는 src/components/ 와 src/app.ts 입니다"
        let folderWords = ChatRules.pathCandidates(folderText).map { (folderText as NSString).substring(with: $0) }
        XCTAssertTrue(folderWords.contains("src/components/"), "\(folderWords)")
        XCTAssertTrue(folderWords.contains("src/app.ts"), "\(folderWords)")

        // 답 서식 글: 백틱 코드와 맨 글의 실제 파일 경로가 file 링크가 된다
        let s = MDRich.inline("코드 `src/app.ts` 와 맨 글 src/app.ts:7 그리고 없는 src/x.ts", font: .systemFont(ofSize: 14), color: .labelColor, base: base)
        var links: [URL] = []
        s.enumerateAttribute(.link, in: NSRange(location: 0, length: s.length)) { v, _, _ in if let u = v as? URL { links.append(u) } }
        XCTAssertEqual(links.count, 2, "\(links)")
        XCTAssertEqual(links.compactMap(ChatRules.linkLine), [7])
        let plain = MDRich.inline("src/app.ts", font: .systemFont(ofSize: 14), color: .labelColor)
        XCTAssertNil(plain.attribute(.link, at: 0, effectiveRange: nil), "기준 폴더가 없으면(문서 화면) 링크하지 않는다")
    }
}
