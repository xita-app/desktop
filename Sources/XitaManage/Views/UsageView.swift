import SwiftUI
import XitaCoreBridge

/* AI 사용량 화면 (새)
 * 변경 전 정책: 연결된 모델 제공자의 사용량을 앱에서 볼 화면이 없었다.
 * 변경 후 정책: 사이드바 'AI 사용량' 화면에서 연결된 모델 제공자(프로필마다)를 카드로 보여 준다. 창(5시간·주간·월간·잔액)마다
 *   사용률 막대·퍼센트·초기화까지 남은 시간·소진 예상을 놓는다. 머리에는 마지막 업데이트 시각과 '새로 고침'이 있고
 *   화면이 보이는 동안 60초마다 다시 읽는다. 제공자가 오류·미지원·로그인 필요 상태면 그 사실만 보이고 오류 원문은 보이지 않는다.
 * 변경 이유: 연결된 제공자의 5시간·주간 사용량과 소진 예상 시간을 보고 싶다 (소유자 2026-11-26).
 * 영향 범위: 새 화면. 데이터는 데몬 `GET /v1/usage` 를 읽기만 하며 쓰기는 없다. */
struct UsageView: View {
    @Binding var selection: AppModel.Selection?
    /// 사용량을 읽는 수단 — 화면은 이것만 믿는다 (기본은 데몬, 테스트는 고정 보고를 준다)
    private let fetch: @Sendable (Bool) throws -> UsageReport
    /// 24시간 추이 샘플 — 없어도 화면은 산다 (샘플이 아직 안 쌓였으면 빈 목록)
    private let trendFetch: @Sendable () throws -> UsageTrend
    /// 마지막으로 받은 보고 — 읽기에 실패하면 이전 보고를 두고 오류 띠만 보인다
    @State private var report: UsageReport?
    @State private var trend: UsageTrend?
    @State private var loading = false
    /// '새로 고침'·'다시 시도'로 데몬에 다시 요청 중
    @State private var refreshing = false
    @State private var failed = false
    /// 'N분 전'·'N시간 뒤' 계산 기준 시각 — 읽을 때마다 움직인다
    @State private var now = Date()

    init(
        selection: Binding<AppModel.Selection?>,
        fetch: @escaping @Sendable (Bool) throws -> UsageReport = { try XitaBridge().usage(refresh: $0) },
        trendFetch: @escaping @Sendable () throws -> UsageTrend = { try XitaBridge().usageTrend() }
    ) {
        _selection = selection
        self.fetch = fetch
        self.trendFetch = trendFetch
    }

