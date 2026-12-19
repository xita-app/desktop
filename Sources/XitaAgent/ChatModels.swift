import Foundation

// xitad 대화 응답 형식 (core 의 xita-harness::commands·xita-daemon 과 같은 키). 모르는 키는 무시한다.

public struct SessionRow: Decodable, Identifiable, Hashable {
    public let id: String
    public let title: String
    /* 대기·빈 대화 표시 (새, 2026-11-19)
     * 변경 전 정책: 목록 행은 id·제목만 받아, 어떤 대화가 사람을 기다리는지(질문·승인) 알 수 없었다.
     * 변경 후 정책: 데몬이 이미 주는 waiting·waiting_kind·busy·empty 를 받는다. 앱을 다시 열 때 기다리는 대화를 먼저 연다.
     * 변경 이유: 앱 껐다 켜면 질문 카드가 사라져 이어 작업이 불가 (사용자 처리메모 8, 2026-11-19).
     * 영향 범위: 읽기만. 옛 데몬(키 없음)은 nil 이라 전과 같이 최근 대화를 연다. */
    public var waiting: Int? = nil
    public var waitingKind: String? = nil
    public var busy: Bool? = nil
    public var empty: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case id, title, waiting, busy, empty
        case waitingKind = "waiting_kind"
    }

    /// 사람이 답해야 하는 카드가 있거나 턴이 도는 중
    public var needsOwner: Bool { (waiting ?? 0) > 0 || busy == true }
}

public struct SessionList: Decodable {
    public let sessions: [SessionRow]
}

public struct Status: Decodable, Equatable {
    public var provider = ""
    public var model = ""
    public var api = ""
    public var effort = ""
    public var ctx_used: UInt64 = 0
    public var ctx_window: UInt64 = 0
    public var ctx_estimated = false
    public var session = ""
    public var cwd = ""
    /// 도구 권한 모드 (auto·ask·plan). 옛 데몬은 보내지 않는다.
    public var mode = "auto"
    /// 작업 폴더의 git 브랜치 (저장소가 아니거나 옛 데몬이면 빈 값)
    public var branch = ""

    enum CodingKeys: String, CodingKey {
        case provider, model, api, effort, ctx_used, ctx_window, ctx_estimated, session, cwd, mode, branch
    }

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        api = try c.decodeIfPresent(String.self, forKey: .api) ?? ""
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? ""
        ctx_used = try c.decodeIfPresent(UInt64.self, forKey: .ctx_used) ?? 0
        ctx_window = try c.decodeIfPresent(UInt64.self, forKey: .ctx_window) ?? 0
        ctx_estimated = try c.decodeIfPresent(Bool.self, forKey: .ctx_estimated) ?? false
        session = try c.decodeIfPresent(String.self, forKey: .session) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "auto"
        branch = try c.decodeIfPresent(String.self, forKey: .branch) ?? ""
    }
}

/// 메시지에 붙이는 그림 (데몬 turn 요청의 `images`)
public struct ImagePart: Codable, Equatable, Identifiable {
    public let media_type: String
    public let data: String
    public var id: String { String(data.prefix(64)) + "\(data.count)" }
}

/// 도구 실행 전 확인 요청 (`approval/request` 이벤트)
public struct Approval: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let summary: String
    /// 2·3번(이 세션 동안·앞으로 항상)이 덮는 범위 — 데몬이 사람이 읽는 글자로 싣는다 (없으면 nil)
    public var scope: String? = nil
    /// 받은 순서 (질문 카드와 같이 있으면 먼저 온 것부터 띄운다)
    public var seq = 0
}

