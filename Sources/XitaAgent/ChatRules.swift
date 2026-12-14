import Foundation

/* 채팅 표시 규칙 (새, 2026-11-14) — xita 웹·xita cli 와 같은 문구·기준을 한곳에 둔 순수 함수들
 * 변경 전 정책: 도구 묶음 머리는 "도구 N개 · M개 실패" 하나였고, 턴 과정 접기·추론 시간·진행 줄·변경 파일 요약·긴 붙여넣기 토큰·
 *   / · @ 자동완성·답 속 파일 경로 링크 규칙이 없었다. 도구 호출 줄은 인자 JSON 을 그대로(앞 160자) 보였다.
 * 변경 후 정책: 아래 규칙을 화면(ChatViews)·세션(ChatSession)이 같이 쓴다. 문구는 xita 웹·xita cli 와 글자 그대로 같다.
 *   - 도구 묶음 머리: 종류(탐색·실행·수정·위임·기타)별 개수, 진행 중이면 진행형 · 실패 수
 *   - 도구 인자 가리기: 비밀 키 값은 [redacted], 긴 본문(content·old_string·new_string 80자 초과)은 [N자]
 *   - 턴 과정 접기: 마지막 답 앞의 추론·도구·중간 답·안내를 머리 하나 아래 (오류 줄은 밖)
 *   - 시간 글자(초·분·시간), 진행 줄 시계(m:ss), 변경 파일(edited/created/overwrote 첫 줄) 합계
 *   - 긴 붙여넣기 토큰, 명령·경로 자동완성 후보, 답 속 파일 경로 판별
 * 변경 이유: 채팅 표시·입력 UX 개선 및 xita 웹·xita cli 와의 규칙 통일 (소유자 2026-11-14).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 표시·입력. 세션 기록·데몬 API 는 그대로. */
public enum ChatRules {
    // MARK: - 시간 글자

    /// 걸린 시간 글자 (ms): 60초 미만 "N초", 1시간 미만 "N분 R초"(나머지 초가 있을 때), 그 위 "N시간 M분"(분이 있을 때). 최소 1초
    public static func duration(ms: Int) -> String {
        let s = max(1, Int((Double(ms) / 1000).rounded()))
        if s < 60 { return "\(s)초" }
        if s < 3600 {
            let r = s % 60
            return "\(s / 60)분" + (r > 0 ? " \(r)초" : "")
        }
        let m = (s % 3600) / 60
        return "\(s / 3600)시간" + (m > 0 ? " \(m)분" : "")
    }

    /// 진행 줄 시계 "m:ss" (초는 내림)
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: - 도구 묶음 머리

    public enum ToolKind: Int, CaseIterable {
        case explore, run, edit, delegate, other
    }

    static let exploreTools: Set<String> = [
        "read_file", "grep", "glob", "web_search", "web_fetch", "context_recall", "memory_read", "skill", "clock",
        "job_output", "xita_work", "xita_records", "xita_projects", "xita_store_listing",
    ]

    public static func toolKind(_ name: String) -> ToolKind {
        if exploreTools.contains(name) { return .explore }
        switch name {
        case "shell", "job_kill": return .run
        case "edit_file", "write_file": return .edit
        case "agent": return .delegate
        default: return .other
        }
    }

    /// 도구 줄("→ name …" · "← name …")의 도구 이름
    public static func toolName(_ line: String) -> String {
        guard line.hasPrefix("→ ") || line.hasPrefix("← ") else { return "" }
        return String(line.dropFirst(2).prefix { $0 != " " })
    }

    /// 종류 하나의 글자 (진행형 / 완료형)
    static func toolPart(_ kind: ToolKind, _ n: Int, running: Bool) -> String {
        switch kind {
        case .explore: return running ? "\(n)건 탐색 중" : "\(n)건 탐색함"
        case .run: return running ? "명령 \(n)개 실행 중" : "명령 \(n)개 실행함"
        case .edit: return running ? "파일 \(n)개 수정 중" : "파일 \(n)개 수정함"
        case .delegate: return running ? "하위 작업 \(n)개 진행 중" : "하위 작업 \(n)개 마침"
        case .other: return running ? "도구 \(n)개 쓰는 중" : "도구 \(n)개 씀"
        }
    }

