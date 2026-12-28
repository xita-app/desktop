import SwiftUI
import AppKit
import XitaAgent
import XitaCoreBridge

/* 보고함 화면 (새 — 옛 '제안' 화면을 대신한다)
 * 변경 전 정책: 사이드바 '제안'은 AI 조언을 종류별 카드로 보이고 할 일로 만들기·숨기기만 했다. 홈에 '오늘의 제안'·'자동 정리'·
 *   '내가 결정할 일'이 따로 있었고, 숨긴 이유가 남지 않아 같은 제안이 다시 왔다.
 * 변경 후 정책: 소유자는 AI 팀의 팀장이다. 보고함 한 화면에 탭 넷 —
 *   결정할 것: 제안 카드(물어보기·즉시 처리·할 일로·나중에·삭제). 맨 위 '승인·검토' 줄은 뺐다(플래너 인박스, 2026-11-20).
 *   처리 중: 차례 기다림·처리 중(경과 시간·대화 보기·멈추기). 처리 중이 있으면 5초마다 다시 읽는다.
 *   확인할 보고: 처리 보고(결과 한 줄·전문·확인·이어가기·할 일로·다시 처리)와 자동 정리 기록(누르면 그 할 일, 확인·되돌리기),
 *     '모두 확인', 옛 홈의 '지금 정리'.
 *   지난 것: 확인함·할 일로·삭제(이유)·나중에(날짜) + 다시 꺼내기.
 *   오른쪽 위 분석 모델·'AI 분석'과 마지막 분석 시각, 아래에 접힌 '근거가 된 신호'.
 * 변경 이유: 제안이 카드로 보이기만 해 너무 단순했다 — 대화로 묻고, AI 에게 맡기고, 보고만 확인하게 (소유자 2026-11-13).
 *   xita 웹의 같은 화면과 구성·문구·동작을 맞춘다.
 * 영향 범위: 사이드바 '보고함'(옛 '제안') 화면. 데이터는 데몬 `/v1/desk` (AppModel 의 보고함 읽기·동작).
 *
 * (변경, 2026-12-22) 확인만 누르는 보고 없애기
 * 변경 전 정책: 자동 정리 기록과 모든 처리 결과가 '확인할 보고'에 쌓여 정할 것이 없어도 확인을 눌러야 했다.
 *   제안은 온 순서대로 전부 보였고, 즉시 처리는 로컬 커밋에서 멈췄다.
 * 변경 후 정책: '답할 보고'에는 실패했거나 소유자가 정할 것이 남은 처리만 온다. 자동 정리 기록은 '지난 것' 안에 확인 단추 없이 접어 둔다.
 *   결정할 것은 매출 효과순 몇 개만 보이고 나머지는 '다음 제안'에 접는다. '승인'은 커밋·푸시·스토어 문구 반영·앱 배포까지,
 *   '작업만 하고 배포 안 함'은 이 컴퓨터의 커밋까지 (이름·푸시 2026-12-23). 나간 제안의 앞뒤 수치는 '지난 것'의 성적표에 보인다.
 * 변경 이유: 의미 없는 확인을 없애고 성장 제안에 집중 (사용자 요청 2026-12-22). 웹과 같은 구성·문구.
 * 영향 범위: 보고함 네 탭·홈 요약·제품 '이 제품 제안'·대화 위 제안 막대. */