    var body: some View {
        XPage(title: "AI 사용량", subtitle: "연결된 모델 제공자의 사용량과 초기화까지 남은 시간을 봅니다.") {
            if let updated = UsageLogic.updatedAgo(UsageLogic.referenceTime(report), now: now) {
                Text(updated).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            Button { refreshNow() } label: {
                if refreshing {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("새로 고침 중…") }
                } else {
                    Label("새로 고침", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(loading)
            .help("각 모델 제공자에 다시 물어 사용량을 최신으로 읽습니다")
        } content: {
            if failed { ErrorBanner(text: "사용량을 가져오지 못했습니다 — 잠시 뒤 다시 시도해 주세요") }
            if let report {
                if report.providers.isEmpty {
                    emptyCard
                } else {
                    // 제공자 카드 사이 세로 간격은 가로보다 넓게 — 카드 경계가 한눈에 나뉘게 (소유자 2026-11-26)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: XUI.gap, alignment: .top)], alignment: .leading, spacing: 24) {
                        // 줄 구분은 순서로 — 모델 연결 id 가 비거나 겹쳐도 카드가 흔들리지 않게
                        ForEach(report.providers.indices, id: \.self) { i in
                            UsageProviderCard(provider: report.providers[i], now: now, trend: trend, retry: refreshNow)
                        }
                    }
                }
            } else if !failed {
                XEmpty("읽는 중…", icon: "clock")
            }
        }
        .task {
            await load(refresh: false)
            // 화면이 보이는 동안 60초마다 다시 읽는다 (화면을 떠나면 취소된다)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { break }
                await load(refresh: false)
            }
        }
    }

    /// 연결된 모델 제공자가 없을 때 — 설정으로 바로 간다 (수익 화면의 미연결 카드와 같은 꼴)
    private var emptyCard: some View {
        XCard {
            HStack(spacing: 12) {
                Image(systemName: "link.badge.plus").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("연결된 모델 제공자가 없습니다").font(.headline).textSelection(.enabled)
                    Text("설정에서 연결하세요 — 사용량과 소진 예상을 보여 드립니다.")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("설정 열기") { selection = .settings }
            }
        }
    }

    private func refreshNow() {
        Task { await load(refresh: true) }
    }

    private func load(refresh: Bool) async {
        guard !loading else { return }
        loading = true
        refreshing = refresh
        defer {
            loading = false
            refreshing = false
        }
        now = Date()
        let fetch = self.fetch
        let trendFetch = self.trendFetch
        let r = await Task.detached(priority: .utility) {
            // 추이는 없어도 사용량 화면은 산다 — 샘플이 아직 안 쌓였거나 못 읽으면 nil
            (Result { try fetch(refresh) }, try? trendFetch())
        }.value
        switch r.0 {
        case let .success(report):
            self.report = report
            failed = false
        case .failure:
            failed = true
        }
        if let t = r.1 { trend = t }
    }
}

/// 모델 제공자 카드 하나 — 이름·종류·상태와 창마다 한 줄
private struct UsageProviderCard: View {
    let provider: UsageProvider
    let now: Date
    let trend: UsageTrend?
    let retry: () -> Void

