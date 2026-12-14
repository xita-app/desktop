import Foundation
import XitaAgent

// xitad 응답 형식 (core 의 xita-harness::commands·xita-daemon 과 같은 키). 모르는 키는 무시한다.

struct Project: Decodable, Identifiable, Hashable {
    let id: String
    let name: String?
    let status: String?
    let production_status: String?
    let monetization: String?
    let summary: String?
    let updated_at: String?
}

struct ProjectList: Decodable {
    let projects: [Project]
}

struct Change: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let status: String
    let priority: String?
    let milestone: String?
    let note: String?
    let updated_at: String?
}

struct Milestone: Decodable, Identifiable, Hashable {
    let id: String
    let name: String?
    let target_date: String?
    let status: String?
    let done: Int
    let total: Int
}

struct Board: Decodable {
    let product: String
    let name: String?
    let changes: [Change]
    let milestones: [Milestone]
}

struct Activity: Decodable, Identifiable, Hashable {
    let eventType: String
    let title: String
    let ts: String
    let product: String?
    let change: String?
    let summary: String?
    var id: String { "\(ts)|\(eventType)|\(title)" }
}

struct ActivityList: Decodable {
    let events: [Activity]
}

struct Undone: Decodable {
    let undone: String
    let op_id: String
}

/// 상태값 → 화면 말 (데이터는 영문 대문자 그대로)
enum Term {
    static func status(_ s: String) -> String {
        switch s.uppercased() {
        case "IDEA": return "아이디어"
        case "PLAN": return "계획"
        case "BUILD": return "만드는 중"
        case "REVIEW": return "리뷰 중"
        case "SHIP_READY": return "출시 직전"
        case "SHIPPED": return "출시됨"
        case "PAUSED": return "잠시 멈춤"
        case "CANCELLED": return "하지 않음"
        case "ACTIVE": return "진행 중"
        case "PLANNED": return "예정"
        case "DONE": return "완료"
        case "LIVE": return "라이브"
        default: return s
        }
    }

    /// 작업 보드 열 순서
    static let flow = ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY", "SHIPPED", "PAUSED", "CANCELLED"]
}