/* 질문 카드 모델 (새, 2026-11-14)
 * 변경 전 정책: 에이전트가 소유자에게 물을 도구가 없어 화면에 질문 카드도 없었다.
 * 변경 후 정책: `tool/call` 중 이름이 `ask_user` 인 호출의 인자(JSON 글자)를 질문으로 읽는다. 질문 1–4개, 질문마다 선택지 2–4개,
 *   질문 글·선택지 이름이 비거나 이름이 겹치면 읽지 않는다(데몬 도구가 같은 인자에 오류를 돌려주므로 카드를 띄우지 않는다).
 * 변경 이유: 대화 중 에이전트가 객관식 질문 카드를 띄우고 답을 받을 수 있게 (소유자 2026-11-14).
 * 영향 범위: 질문 도구 호출만. 다른 도구 호출은 그대로. */
public struct AskQuestion: Identifiable, Equatable {
    /// 도구 호출 id (`/answer` 의 id, 같은 id 의 `tool/result` 가 오면 닫는다)
    public let id: String
    public let items: [Item]
    /// 받은 순서 (승인 카드와 같이 있으면 먼저 온 것부터)
    public var seq = 0

    public struct Item: Equatable {
        public let question: String
        public let header: String?
        public let options: [Option]
        public let multiSelect: Bool
    }

    public struct Option: Equatable {
        public let label: String
        public let description: String?
        /// 에이전트가 추천한 선택지 (카드에 배지)
        public let recommended: Bool

        public init(label: String, description: String?, recommended: Bool = false) {
            self.label = label
            self.description = description
            self.recommended = recommended
        }
    }

    /// 질문 도구 이름 (데몬 계약)
    public static let tool = "ask_user"

    /// 도구 인자 → 질문. 계약과 다르면 nil
    public static func parse(id: String, arguments: String) -> AskQuestion? {
        func text(_ v: Any?) -> String? {
            guard let s = v as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any],
              let raw = obj["questions"] as? [[String: Any]], (1...4).contains(raw.count) else { return nil }
        var items: [Item] = []
        for q in raw {
            guard let question = text(q["question"]),
                  let rawOptions = q["options"] as? [[String: Any]], (2...4).contains(rawOptions.count) else { return nil }
            var options: [Option] = []
            var seen = Set<String>()
            for o in rawOptions {
                guard let label = text(o["label"]),
                      seen.insert(label.trimmingCharacters(in: .whitespacesAndNewlines)).inserted else { return nil }
                options.append(Option(label: label, description: text(o["description"]), recommended: o["recommended"] as? Bool ?? false))
            }
            items.append(Item(question: question, header: text(q["header"]), options: options,
                              multiSelect: q["multi_select"] as? Bool ?? false))
        }
        return AskQuestion(id: id, items: items)
    }
}

public struct Line: Decodable, Equatable {
    public let kind: String
    public let text: String
    /// 로그 시각(epoch ms). 옛 데몬에는 키가 없을 수 있다(추가 키)
    public let at: Double?

    public init(kind: String, text: String, at: Double? = nil) {
        self.kind = kind
        self.text = text
        self.at = at
    }
}

/* 세션 화면 (변경, 2026-11-14)
 * 변경 전 정책: status·transcript·status_line·models 만 읽었다. 명령 후보는 화면에 없었다(입력창 자리 글자만).
 * 변경 후 정책: "commands"(사용자 정의 명령 [이름, 설명] 쌍)와 "builtin_commands"([{name,args,about}], 기본 명령)도 읽어
 *   commandHints 로 잇는다 (사용자 정의 먼저). 옛 데몬처럼 필드가 없거나 모양이 다르면 그 필드만 비운다.
 * 변경 이유: 입력창 / 명령 자동완성 지원 (소유자 2026-11-14).
 * 영향 범위: 세션 열기·명령 응답의 화면 읽기. 나머지 필드는 그대로. */
public struct SessionView: Decodable {
    public let status: Status
    public let transcript: [Line]
    public let status_line: String
    public let models: [String]
    /// / 자동완성 후보 (사용자 정의 + 기본 명령)
    public let commandHints: [ChatRules.CommandHint]

    enum CodingKeys: String, CodingKey { case status, transcript, status_line, models, commands, builtin_commands }

