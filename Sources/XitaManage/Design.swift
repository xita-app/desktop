import SwiftUI

/// 공용 디자인 토큰 — 8pt 그리드, 통일 card/section/여백. 전체 화면이 이 하나를 쓴다.
enum XUI {
    /* ======================================================================
     * 표시 용어 계층 (Terminology layer) — research run 20260830
     * 변경 전 정책: 데이터 모델 명사(change/dispatch/capability...)가 화면에 그대로 노출
     *   — 사용자 진언: "changes라는 개념이 확 와 닿지가 않아"
     * 변경 후 정책: 화면은 사용자 언어(Korean everyday noun), 정본 frontmatter/REST/스키마는
     *   기존 영문 키 불변. 용어는 표시 계층에서 변환하고 내부 스키마·경로·ID는 건드리지 않아
     *   기존 데이터·API 호환성을 유지한다.
     * 변경 이유: 내부 모델명('change' 등)을 화면 최상위 명칭으로 노출하지 않고 '기능/할 일/출시' 등
     *   일상어로 분리해 직관성을 높이기 위함
     * 영향 범위: ContentView/AppModel 오류문구 전체. type·target·REST 경로·파일명 무변경
     * ==================================================================== */
    static func term(_ model: String) -> String {
        switch model {
        case "change": return "할 일"           // 작업의 기본 단위
        case "workbench": return "메모"
        case "milestone": return "마일스톤"       // 익숙한 일상어 유지
        case "capability": return "기능"
        case "release": return "출시"
        case "dispatch": return "위임"            // 에이전트에 넘긴 일
        case "proposal": return "제안"
        case "insight": return "관찰"
        case "decision": return "결정"
        case "artifact": return "문서"
        case "reference": return "참조"
        case "patch": return "문서 보완"
        case "readiness": return "출시 준비"
        case "product": return "제품"
        default: return model
        }
    }

    /// 열거값 상태 → 한국어 한 단락 (isometric: 데이터는 영문 대문자 불변)
    static func termStatus(_ status: String) -> String {
        switch status.uppercased() {
        case "IDEA": return "아이디어"
        case "PLAN": return "계획"
        case "BUILD": return "만드는 중"
        case "REVIEW": return "리뷰 중"
        case "SHIP_READY": return "출시 직전"
        case "SHIPPED": return "출시됨"
        case "PAUSED": return "잠시 멈춤"
        case "CANCELLED": return "하지 않음"
        // 관찰/가설
        case "OPEN": return "열림"
        case "VALIDATED": return "검증됨"
        case "OUTDATED": return "지난 것"
        // 위임(에이전트) 런 상태
        case "DISPATCHED": return "보냄"
        case "AWAITING_INPUT": return "나를 기다림"
        case "RESULT_READY": return "결과 확인 필요"
        case "WORKING": return "작업 중"
        case "MERGED": return "반영됨"
        case "CLOSED": return "끝남"
        case "FAILED": return "실패"
        // 출시 (PLANNED는 아래 마일스톤과 공유)
        case "PREPARING": return "준비 중"
        case "READY": return "제출 대기"
        case "SUBMITTED": return "제출됨"
        case "RELEASED": return "나갔음"
        case "ROLLED_BACK": return "되돌림"
        // 메모함(워크벤치)
        case "CAPTURED": return "담김"
        case "PROMOTED": return "승격됨"
        case "ARCHIVED": return "보관함"
        case "DISCARDED": return "버림"
        // 제안
        case "PENDING": return "내 판단 대기"
        case "APPROVED": return "승인함"
        case "REJECTED": return "거절함"
        // 마일스톤/제품 운영 상태
        case "PLANNED": return "예정"
        case "ACTIVE": return "진행"
        case "DONE": return "완료"
        case "PRODUCTION": return "운영 중"
        case "BETA": return "베타"
        case "DEVELOPMENT": return "개발 중"
        case "MAINTENANCE": return "관리 모드"
        case "RETIRED": return "은퇴"
        case "OK": return "정상"
        case "DRIFT": return "컨텍스트 어긋남"
        case "OFFLINE": return "오프라인"
        /* 보고함 제안 상태 (새, 소유자 2026-11-13) — 데몬 `/v1/desk` 의 소문자 status 를 대문자로 받아 같은 층에서 바꾼다.
         * done 은 위의 "완료"를 쓰고, 보고함의 지난 것 칸은 XUI.deskPastLabel 이 '확인함'으로 보인다. */
        case "NEW": return "새 제안"
        case "DISCUSSING": return "대화 중"
        case "QUEUED": return "차례 기다림"
        case "PROCESSING": return "처리 중"
        case "REPORTED": return "보고 도착"
        case "TODO": return "할 일로"
        case "LATER": return "나중에"
        case "DELETED": return "삭제함"
        default: return status
        }
    }

