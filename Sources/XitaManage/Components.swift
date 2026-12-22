import SwiftUI
import XitaCoreBridge

// 화면 공용 조각 — 페이지 틀, 섹션 머리, 지표 타일, 알약, 작은 추이선, 빈 자리.
// 여백·글꼴은 Design.swift 의 XUI 토큰만 쓴다.

extension View {
    /* 카드 면 (변경, 2026-11-13) — 배경과 또렷하게 구분되는 표면
     * 변경 전 정책: regularMaterial(반투명) — 창 배경과 색이 너무 비슷해 카드가 눈에 안 띄었다 (소유자 2026-11-13).
     * 변경 후 정책: 단색 표면(controlBackgroundColor = 라이트 흰색·다크 짙은 회색) + 뚜렷한 경계선 + 그림자.
     *   어떤 테마에서도 배경과 2단계 이상 색 차이가 난다. */
    func xCardSurface(radius: CGFloat = XUI.cardRadius) -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5)))
            .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
    }
}

/// 페이지 틀: 큰 제목 + 한 줄 설명 + 오른쪽 동작, 그 아래 섹션들
struct XPage<Actions: View, Content: View>: View {
    let title: String
    var subtitle: String?
    var icon: String?
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            /* 지연 스택 (새)
             * 변경 전 정책: 일반 VStack 이라 화면에 안 보이는 아래쪽 내용도 스크롤하는 동안 계속 레이아웃했다. 설정처럼 긴
             *   화면은 스크롤이 무거웠다.
             * 변경 후 정책: LazyVStack — 보이는 것만 만들고 지나간 것은 놓아 준다. 모든 XPage 화면(홈·설정·수익 등)이 가벼워진다.
             * 변경 이유: 설정 메뉴 스크롤이 느리다 (소유자 2026-11-10).
             * 영향 범위: 페이지 스크롤 성능만. 각 화면의 상태는 화면(뷰)이 들고 있어 그대로 유지된다. */
            LazyVStack(alignment: .leading, spacing: XUI.sectionGap) {
                HStack(alignment: .center, spacing: 12) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: 26, weight: .bold))
                            .lineLimit(1)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 16)
                    HStack(spacing: 8) { actions() }
                }
                content()
            }
            .padding(.horizontal, XUI.pageInset)
            .padding(.vertical, XUI.pageTop)
            /* 페이지 폭 (변경)
             * 변경 전 정책: 내용을 1180px 까지 늘리되 왼쪽에 붙였다 — 창이 넓으면 오른쪽에만 빈 자리가 남아 어색했다.
             * 변경 후 정책: 창이 1180px 보다 넓으면 내용을 그 폭으로 정하고 가운데 둔다(좁으면 화면 폭 그대로).
             * 변경 이유: 현황 패널이 전체 너비를 안 쓰고 일부 너비로 고정돼 보인다 (소유자 2026-11-12).
             * 영향 범위: XPage 를 쓰는 모든 화면의 가로 배치만. */
            .frame(maxWidth: 1180, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

extension XPage where Actions == EmptyView {
    init(title: String, subtitle: String? = nil, icon: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, icon: icon, actions: { EmptyView() }, content: content)
    }
}

/// 섹션 머리: 제목 · 개수 · 오른쪽 동작
struct XSectionHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            if let count {
                Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }
}

extension XSectionHeader where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil) {
        self.init(title: title, count: count, trailing: { EmptyView() })
    }
}

/// 섹션 = 머리 + 내용 (간격 고정)
struct XSection<Trailing: View, Content: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.gap) {
            XSectionHeader(title: title, count: count, trailing: trailing)
            content()
        }
    }
}

extension XSection where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, count: count, trailing: { EmptyView() }, content: content)
    }
}

/// 작은 알약 라벨
struct XPill: View {
    let text: String
    var color: Color = .secondary
    var icon: String?

    init(_ text: String, color: Color = .secondary, icon: String? = nil) {
        self.text = text
        self.color = color
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.13), in: Capsule())
    }
}