    private struct Builtin: Decodable {
        let name: String
        let args: String?
        let about: String?
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        status = try c.decode(Status.self, forKey: .status)
        transcript = try c.decode([Line].self, forKey: .transcript)
        status_line = try c.decode(String.self, forKey: .status_line)
        models = try c.decode([String].self, forKey: .models)
        let user = ((try? c.decodeIfPresent([[String]].self, forKey: .commands)) ?? nil) ?? []
        let builtin = ((try? c.decodeIfPresent([Builtin].self, forKey: .builtin_commands)) ?? nil) ?? []
        commandHints = user.compactMap { p in p.first.map { ChatRules.CommandHint(name: $0, args: "", about: p.count > 1 ? p[1] : "") } }
            + builtin.map { ChatRules.CommandHint(name: $0.name, args: $0.args ?? "", about: $0.about ?? "") }
    }
}

/// `POST /v1/sessions/{id}/close` 응답
public struct Closed: Decodable {
    public let closed: Bool
}

public struct Opened: Decodable {
    public let id: String
    public let view: SessionView
}

public struct PickItem: Decodable, Identifiable, Hashable {
    public let value: String
    public let label: String
    public let detail: String
    public let current: Bool
    public var group: String?
    public var id: String { value }
}

public struct PickGroup: Decodable, Hashable {
    public let id: String
    public let detail: String
}

public struct Pick: Decodable, Identifiable {
    public let title: String
    public let command: String
    public let items: [PickItem]
    public var groups: [PickGroup]?
    public var id: String { command }
}

public struct CommandResult: Decodable {
    public let lines: [String]
    public let exit: Bool
    public let session_changed: Bool
    public let session: String?
    public let pick: Pick?
    /// 이어서 보낼 메시지 (사용자 정의 명령·`/go`·`/work`)
    public let submit: String?
    /// 입력창에 채울 글 (대화 되감기)
    public let fill: String?
}

public struct CommandResponse: Decodable {
    public let result: CommandResult
    public let view: SessionView
}

public struct Summary: Decodable {
    public let session: String
    public let provider: String
    public let model: String
    public let effort: String?
    public let reason: String
    public let steps: UInt64
    public let context_used: UInt64
    public let context_window: UInt64
}

/// 대화 화면 한 줄
public struct ChatItem: Identifiable, Equatable {
    public enum Kind: String {
        case user, assistant, reasoning, tool, notice, error
    }

    public let id = UUID()
    public var kind: Kind
    public var text: String
    /* 도구 묶음 (이식, 2026-11-12)
     * 변경 전 정책: 도구 호출·결과마다 낱줄로 대화에 쌓였다 (옅은 고정 글꼴). CLI 만 연속 도구를 "도구 N개" 로 접었다.
     * 변경 후 정책: 연속된 도구 줄은 한 ChatItem 의 children 에 쌓아 접는다 — text 는 머리("도구 N개 · M개 실패"),
     *   펼치면 옅은 children 줄들. 답·추론·안내가 오면 묶음이 끊긴다. 긴 결과는 detail 미리보기를 또 접어 보여준다.
     * 변경 이유: CLI 와 같은 표시를 앱·웹에도 (소유자 요청 2026-11-12).
     * 영향 범위: 대화 화면 표시만. 세션 기록·데몬 이벤트는 그대로. */
    /// 도구 묶음 안의 줄들 (비었으면 일반 항목)
    public var children: [ChatItem] = []
    /// 접힌 항목(묶음·긴 결과 미리보기)이 펼쳐졌는가
    public var open = false
    /// 결과 미리보기 (머리 줄 밑에 펼쳐 보는 것). 호출 줄에는 없다
    public var detail: String?
    /* 도구별 표시·턴 과정 접기용 필드 (새, 2026-11-14)
     * 실시간 이벤트에서만 채운다. 이어가기(transcript) 줄에는 도구 이름만 있다(줄 글에서 읽는다). */
    /// 도구 이름 (묶음 안 줄 — 머리 종류 나누기·도구별 표시)
    public var tool: String?
    /// 호출 인자의 "path" (수정 개수 세기)
    public var path: String?
    /// 결과 원문 일부 (shell 은 끝, 수정·실패는 앞 — ChatRules.toolOutput)
    public var output: String?
    /// 결과가 고친 파일 (edited·created·overwrote 첫 줄)
    public var change: ChatRules.FileChange?
    /// 서브에이전트 진행 줄 식별용 자식 세션 id·표시 라벨
    public var subagentSession: String?
    public var subagentLabel: String?
    /// 시작한 때: 내 말 = 그 턴(작업)을 시작한 때
    public var startedAt: Date?
    /// 끝난 때: 내 말 = 그 턴이 끝난 때 (라이브 시계 닫을 때). 기록 턴은 멤버 줄 시각으로 턴 배치가 낸다
    public var endedAt: Date?
    /// 걸린 시간(ms): 내 말 = 그 턴 작업 시간, 생각 = 첫 추론 조각부터 추론이 아닌 다음 이벤트까지
    public var durationMs: Int?
    /// 이 줄의 시각(로그 또는 라이브 수신) — 메시지 보조 시각과 턴 끝 계산에 쓴다
    public var at: Date?
    /// 데몬 기록(transcript)에서 온 줄인가 — `at` 이 서버 로그 시각이다 (watch/turn 사용자 말 중복 판정)
    public var logged = false