    var body: some View {
        XCard {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(provider.name.isEmpty ? "모델 연결" : provider.name)
                    .font(.headline).textSelection(.enabled)
                if let note = UsageLogic.kindNote(provider.kind, name: provider.name) {
                    Text("· \(note)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                XPill(UsageLogic.stateLabel(provider.state), color: UsageLogic.stateColor(provider.state))
            }
            switch UsageLogic.state(provider.state) {
            case .ok:
                if provider.windows.isEmpty {
                    Text("표시할 사용량이 없습니다").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    VStack(spacing: 0) {
                        ForEach(provider.windows.indices, id: \.self) { i in
                            windowRow(provider.windows[i], points: trend?.points(provider: provider.id, label: provider.windows[i].label) ?? [])
                            if i < provider.windows.count - 1 { XRowDivider() }
                        }
                    }
                }
            case .unsupported, .loginRequired:
                Text(UsageLogic.notice(kind: provider.kind, state: UsageLogic.state(provider.state)))
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            case .failed:
                HStack(spacing: 12) {
                    Text("사용량을 가져오지 못했습니다")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("다시 시도", action: retry).controlSize(.small)
                }
            }
        }
    }

    /* 창 한 줄 (변경, 2026-11-26)
     * 변경 전 정책: 첫 줄에 창 이름(왼쪽)과 퍼센트(오른쪽), 둘째 줄에 막대가 폭을 다 차지했다.
     * 변경 후 정책: 첫 줄은 창 이름만, 둘째 줄은 막대와 그 오른쪽 끝에 퍼센트(오른쪽 정렬, 자릿수가 바뀌어도 막대가 흔들리지 않게 최소 폭)다.
     * 변경 이유: 사용량 비율은 막대 오른쪽에 보이게 (소유자 2026-11-26).
     * 영향 범위: AI 사용량 화면의 창 줄 배치만. 문구·계산은 그대로다. */
    private func windowRow(_ w: UsageWindow, points: [[Double]]) -> some View {
        let percent = UsageLogic.usedPercent(w)
        let reset = UsageLogic.resetText(w.resetsAt, now: now)
        let pace = UsageLogic.pace(w.pace, now: now)
        return VStack(alignment: .leading, spacing: 6) {
            Text(w.label.isEmpty ? "사용량" : w.label)
                .font(.callout.weight(.semibold)).textSelection(.enabled)
            HStack(alignment: .center, spacing: 10) {
                ProgressView(value: UsageLogic.barValue(percent), total: 100)
                    .tint(barColor(UsageLogic.level(percent)))
                Text(UsageLogic.percentText(percent) ?? "—")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                    .textSelection(.enabled)
            }
            if reset != nil || pace != nil {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let reset { Text(reset).textSelection(.enabled) }
                    if reset != nil, pace != nil { Text("·") }
                    if let pace {
                        Text(pace.text)
                            .foregroundStyle(pace.warns ? XUI.caution : Color.secondary)
                            .textSelection(.enabled)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            UsageSparkline(points: points)
        }
        .padding(.vertical, 4)
    }

    private func barColor(_ level: UsageLogic.Level) -> Color {
        switch level {
        case .normal: return .accentColor
        case .caution: return XUI.caution
        case .critical: return .red
        }
    }
}

/* 창별 24시간 추이 (새, 2026-12-06)
 * 변경 전 정책: 없음 — 사용량은 지금 막대 한 줄만 봤다.
 * 변경 후 정책: 데몬이 쌓은 샘플(5분 간격, 최대 7일)을 24시간 범위의 꺾은선+채움으로 그린다.
 *   점이 2개 미만이면 그리지 않는다 — 한 점으로는 추이가 아니라 그냥 지금 값이라 막대와 겹친다.
 * 변경 이유: 사용량이 늘고 있는지·빨리 쓰고 있는지를 눈으로 보게 (소유자 2026-12-06).
 * 영향 범위: AI 사용량 화면의 창 줄 아래 그림 하나. 계산·문구는 그대로다. */
struct UsageSparkline: View {
    /// [Unix 초, 사용률 0~100]
    let points: [[Double]]

    var body: some View {
        if points.count >= 2 {
            GeometryReader { geo in
                let (line, area) = Self.paths(points, size: geo.size)
                ZStack(alignment: .topLeading) {
                    area.fill(Color.accentColor.opacity(0.12))
                    line.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(height: 26)
            .frame(maxWidth: 220, alignment: .leading)
            .help("최근 24시간 추이 (5분 간격 샘플)")
        }
    }

    /// 샘플 → 꺾은선과 아래쪽을 잠근 채움 경로. 테스트로 좌표를 확인한다
    static func paths(_ points: [[Double]], size: CGSize) -> (line: Path, area: Path) {
        var line = Path()
        var area = Path()
        guard points.count >= 2, size.width > 0, size.height > 0 else { return (line, area) }
        let t0 = points[0][0]
        let t1 = max(points[points.count - 1][0], t0 + 60)
        let y = { (p: Double) in size.height - (max(0, min(100, p)) / 100) * size.height }
        for (i, point) in points.enumerated() {
            let x = (point[0] - t0) / (t1 - t0) * size.width
            let pt = CGPoint(x: x, y: y(point[1]))
            if i == 0 { line.move(to: pt); area.move(to: CGPoint(x: x, y: size.height)) } else { line.addLine(to: pt) }
            area.addLine(to: pt)
        }
        if let first = points.first, let last = points.last {
            area.addLine(to: CGPoint(x: (last[0] - t0) / (t1 - t0) * size.width, y: size.height))
            area.addLine(to: CGPoint(x: (first[0] - t0) / (t1 - t0) * size.width, y: size.height))
            area.closeSubpath()
        }
        return (line, area)
    }
}

/// 이 화면의 순수 계산 — 테스트로 확인한다
enum UsageLogic {
    /// 사용률에 따른 막대 색 단계
    enum Level: Equatable { case normal, caution, critical }

    /// 제공자 상태 — 모르는 값은 실패로 본다 (정상으로 보이지 않게)
    enum State: Equatable { case ok, failed, unsupported, loginRequired }

    /// 조회할 수 없거나 로그인이 필요할 때의 안내 — 제공자 종류마다 사정이 다르다
    /// (Alibaba 토큰 플랜은 bl CLI 로그인, Claude 구독은 Claude Code 로그인, Gemini 구독은 agy CLI)
    static func notice(kind: String, state: State) -> String {
        switch state {
        case .unsupported:
            switch kind {
            case "alibaba":
                "이 모델 연결의 사용량은 조회할 수 없습니다 — 토큰 플랜은 bl CLI 가, 코딩 플랜은 코딩 플랜 키가 필요합니다"
            case "gemini":
                "이 기기에서 agy CLI 를 찾을 수 없어 조회할 수 없습니다 — agy 를 설치하고 Google 계정으로 로그인해 주세요"
            default:
                "이 모델 연결은 사용량 조회를 지원하지 않습니다"
            }
        case .loginRequired:
            kind == "alibaba" ? "bl CLI 로그인이 필요합니다 (bl auth login --console)" : "Claude Code 로그인이 필요합니다"
        case .ok, .failed:
            ""
        }
    }

    /// 소진 예상 한 줄
    enum PaceLine: Equatable {
        /// 지금 페이스면 초기화까지 충분
        case enough
        /// 기준선보다 느리게 쓰는 중
        case behind
        /// 약 N시간 N분 뒤 소진
        case runsOutIn(String)
        /// 소진 시각을 알 수 없거나 이미 지났다
        case runsOut

        var text: String {
            switch self {
            case .enough: return "지금 페이스면 초기화까지 충분합니다"
            case .behind: return "여유 있게 쓰고 있습니다 — 지금 페이스면 초기화까지 충분합니다"
            case let .runsOutIn(left): return "지금 페이스면 약 \(left) 뒤 소진 예상"
            case .runsOut: return "지금 페이스면 초기화 전에 소진될 예정입니다"
            }
        }

        /// 소진이 예상되는 줄은 주의 색으로 본다
        var warns: Bool {
            switch self {
            case .runsOutIn, .runsOut: return true
            case .enough, .behind: return false
            }
        }
    }

    /// 종류가 이름에 드러나 있지 않을 때만 붙이는 짧은 설명
    private static let kinds: [(id: String, note: String, hints: [String])] = [
        ("zai", "Z.AI", ["z.ai", "zai", "glm"]),
        ("alibaba", "Alibaba Cloud", ["alibaba", "aliyun", "qwen", "dashscope"]),
        ("claude", "Claude", ["claude", "anthropic"]),
        // 조회 API 없이 모델 응답에 실려 오는 한도(EXAONE 등) — 마지막으로 받은 값이라 늘 밝힌다 (2026-12-11, 웹 USAGE_KIND 와 같은 문구)
        ("headers", "마지막 응답 기준", []),
    ]

    /// 보고를 만든 시각 (Unix 초) — 없으면 가장 늦게 받은 제공자 시각
    static func referenceTime(_ report: UsageReport?) -> Double? {
        guard let report else { return nil }
        return report.fetchedAt ?? report.providers.compactMap(\.updatedAt).max()
    }

    /// 사용률(0~100). 사용률이 없으면 사용량/총량으로 구한다
    static func usedPercent(_ w: UsageWindow) -> Double? {
        if let p = w.usedPercent, p.isFinite { return p }
        guard let used = w.used, let total = w.total, used.isFinite, total.isFinite, total > 0 else { return nil }
        return used / total * 100
    }

    /// 퍼센트 글 — "61%", 소수점은 한 자리까지 ("7.5%")
    static func percentText(_ percent: Double?) -> String? {
        guard let percent else { return nil }
        let s = String(format: "%.1f", percent)
        return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "%"
    }

    /// 막대 길이 (0~100)
    static func barValue(_ percent: Double?) -> Double {
        min(max(percent ?? 0, 0), 100)
    }

    /// 사용률 단계 — 70% 부터 주의, 90% 부터 위험
    static func level(_ percent: Double?) -> Level {
        guard let percent else { return .normal }
        if percent >= 90 { return .critical }
        if percent >= 70 { return .caution }
        return .normal
    }

    /// 남은 초 → "2시간 13분". 하루 이상은 "2일 3시간", 0 인 단위는 뺀다. 1분 미만이면 nil
    static func duration(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 60 else { return nil }
        let minutes = Int(min(seconds / 60, Double(Int32.max)))
        let (d, h, m) = (minutes / 1440, minutes / 60 % 24, minutes % 60)
        if d > 0 { return h > 0 ? "\(d)일 \(h)시간" : "\(d)일" }
        if h > 0 { return m > 0 ? "\(h)시간 \(m)분" : "\(h)시간" }
        return "\(m)분"
    }

    /// 초기화까지 남은 시간 — 지났거나 1분 미만이면 "곧 초기화"
    static func resetText(_ resetsAt: Double?, now: Date) -> String? {
        guard let resetsAt else { return nil }
        guard let left = duration(resetsAt - now.timeIntervalSince1970) else { return "곧 초기화" }
        return "\(left) 뒤 초기화"
    }

    /// 소진 예상 — 데몬이 알려 준 소진 여부(lastsToReset)가 사실이고 시각·단계는 보조다
    static func pace(_ pace: UsagePace?, now: Date) -> PaceLine? {
        guard let pace else { return nil }
        if pace.lastsToReset == false {
            if let eta = pace.etaAt, let left = duration(eta - now.timeIntervalSince1970) { return .runsOutIn(left) }
            return .runsOut
        }
        if isBehind(pace.stage) { return .behind }
        return pace.lastsToReset == true ? .enough : nil
    }

    /// 기준선보다 크게 뒤인 단계인가 — 단계 이름(`on_track`·`behind` 계열)에 'behind' 가 들면 본다
    static func isBehind(_ stage: String?) -> Bool {
        (stage ?? "").lowercased().contains("behind")
    }

    /// 마지막 업데이트 — "방금 업데이트" · "업데이트 N분 전" · "업데이트 N시간 전" · "업데이트 N일 전"
    static func updatedAgo(_ fetchedAt: Double?, now: Date) -> String? {
        guard let fetchedAt else { return nil }
        let passed = now.timeIntervalSince1970 - fetchedAt
        guard passed >= 60 else { return "방금 업데이트" }
        let minutes = Int(min(passed / 60, Double(Int32.max)))
        if minutes < 60 { return "업데이트 \(minutes)분 전" }
        let hours = minutes / 60
        return hours < 24 ? "업데이트 \(hours)시간 전" : "업데이트 \(hours / 24)일 전"
    }

    static func state(_ raw: String) -> State {
        switch raw {
        case "ok": return .ok
        case "unsupported": return .unsupported
        case "login_required": return .loginRequired
        default: return .failed
        }
    }

    static func stateLabel(_ raw: String) -> String {
        switch state(raw) {
        case .ok: return "정상"
        case .failed: return "오류"
        case .unsupported: return "지원 안 함"
        case .loginRequired: return "로그인 필요"
        }
    }

    static func stateColor(_ raw: String) -> Color {
        switch state(raw) {
        case .ok: return .green
        case .failed: return .red
        case .unsupported: return .secondary
        case .loginRequired: return .orange
        }
    }

    /// 종류 설명 — 이름이 이미 그 종류를 말하고 있으면 붙이지 않는다. 모르는 종류·미지원은 nil
    static func kindNote(_ kind: String, name: String) -> String? {
        guard let k = kinds.first(where: { $0.id == kind.lowercased() }) else { return nil }
        let lowered = name.lowercased()
        return k.hints.contains(where: lowered.contains) ? nil : k.note
    }
}
