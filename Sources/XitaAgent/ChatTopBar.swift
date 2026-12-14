import SwiftUI

/* 채팅 머리줄 아래 끼움 자리 (새)
 * 변경 전 정책: 채팅 화면은 머리줄·대화·입력창뿐이라, 앱이 지금 대화에 맞춘 막대를 얹을 자리가 없었다.
 * 변경 후 정책: 앱(관리 화면)이 환경값 `chatTopBar` 로 머리줄 바로 아래에 얇은 막대를 끼운다. 막대는 지금 대화(ChatSession)를
 *   보고 스스로 보일지 정한다(보고함 제안 세션일 때만 보이는 등). 넣지 않은 화면은 전과 같다.
 * 변경 이유: 보고함 제안을 채팅에서 논의하다가 바로 즉시 처리·할 일·삭제로 넘어가게 (소유자 2026-11-13).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 머리줄 아래 자리만. 대화 로직은 그대로. */
public struct ChatTopBar {
    let make: @MainActor (ChatSession) -> AnyView

    public init(_ make: @escaping @MainActor (ChatSession) -> AnyView) {
        self.make = make
    }
}

private struct ChatTopBarKey: EnvironmentKey {
    static let defaultValue: ChatTopBar? = nil
}

public extension EnvironmentValues {
    /// 채팅 머리줄 아래에 끼울 막대 (없으면 nil)
    var chatTopBar: ChatTopBar? {
        get { self[ChatTopBarKey.self] }
        set { self[ChatTopBarKey.self] = newValue }
    }
}

public extension ChatSession {
    /// 보고함이 연 세션의 제목 머리 (데몬 보고함 첫 턴의 첫 줄)
    static let proposalPrefixes = ["제안 논의: ", "제안 처리: "]

    /// 지금 대화 제목이 제안 세션이면 그 제안 제목 (머리 뺀 첫 줄)
    var proposalTitle: String? {
        guard let id = sessionID, let row = sessions.first(where: { $0.id == id }) else { return nil }
        let first = row.title.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        guard let p = Self.proposalPrefixes.first(where: { first.hasPrefix($0) }) else { return nil }
        return String(first.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
    }
}

public extension Notification.Name {
    /// 에이전트 대화 창에서 세션 하나를 연다 (object: 세션 id). 앱 진입점이 받아 창을 열고 그 대화로 간다
    static let xitaOpenAgentSession = Notification.Name("xita.openAgentSession")
}