    public init(_ kind: Kind, _ text: String, detail: String? = nil) {
        self.kind = kind
        self.text = text
        self.detail = detail
    }

    /// 데몬 transcript 줄 → 대화 줄 (모르는 종류는 안내로). 로그 시각이 있으면 싣는다
    public init(line: Line) {
        self.init(Kind(rawValue: line.kind) ?? .notice, line.text)
        at = line.at.map { Date(timeIntervalSince1970: $0 / 1000) }
        logged = line.at != nil
        if kind == .user { startedAt = at }
    }

    /* 묶음 머리 (변경, 2026-11-14)
     * 변경 전 정책: "도구 N개 · M개 실패" — 개수는 호출(→) 수, 결과만 있으면(이어가기) 결과(←) 수.
     * 변경 후 정책: 도구 이름으로 종류를 나눠 "2건 탐색함 · 명령 1개 실행함 · 1개 실패" 처럼 쓴다. 결과 없는 호출이 있고 응답 중이면
     *   진행형("… 탐색 중"). 규칙·문구는 ChatRules.toolGroupHeader (xita 웹·xita cli 와 같다).
     * 변경 이유: 묶음 머리만 보고 무엇을 했는지 한눈에 알 수 있게 (소유자 2026-11-14).
     * 영향 범위: 대화 화면·대화 복사의 도구 묶음 머리 글자. 묶는 규칙(연속 도구 한 묶음)은 그대로. */
    public static func toolGroupHeader(_ children: [ChatItem], busy: Bool = false) -> String {
        ChatRules.toolGroupHeader(children, busy: busy)
    }

    /// 도구 결과 미리보기: 앞 40줄(줄마다 400자) + 남은 줄 수. CLI 는 2000줄까지 두지만 채팅 화면 스크롤에선 40줄이면 충분하다
    public static func toolPreview(_ content: String) -> String? {
        guard !content.isEmpty else { return nil }
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out = lines.prefix(40).map { $0.count > 400 ? String($0.prefix(400)) + "…" : $0 }.joined(separator: "\n")
        if lines.count > 40 { out += "\n… +\(lines.count - 40)줄" }
        return out.isEmpty ? nil : out
    }