    /* 묶음 머리 — 개수는 호출(→) 수, 호출 줄이 없으면(이어가기) 결과(←) 수. 수정은 인자 path 의 서로 다른 값 수(path 를 못 읽은
     * 호출은 하나씩 센다). 결과 없는 호출이 있고 응답 중이면 진행형. 0개인 종류는 빼고 탐색·실행·수정·위임·기타 차례로 " · " 로 잇는다. */
    public static func toolGroupHeader(_ children: [ChatItem], busy: Bool) -> String {
        let calls = children.filter { $0.text.hasPrefix("→ ") }
        let results = children.filter { $0.text.hasPrefix("← ") }
        let failed = children.filter { $0.kind == .error }.count
        let basis = calls.isEmpty ? results : calls
        var counts = [Int](repeating: 0, count: ToolKind.allCases.count)
        var paths = Set<String>()
        var unknownPaths = 0
        for c in basis {
            let kind = toolKind(c.tool ?? toolName(c.text))
            if kind == .edit, c.text.hasPrefix("→ ") {
                if let p = c.path, !p.isEmpty { paths.insert(p) } else { unknownPaths += 1 }
            } else {
                counts[kind.rawValue] += 1
            }
        }
        counts[ToolKind.edit.rawValue] += paths.count + unknownPaths
        let running = busy && calls.count > results.count
        let parts = ToolKind.allCases.compactMap { k in counts[k.rawValue] > 0 ? toolPart(k, counts[k.rawValue], running: running) : nil }
        var out = parts.isEmpty ? "도구 1개 씀" : parts.joined(separator: " · ")
        if failed > 0 { out += " · \(failed)개 실패" }
        return out
    }

    // MARK: - 도구 인자 가리기

    static let secretKeys = ["token", "secret", "password", "passwd", "api_key", "apikey", "authorization", "cookie"]
    static let bulkyKeys: Set<String> = ["content", "old_string", "new_string"]

    /// 호출 줄에 보일 인자: 비밀 키(소문자·`-`→`_` 로 맞춘 키가 이름과 같거나 `_이름` 으로 끝남) 값은 "[redacted]",
    /// 긴 본문 문자열(80자 초과)은 "[N자]".
    /// 키 차례·바꾸지 않은 값의 원문은 그대로 둔다. JSON 이 아니면 받은 그대로
    public static func redactArguments(_ raw: String) -> String {
        var r = ArgRewriter(Array(raw.unicodeScalars))
        guard let out = r.document(), r.changed else { return raw }
        return out
    }

    /// 비밀 키인가 — `github_token`·`X-Api-Key` 는 가리고 `max_tokens` 처럼 이름이 낱말 안에 든 것은 두는 규칙 (xita cli `secret_key` 와 같다)
    static func isSecretKey(_ key: String) -> Bool {
        let k = key.lowercased().replacingOccurrences(of: "-", with: "_")
        return secretKeys.contains { k == $0 || k.hasSuffix("_" + $0) }
    }