    /* 실행이 남긴 확인 필요 (새, 2026-11-18, C2)
     * 변경 전 정책: 할 일이 실행 실패로 멈춰도 카드에 아무 표시가 없었다. 데몬이 남긴 신호를 읽는 곳이 없었다.
     * 변경 후 정책: 데몬이 할 일에 남긴 run_attention 을 사람 말로 바꿔 카드에 붙인다.
     * 변경 이유: 실패·finish 없이 끝난 실행을 소유자가 알아챌 수 있어야 한다 (소유자 승인 2026-11-18).
     * 영향 범위: 표시 글자만. 필드가 없는 옛 데몬에서는 nil 이라 아무것도 붙지 않는다. */
    /// 실행이 남긴 확인 필요 이유 → 사람 말 (모르는 값은 nil)
    static func runAttention(_ reason: String?) -> String? {
        switch reason?.lowercased() {
        case "failed": return "실행 실패"
        case "unfinished": return "끝나지 않음"
        case "retry_spent": return "재시도 소진"
        default: return nil
        }
    }

    /* 보고함 표시 말 (새)
     * 변경 전 정책: 없음 (새 화면).
     * 변경 후 정책: 보고함의 삭제 이유·지난 것 상태·자동 정리 기록 종류를 사람 말로 바꾼다. 모르는 값은 원시값 대신 뭉뚱그린 말.
     * 변경 이유: 보고함 화면 (소유자 2026-11-13). 데몬 값(unneeded·move 등)을 화면에 그대로 내지 않게.
     * 영향 범위: 보고함·홈 요약·제품 제안·채팅 제안 막대 표시만. */
    static let deskReasons: [(String, String)] = [("unneeded", "필요 없음"), ("already", "이미 함"), ("wrong", "방향이 틀림")]

    static func deskReasonLabel(_ r: String?) -> String? {
        guard let r, !r.isEmpty else { return nil }
        return deskReasons.first { $0.0 == r }?.1 ?? "기타"
    }