    /// 낱줄 도구 목록을 묶음으로 접는다(이어가기·옛 기록). 연속된 tool 줄만 한 묶음이고, 결과의 결말이 OK 가 아니면 실패 줄로 둔다
    public static func foldToolLines(_ lines: [ChatItem]) -> [ChatItem] {
        var out: [ChatItem] = []
        for it in lines {
            if it.kind == .tool {
                // 이어가기 transcript 의 결말은 Rust Debug 표기("Ok"·"Error"), 실시간 이벤트는 "OK"·"ERROR" 다
                let outcome = it.text.split(separator: " ").dropFirst(2).first.map { $0.uppercased() } ?? "OK"
                var child = ChatItem(outcome == "OK" ? .tool : .error, it.text)
                child.tool = ChatRules.toolName(it.text)
                child.at = it.at
                if var last = out.last, !last.children.isEmpty {
                    last.children.append(child)
                    if last.at == nil { last.at = child.at }
                    last.text = toolGroupHeader(last.children)
                    out[out.count - 1] = last
                } else {
                    var g = ChatItem(.tool, "")
                    g.children = [child]
                    g.at = child.at
                    g.text = toolGroupHeader(g.children)
                    out.append(g)
                }
            } else {
                out.append(it)
            }
        }
        return out
    }
}


/// `/v1/approvals` 의 요청 하나 (에이전트가 남긴 출시·출시 완료·배포 승인)
public struct OwnerRequest: Decodable, Identifiable, Equatable {
    public let id: String
    public let action: String?
    public let status: String?
    public let product: String?
    public let title: String?
    public let detail: String?
    public let result: String?
    public let job: String?
    /// 배포 트랙 (`params.track`)
    public let track: String?

    enum CodingKeys: String, CodingKey { case id, action, status, product, title, detail, result, job, params }
    struct Params: Decodable { let track: String? }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        action = try c.decodeIfPresent(String.self, forKey: .action)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        product = try c.decodeIfPresent(String.self, forKey: .product)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        result = try c.decodeIfPresent(String.self, forKey: .result)
        job = try c.decodeIfPresent(String.self, forKey: .job)
        track = (try? c.decodeIfPresent(Params.self, forKey: .params))??.track
    }

    /// 화면에 보일 이름
    public var label: String {
        title ?? ["work.ship": "출시", "release.complete": "출시 완료", "deploy": "배포", "store.listing": "등록정보 업로드"][action ?? ""] ?? id
    }
}

struct OwnerList: Decodable {
    let pending: [OwnerRequest]
    let recent: [OwnerRequest]
}

struct JobReply: Decodable {
    struct Job: Decodable { let log: [String] }
    let job: Job?
}

/* 턴 메트릭 (새) — xita cli 메트릭 줄(`metrics.rs`)과 같은 정의
 * 변경 전 정책: xita 데스크탑 채팅은 컨텍스트 % 만 보였다. 시간·TTFT·TPS·캐시 같은 턴 메트릭은 xita cli 에만 있었다.
 * 변경 후 정책: 턴 이벤트로 같은 값을 잰다. TTFT = 시작→첫 답 글자, TPS = 출력 토큰 ÷ 생성 시간(도구 시간 빼고, 250ms 미만이면 내지 않음),
 *   cache = 입력 중 캐시 적중 비율(내림), write = 새로 캐시에 쓴 토큰, stall = 같은 step 안 1초 이상 빈 구간. 토큰·비용은 턴 요약 값.
 * 변경 이유: 앱·웹에서도 cli 와 같은 메트릭을 보게 (소유자 2026-11-04).
 * 영향 범위: 채팅 상태 줄의 메트릭 상자 표시만. */
public struct TurnMetrics: Equatable {
    var started = Date()
    var ended: Date?
    var firstText: Date?
    var roundFirst: Date?
    var lastDelta: Date?
    var broken = true
    var generation: TimeInterval = 0
    var stalls: [TimeInterval] = []
    var tools = 0
    var steps: UInt64 = 0
    var input: UInt64 = 0
    var output: UInt64 = 0
    var cacheRead: UInt64 = 0
    var cacheWrite: UInt64 = 0
    var cost: Double?
    var reason = ""

    public init() {}

    public var running: Bool { ended == nil }