/// 지표 타일: 이름 · 큰 값 · 보조 줄(증감 등) · 선택적 추이선
struct XMetric: View {
    let label: String
    let value: String
    var detail: String?
    var detailColor: Color = .secondary
    var icon: String?
    var tint: Color = .accentColor
    var series: [Double]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon).font(.caption.weight(.semibold)).foregroundStyle(tint)
                }
                Text(label).font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(value)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if let series, series.count > 1 {
                    Sparkline(values: series, color: tint).frame(width: 64, height: 22)
                }
            }
            Text(detail ?? " ")
                .font(.caption)
                .foregroundStyle(detailColor)
                .lineLimit(1)
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .xCardSurface()
    }
}

/// 작은 추이선 (값 배열, 오래된 것부터)
struct Sparkline: View {
    let values: [Double]
    var color: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 0, 0.000_001)
            let step = values.count > 1 ? geo.size.width / CGFloat(values.count - 1) : 0
            let points = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: geo.size.height - CGFloat(v / maxV) * (geo.size.height - 2) - 1)
            }
            ZStack {
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: CGPoint(x: first.x, y: geo.size.height))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: points.last?.x ?? 0, y: geo.size.height))
                    p.closeSubpath()
                }
                .fill(color.opacity(0.14))
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// 빈 자리 안내 (회색 한 줄)
struct XEmpty: View {
    let text: String
    var icon: String = "checkmark.circle"

    init(_ text: String, icon: String = "checkmark.circle") {
        self.text = text
        self.icon = icon
    }

    var body: some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
    }
}

/// 카드 안 목록 행 사이 구분선 (왼쪽 들여쓰기 맞춤)
struct XRowDivider: View {
    var inset: CGFloat = 0
    var body: some View {
        Divider().padding(.leading, inset)
    }
}

// ---- 표시 규칙 (값 → 사람 말) ---------------------------------------------------