struct DeskView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    /// 고른 탭 (홈 요약 카드가 숫자를 누르면 그 탭으로 연다)
    @AppStorage(DeskTab.storageKey) private var tabRaw = DeskTab.decide.rawValue
    @State private var confirmAckAll = false
    @State private var ackError: String?
    @State private var ackBusy = false

    private var tab: DeskTab { DeskTab(rawValue: tabRaw) ?? .decide }
    private var working: Bool { (model.desk?.counts.working ?? 0) > 0 }

    var body: some View {
        XPage(title: "보고함", subtitle: subtitle) {
            if let info = analysisInfo {
                Text(info).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            AdviceModelMenu()
            AnalyzeButton(product: nil)
            /* 할 일 자동정리 (새, 2026-11-19)
             * 변경 전 정책: 정리는 '확인할 보고' 탭의 '지금 정리'(자가 관리 한 바퀴 전체)뿐이었고 모델·지시를 못 골랐다.
             * 변경 후 정책: 보고함 머리에도 자동정리를 둔다 — 누르면 모델·effort(기본은 xita 기본값)와 추가 지시를 묻고 할 일 정리만 시킨다.
             * 변경 이유: 할일·보고함에 자동정리 기능 추가 (사용자 처리메모 1, 2026-11-19).
             * 영향 범위: 보고함 머리 동작 하나. '지금 정리'(한 바퀴 전체)는 그대로 둔다.
             *
             * (변경, 2026-12-09) 묻지 않고 바로 정리
             * 변경 전 정책: 누르면 모델·effort·추가 지시 시트를 띄웠다.
             * 변경 후 정책: 시트 없이 바로 시작한다(xita 기본값). 에이전트가 마친 할 일은 규칙으로 먼저 닫힌다.
             * 변경 이유: 마친 일은 규칙으로 닫으니 고를 것이 없다 (사용자 결정 2026-12-09). 웹과 같은 동작.
             * 영향 범위: 이 버튼. 진행 표시·끝 알림은 그대로. */
            Button { model.runTidy() } label: {
                Label(model.autopilotRunning ? "정리 중…" : "자동정리", systemImage: "wand.and.stars")
            }
            .controlSize(.small)
            .disabled(model.autopilotRunning)
            .help("에이전트가 마친 할 일을 닫고, 이미 끝났거나 필요 없어진 할 일을 찾아 정리합니다")
        } content: {
            if let err = model.deskError { ErrorBanner(text: err) }
            if let err = model.portfolioError ?? model.lastError { ErrorBanner(text: err) }
            if let errs = model.desk?.analysis?.errors, !errs.isEmpty {
                Label("AI 분석이 일부 실패했습니다 — " + errs.joined(separator: " · "), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(XUI.caution).lineLimit(3)
            }
            Picker("", selection: $tabRaw) {
                ForEach(DeskTab.allCases) { t in Text(label(t)).tag(t.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 560)
            switch tab {
            case .decide: DeskDecideTab()
            case .working: workingTab
            case .reports: reportsTab
            case .past: pastTab
            }
            AdviceSignalsSection(selection: $selection)
        }
        .task { model.loadDesk() }
        // 처리 중인 것이 있으면 5초마다 다시 읽는다 — 화면이 사라지거나 처리가 다 끝나면 멈춘다
        .task(id: working) {
            guard working else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                await model.reloadDesk()
            }
        }
        .confirmationDialog("답할 보고를 모두 닫을까요?", isPresented: $confirmAckAll, titleVisibility: .visible) {
            Button("모두 닫기") { ackAll() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("보고는 '지난 것'에 남습니다.")
        }
    }

    private func label(_ t: DeskTab) -> String {
        switch t {
        case .decide: return "결정할 것 (\(model.deskDecideCount))"
        case .working: return "처리 중 (\(model.desk?.counts.working ?? 0))"
        case .reports: return "답할 보고 (\(model.desk?.counts.reports ?? 0))"
        case .past: return "지난 것"
        }
    }

    private var subtitle: String {
        "AI 팀이 올린 성장 제안을 결정합니다"
    }

    /// 마지막 분석: "규칙 기반 · 3분 전"
    private var analysisInfo: String? {
        guard let a = model.desk?.analysis, let ago = XUI.ago(a.at) else { return nil }
        let src = a.source == "rule" ? "규칙 기반" : (a.source ?? "")
        return [src.isEmpty ? nil : src, "마지막 분석 \(ago)"].compactMap { $0 }.joined(separator: " · ")
    }

    // ---- 처리 중 ----------------------------------------------------------------

    @ViewBuilder private var workingTab: some View {
        let cards = (model.desk?.working ?? []).compactMap(\.card)
        if cards.isEmpty {
            XEmpty("처리 중인 제안이 없습니다 — '승인'을 누르면 여기서 차례대로 처리합니다", icon: "gearshape.2")
                .padding(XUI.pad).xCardSurface()
        } else {
            LazyVStack(spacing: XUI.gap) {
                ForEach(cards) { c in DeskCardView(card: c, phase: .working) }
            }
        }
    }

    // ---- 확인할 보고 --------------------------------------------------------------

    @ViewBuilder private var reportsTab: some View {
        let items = model.desk?.reports ?? []
        LazyVStack(alignment: .leading, spacing: XUI.gap) {
            HStack(spacing: 12) {
                AutopilotControl()
                Spacer(minLength: 8)
                if ackBusy { ProgressView().controlSize(.small) }
                Button("모두 닫기") { confirmAckAll = true }
                    .controlSize(.small)
                    .disabled(items.isEmpty || ackBusy)
            }
            if let ackError {
                Label(ackError, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
            if items.isEmpty {
                XEmpty("답할 보고가 없습니다 — 실패했거나 직접 정할 것이 남은 처리만 여기로 옵니다", icon: "tray")
                    .padding(XUI.pad).xCardSurface()
            } else {
                ForEach(items.compactMap(\.card)) { c in DeskCardView(card: c, phase: .reported) }
            }
        }
    }

    private func ackAll() {
        ackBusy = true
        ackError = nil
        Task {
            defer { ackBusy = false }
            do { try await model.deskAck(keys: [], all: true) } catch {
                ackError = "모두 닫지 못했습니다 — \(AppModel.deskMessage(error))"
            }
        }
    }

    // ---- 지난 것 ----------------------------------------------------------------

    @ViewBuilder private var pastTab: some View {
        let cards = (model.desk?.past ?? []).compactMap(\.card)
        let outcomes = model.desk?.outcomes ?? []
        let records = (model.desk?.log ?? []).compactMap(\.record)
        LazyVStack(spacing: XUI.gap) {
            if !outcomes.isEmpty { DeskOutcomesCard(rows: outcomes) }
            if cards.isEmpty {
                XEmpty("아직 지난 결정이 없습니다", icon: "clock.arrow.circlepath")
                    .padding(XUI.pad).xCardSurface()
            } else {
                ForEach(cards) { c in DeskCardView(card: c, phase: .past) }
            }
            if !records.isEmpty { DeskNotesCard(records: records) }
        }
    }
}

/// 보고함 탭
enum DeskTab: String, CaseIterable, Identifiable {
    case decide, working, reports, past
    var id: String { rawValue }
    static let storageKey = "xita.desk.tab"
}

/// '결정할 것' 탭: 제안 카드
struct DeskDecideTab: View {
    @EnvironmentObject private var model: AppModel
    @State private var showNext = false

    var body: some View {
        let cards = (model.desk?.decide ?? []).compactMap(\.card)
        let next = (model.desk?.backlog ?? []).compactMap(\.card)
        /* 보이는 카드만 그리기 (변경, 2026-12-22)
         * 변경 전 정책: 보고함 네 탭이 카드를 일반 스택에 담아, 화면 밖 카드까지 열 때·갱신할 때마다 모두 그렸다.
         * 변경 후 정책: 지연 스택으로 보이는 카드만 그린다.
         * 변경 이유: 카드가 많으면 보고함이 늦게 열린다 (사용자 2026-12-22).
         * 영향 범위: 보고함 네 탭의 그리기 성능만. 내용·동작은 그대로다. */
        LazyVStack(alignment: .leading, spacing: XUI.gap) {
            if model.desk?.paused == true {
                Label("자동 조사가 꺼져 있어 새 제안이 올라오지 않습니다 — 설정에서 켤 수 있습니다", systemImage: "pause.circle")
                    .font(.callout).foregroundStyle(XUI.caution)
            }
            if cards.isEmpty {
                XEmpty(model.desk?.analysis?.at == nil
                       ? "아직 분석 전입니다 — 'AI 분석'을 누르면 수익·기능·오류·출시 제안을 만듭니다"
                       : "지금 결정할 제안이 없습니다", icon: "sparkles")
                    .padding(XUI.pad).xCardSurface()
            } else {
                DeskDecideList(cards: cards)
            }
            if !next.isEmpty {
                DisclosureGroup("다음 보고 \(DeskDecideGroup.make(next).count)개 · 위에서 정하면 차례로 올라옵니다", isExpanded: $showNext) {
                    LazyVStack(alignment: .leading, spacing: XUI.gap) {
                        DeskDecideList(cards: next)
                    }
                    .padding(.top, 8)
                }
                .font(.callout)
            }
        }
    }
}

/// 제안 성적표: 나간 제안마다 앞뒤 같은 기간의 수치
struct DeskOutcomesCard: View {
    @EnvironmentObject private var model: AppModel
    let rows: [DeskOutcome]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("제안 성적표").font(.headline)
                Text("나간 날 앞뒤 같은 기간 비교 · 다른 요인이 섞일 수 있습니다").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows) { o in
                HStack(alignment: .top, spacing: 8) {
                    XPill(Self.verdict(o.verdict).0, color: Self.verdict(o.verdict).1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(o.title ?? o.change).font(.callout).lineLimit(2)
                        Text(detail(o)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .xCardSurface()
    }

    private func detail(_ o: DeskOutcome) -> String {
        let product: String? = o.product.map { model.item("products", $0)?.name ?? $0 }
        let parts: [String?] = [product, XUI.adviceKindLabel(o.kind), o.shipped.map { "\($0) 나감" }, Self.change(o)]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// "스토어 설치 30 → 60 (10일씩)"
    static func change(_ o: DeskOutcome) -> String {
        let days = o.days ?? 0
        guard let b = o.before, let a = o.after else { return "\(days)일째, 7일이 지나면 비교합니다" }
        let label = ["visitors": "스토어 방문", "orders": "판매", "ad_usd": "광고 수익"][o.measure ?? ""] ?? "스토어 설치"
        let show = { (x: Double) in o.measure == "ad_usd" ? XUI.money(x) : "\(Int(x))" }
        return "\(label) \(show(b[o.measure])) → \(show(a[o.measure])) (\(days)일씩)"
    }

    static func verdict(_ v: String?) -> (String, Color) {
        switch v {
        case "better": return ("좋아짐", .green)
        case "worse": return ("나빠짐", .red)
        case "same": return ("차이 없음", .secondary)
        case "measuring": return ("재는 중", .blue)
        default: return ("판단하기엔 적음", .secondary)
        }
    }
}

/* 보고함 숫자 (변경)
 * 변경 전 정책: '결정할 것' = 승인·검토 줄(에이전트 대기·충돌·승인 요청·판단 대기 제안·리뷰/출시 직전 할 일) + 보고함 제안.
 *   사이드바 '보고함'·메뉴바 종 = 결정할 것 + 확인할 보고. 승인·검토 줄은 DeskNeedRow·deskApprovalRows·DeskApprovalsSection 이 그렸다.
 * 변경 후 정책: '결정할 것' = 보고함 제안(decide)뿐. 승인·검토 줄과 그 섹션은 보고함에서 뺀다.
 * 변경 이유: 보고함은 플래너 인박스 — CLI가 알아서 처리·관리하는 승인·검토 신호는 앱·웹에서 볼 필요 없다 (사용자 2026-11-20).
 * 영향 범위: 보고함 '결정할 것' 탭·사이드바 배지·메뉴바 종·홈 '결정 대기' 숫자. needsYouCount 는 그대로 둔다(다른 계산이 쓴다). */
extension AppModel {
    /// 보고함 '결정할 것' 개수 (제안)
    public var deskDecideCount: Int { desk?.counts.decide ?? 0 }

    /// 사이드바 '보고함'·메뉴바 숫자 = 결정할 것 + 답할 보고
    public var deskBadge: Int { deskDecideCount + (desk?.counts.reports ?? 0) }
}

// ---- 제안 카드 -------------------------------------------------------------------

/// 카드가 어느 칸의 모습으로 그려지나
enum DeskPhase {
    case decide, working, reported, past

    /// 상태로 정한다 ('나중에'는 기한이 됐으면 결정할 것)
    static func of(_ c: DeskCard) -> DeskPhase {
        switch c.status {
        case "queued", "processing": return .working
        case "reported": return .reported
        case "done", "todo", "deleted": return .past
        case "later": return DeskDates.due(c.until) ? .decide : .past
        default: return .decide
        }
    }
}

/// 보고함 날짜 계산 (기한은 YYYY-MM-DD)
enum DeskDates {
    static func ymd(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// 오늘에서 days 일·months 달 뒤
    static func later(days: Int = 0, months: Int = 0) -> String {
        var c = DateComponents()
        c.day = days
        c.month = months
        return ymd(Calendar.current.date(byAdding: c, to: Date()) ?? Date())
    }

    /// 기한이 됐나 (기한이 없으면 된 것)
    static func due(_ until: String?) -> Bool {
        guard let until, !until.isEmpty else { return true }
        return until <= ymd(Date())
    }

    /// "2026-11-20" → "11월 20일"
    static func short(_ ymd: String?) -> String? {
        guard let ymd else { return nil }
        let parts = ymd.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return ymd }
        return "\(parts[1])월 \(parts[2])일"
    }

    /// 처리를 시작한 뒤 지난 시간 "3분 12초"
    static func elapsed(since iso: String?, now: Date) -> String? {
        guard let iso, let start = AppModel.parseDateLoose(iso) else { return nil }
        let s = max(0, Int(now.timeIntervalSince(start)))
        if s < 60 { return "\(s)초" }
        if s < 3600 { return "\(s / 60)분 \(s % 60)초" }
        return "\(s / 3600)시간 \(s % 3600 / 60)분"
    }
}

extension XUI {
    /// 지난 것 칸의 상태 말: 확인함 · 할 일로 · 삭제(이유) · 나중에(날짜)
    static func deskPastLabel(_ c: DeskCard) -> String {
        switch c.status {
        case "done": return "끝남"
        case "todo": return "할 일로"
        case "deleted": return "삭제" + (deskReasonLabel(c.reason).map { " · \($0)" } ?? "")
        case "later": return "나중에" + (DeskDates.short(c.until).map { " · \($0)까지" } ?? "")
        default: return termStatus(c.status)
        }
    }
}

/// 화면 이동·대화 열기 (본 창 선택은 알림으로 바꾼다 — 어느 화면·창에서 불러도 같다)
@MainActor
enum DeskNav {
    static func go(_ s: AppModel.Selection) {
        NotificationCenter.default.post(name: .xitaNavigate, object: s)
    }

    /// 본 창을 앞으로 (에이전트 대화 창에서 '보고함으로')
    static func showMain() {
        NSApp.windows.first { ($0.identifier?.rawValue ?? "").hasPrefix("main") }?.makeKeyAndOrderFront(nil)
    }

    /* 제안 대화 열기 (새)
     * 변경 전 정책: 없음 (새 기능).
     * 변경 후 정책: 제품이 있는 제안은 그 제품 화면의 채팅(제품 저장소 세션)으로 가서 그 세션을 연다. 제품이 없거나 모르는 제품이면
     *   '에이전트 대화' 창을 열고 그 세션을 연다(앱 진입점이 알림을 받아 연다). 연 세션은 데몬 지켜보기로 처리 중인 턴도 실시간으로 보인다.
     * 변경 이유: 보고함 물어보기·대화 보기·이어가기 (소유자 2026-11-13).
     * 영향 범위: 제품 채팅의 지금 대화·에이전트 대화 창의 지금 대화가 그 세션으로 바뀐다. */
    static func openSession(_ sid: String, product: String?, model: AppModel, openWindow: OpenWindowAction) {
        if let p = product, model.item("products", p) != nil {
            let root = productRoot(model.metrics(p), repo: model.portfolioCard(p)?.repoPath)
            let chat = WorkspaceStore.shared.chat(product: p, root: root)
            WorkspaceStore.shared.modes[p] = .chat
            Task { await chat.reveal(sid) }
            go(.product(p))
            showMain()
        } else {
            NotificationCenter.default.post(name: .xitaOpenAgentSession, object: sid)
            openWindow(id: "agent")
        }
    }
}

/// 결정할 것의 앱 하나 묶음. 제품 없는 제안은 한 장씩
struct DeskDecideGroup: Identifiable, Equatable {
    var id: String
    var product: String?
    var cards: [DeskCard]

    /// 같은 앱끼리 모은다 (먼저 나온 앱부터, 안의 순서는 그대로)
    static func make(_ cards: [DeskCard]) -> [DeskDecideGroup] {
        var out: [DeskDecideGroup] = []
        for c in cards {
            let p = c.product.flatMap { $0.isEmpty ? nil : $0 }
            if let p, let i = out.firstIndex(where: { $0.product == p }) {
                out[i].cards.append(c)
            } else {
                out.append(DeskDecideGroup(id: p ?? "-\(c.id)", product: p, cards: [c]))
            }
        }
        return out
    }
}

/* 결정할 것을 앱별로 묶기 (새, 2026-12-23)
 * 변경 전 정책: 제안을 한 장씩 보여 하나씩 승인했다. 같은 앱의 제안 여럿을 승인하면 처리·배포·보고가 그만큼 따로였다.
 * 변경 후 정책: 같은 앱의 제안이 둘 이상이면 한데 모으고 머리에 '모두 승인'을 둔다. 처리·배포·보고는 앱마다 한 번이다.
 *   카드의 승인·나중에·삭제로 하나씩 정할 수도 있다.
 * 변경 이유: 여러 사항이면 묶어서 보고하고 한 번에 처리하게 (사용자 요청 2026-12-23). 웹 deskDecideList 와 같은 구성·문구.
 * 영향 범위: 보고함 결정할 것·다음 제안의 순서와 묶음 머리.
 *
 * (변경, 2026-12-23) 앱마다 최종 보고 카드 하나
 * 변경 전 정책: 앱 머리 아래에 제안 카드가 낱장으로 이어졌고, 조사원마다의 제안을 직접 견줘야 했다.
 * 변경 후 정책: 정리 담당이 취합한 결론·설명과 효과순 항목을 카드 하나로 보인다. 항목의 체크를 빼면 이번에는 하지 않고 30일 뒤 다시
 *   올라온다. 정리 담당이 뺀 것과 이유, 제안 원문은 접어 둔다. 최종 보고가 아직 없으면 항목만 묶어 보인다.
 * 변경 이유: 취합한 최종 보고 하나를 보고 정하게 (사용자 요청 2026-12-23).
 * 영향 범위: 보고함 결정할 것·다음 보고, 홈 요약, 제품 '이 제품 제안'.
 *
 * (변경, 2026-12-24) 체크를 뺀 항목은 폐기
 * 변경 전 정책: 승인·작업만 할 때 체크를 뺀 항목은 30일 뒤 다시 올라왔다(later).
 * 변경 후 정책: 체크를 뺀 항목은 폐기한다(drop). '모두 나중에'만 30일 뒤로 미룬다. 확인 창에 폐기 건수를 알린다.
 * 변경 이유: 고른 것만 처리하고 고르지 않은 것은 버린다 (사용자 요청 2026-12-24). 웹 deskApproveAll 과 같다.
 * 영향 범위: 앱 보고 카드의 승인·작업만 단추. */
struct DeskDecideList: View {
    @EnvironmentObject private var model: AppModel
    let cards: [DeskCard]

    var body: some View {
        ForEach(DeskDecideGroup.make(cards)) { g in
            if let p = g.product {
                DeskAppCard(app: report(p) ?? DeskApp(product: p, items: g.cards.map { .init(id: $0.id) }), cards: g.cards)
            } else {
                ForEach(g.cards) { c in DeskCardView(card: c, phase: .decide) }
            }
        }
    }

    private func report(_ product: String) -> DeskApp? { model.desk?.apps?.first { $0.product == product } }
}

struct DeskAppCard: View {
    @EnvironmentObject private var model: AppModel
    let app: DeskApp
    let cards: [DeskCard]
    /// 이번에는 뺀 항목
    @State private var off: Set<String> = []
    @State private var confirm = false
    @State private var confirmLocal = false
    @State private var each = false
    @State private var showDropped = false
    @State private var busy = false
    @State private var error: String?

    private struct Row: Identifiable {
        var n: Int
        var item: DeskApp.Item
        var card: DeskCard
        var id: String { item.id }
    }

    private var name: String { model.item("products", app.product)?.name ?? app.product }
    private var rows: [Row] {
        let found = app.items.compactMap { i in cards.first { $0.id == i.id }.map { (i, $0) } }
        return found.enumerated().map { Row(n: $0.offset + 1, item: $0.element.0, card: $0.element.1) }
    }

    /// 확인 문구 (웹과 같은 말)
    static func message(_ name: String, _ count: Int, skipped: Int = 0) -> String {
        "\(name): 제안 \(count)건을 한 번에 처리합니다. 검증을 통과하면 커밋·푸시하고 스토어 문구 반영과 앱 프로덕션 배포(심사 제출)를 한 번만 하고, 보고도 하나로 옵니다. 아직 푸시하지 않은 이전 커밋도 함께 올라갑니다. 가격 변경과 돈 쓰는 광고는 하지 않고 초안만 만들어 묻습니다."
            + skippedNote(skipped)
    }

    /// 체크를 뺀 항목 안내 (웹과 같은 말)
    static func skippedNote(_ skipped: Int) -> String {
        skipped > 0 ? " 체크를 뺀 \(skipped)건은 폐기합니다." : ""
    }

    var body: some View {
        let rows = rows
        let picked = rows.filter { !off.contains($0.id) }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(name) { DeskNav.go(.product(app.product)) }.buttonStyle(.link)
                Text("제안 \(rows.count)건").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let m = XUI.modified(app.at) { Text(m).font(.caption2).foregroundStyle(.tertiary) }
            }
            if let h = app.headline, !h.isEmpty {
                Text(h).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            if let s = app.summary, !s.isEmpty {
                Text(s).font(.callout).foregroundStyle(.secondary).lineSpacing(XUI.lineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows) { row($0) }
            details
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red) }
            HStack(spacing: 8) {
                Button("\(picked)건 승인") { confirm = true }.buttonStyle(.borderedProminent).disabled(picked == 0)
                Button("작업만 하고 배포 안 함") { confirmLocal = true }.disabled(picked == 0)
                Button("모두 나중에") { send(ids: [], later: app.split(off: []).ids, drop: [], ship: false) }
                    .help("지우지 않고 30일 뒤 다시 올립니다")
                if busy { ProgressView().controlSize(.small) }
            }
            .controlSize(.small)
            .disabled(busy)
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .xCardSurface()
        .confirmationDialog("\(name) 제안 \(picked)건을 승인할까요?", isPresented: $confirm, titleVisibility: .visible) {
            Button("승인하고 끝까지 실행") { approve(ship: true) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(Self.message(name, picked, skipped: rows.count - picked))
        }
        .confirmationDialog("작업만 하고 배포는 하지 않을까요?", isPresented: $confirmLocal, titleVisibility: .visible) {
            Button("작업만 하기") { approve(ship: false) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(DeskCardView.processMessage(name) + Self.skippedNote(rows.count - picked))
        }
    }

    @ViewBuilder private var details: some View {
        DisclosureGroup("제안 원문 보기", isExpanded: $each) {
            VStack(spacing: XUI.gap) {
                ForEach(cards) { c in DeskCardView(card: c, phase: .decide, showProduct: false) }
            }
            .padding(.top, 8)
        }
        .font(.callout)
        if let d = app.dropped, !d.isEmpty {
            DisclosureGroup("정리하며 뺀 제안 \(d.count)건", isExpanded: $showDropped) {
                ForEach(d) { x in
                    Text("· \(x.title ?? x.id) — \(x.reason ?? "")").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
        }
    }

    private func row(_ r: Row) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(r.card.title ?? "", isOn: Binding(get: { !off.contains(r.id) },
                                                    set: { if $0 { off.remove(r.id) } else { off.insert(r.id) } }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(r.n). \(r.card.title ?? "")").font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    XPill(XUI.adviceKindLabel(r.card.kind), color: .accentColor, icon: XUI.adviceIcon(r.card.kind))
                }
                if let t = [r.item.note, r.card.why].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
                    Text(t).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                if let k = r.item.also?.count, k > 0 {
                    Text("같은 제안 \(k)건을 합쳤습니다").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .opacity(off.contains(r.id) ? 0.5 : 1)
    }

    private func approve(ship: Bool) {
        let s = app.split(off: off)
        send(ids: s.ids, later: [], drop: s.skipped, ship: ship)
    }

    private func send(ids: [String], later: [String], drop: [String], ship: Bool) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await model.deskApprove(ids: ids, later: later, drop: drop, ship: ship) } catch { self.error = AppModel.deskMessage(error) }
        }
    }
}

/* 보고함 제안 카드 (새 — 옛 AdviceCard 를 대신한다)
 * 변경 전 정책: 카드는 종류·영향·제목·근거·할 일과 '할 일로 만들기'·'숨기기' 두 단추뿐이었다.
 * 변경 후 정책: 칸(phase)에 따라 —
 *   결정할 것: 물어보기(대화 열기) · 즉시 처리(확인) · 할 일로(성공하면 그 할 일 알림) · 나중에(내일·1주·1달) · 삭제(이유 셋 + 메모).
 *     대화 중·다시 올라옴 표시, 근거·할 일 펼치기.
 *   처리 중: 차례 기다림 / 처리 중(경과 시간) + 대화 보기 · 멈추기(확인).
 *   확인할 보고: 결과 한 줄·성공/실패, 펼치면 보고 전문(마크다운) + 확인 · 대화에서 이어가기 · 할 일로 · 다시 처리.
 *   지난 것: 상태 말 + 다시 꺼내기 · 할 일 보기.
 *   동작은 데몬에 보내고 끝나면 보고함을 다시 읽는다. 실패는 카드 안에 빨간 글.
 * 변경 이유: 보고함 (소유자 2026-11-13, 웹과 같은 동작).
 * 영향 범위: 보고함·홈 요약·제품 '이 제품 제안'. */
struct DeskCardView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    let card: DeskCard
    var phase: DeskPhase?
    var showProduct = true
    @State private var expanded = false
    @State private var busy: String?
    @State private var error: String?
    @State private var confirmApprove = false
    @State private var confirmProcess = false
    @State private var confirmStop = false
    @State private var deleting = false
    /* 물어보기: 내 의견·지시를 먼저 적어 넘긴다 (새, 2026-11-27). 웹과 동일. */
    @State private var askingDiscuss = false
    @State private var askMessage = ""

    private var stage: DeskPhase { phase ?? DeskPhase.of(card) }
    private var productName: String? {
        card.product.map { model.item("products", $0)?.name ?? $0 }
    }
    private var members: [DeskCard.Member] { card.with ?? [] }
    /// 함께 처리한 제안이 있으면 앱 이름과 개수가 제목이다
    private var title: String {
        members.isEmpty ? card.title ?? "" : "\(productName ?? "") 제안 \(members.count + 1)건"
    }

    /// 함께 처리한 제안 목록. 전에 따로 받은 보고가 있으면 접어 둔다 (웹 deskWith 와 같다)
    private var memberList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("· \(card.title ?? "")").fixedSize(horizontal: false, vertical: true)
            ForEach(members) { m in
                if let r = m.report, !r.isEmpty {
                    DisclosureGroup("· \(m.title ?? m.id) (이전 보고)") { MarkdownView(text: r).padding(8) }
                } else {
                    Text("· \(m.title ?? m.id)").fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(title).font(.headline)
                .lineLimit(expanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if !members.isEmpty { memberList }
            content
            actions
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .xCardSurface()
        /* 우클릭 삭제 (새, 2026-11-19)
         * 변경 전 정책: 삭제는 '결정할 것' 카드의 삭제 단추로만 열렸고, 다른 칸의 카드는 지울 길이 없었다.
         * 변경 후 정책: 카드 우클릭 '삭제…'가 같은 이유 입력 팝오버를 연다(팝오버를 카드에 붙여 어느 칸에서든 열리게).
         * 변경 이유: 보고함에서 우클릭 삭제를 원함 (사용자 처리메모 4, 2026-11-19).
         * 영향 범위: 보고함 카드. 삭제 동작·이유 필수 규칙은 데몬 그대로. 처리 중 카드는 멈추기가 먼저라 삭제를 내지 않는다. */
        .contextMenu {
            if let s = card.anySession {
                Button("대화 열기") { open(s) }
            }
            if stage != .working {
                Divider()
                Button("삭제…", role: .destructive) { deleting = true }
            }
        }
        .popover(isPresented: $deleting, arrowEdge: .bottom) {
            DeskDeleteForm { reason, note in
                deleting = false
                run("delete", reason: reason, note: note)
            } cancel: {
                deleting = false
            }
        }
        .confirmationDialog("승인할까요?", isPresented: $confirmApprove, titleVisibility: .visible) {
            Button("승인하고 끝까지 실행") { run("process", ship: true) }
            Button("취소", role: .cancel) {}
        } message: {
            Text(DeskCardView.approveMessage(productName))
        }
        .confirmationDialog("작업만 하고 배포는 하지 않을까요?", isPresented: $confirmProcess, titleVisibility: .visible) {
            Button("작업만 하기") { run("process") }
            Button("취소", role: .cancel) {}
        } message: {
            Text(DeskCardView.processMessage(productName))
        }
        /* 물어보기 의견 작성 (새, 2026-11-27) — 내 의견·지시를 적어 넘긴다. 비우면 일반 분석. */
        .alert("제안 논의 — 내 의견 먼저", isPresented: $askingDiscuss) {
            TextField("내 의견·지시 (예: 확인만 해줘 / 이미 처리됐으니 정리해줘)", text: $askMessage)
            Button("대화 시작") { startDiscuss() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(card.title ?? "")
        }
        .confirmationDialog(card.status == "queued" ? "차례에서 뺄까요?" : "처리를 멈출까요?", isPresented: $confirmStop,
                            titleVisibility: .visible) {
            Button("멈추기", role: .destructive) { run("cancel") }
            Button("계속 두기", role: .cancel) {}
        } message: {
            Text(card.status == "queued" ? "아직 시작 전이라 바뀐 것은 없습니다." : "지금까지 한 일은 남고, 보고에 '사용자가 멈춤'으로 적힙니다.")
        }
    }

    /// 승인 확인 문구 (웹과 같은 말)
    static func approveMessage(_ product: String?) -> String {
        "\(product.map { "\($0): " } ?? "")AI 가 끝까지 실행합니다. 검증을 통과하면 커밋·푸시하고 스토어 문구 반영과 앱 프로덕션 배포(심사 제출)까지 합니다. 아직 푸시하지 않은 이전 커밋도 함께 올라갑니다. 가격 변경과 돈 쓰는 광고는 하지 않고 초안만 만들어 묻습니다."
    }

    /// 작업만 하기 확인 문구 (웹과 같은 말)
    static func processMessage(_ product: String?) -> String {
        "AI 가 \(product ?? "기본 작업 폴더") 저장소에서 작업하고 보고합니다. 이 컴퓨터에 커밋까지만 하고 푸시·배포·스토어 반영은 하지 않습니다."
    }

    // ---- 머리: 종류·영향·상태·제품 ----

    private var header: some View {
        HStack(spacing: 6) {
            XPill(XUI.adviceKindLabel(card.kind), color: .accentColor, icon: XUI.adviceIcon(card.kind))
            XPill(XUI.impactLabel(card.impact), color: XUI.impactColor(card.impact))
            statusPill
            Spacer(minLength: 0)
            if let m = XUI.modified(card.updated) {
                Text(m).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    .help(XUI.stamp(card.updated).map { "마지막 수정 \($0)" } ?? "")
            }
            if showProduct, let p = card.product, let name = productName {
                Button(name) { DeskNav.go(.product(p)) }
                    .buttonStyle(.link).font(.caption).lineLimit(1)
                    .help("\(name) 화면으로")
            }
        }
    }

    @ViewBuilder private var statusPill: some View {
        switch stage {
        case .decide:
            if card.status == "discussing" {
                XPill("대화 중", color: .purple, icon: "bubble.left.and.bubble.right")
            } else if card.status == "later" {
                XPill("다시 올라옴", color: .teal, icon: "arrow.uturn.up")
            }
        case .working:
            if card.status == "processing" {
                XPill("처리 중", color: .blue, icon: "gearshape.2")
            } else {
                XPill("차례 기다림", color: .secondary, icon: "hourglass")
            }
        case .reported:
            if card.report?.ok == true {
                XPill("성공", color: .green, icon: "checkmark.circle")
            } else {
                XPill("실패", color: .red, icon: "xmark.octagon")
            }
            if card.pending == true { XPill("아직 안 나감", color: .orange) }
        case .past:
            XPill(XUI.deskPastLabel(card), color: .secondary)
        }
    }

    // ---- 본문 ----

    @ViewBuilder private var content: some View {
        switch stage {
        case .decide, .past:
            if members.isEmpty, let why = card.why, !why.isEmpty {
                Text(why).font(.callout).foregroundStyle(.secondary)
                    .lineSpacing(XUI.lineSpacing).lineLimit(expanded ? nil : (stage == .past ? 1 : 2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if members.isEmpty, let action = card.action, !action.isEmpty, stage == .decide || expanded {
                Label(action, systemImage: "arrow.right.circle")
                    .font(.callout).lineLimit(expanded ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if members.isEmpty, let gain = card.expected, !gain.isEmpty {
                Text("기대 효과 · \(gain)" + (card.metric.map { " (볼 지표: \($0))" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(expanded ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            /* 새 제품 제안의 상세 내용 (새, 2026-12-28)
             * 변경 전 정책: '자세히'를 눌러도 짧게 자른 근거만 다 보였다. 우리 각도·수익 모델·출처는 메모함에 가야 볼 수 있었다.
             * 변경 후 정책: 상세(`detail`)가 있으면 펼쳤을 때 전문을 마크다운으로 보인다.
             * 변경 이유: 새 제품 제안의 내용을 다 읽고 정하게 (사용자 요청 2026-12-28).
             * 영향 범위: 보고함 결정할 것·지난 것의 제품 없는 제안 카드. 웹 deskCard 와 같은 내용. */
            if expanded, members.isEmpty, let detail = card.detail, !detail.isEmpty {
                MarkdownView(text: detail)
                    .padding(12)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if stage == .past, !(card.note ?? "").isEmpty {
                Text("메모: \(card.note ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        case .working:
            if card.status == "processing" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(DeskDates.elapsed(since: card.updated, now: ctx.date).map { "\($0)째 처리 중" } ?? "처리 중")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            } else {
                Text("앞의 처리가 끝나면 시작합니다 (제품마다 한 번에 하나)")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .reported:
            let text = card.report?.text ?? ""
            Text(DeskCard.resultLine(text)).font(.callout)
                .lineLimit(expanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if expanded, !text.isEmpty {
                MarkdownView(text: text)
                    .padding(12)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    // ---- 동작 ----

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch stage {
            case .decide: decideActions
            case .working: workingActions
            case .reported: reportedActions
            case .past: pastActions
            }
            Spacer(minLength: 0)
            if busy != nil { ProgressView().controlSize(.small) }
            if canExpand {
                Button { withAnimation(.snappy(duration: 0.15)) { expanded.toggle() } } label: {
                    Label(expanded ? "접기" : (stage == .reported ? "보고 펼치기" : "자세히"),
                          systemImage: expanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.borderless).font(.caption)
            }
        }
        .controlSize(.small)
        .disabled(busy != nil)
    }

    private var canExpand: Bool {
        switch stage {
        case .reported: return !(card.report?.text ?? "").isEmpty
        case .working: return false
        case .decide, .past: return !(card.detail ?? "").isEmpty || (card.why ?? "").count > 60 || (card.action ?? "").count > 40 || (stage == .past && !(card.action ?? "").isEmpty)
        }
    }

    @ViewBuilder private var decideActions: some View {
        Button(card.session == nil ? "물어보기" : "대화 열기") { ask() }
            .help("AI 와 이 제안을 대화로 따져 봅니다 (제품 저장소에서)")
        Button("승인") { confirmApprove = true }
            .buttonStyle(.borderedProminent)
            .help("AI 가 커밋·푸시·스토어 반영·배포까지 끝냅니다")
        Button("작업만 하고 배포 안 함") { confirmProcess = true }
            .help("AI 가 작업하고 이 컴퓨터에 커밋한 뒤 멈춥니다")
        Button("할 일로") { makeTodo() }
        // 바로 완료 (2026-12-09): 처리·할 일 없이 지난 것으로 옮긴다. 다시 꺼내기로 되돌린다 — 웹 deskCard 와 같다
        Button("완료") { run("done") }
            .help("처리할 필요 없는 제안을 바로 완료로 옮깁니다")
        Menu("나중에") {
            Button("내일") { run("later", until: DeskDates.later(days: 1)) }
            Button("1주 뒤") { run("later", until: DeskDates.later(days: 7)) }
            Button("1달 뒤") { run("later", until: DeskDates.later(months: 1)) }
        }
        .fixedSize()
        Button("삭제") { deleting = true }
            .foregroundStyle(.red)
    }

    @ViewBuilder private var workingActions: some View {
        if let s = card.anySession {
            Button("대화 보기") { open(s) }
                .help("처리하는 대화를 실시간으로 봅니다")
        }
        Button("멈추기") { confirmStop = true }
            .foregroundStyle(.red)
    }

    @ViewBuilder private var reportedActions: some View {
        Button("확인") { run("done") }
            .buttonStyle(.borderedProminent)
        if let s = card.anySession {
            Button("대화에서 이어가기") { open(s) }
        }
        Button("할 일로") { makeTodo() }
        // 처음 맡긴 범위 그대로 다시 한다 (승인한 것은 배포까지)
        Button("다시 처리") { if card.ship == true { confirmApprove = true } else { confirmProcess = true } }
    }

    /* 지난 것 대화 보기 (변경)
     * 변경 전 정책: 지난 것 카드에는 '다시 꺼내기'와 '할 일 보기/메모 보기'만 있었고, 연결된 대화를 보려면 우클릭 메뉴를 열어야 했다.
     * 변경 후 정책: 카드에 연결된 세션(`card.anySession`)이 있으면 버튼 줄에 '대화 보기' 버튼을 함께 표시한다.
     * 변경 이유: 완료·할 일 전환·삭제·미룸 이후에도 지난 결정의 논의·처리 대화를 바로 다시 열어 볼 수 있게 개선.
     * 영향 범위: 보고함 지난 것 탭의 `DeskCardView.pastActions`. */
    @ViewBuilder private var pastActions: some View {
        if let s = card.anySession {
            Button("대화 보기") { open(s) }
                .help("이 제안에서 나눈 대화를 봅니다")
        }
        Button("다시 꺼내기") { run("reopen") }
            .help("결정할 것으로 되돌립니다")
        if let target = model.deskTarget(change: card.change, product: nil) {
            Button(card.product == nil ? "메모 보기" : "할 일 보기") { DeskNav.go(target) }
                .buttonStyle(.link)
        }
    }

    private func ask() {
        if let s = card.session, card.status == "discussing" { return open(s) }
        // 새 논의는 내 의견·지시를 먼저 적어 넘긴다 (2026-11-27) — 비우면 일반 분석으로 시작
        askMessage = ""
        askingDiscuss = true
    }

    private func startDiscuss() {
        let msg = askMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        run("discuss", message: msg.isEmpty ? nil : msg) { out in
            if let s = out.session ?? out.card?.session ?? card.session { open(s) }
        }
    }

    private func makeTodo() {
        let title = card.title ?? ""
        let product = card.product
        run("todo") { out in
            let target = model.deskTarget(change: out.change, product: nil)
            let place = product.flatMap { model.item("products", $0)?.name }
            model.notice = AppModel.Notice(
                text: place.map { "'\(title)'을(를) \($0)의 할 일로 만들었습니다" } ?? "제품이 정해지지 않은 제안이라 메모함에 담았습니다",
                target: target)
        }
    }

    private func open(_ sid: String) {
        DeskNav.openSession(sid, product: card.product, model: model, openWindow: openWindow)
    }

    /// 데몬에 동작 하나. 실패는 카드 안에 빨간 글
    private func run(_ action: String, reason: String? = nil, note: String? = nil, until: String? = nil,
                     message: String? = nil, ship: Bool = false, then: ((DeskActResult) -> Void)? = nil) {
        guard busy == nil else { return }
        busy = action
        error = nil
        Task {
            defer { busy = nil }
            do {
                let out = try await model.deskAct(card.id, action, reason: reason, note: note, until: until, message: message, ship: ship)
                then?(out)
            } catch {
                self.error = "\(DeskCardView.verb(action)) 못했습니다 — \(AppModel.deskMessage(error))"
            }
        }
    }

    /// "할 일로 만들지 못했습니다" 의 앞말
    static func verb(_ action: String) -> String {
        switch action {
        case "discuss": return "대화를 열지"
        case "process": return "처리를 맡기지"
        case "cancel": return "멈추지"
        case "todo": return "할 일로 만들지"
        case "later": return "미루지"
        case "delete": return "지우지"
        case "done": return "확인하지"
        case "reopen": return "다시 꺼내지"
        default: return "하지"
        }
    }
}

/// 삭제 팝오버: 이유 셋 중 하나 + 메모(선택). 다음 분석이 이유를 보고 같은 제안을 다시 내지 않는다
struct DeskDeleteForm: View {
    let delete: (String, String) -> Void
    let cancel: () -> Void
    @State private var reason = ""
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("왜 지울까요?").font(.headline)
            Picker("", selection: $reason) {
                ForEach(XUI.deskReasons, id: \.0) { r in Text(r.1).tag(r.0) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            TextField("메모 (선택)", text: $note)
                .textFieldStyle(.roundedBorder)
            Text("다음 제안에 반영됩니다").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("취소", action: cancel)
                Button("삭제") { delete(reason, note.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(reason.isEmpty)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 280)
    }
}

// ---- 자동 정리 기록 (확인할 보고) ------------------------------------------------------

/* 내용 보고 묶음 (변경, 2026-12-22)
 * 변경 전 정책: 자동 정리 기록마다 확인·되돌리기 단추가 붙은 줄을 하나씩 보여, 하나하나 확인해야 했다.
 * 변경 후 정책: 기록을 한 카드에 글로만 모으고 '확인' 하나로 모두 닫는다. 되돌리기·대상 열기는 접힌 '자세히' 안에 둔다.
 *   실제 진행이 필요한 제안은 데몬이 '결정할 것' 카드로 올린다.
 * 변경 이유: 내용만 알리는 보고가 너무 많았다 (사용자 요청 2026-12-22). 웹과 같은 구성·문구.
 * 영향 범위: 보고함 확인할 보고 탭.
 * (변경, 2026-12-22) 확인 단추를 없애고 '지난 것'의 접힌 칸으로 옮겼다. 14일이 지나면 저절로 빠진다. */
struct DeskNotesCard: View {
    @EnvironmentObject private var model: AppModel
    let records: [DeskRecord]
    @State private var open = false
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(records) { r in
                    Text("· " + Self.text(r, product: r.product.map { model.item("products", $0)?.name ?? $0 }))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("자세히 · 되돌리기", isExpanded: $expanded) {
                    VStack(spacing: 0) {
                        ForEach(records) { r in DeskRecordRow(record: r) }
                    }
                }
                .font(.caption)
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 8) {
                Text("자동으로 처리한 기록").font(.headline)
                Text("\(records.count)건 · 확인하지 않아도 됩니다").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, alignment: .leading)
        .xCardSurface()
    }

    /// 한 줄 글: 무엇을 했는지만
    static func text(_ r: DeskRecord, product: String?) -> String {
        let name = r.name ?? r.target ?? ""
        let what: String
        switch r.kind {
        case "move":
            what = name + ": " + [r.from, r.to].compactMap { $0 }.map { XUI.termStatus($0) }.joined(separator: " → ")
        case "version": what = [r.from, r.to].compactMap { $0 }.joined(separator: " → ")
        case "release": what = name + " 출시됨"
        default: what = r.name ?? r.reason ?? name
        }
        return (product.map { $0 + " · " } ?? "") + XUI.recordKindLabel(r.kind) + " — " + what
    }
}

/* 자동 정리 기록 한 줄 (새 — 옛 홈 '자동 정리' 카드의 줄을 옮겼다)
 * 변경 전 정책: 홈 카드에 최근 8개를 보이고 되돌리기만 있었다. 확인해서 닫을 수 없어 늘 같은 기록이 남았다.
 * 변경 후 정책: 확인 안 한 기록만 보고함 '확인할 보고'에 온다. 줄을 누르면 그 할 일로 가고, 펼치면 이전→다음 상태와 이유.
 *   확인(그 기록만 닫기) · 되돌리기(확인 후, 데몬이 그 작업을 되돌린다).
 * 변경 이유: 자동 정리 결과도 팀장에게 올라온 보고로 확인하고 닫게 (소유자 2026-11-13).
 * 영향 범위: 보고함 확인할 보고. 문구·종류 말은 옛 홈 카드와 같다. */
struct DeskRecordRow: View {
    @EnvironmentObject private var model: AppModel
    let record: DeskRecord
    @State private var expanded = false
    @State private var busy = false
    @State private var error: String?
    @State private var confirmUndo = false
    /// 우클릭 삭제를 확인받는 중
    @State private var confirmDelete = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: XUI.recordKindIcon(record.kind))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Button { open() } label: {
                    Text(title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("그 할 일로 갑니다")
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if expanded {
                    if let move = movement {
                        Text(move).font(.caption).foregroundStyle(.secondary)
                    }
                    if let r = record.reason, !r.isEmpty {
                        Text(r).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if busy { ProgressView().controlSize(.small) }
            Button { expanded.toggle() } label: {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
            }
            .buttonStyle(.borderless)
            .help(expanded ? "접기" : "자세히")
            if record.opId != nil {
                Button("되돌리기") { confirmUndo = true }
                    .controlSize(.small)
                    .disabled(busy)
            }
        }
        .padding(.horizontal, XUI.pad).padding(.vertical, 10)
        .contentShape(Rectangle())
        /* 기록 우클릭 (변경, 2026-11-20)
         * 변경 전 정책: 기록 줄은 확인·되돌리기 단추로만 정리했고, 우클릭에도 삭제가 없었다(삭제 API 가 없어서).
         * 변경 후 정책: 우클릭에 자세히·확인(목록에서 닫기)·되돌리기·삭제…를 둔다. 삭제는 /v1/desk/record/delete 로
         *   감시 로그에서 그 기록을 영구히 지운다(저널은 그대로라 작업 되돌리기는 계속 된다).
         * 변경 이유: 보고함 기록도 제대로 삭제하고 싶다는 요청 (사용자 처리메모 4, 2026-11-20). 웹과 같은 API.
         * 영향 범위: 보고함 기록 줄. 확인·되돌리기 동작은 기존 단추와 같다. */
        .contextMenu {
            Button(expanded ? "접기" : "자세히") { expanded.toggle() }
            if record.opId != nil {
                Divider()
                Button("되돌리기…", role: .destructive) { confirmUndo = true }
            }
            Divider()
            Button("삭제…", role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog("이 자동 정리를 되돌릴까요?", isPresented: $confirmUndo, titleVisibility: .visible) {
            Button("되돌리기", role: .destructive) { undo() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(title) — 정리하기 전 상태로 돌아갑니다.")
        }
        /* 기록 삭제 (새, 2026-11-20)
         * 변경 전 정책: 기록은 확인(닫기)으로 목록에서 숨기기만 했고, 감시 로그에는 그대로 남았다.
         * 변경 후 정책: 우클릭 '삭제…'가 감시 로그에서 그 기록을 영구히 지운다(데몬 /v1/desk/record/delete).
         *   저널은 그대로라 그 작업의 되돌리기(xita_undo)는 계속 된다.
         * 변경 이유: 보고함 기록도 제대로 삭제하고 싶다는 요청 (사용자 처리메모 4, 2026-11-20). 웹과 같은 API.
         * 영향 범위: 그 기록 하나. 확인 창을 거친다. */
        .confirmationDialog("이 자동 정리 기록을 삭제할까요?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("삭제", role: .destructive) { deleteRecord() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(title) — 기록이 목록에서 영구히 사라집니다. 그 작업의 되돌리기는 계속 할 수 있습니다.")
        }
    }

    /// "할 일 · 끝난 할 일 → 출시됨" (옛 홈 카드와 같은 말)
    private var title: String {
        let to = record.to.map { " → " + XUI.termStatus($0) } ?? ""
        return "\(XUI.recordKindLabel(record.kind)) · \(record.name ?? record.target ?? "")\(to)"
    }

    private var detail: String {
        let product: String? = record.product.map { model.item("products", $0)?.name ?? $0 }
        let parts: [String?] = [product, expanded ? nil : record.reason, XUI.modified(record.at)]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var movement: String? {
        guard record.from != nil || record.to != nil else { return nil }
        let from = record.from.map { XUI.termStatus($0) } ?? "없음"
        let to = record.to.map { XUI.termStatus($0) } ?? "없음"
        return "\(from) → \(to)"
    }

    private func open() {
        if let t = model.deskTarget(change: record.target, product: record.product) { DeskNav.go(t) }
    }

    private func undo() {
        guard let op = record.opId else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await model.deskUndo(opId: op) } catch {
                self.error = "되돌리지 못했습니다 — \(AppModel.deskMessage(error))"
            }
        }
    }

    /// 기록을 감시 로그에서 영구히 지운다 (우클릭 삭제)
    private func deleteRecord() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await model.deskDeleteRecord(key: record.key) } catch {
                self.error = "삭제하지 못했습니다 — \(AppModel.deskMessage(error))"
            }
        }
    }
}

/* 자동 정리 제어 (옮김 — 옛 홈 '자동 정리' 카드의 '지금 정리')
 * 변경 전 정책: 홈 '자동 정리' 카드에 켜짐 설명·마지막 시각·'지금 정리' 단추가 있었다.
 * 변경 후 정책: 같은 설명·단추를 보고함 '확인할 보고' 위로 옮긴다. 도는 동안은 진행 표시, 끝나면 보고함·목록을 다시 읽는다.
 * 변경 이유: 홈의 자동 정리 카드를 보고함 요약으로 합치면서 제어는 보고함에 남긴다 (소유자 2026-11-13).
 * 영향 범위: 보고함 확인할 보고 탭. 데몬 `/v1/portfolio/autopilot` 은 그대로. */
struct AutopilotControl: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.stars").foregroundStyle(.secondary)
            Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .help("수집할 때마다 스토어 기준으로 출시·버전을 맞추고, 끝난 할 일을 정리하고, 크래시·코드 결함·리뷰·경쟁 앱·조언에서 할 일을, 트렌드에서 새 제품 아이디어를 제안합니다.")
            Button { model.runAutopilot() } label: {
                if model.autopilotRunning { ProgressView().controlSize(.mini) } else { Text("지금 정리") }
            }
            .controlSize(.small)
            .disabled(model.autopilotRunning)
            .help("스토어 기준으로 출시·버전을 맞추고 할 일을 정리하는 한 바퀴를 지금 돌립니다")
        }
        .task { await model.loadAutopilot() }
    }

    private var status: String {
        if model.autopilotRunning { return "자동 정리 중…" }
        if model.autopilotLog.enabled == false { return "자동 정리가 꺼져 있습니다 (config [portfolio] autopilot)" }
        return "자동 정리" + (XUI.ago(model.autopilotLog.last).map { " · 마지막 \($0)" } ?? " · 수집할 때마다 돕니다")
    }
}

// ---- 홈 요약 카드 ---------------------------------------------------------------

/* 홈 보고함 요약 (새 — 옛 '오늘의 제안'·'자동 정리'·'내가 결정할 일' 세 카드를 대신한다)
 * 변경 전 정책: 홈에 제안 상위 3개(할 일로·숨기기), 자동 정리 기록 8개, 내가 결정할 일 목록이 각각 있었다.
 * 변경 후 정책: 카드 하나 — 숫자 셋(결정할 것·처리 중·확인할 보고, 누르면 그 탭으로) +
 *   결정할 것 제안 상위 3개(보고함과 같은 카드·같은 동작) + '보고함 열기'. 승인·검토 줄은 뺐다(플래너 인박스, 2026-11-20).
 * 변경 이유: 홈은 요약만, 결정은 보고함에서 (소유자 2026-11-13).
 * 영향 범위: 홈 화면. 다른 홈 카드(지표·제품·메모)는 그대로. */
struct DeskSummaryCard: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(DeskTab.storageKey) private var tabRaw = DeskTab.decide.rawValue

    var body: some View {
        let top = DeskDecideGroup.make((model.desk?.decide ?? []).compactMap(\.card)).prefix(3).flatMap(\.cards)
        XSection(title: "보고함", count: nil) {
            Button("보고함 열기") { open(.decide) }.buttonStyle(.link)
        } content: {
            VStack(alignment: .leading, spacing: XUI.gap) {
                HStack(spacing: XUI.gap) {
                    number("결정할 것", model.deskDecideCount, .orange, "hand.raised", .decide)
                    number("처리 중", model.desk?.counts.working ?? 0, .blue, "gearshape.2", .working)
                    number("답할 보고", model.desk?.counts.reports ?? 0, .green, "tray.full", .reports)
                }
                if top.isEmpty {
                    XEmpty(model.desk?.analysis?.at == nil
                           ? "아직 분석 전입니다 — 'AI 분석'을 누르면 수익·기능·오류 제안을 만듭니다"
                           : "지금 결정할 제안이 없습니다", icon: "sparkles")
                        .padding(XUI.pad).xCardSurface()
                } else {
                    DeskDecideList(cards: top)
                }
            }
        }
    }

    private func number(_ label: String, _ n: Int, _ color: Color, _ icon: String, _ tab: DeskTab) -> some View {
        Button { open(tab) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(label, systemImage: icon).font(.callout).foregroundStyle(.secondary)
                Text("\(n)")
                    .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(n > 0 ? color : Color.secondary)
            }
            .padding(XUI.pad)
            .frame(maxWidth: .infinity, alignment: .leading)
            .xCardSurface()
            .contentShape(RoundedRectangle(cornerRadius: XUI.cardRadius))
        }
        .buttonStyle(.plain)
        .help("보고함 '\(label)'")
    }

    private func open(_ tab: DeskTab) {
        tabRaw = tab.rawValue
        DeskNav.go(.advice)
    }
}

// ---- 채팅 위 제안 막대 -------------------------------------------------------------

public extension ChatTopBar {
    /// 보고함 제안 막대 (제품 채팅·에이전트 대화 창에 끼운다. 환경에 AppModel 이 있어야 한다)
    @MainActor static var desk: ChatTopBar {
        ChatTopBar { chat in AnyView(DeskChatBar(chat: chat)) }
    }
}

/* 채팅 위 제안 막대 (새)
 * 변경 전 정책: 보고함에서 연 제안 대화도 보통 대화와 같아, 논의하다 처리로 넘어가려면 보고함으로 돌아가야 했다.
 * 변경 후 정책: 지금 대화가 제안 세션이면(보고함 카드의 세션이거나 제목이 '제안 논의: '·'제안 처리: ') 머리줄 아래 얇은 막대 —
 *   '제안: 제목' + 즉시 처리(확인) · 할 일로 · 삭제(이유) · 보고함으로. 처리 중이면 상태만, 지난 것이면 상태 말만 보인다.
 *   카드를 못 찾으면 보고함을 한 번 다시 읽는다.
 * 변경 이유: 대화하다 바로 처리로 넘어가는 길 (소유자 2026-11-13).
 * 영향 범위: 제품 채팅·에이전트 대화 창 머리줄 아래 (제안 세션일 때만). */
struct DeskChatBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var chat: ChatSession
    @State private var busy: String?
    @State private var error: String?
    @State private var confirmProcess = false
    @State private var deleting = false

    /// 이 대화의 제안 카드 (세션으로, 없으면 제목으로)
    private var card: DeskCard? {
        guard let sid = chat.sessionID else { return nil }
        let cards = model.desk?.allCards ?? []
        if let c = cards.first(where: { $0.session == sid || $0.report?.session == sid }) { return c }
        guard let t = chat.proposalTitle, !t.isEmpty else { return nil }
        return cards.first { ($0.title ?? "") == t }
    }

    var body: some View {
        let c = card
        Group {
            if let title = c?.title ?? chat.proposalTitle {
                bar(title, c)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: chat.sessionID ?? "") {
            if chat.proposalTitle != nil, card == nil { await model.reloadDesk() }
        }
        .onChange(of: chat.busy) { _, busy in
            if !busy { Task { await model.reloadDesk() } }
        }
    }

    private func bar(_ title: String, _ c: DeskCard?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(.orange).font(.caption)
            Text("제안: \(title)").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                .help(title)
            if let c { pill(c) }
            Spacer(minLength: 6)
            if let error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(error)
            }
            if busy != nil { ProgressView().controlSize(.mini) }
            if let c, actionable(c) {
                Button("승인") { confirmProcess = true }
                Button("할 일로") { todo(c) }
                Button("삭제") { deleting = true }
                    .foregroundStyle(.red)
                    .popover(isPresented: $deleting, arrowEdge: .bottom) {
                        DeskDeleteForm { reason, note in
                            deleting = false
                            run(c, "delete", reason: reason, note: note)
                        } cancel: {
                            deleting = false
                        }
                    }
            }
            Button("보고함으로") {
                DeskNav.go(.advice)
                DeskNav.showMain()
            }
            .buttonStyle(.link)
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(busy != nil)
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Color.orange.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
        .confirmationDialog("승인할까요?", isPresented: $confirmProcess, titleVisibility: .visible) {
            Button("승인하고 끝까지 실행") { if let c { run(c, "process", ship: true) } }
            Button("작업만 하고 배포 안 함") { if let c { run(c, "process") } }
            Button("취소", role: .cancel) {}
        } message: {
            Text(DeskCardView.approveMessage(c?.product.map { model.item("products", $0)?.name ?? $0 }))
        }
    }

    /// 결정할 수 있는 상태 (처리 줄·지난 것이 아니다)
    private func actionable(_ c: DeskCard) -> Bool {
        let p = DeskPhase.of(c)
        return p == .decide || p == .reported
    }

    @ViewBuilder private func pill(_ c: DeskCard) -> some View {
        switch DeskPhase.of(c) {
        case .working:
            XPill(c.status == "processing" ? "처리 중" : "차례 기다림", color: .blue)
        case .past:
            XPill(XUI.deskPastLabel(c), color: .secondary)
        case .reported:
            XPill(c.report?.ok == true ? "보고 도착" : "실패 보고", color: c.report?.ok == true ? .green : .red)
        case .decide:
            EmptyView()
        }
    }

    private func todo(_ c: DeskCard) {
        let title = c.title ?? ""
        run(c, "todo") { out in
            model.notice = AppModel.Notice(
                text: c.product.flatMap { model.item("products", $0)?.name }.map { "'\(title)'을(를) \($0)의 할 일로 만들었습니다" }
                    ?? "제품이 정해지지 않은 제안이라 메모함에 담았습니다",
                target: model.deskTarget(change: out.change, product: nil))
        }
    }

    private func run(_ c: DeskCard, _ action: String, reason: String? = nil, note: String? = nil, ship: Bool = false,
                     then: ((DeskActResult) -> Void)? = nil) {
        guard busy == nil else { return }
        busy = action
        error = nil
        Task {
            defer { busy = nil }
            do {
                let out = try await model.deskAct(c.id, action, reason: reason, note: note, ship: ship)
                then?(out)
            } catch {
                self.error = "\(DeskCardView.verb(action)) 못했습니다 — \(AppModel.deskMessage(error))"
            }
        }
    }
}