    /// 자동 정리 기록 종류 → 말 (옛 홈 '자동 정리' 카드와 같은 말)
    static func recordKindLabel(_ kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "release": return "출시"
        case "move": return "할 일"
        case "version": return "버전"
        case "new": return "새 할 일"
        case "research": return "경쟁 조사"
        case "review": return "코드 리뷰"
        case "idea": return "제품 아이디어"
        case "triage": return "정리"
        case "issues": return "이슈 정리"
        case "judge": return "할 일 판정"
        case "undo": return "되돌림"
        default: return "자동 정리"
        }
    }

    static func recordKindIcon(_ kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "release": return "paperplane"
        case "move": return "arrow.right.circle"
        case "version": return "tag"
        case "new": return "plus.circle"
        case "research": return "magnifyingglass"
        case "review": return "eye"
        case "idea": return "lightbulb"
        case "triage", "judge": return "checkmark.seal"
        case "issues": return "exclamationmark.bubble"
        default: return "wand.and.stars"
        }
    }

    /// kind/유형 원시값 → 사용자어 (OBSERVATION 같은 코드를 화면에 그대로 안 낸다)
    static func termKind(_ k: String) -> String {
        switch k.uppercased() {
        case "OBSERVATION": return "관찰"
        case "INTERVIEW": return "인터뷰"
        case "FOCUS_GROUP": return "포커스 그룹"
        case "SECONDARY": return "다른 곳에서 얻은 자료"
        case "DERIVED": return "따져낸 것"
        case "RETRO": return "회고"
        case "OPPORTUNITY": return "기회"
        case "ASSUMPTION": return "가정"
        case "DIRECTION": return "방향"
        case "SCOPE": return "범위"
        case "ARCHITECTURE": return "구조"
        case "UX": return "경험"
        case "DECISION": return "결정"
        case "REVIEW": return "리뷰"
        case "RELEASE": return "출시"
        case "CONTEXT_DRIFT": return "컨텍스트가 어긋남"
        case "ARTIFACT_CONFLICT": return "문서 충돌"
        case "SHIP_BLOCKER": return "출시 차단"
        case "SYNC_CONFLICT": return "동기화 충돌"
        case "AGENT_WAITING": return "에이전트 대기"
        case "GITHUB": return "깃허브"
        case "FIGMA": return "피그마"
        case "LINEAR": return "리니어"
        case "GENERIC": return "일반"
        case "PAGE": return "페이지"
        case "LINK": return "링크"
        case "ASSET": return "자산"
        case "MOBILE_SAAS": return "모바일 서비스"
        case "WEB_SAAS": return "웹 서비스"
        default: return k
        }
    }

    /* 토큰 원천 — 개별 뷰가 이 값들을 우회해 하드코딩하지 않는다(2026-09 감사 P3).
     * 변경 전 정책: 카드는 옅은 면(primary 4%) + 머리카락 경계선(primary 8%)으로 라이트·다크 모두 같은 깊이로 보였다.
     * 변경 후 정책: 카드는 mac glass — 반투명 재료(regularMaterial) + 머리카락 경계선(primary 6%) + 아주 옅은 그림자.
     *   뒤에 깔린 창 배경이 비쳐 유리 느낌을 낸다(라이트·다크 모두 시스템 재료를 따른다).
     * 변경 이유: 전체 UI에 mac glass 느낌 적용 (소유자 2026-11-06).
     * 영향 범위: XCard·XUI.card·카드형 행 전부(xCardSurface). 데이터 무관. */
    static let pad: CGFloat = 16
    static let gap: CGFloat = 12
    static let cardRadius: CGFloat = 12
    static let chipRadius: CGFloat = 6
    /// 페이지 좌우 여백 / 위아래 여백 / 섹션 사이
    static let pageInset: CGFloat = 28
    static let pageTop: CGFloat = 24
    static let sectionGap: CGFloat = 28
    /// 본문 줄 사이 추가 간격 (한글 본문이 빽빽해 보이지 않게)
    static let lineSpacing: CGFloat = 3
    static let cardFill = Color.primary.opacity(0.04)
    static let cardStroke = Color.primary.opacity(0.06)

    /* 주의(경고) 텍스트 색 — 라이트/다크 공용
     * 변경 전 정책: 경고 라벨에 .yellow 텍스트 사용
     * 변경 후 정책: systemOrange 기반 토큰(XUI.caution)으로 통일
     * 변경 이유: 노란 글자는 라이트 모드의 밝은 카드 배경에서 대비가 부족해 읽기 어렵다(테마 지원 감사)
     * 영향 범위: 경고 텍스트 색만. 배경 tint(.yellow.opacity) 는 글자색이 primary 라 그대로 둔다 */
    static let caution = Color(nsColor: .systemOrange)

    static func card<Content: View>(_ content: () -> Content) -> some View {
        content()
            .padding(pad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .xCardSurface()
    }

    static func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
            .padding(.bottom, 2)
    }

    /* 제품 운영 상태 색 (새, 2026-11-19)
     * 변경 전 정책: 제품 상태(DEVELOPMENT·BETA·PRODUCTION·MAINTENANCE·RETIRED)가 이 표에 없어 전부 회색(기본값)으로 보였다.
     * 변경 후 정책: 제품 상태도 할 일 상태처럼 제 색을 가진다 — 개발 중 파랑, 베타 주황, 운영 중 초록, 관리 모드 청록, 은퇴 회색.
     * 변경 이유: 현황 제품 카드에서 상태가 색으로 구분되지 않는다 (사용자 처리메모 3, 2026-11-19).
     * 영향 범위: XUI.statusChip·statusColor 를 쓰는 표시만(현황 카드·제품 화면 머리·사이드바 상태 점). 데이터 무관. */
    static func statusColor(_ status: String) -> Color {
        switch status.uppercased() {
        case "SHIPPED", "DONE", "APPLIED", "APPROVED", "ACTIVE", "MERGED", "PRODUCTION": return .green
        case "REVIEW", "SHIP_READY", "PENDING", "SUBMITTED", "PREPARING", "RESULT_READY", "BETA": return .orange
        case "BUILD", "WORKING", "DEVELOPMENT": return .blue
        case "PLAN", "READY": return .purple
        case "MAINTENANCE": return .teal
        case "BLOCKED", "CONFLICT", "CRITICAL", "AWAITING_INPUT", "FAILED": return .red
        case "CANCELLED", "ROLLED_BACK", "SUPERSEDED", "REJECTED", "ARCHIVED", "DISMISSED", "RETIRED": return .gray
        default: return Color(nsColor: .secondaryLabelColor)
        }
    }

    static func statusChip(_ status: String) -> some View {
        XPill(XUI.termStatus(status), color: statusColor(status))
    }
}

/// 카드 셸 — GroupBox 대체 표준
struct XCard<Content: View>: View {
    let title: String?
    let trailing: AnyView?
    @ViewBuilder let content: () -> Content

    init(_ title: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.gap) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline)
                    Spacer()
                    if let trailing { trailing }
                }
            }
            content()
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .xCardSurface()
    }
}