extension XUI {
    /// 지표 타일 줄: 늘 4칸 (창 폭에 따라 칸 너비만 바뀐다)
    static let metricColumns = Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: 4)

    static let appTypes = ["ANDROID", "IOS", "MACOS", "WEB", "SERVER", "CLI", "LIBRARY", "OTHER"]

    static func appTypeLabel(_ t: String?) -> String {
        switch (t ?? "").uppercased() {
        case "ANDROID": return "Android 앱"
        case "IOS": return "iOS 앱"
        case "MACOS": return "macOS 앱"
        case "WEB": return "웹 서비스"
        case "SERVER": return "서버"
        case "CLI": return "명령줄 도구"
        case "LIBRARY": return "라이브러리"
        case "OTHER": return "기타"
        default: return "종류 미정"
        }
    }

    static func appTypeIcon(_ t: String?) -> String {
        switch (t ?? "").uppercased() {
        case "ANDROID": return "candybarphone"
        case "IOS": return "iphone"
        case "MACOS": return "laptopcomputer"
        case "WEB": return "globe"
        case "SERVER": return "server.rack"
        case "CLI": return "terminal"
        case "LIBRARY": return "shippingbox"
        default: return "square.dashed"
        }
    }

    /// 제품 종류 표시: 구성이 여럿이면 종류들을 잇는다 (예: "Android 앱 · macOS 앱 · 웹 서비스")
    static func productTypeLabel(_ m: ProductMetrics?) -> String {
        guard let m, m.isMulti, let cs = m.components else { return appTypeLabel(m?.appType) }
        var seen: [String] = []
        for c in cs where !seen.contains(appTypeLabel(c.appType)) { seen.append(appTypeLabel(c.appType)) }
        return seen.joined(separator: " · ")
    }

    static func productTypeIcon(_ m: ProductMetrics?) -> String {
        (m?.isMulti ?? false) ? "square.stack.3d.up" : appTypeIcon(m?.appType)
    }

    static func adviceIcon(_ kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "revenue": return "dollarsign.circle"
        case "marketing": return "megaphone"
        case "store": return "bag"
        case "pricing": return "tag"
        case "feature": return "sparkles"
        case "error": return "ant"
        case "release": return "paperplane"
        case "work": return "checklist"
        default: return "lightbulb"
        }
    }

    static func adviceKindLabel(_ kind: String?) -> String {
        switch (kind ?? "").lowercased() {
        case "revenue": return "수익"
        case "marketing": return "마케팅"
        case "store": return "스토어"
        case "pricing": return "가격"
        case "feature": return "기능"
        case "error": return "오류"
        case "release": return "출시"
        case "work": return "작업"
        default: return "제안"
        }
    }

    static func impactLabel(_ impact: String?) -> String {
        switch (impact ?? "").lowercased() {
        case "high": return "효과 큼"
        case "low": return "효과 작음"
        default: return "효과 보통"
        }
    }

    static func impactColor(_ impact: String?) -> Color {
        switch (impact ?? "").lowercased() {
        case "high": return .orange
        case "low": return .secondary
        default: return .blue
        }
    }

    static func severityColor(_ s: String?) -> Color {
        switch (s ?? "").lowercased() {
        case "high": return .red
        case "medium": return .orange
        default: return .secondary
        }
    }

    /// 달러 금액 (수익은 작아서 1센트 미만도 보이게)
    static func money(_ v: Double?) -> String {
        guard let v else { return "—" }
        if v != 0 && abs(v) < 0.01 { return String(format: "$%.3f", v) }
        return String(format: "$%.2f", v)
    }

    /// 이전 대비 증감 문구와 색 ("▲ 35%", 초록)
    static func delta(_ now: Double?, _ prev: Double?, than: String = "지난주") -> (String, Color)? {
        guard let now, let prev else { return nil }
        if prev <= 0 { return now > 0 ? ("새로 발생", .green) : ("변화 없음", .secondary) }
        let pct = Int(((now - prev) / prev * 100).rounded())
        if pct == 0 { return ("\(than)와 같음", .secondary) }
        return pct > 0 ? ("\(than)보다 ▲ \(pct)%", .green) : ("\(than)보다 ▼ \(-pct)%", .red)
    }

    /// 0~1 비율 → "1.2%"
    static func percent(_ v: Double?) -> String {
        guard let v else { return "—" }
        return String(format: v < 0.1 ? "%.2f%%" : "%.1f%%", v * 100)
    }

    /// ISO 시각 → "3분 전"
    static func ago(_ iso: String?) -> String? {
        guard let iso, let d = AppModel.parseDateLoose(iso) else { return nil }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }

    /* 목록 행의 최근 수정일시 (새, 2026-11-19)
     * 변경 전 정책: 화면마다 제각각이었다 — 메모함은 "11월 19일"(시각 없음), 할 일·문서·기획은 수정일시를 아예 안 보였다.
     * 변경 후 정책: 하루 안이면 "3분 전", 그보다 오래면 "11월 19일"(해가 다르면 "2025년 11월 19일")로 한 줄에 보이게 한다.
     *   정확한 시각은 stamp() 로 도움말(.help)에 붙인다.
     * 변경 이유: 할일·보고함·작업보드·기획·메모함·문서에서 각 항목의 최근 수정일시를 보여 달라 (사용자 처리메모 2, 2026-11-19).
     * 영향 범위: 표시 글자만. 값이 없거나 못 읽으면 nil 이라 아무것도 붙지 않는다(옛 데몬·날짜 없는 기록). */
    static func modified(_ iso: String?) -> String? {
        guard let iso, let d = AppModel.parseDateLoose(iso) else { return nil }
        let now = Date()
        if now.timeIntervalSince(d) < 86_400, now.timeIntervalSince(d) > -300 { return ago(iso) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = Calendar.current.component(.year, from: d) == Calendar.current.component(.year, from: now)
            ? "M월 d일" : "yyyy년 M월 d일"
        return f.string(from: d)
    }

    /// 도움말용 정확한 수정일시 "2026-11-19 14:32"
    static func stamp(_ iso: String?) -> String? {
        guard let iso, let d = AppModel.parseDateLoose(iso) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    /// 행 부제에 붙일 "수정 …" 한 칸 (값이 없으면 nil)
    static func modifiedLabel(_ iso: String?) -> String? {
        modified(iso).map { "수정 \($0)" }
    }
}