    private mutating func closeRound(_ now: Date) {
        if let f = roundFirst { generation += now.timeIntervalSince(f) }
        roundFirst = nil
        broken = true
    }

    private static func n(_ v: Any?) -> UInt64 { (v as? NSNumber)?.uint64Value ?? 0 }

    public mutating func on(_ name: String, _ v: [String: Any], now: Date = Date()) {
        guard ended == nil else { return }
        switch name {
        case "text", "reasoning":
            if name == "text", firstText == nil { firstText = now }
            if roundFirst == nil { roundFirst = now }
            if let l = lastDelta, !broken, now.timeIntervalSince(l) >= 1 { stalls.append(now.timeIntervalSince(l)) }
            lastDelta = now
            broken = false
        case "tool/call":
            tools += 1
            broken = true
        case "step/start":
            broken = true
        case "step/end":
            closeRound(now)
            steps += 1
            let u = v["usage"] as? [String: Any] ?? [:]
            input += Self.n(u["input_tokens"])
            output += Self.n(u["output_tokens"])
            cacheRead += Self.n(u["cache_read_tokens"])
            cacheWrite += Self.n(u["cache_write_tokens"])
            if let c = (u["cost_usd"] as? NSNumber)?.doubleValue { cost = (cost ?? 0) + c }
        case "summary", "error":
            closeRound(now)
            ended = now
            let u = v["usage"] as? [String: Any] ?? [:]
            if Self.n(u["input_tokens"]) > 0 || Self.n(u["output_tokens"]) > 0 {
                input = Self.n(u["input_tokens"])
                output = Self.n(u["output_tokens"])
                cacheRead = Self.n(u["cache_read_tokens"])
                cacheWrite = Self.n(u["cache_write_tokens"])
                if let c = (u["cost_usd"] as? NSNumber)?.doubleValue { cost = c }
            }
            if Self.n(v["steps"]) > 0 { steps = Self.n(v["steps"]) }
            reason = (v["reason"] as? String) ?? (name == "error" ? "Failed" : "")
        default:
            break
        }
    }

    public static func duration(_ s: TimeInterval) -> String {
        if s < 1 { return "\(Int(s * 1000))ms" }
        if s < 10 { return String(format: "%.1fs", s).replacingOccurrences(of: ".0s", with: "s") }
        if s < 60 { return "\(Int(s.rounded()))s" }
        let m = Int(s) / 60
        if m < 60 { return "\(m)m \(Int(s) % 60)s" }
        return "\(m / 60)h \(m % 60)m"
    }

    public static func commas(_ n: UInt64) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// 화면에 보일 줄 (모르는 값은 뺀다)
    public func rows(now: Date = Date()) -> [(String, String)] {
        var r: [(String, String)] = [("상태", running ? "응답 중" : (reason.isEmpty ? "끝남" : reason))]
        if output > 0, generation >= 0.25 { r.append(("TPS", String(format: "%.1f", Double(output) / generation))) }
        if let f = firstText { r.append(("TTFT", Self.duration(f.timeIntervalSince(started)))) }
        r.append(("소요 시간", Self.duration((ended ?? now).timeIntervalSince(started))))
        if input > 0 { r.append(("입력", Self.commas(input))) }
        if output > 0 { r.append(("출력", Self.commas(output))) }
        if input > 0, cacheRead > 0, cacheRead <= input {
            r.append(("캐시 적중", "\(cacheRead * 100 / input)% · \(Self.commas(cacheRead))"))
        }
        if cacheWrite > 0 { r.append(("캐시 쓰기", Self.commas(cacheWrite))) }
        if tools > 0 { r.append(("도구", Self.commas(UInt64(tools)))) }
        if steps > 0 { r.append(("step", Self.commas(steps))) }
        if let c = cost { r.append(("비용", c < 0.01 ? String(format: "$%.4f", c) : String(format: "$%.2f", c))) }
        if let m = stalls.max() { r.append(("멈칫", "\(Self.duration(m)) × \(stalls.count)")) }
        return r
    }
}