    /// 인자 JSON 의 "path" (수정 개수 세기)
    public static func argumentPath(_ raw: String) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return nil }
        return obj["path"] as? String
    }

    // MARK: - 도구 결과

    /* 도구별 표시에 쓸 결과 원문 — shell 은 끝 200줄(끝에서 2만 자), 수정·실패는 앞 2만 자. 그 밖은 담지 않는다(미리보기로 충분) */
    public static func toolOutput(name: String, content: String, failed: Bool) -> String? {
        guard !content.isEmpty else { return nil }
        let cap = 20_000
        if name == "shell" {
            let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
            var tail = lines.count > 200 ? lines.suffix(200).joined(separator: "\n") : content
            if tail.count > cap { tail = String(tail.suffix(cap)) }
            return tail
        }
        guard failed || toolKind(name) == .edit else { return nil }
        return content.count > cap ? String(content.prefix(cap)) : content
    }

    /// 결과가 고친 파일 하나 (경로 · 추가 줄 · 삭제 줄)
    public struct FileChange: Equatable {
        public let path: String
        public var added: Int
        public var deleted: Int
    }

    // swiftlint:disable:next force_try
    static let changeRegex = try! NSRegularExpression(pattern: #"^(edited|created|overwrote) (.+?) \(\+(\d+) -(\d+)\)"#)

    /// 결과 첫 줄이 "edited|created|overwrote {경로} (+a -d)" 면 그 변경
    public static func fileChange(_ content: String) -> FileChange? {
        let first = String(content.prefix { $0 != "\n" })
        let ns = first as NSString
        guard let m = changeRegex.firstMatch(in: first, range: NSRange(location: 0, length: ns.length)),
              let add = Int(ns.substring(with: m.range(at: 3))), let del = Int(ns.substring(with: m.range(at: 4)))
        else { return nil }
        return FileChange(path: ns.substring(with: m.range(at: 2)), added: add, deleted: del)
    }

    /// 경로별로 더한다 (처음 나온 차례)
    public static func mergeChanges(_ list: [FileChange]) -> [FileChange] {
        var out: [FileChange] = []
        for c in list {
            if let i = out.firstIndex(where: { $0.path == c.path }) {
                out[i].added += c.added
                out[i].deleted += c.deleted
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// 접힌 줄: "파일 {n}개 변경 · +{A} −{D}" (− 는 U+2212)
    public static func changeHeader(_ merged: [FileChange]) -> String {
        let a = merged.reduce(0) { $0 + $1.added }
        let d = merged.reduce(0) { $0 + $1.deleted }
        return "파일 \(merged.count)개 변경 · +\(a) \u{2212}\(d)"
    }

    /// 펼친 줄 하나: "{경로} +a −d"
    public static func changeRow(_ c: FileChange) -> String {
        "\(c.path) +\(c.added) \u{2212}\(c.deleted)"
    }

    // MARK: - 턴 과정 접기

    /// 과정 머리 하나 (그 턴의 첫 과정 항목 앞에 그린다)
    public struct TurnHeader: Equatable {
        /// 그 턴의 내 말 id (접힘 상태의 열쇠)
        public let key: UUID
        public let open: Bool
        public let running: Bool
        public let startedAt: Date?
        public let endedAt: Date?
        public let durationMs: Int?
    }

    /// 대화 전체의 턴 배치 — 화면이 그릴 때 한 번 만든다
    public struct TurnPlan: Equatable {
        /// 접혀서 안 보이는 항목
        public var hidden: Set<UUID> = []
        /// 이 항목 앞에 둘 과정 머리
        public var headers: [UUID: TurnHeader] = [:]
        /// 이 항목 아래에 둘 변경 파일 요약 (경로별로 더한 것)
        public var changes: [UUID: [FileChange]] = [:]
        /// 턴 복사 단추를 둘 답 (답이 둘 이상인 턴의 마지막 답)
        public var turnCopy: Set<UUID> = []
        /// 갈라치기를 둘 답 (대화의 마지막 답, 응답 중 아님)
        public var fork: UUID?
        /// 다시 시도를 둘 오류 (마지막 턴이 오류로 끝남)
        public var retry: UUID?
    }

    /* 턴 배치 — 한 턴은 내 말 다음부터 다음 내 말 전까지. 마지막 답(assistant) 앞의 추론·도구 묶음·중간 답·안내가 과정이다
     *   (답이 아직 없으면 오류를 뺀 전부). 과정이 없으면 머리를 두지 않는다. 오류 줄은 접어도 보인다.
     *   기본 펼침: 응답 중이거나 턴이 마지막 답으로 끝나지 않았으면(오류·안내로 끝남) 펼친다. 사람이 열고 닫은 턴은 overrides 를 따른다.
     *   변경 파일은 끝난 턴의 마지막 답(없으면 턴의 마지막 줄) 아래. */
    public static func turnPlan(_ items: [ChatItem], busy: Bool, overrides: [UUID: Bool]) -> TurnPlan {
        var plan = TurnPlan()
        let users = items.indices.filter { items[$0].kind == .user }
        for (n, u) in users.enumerated() {
            let end = n + 1 < users.count ? users[n + 1] : items.count
            let body = (u + 1)..<end
            guard !body.isEmpty else { continue }
            let user = items[u]
            let isLast = n == users.count - 1
            let running = busy && isLast
            let lastAnswer = body.last { items[$0].kind == .assistant }
            let processEnd = lastAnswer ?? end
            let process = items[(u + 1)..<processEnd].filter { $0.kind != .error }
            // 기록 턴의 끝·소요: 멤버 줄의 로그 시각으로 낸다 (라이브는 닫힌 시계 값이 먼저)
            let memberEnd = items[body].compactMap(\.at).max()
            let started = user.startedAt ?? user.at
            let ended = user.endedAt ?? memberEnd
            let ms = user.durationMs ?? started.flatMap { s in ended.map { e in max(0, Int(e.timeIntervalSince(s) * 1000)) } }
            if let first = process.first {
                let endsWithAnswer = items[end - 1].kind == .assistant
                let open = overrides[user.id] ?? (running || !endsWithAnswer)
                plan.headers[first.id] = TurnHeader(key: user.id, open: open, running: running,
                                                    startedAt: started, endedAt: ended, durationMs: ms)
                if !open { plan.hidden.formUnion(process.map(\.id)) }
            } else if !running, started != nil || ms != nil {
                // 과정이 없는 턴(답 하나)도 시각 메타 머리를 답 위에 둔다 — 웹의 턴 메타 줄과 같은 규칙
                plan.headers[items[lastAnswer ?? (end - 1)].id] = TurnHeader(key: user.id, open: false, running: false,
                                                                            startedAt: started, endedAt: ended, durationMs: ms)
            }
            if !running {
                let changes = items[body].flatMap { $0.children.compactMap(\.change) }
                if !changes.isEmpty { plan.changes[items[lastAnswer ?? (end - 1)].id] = mergeChanges(changes) }
            }
            if let a = lastAnswer, items[body].filter({ $0.kind == .assistant }).count > 1 { plan.turnCopy.insert(items[a].id) }
            if isLast, !busy {
                if let a = lastAnswer { plan.fork = items[a].id }
                if items[end - 1].kind == .error { plan.retry = items[end - 1].id }
            }
        }
        return plan
    }

    /* 메시지·턴 시각 포맷 (변경)
     * 변경 전 정책: 오늘 HH:mm · 어제 '어제 HH:mm' · 그 밖 'MM-DD HH:mm' 의 상대 표기였다.
     * 변경 후 정책: 늘 풀포맷 'YYYY-MM-DD HH:mm'. 웹·데스크탑·CLI 같은 규칙.
     * 변경 이유: 터미널 세션은 계속 떠 있고 스크롤 버퍼는 다시 그리지 않아, 날이 바뀌면 상대 표기가 틀려진다 (소유자 지시).
     * 영향 범위: 메시지 보조 시각과 턴 머리의 시작–끝 시각. */
    public static func when(_ d: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    /* 과정 머리 글자 (변경)
     * 변경 전 정책: 응답 중 "작업 중 · {dur}", 끝나면 "{dur} 작업함", 시간을 모르면 "작업 과정".
     * 변경 후 정책: 끝난 턴은 시작–끝 시각을 알면 "{when(시작)} – {when(끝)} · {dur} 작업함". 못 알면 종전 문구.
     *   진행 중 문구는 그대로. 웹·데스크탑·CLI 같은 규칙.
     * 변경 이유: 나중에 응답을 확인하면 언제 작업한 건지 헷갈림 (소유자 요청).
     * 영향 범위: 과정 머리 글자만. 접기·펼치기는 그대로. */
    public static func turnTitle(_ h: TurnHeader, now: Date) -> String {
        if h.running {
            guard let s = h.startedAt else { return "작업 중" }
            return "작업 중 · " + duration(ms: Int(now.timeIntervalSince(s) * 1000))
        }
        if let d = h.durationMs {
            if let s = h.startedAt, let e = h.endedAt {
                return "\(when(s, now: now)) – \(when(e, now: now)) · \(duration(ms: d)) 작업함"
            }
            return "\(duration(ms: d)) 작업함"
        }
        return "작업 과정"
    }

    /// 추론 머리: 응답 중 "생각 중 — {마지막 비어 있지 않은 줄 앞 60자}", 끝나면 "{dur} 생각함", 시간을 모르면 "생각"
    public static func reasoningTitle(_ text: String, live: Bool, durationMs: Int?) -> String {
        if let d = durationMs { return "\(duration(ms: d)) 생각함" }
        guard live else { return "생각" }
        // 뒤에서부터 줄을 찾는다 — 응답 중(60ms 마다) 긴 추론 전체를 쪼개지 않게
        var end = text.endIndex
        while end > text.startIndex {
            let start = text[..<end].lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
            let line = text[start..<end].trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return "생각 중 — " + String(line.prefix(60)) }
            guard start > text.startIndex else { break }
            end = text.index(before: start)
        }
        return "생각 중"
    }

    /// 진행 줄 글자: "작업 중 · m:ss"
    public static func workingLine(_ seconds: TimeInterval) -> String {
        "작업 중 · " + clock(seconds)
    }

    public enum DiffTone { case added, removed, context }

    /// diff 줄 색: + 로 시작하면 추가, - 로 시작하면 삭제 (+++ · --- 머리는 빼고)
    public static func diffTone<S: StringProtocol>(_ line: S) -> DiffTone {
        if line.hasPrefix("+"), !line.hasPrefix("+++") { return .added }
        if line.hasPrefix("-"), !line.hasPrefix("---") { return .removed }
        return .context
    }

    /// 보낸 말에 붙은 그림 꼬리(\n[그림 N장])를 뗀다
    public static func stripImageTail(_ text: String) -> String {
        guard let r = text.range(of: #"\n\[그림 \d+장\]$"#, options: .regularExpression) else { return text }
        return String(text[..<r.lowerBound])
    }

    // MARK: - 알림

    public enum Alert {
        case finished, approval, failed, question
    }

    /* 시스템 알림 본문 (변경, 2026-11-14)
     * 변경 전 정책: 응답 마침·승인 대기·오류 세 가지였다.
     * 변경 후 정책: 질문 카드가 뜨면 "{대화 제목}: 질문에 답해 주세요" 도 보낸다 (승인 대기와 같은 규칙 — 이 화면이 보낸 턴만, Dock 배지 "!").
     * 변경 이유: 질문 카드가 떴을 때 앱이 비활성이어도 놓치지 않도록 알림 추가 (소유자 2026-11-14).
     * 영향 범위: 질문 도구 호출의 알림. 다른 알림 문구는 그대로. */
    public static func alertBody(_ title: String, _ kind: Alert) -> String {
        switch kind {
        case .finished: return "\(title): 응답을 마쳤습니다"
        case .approval: return "\(title): 승인을 기다립니다"
        case .failed: return "\(title): 오류로 멈췄습니다"
        case .question: return "\(title): 질문에 답해 주세요"
        }
    }

    // MARK: - 긴 붙여넣기

    /// 붙여넣은 글 하나 (토큰과 원문)
    public struct Pasted: Equatable {
        public let n: Int
        public let token: String
        public let body: String
    }

    /// 줄 수 (끝 줄바꿈 하나는 빈 줄로 치지 않는다)
    public static func lineCount(_ s: String) -> Int {
        let n = s.split(separator: "\n", omittingEmptySubsequences: false).count
        return s.hasSuffix("\n") && n > 1 ? n - 1 : n
    }

    /// 토큰으로 바꿀 만큼 긴가 — 20줄 이상이거나 15,000자 이상
    public static func isLongPaste(_ s: String) -> Bool {
        lineCount(s) >= 20 || s.count >= 15_000
    }

    public static func pasteToken(_ n: Int, lines: Int) -> String {
        "[Paste #\(n) +\(lines) lines]"
    }

    /// 보낼 글: 토큰이 남아 있는 붙여넣기만 끝에 "\n\n" 뒤 <pasted #n> 블록으로 붙인다 (여럿이면 "\n\n" 로). 지운 토큰의 원문은 버린다
    public static func expandPastes(_ text: String, _ pastes: [Pasted]) -> String {
        let kept = pastes.filter { text.contains($0.token) }.sorted { $0.n < $1.n }
        guard !kept.isEmpty else { return text }
        return text + "\n\n" + kept.map { "<pasted #\($0.n)>\n\($0.body)\n</pasted>" }.joined(separator: "\n\n")
    }

    // MARK: - 인용

    /// 고른 글을 "> " 인용으로 입력 끝에 붙인 글
    public static func appendingQuote(_ selection: String, to input: String) -> String {
        let clean = selection.replacingOccurrences(of: "\u{2028}", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return input }
        let quote = clean.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return quote + "\n" }
        return input + (input.hasSuffix("\n") ? "" : "\n") + quote + "\n"
    }

    // MARK: - 자동완성

    /// 명령 하나 (사용자 정의 · 기본 명령)
    public struct CommandHint: Equatable {
        public let name: String
        public let args: String
        public let about: String

        public init(name: String, args: String, about: String) {
            self.name = name
            self.args = args
            self.about = about
        }
    }

    /// 자동완성 후보 하나 — 고르면 입력이 replacement 가 된다
    public struct Completion: Equatable, Identifiable {
        public let label: String
        public let detail: String
        public let replacement: String
        public var id: String { replacement }
    }

    /// 입력 맨 앞이 / 이고 아직 빈칸이 없으면 명령 후보 (사용자 정의 + 기본 명령, 이름 앞부분이 맞는 것). 아니면 nil
    public static func commandCompletions(_ input: String, _ hints: [CommandHint]) -> [Completion]? {
        guard input.hasPrefix("/"), !input.contains(where: \.isWhitespace) else { return nil }
        let q = input.lowercased()
        var seen = Set<String>()
        return hints.compactMap { h in
            guard h.name.lowercased().hasPrefix(q), seen.insert(h.name).inserted else { return nil }
            return Completion(label: h.args.isEmpty ? h.name : "\(h.name) \(h.args)", detail: h.about, replacement: h.name + " ")
        }
    }

    /// 입력 끝 낱말이 @ 로 시작하면 그 뒤 경로 조각 ("@src/ap" → "src/ap")
    public static func atFragment(_ input: String) -> String? {
        let last = input.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        guard last.hasPrefix("@") else { return nil }
        return String(last.dropFirst())
    }

    static let skippedNames: Set<String> = [".git", "node_modules", "target", ".build"]

    /// @ 경로 후보 — 작업 폴더(cwd) 기준 그 디렉터리에서 이름 앞부분이 맞는 것 최대 20개. 숨김 파일·.git·node_modules·target·.build
    /// 제외, 디렉터리는 / 를 붙인다. listing 은 디렉터리 이름 목록을 준다(화면이 짧게 기억해 둔다)
    public static func fileCompletions(_ input: String, cwd: String,
                                       listing: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
                                       isDirectory: (String) -> Bool = { p in
                                           var d: ObjCBool = false
                                           return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
                                       }) -> [Completion]? {
        guard let fragment = atFragment(input) else { return nil }
        let slash = fragment.lastIndex(of: "/")
        let dirPart = slash.map { String(fragment[...$0]) } ?? ""
        let prefix = (slash.map { String(fragment[fragment.index(after: $0)...]) } ?? fragment).lowercased()
        let dir: String
        if dirPart.hasPrefix("/") {
            dir = dirPart
        } else if dirPart.hasPrefix("~/") {
            dir = (dirPart as NSString).expandingTildeInPath
        } else {
            dir = (cwd as NSString).appendingPathComponent(dirPart)
        }
        let names = listing(dir)
            .filter { !$0.hasPrefix(".") && !skippedNames.contains($0) && $0.lowercased().hasPrefix(prefix) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .prefix(20)
        let head = String(input.dropLast(fragment.count + 1))
        return names.map { name in
            let folder = isDirectory((dir as NSString).appendingPathComponent(name))
            let value = dirPart + name + (folder ? "/" : "")
            return Completion(label: name + (folder ? "/" : ""), detail: "", replacement: head + "@" + value + (folder ? "" : " "))
        }
    }

    // MARK: - 답 속 파일 경로

    // swiftlint:disable:next force_try
    /* 답 속 경로 후보 (변경, 2026-11-19)
     * 변경 전 정책: 확장자가 있는 글자만 후보다 — 폴더 경로(desktop/Sources/XitaManage)는 링크가 되지 않았다.
     * 변경 후 정책: 슬래시가 하나 이상 있는 경로도 후보다(확장자 없어도, 끝 슬래시 있어도). 실제 존재 여부는 fileLink 가 가린다.
     * 변경 이유: 채팅 답의 폴더 경로를 누르면 탐색기에서 열리게 (사용자 처리메모 10, 2026-11-19).
     * 영향 범위: 경로 후보 수만 늘어난다. 없는 경로·날짜(2026/11/19)·URL 은 fileLink 에서 걸러져 링크가 되지 않는다. */
    static let pathRegex = try! NSRegularExpression(
        pattern: #"(?<![\w/.~-])(?:(?:~?/|\.{1,2}/)?(?:[\w.-]+/)*[\w.-]*[\w-]\.[A-Za-z0-9]{1,10}|(?:~?/|\.{1,2}/)?(?:[\w.-]+/)+[\w.-]*/?)(?::\d+(?::\d+)?)?"#)

    /// 경로 글자("src/app.ts", "src/app.ts:42", "/Users/…/x.swift", "~/x", "src/components")가 cwd 기준 실제 파일·폴더면 그 URL (줄은 #L42). 아니면 nil
    public static func fileLink(_ token: String, base: String) -> URL? {
        var t = token.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count < 400, !t.contains("://"), !t.contains(where: \.isWhitespace) else { return nil }
        var line: Int?
        if let r = t.range(of: #":(\d+)(?::\d+)?$"#, options: .regularExpression) {
            line = Int(t[t.index(after: r.lowerBound)...].prefix { $0.isNumber })
            t = String(t[..<r.lowerBound])
        }
        guard !t.isEmpty else { return nil }
        let path: String
        if t.hasPrefix("/") {
            path = t
        } else if t.hasPrefix("~/") {
            path = (t as NSString).expandingTildeInPath
        } else {
            guard !base.isEmpty else { return nil }
            path = (base as NSString).appendingPathComponent(t)
        }
        let full = (path as NSString).standardizingPath
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &dir) else { return nil }
        var c = URLComponents()
        c.scheme = "file"
        c.path = full
        // 폴더에는 줄 번호가 없다 (폴더 링크는 탐색기에서 펼친다)
        if let line, !dir.boolValue { c.fragment = "L\(line)" }
        return c.url
    }

    /// 링크 URL 의 줄 번호 (#L42)
    public static func linkLine(_ url: URL) -> Int? {
        guard let f = url.fragment, f.hasPrefix("L") else { return nil }
        return Int(f.dropFirst())
    }

    /// 맨 글 안의 경로 후보 범위들 (NSString 범위)
    static func pathCandidates(_ text: String) -> [NSRange] {
        let ns = text as NSString
        return pathRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
    }
}

/// 인자 JSON 을 키 차례 그대로 다시 쓴다 — 바꿀 값만 바꾸고 나머지 원문은 그대로 (JSONSerialization 은 키 차례를 잃는다)
private struct ArgRewriter {
    let s: [Unicode.Scalar]
    var i = 0
    var changed = false

    init(_ s: [Unicode.Scalar]) { self.s = s }

    private static let space: Set<Unicode.Scalar> = [" ", "\n", "\t", "\r"]
    private static let stop: Set<Unicode.Scalar> = [",", "}", "]", " ", "\n", "\t", "\r"]

    mutating func document() -> String? {
        guard let v = value(key: nil) else { return nil }
        skip()
        return i == s.count ? v : nil
    }

    private mutating func skip() {
        while i < s.count, Self.space.contains(s[i]) { i += 1 }
    }

    private func text(_ a: Int, _ b: Int) -> String {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: s[a..<b])
        return String(v)
    }

    private mutating func value(key: String?) -> String? {
        skip()
        guard i < s.count else { return nil }
        let first = s[i]
        let raw: String
        switch first {
        case "{": guard let t = object() else { return nil }; raw = t
        case "[": guard let t = array() else { return nil }; raw = t
        case "\"": guard let t = string() else { return nil }; raw = t
        default:
            let a = i
            while i < s.count, !Self.stop.contains(s[i]) { i += 1 }
            guard i > a else { return nil }
            raw = text(a, i)
        }
        guard let key else { return raw }
        if ChatRules.isSecretKey(key) {
            changed = true
            return "\"[redacted]\""
        }
        if ChatRules.bulkyKeys.contains(key), first == "\"",
           let decoded = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)) as? String,
           decoded.count > 80 {
            changed = true
            return "\"[\(decoded.count)자]\""
        }
        return raw
    }

    private mutating func string() -> String? {
        let a = i
        i += 1
        while i < s.count {
            if s[i] == "\\" {
                i += 2
                continue
            }
            if s[i] == "\"" {
                i += 1
                return text(a, i)
            }
            i += 1
        }
        return nil
    }

    private mutating func object() -> String? {
        i += 1
        var parts: [String] = []
        skip()
        if i < s.count, s[i] == "}" {
            i += 1
            return "{}"
        }
        while true {
            skip()
            guard i < s.count, s[i] == "\"", let rawKey = string(),
                  let key = (try? JSONSerialization.jsonObject(with: Data(rawKey.utf8), options: .fragmentsAllowed)) as? String
            else { return nil }
            skip()
            guard i < s.count, s[i] == ":" else { return nil }
            i += 1
            guard let v = value(key: key) else { return nil }
            parts.append(rawKey + ":" + v)
            skip()
            guard i < s.count else { return nil }
            if s[i] == "," { i += 1; continue }
            if s[i] == "}" { i += 1; break }
            return nil
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    private mutating func array() -> String? {
        i += 1
        var parts: [String] = []
        skip()
        if i < s.count, s[i] == "]" {
            i += 1
            return "[]"
        }
        while true {
            guard let v = value(key: nil) else { return nil }
            parts.append(v)
            skip()
            guard i < s.count else { return nil }
            if s[i] == "," { i += 1; continue }
            if s[i] == "]" { i += 1; break }
            return nil
        }
        return "[" + parts.joined(separator: ",") + "]"
    }
}
