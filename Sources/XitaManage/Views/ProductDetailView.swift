import SwiftUI
import AppKit
import Charts
import XitaCoreBridge

/* 제품 화면 — 2026-10 화면 재정비
 * 변경 전 정책: 탭 8개(개요·보드·계획·운영·할 일·출시 기록·되는 것·자취)에 입력 폼이 흩어져 있었다. 버전·배포처는
 *   손으로 적은 값만 보였고 스토어·수익·크래시는 없었다.
 * 변경 후 정책: 탭 4개.
 *   개요 = 버전(로컬 vs 스토어)·7일 수익·안정성·평점 지표 + 미배포 + 진행 중 + 이 제품 AI 제안 + 수익 추이 + 오류·리뷰.
 *   작업 = 마일스톤 진행 + 단계 보드(빠른 추가, 우클릭 이동) / 계획(지금·다음·나중) 전환.
 *   출시 = 미배포 커밋·출시 대기 할 일 + 출시 목록 + 출시 준비 체크.
 *   기록 = 결정·관찰·기능·타임라인·문서.
 *   제품 정보(종류·패키지명·bundle id·AdMob 앱 ID·저장소·운영 상태·수익 모델·배포처·비전·외부 관측)는 '정보' 시트 하나로.
 * 변경 이유: 직관적인 제품 관리 — 사람은 요약·결과를 보고, 진행·요구사항은 쉽게 (사용자 요청).
 * 영향 범위: 제품 화면 표시·입력 위치. 데이터 규칙(op·필드 이름)은 그대로, 새 필드 app_type·package·bundle_id·
 *   admob_app_id·web_url 은 데몬 포트폴리오 수집이 읽는다. */
struct ProductDetailView: View {
    @EnvironmentObject private var model: AppModel
    let product: AppModel.Item
    @Binding var selection: AppModel.Selection?
    @State private var tab: ProductTab = .overview
    @State private var showInfo = false
    @State private var confirmDelete = false

    enum ProductTab: Hashable { case overview, work, release, marketing, records }

    private var m: ProductMetrics? { model.metrics(product.id) }
    private var card: PortfolioCard? { model.portfolioCard(product.id) }

    @ObservedObject private var store = WorkspaceStore.shared
    /// 한 번 만든 탭 화면 (다시 만들지 않는다)
    @State private var built: Set<WorkspaceStore.Mode> = []

    private func pane<V: View>(_ m: WorkspaceStore.Mode, _ current: WorkspaceStore.Mode, @ViewBuilder _ v: () -> V) -> some View {
        v()
            .opacity(m == current ? 1 : 0)
            .allowsHitTesting(m == current)
            .accessibilityHidden(m != current)
            .animation(.easeOut(duration: 0.15), value: current)
    }

    /* 제품 화면 머리 — 창 툴바
     * 변경 전 정책: 현황|채팅 전환만 창 툴바에 있고, 분석·정보·더보기는 현황 페이지 머리(스크롤됨)에, 사이드바 버튼은 채팅일 때만 툴바에 생겼다.
     *   채팅·만드는 중으로 바꾸면 버튼이 사라지거나 자리가 바뀌었다.
     * 변경 후 정책: 창 최상단 툴바에 현황 | 만드는 중 | 채팅 전환과 분석·정보·더보기·사이드바를 늘 같은 자리에 둔다
     *   (사이드바 버튼은 채팅에서만 누를 수 있다). 제품 이름·요약은 현황 페이지 머리에 남긴다.
     * 변경 이유: 탭 전환과 헤더 메뉴를 최상단 같은 영역에 고정 (소유자 요청 2026-11-03).
     * 영향 범위: 제품 화면 툴바·머리. 개요·작업·출시·기록 탭과 내용은 그대로. */
    /* 탭 전환
     * 변경 전 정책: 현황·만드는 중·채팅을 고를 때마다 그 화면을 새로 만들었다. 만드는 동안 메인 스레드가 멈춰 툴바 선택 표시가 끊겨 움직였다.
     * 변경 후 정책: 한 번 연 화면은 살려 두고 투명도만 바꾼다. 처음 여는 화면은 선택 표시가 다 움직인 뒤(0.22초) 만든다.
     * 변경 이유: 탭 이동이 부드럽게 옆으로 미끄러지게 (소유자 요청 2026-11-03).
     * 영향 범위: 제품 화면. 숨은 화면도 살아 있어 채팅 연결·터미널·만드는 중 새로 고침이 계속 돈다 (원래 앱이 켜져 있는 동안 유지하던 것과 같다). */
    var body: some View {
        let mode = store.mode(product.id)
        ZStack {
            if built.contains(.overview) { pane(.overview, mode) { overviewPage } }
            if built.contains(.work) { pane(.work, mode) { ProductWorkPane(product: product) } }
            if built.contains(.chat) {
                pane(.chat, mode) { ProductChatPane(product: product, root: productRoot(m, repo: card?.repoPath)) }
            }
            if !built.contains(mode) { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { built.insert(mode) }
        .onChange(of: mode) { _, new in
            // 숨은 탭의 터미널이 키 입력을 가져가지 않게 초점을 놓는다
            NSApp.keyWindow?.makeFirstResponder(nil)
            guard !built.contains(new) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { built.insert(new) }
        }
        .navigationTitle(product.name)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                /* 상단 모드 전환 — 선택 탭 강조 (변경)
                 * 변경 전 정책: 시스템 segmented picker 그대로였다 — 선택된 탭이 옅어 구분이 어려웠다.
                 * 변경 후 정책: 고른 탭을 강조색으로 채워 또렷하게 구분한다.
                 * 변경 이유: 툴바에서 현재 포커스 중인 탭 색상 구분이 힘들다 (소유자 2026-11-13).
                 * 영향 범위: 제품 화면 상단 전환 모양만. 동작은 그대로. */
                HStack(spacing: 4) {
                    modeTab("현황", "square.grid.2x2", .overview)
                    modeTab("만드는 중", "terminal", .work)
                    modeTab("채팅", "bubble.left.and.bubble.right", .chat)
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                .help("현황 · 만드는 중(작업 터미널) · 채팅 전환")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                AnalyzeButton(product: product.id)
                Button { showInfo = true } label: { Label("정보", systemImage: "info.circle") }
                    .help("제품 정보")
                Menu {
                    if let repo = card?.repoPath, !repo.isEmpty {
                        Button("Finder 에서 열기") { openRepo(repo, inTerminal: false) }
                        Button("터미널에서 열기") { openRepo(repo, inTerminal: true) }
                        Divider()
                    }
                    Button("제품 삭제…", role: .destructive) { confirmDelete = true }
                } label: {
                    Label("더보기", systemImage: "ellipsis.circle")
                }
                Button { store.inspectorShown.toggle() } label: { Label("사이드바", systemImage: "sidebar.right") }
                    .help("터미널·탐색기·Git·브라우저 (채팅)")
                    .disabled(mode != .chat)
            }
        }
        .sheet(isPresented: $showInfo) {
            ProductInfoSheet(product: product)
        }
        .sheet(isPresented: $confirmDelete) {
            DeleteProductSheet(product: product) { selection = .home }
        }
    }

    /// 상단 모드 탭 하나 — 고른 탭은 강조색으로 채운다
    private func modeTab(_ title: String, _ icon: String, _ mode: WorkspaceStore.Mode) -> some View {
        let on = store.mode(product.id) == mode
        return Button {
            store.modes[product.id] = mode
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(title).font(.callout.weight(on ? .semibold : .regular))
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(on ? Color.accentColor : Color.clear)
            )
            .foregroundStyle(on ? Color.white : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var overviewPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: XUI.sectionGap) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: XUI.productTypeIcon(m))
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(product.name).font(.system(size: 26, weight: .bold)).lineLimit(1)
                        Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                if let err = model.lastError { ErrorBanner(text: err) }
                Picker("", selection: $tab) {
                    Text("개요").tag(ProductTab.overview)
                    Text("작업").tag(ProductTab.work)
                    Text("출시").tag(ProductTab.release)
                    Text("마케팅").tag(ProductTab.marketing)
                    Text("기록").tag(ProductTab.records)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                switch tab {
                case .overview: ProductOverviewTab(product: product, selection: $selection)
                case .work: ProductWorkTab(product: product, selection: $selection)
                case .release: ProductReleaseTab(product: product, selection: $selection)
                case .marketing: ProductMarketingTab(product: product)
                case .records: ProductRecordsTab(product: product, selection: $selection)
                }
            }
            .padding(.horizontal, XUI.pageInset)
            .padding(.vertical, XUI.pageTop)
            // 창이 넓으면 1180px 로 정해 가운데 (XPage 와 같은 규칙)
            .frame(maxWidth: 1180, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var subtitle: String {
        var parts = [XUI.productTypeLabel(m)]
        let status = m?.status ?? card?.productionStatus ?? ""
        if !status.isEmpty { parts.append(XUI.termStatus(status)) }
        if let money = card?.monetization, !money.isEmpty { parts.append(money) }
        if let pkg = m?.package ?? m?.bundleId { parts.append(pkg) }
        return parts.joined(separator: " · ")
    }

    /// repo_path 폴더를 Finder 또는 터미널로 연다. 경로가 없으면 조용히 실패하지 않고 안내한다.
    private func openRepo(_ raw: String, inTerminal: Bool) {
        let path = (raw as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            model.lastError = "저장소 폴더를 찾을 수 없습니다 — \(path)"
            return
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if inTerminal {
            guard let term = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                model.lastError = "터미널 앱을 찾지 못했습니다"
                return
            }
            NSWorkspace.shared.open([url], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error {
                    Task { @MainActor in model.lastError = "터미널로 열지 못했습니다 — \(error.localizedDescription)" }
                }
            }
        } else if !NSWorkspace.shared.open(url) {
            model.lastError = "Finder 에서 열지 못했습니다 — \(path)"
        }
    }
}

// ---- 개요 --------------------------------------------------------------------

struct ProductOverviewTab: View {
    @EnvironmentObject private var model: AppModel
    let product: AppModel.Item
    @Binding var selection: AppModel.Selection?

    private var m: ProductMetrics? { model.metrics(product.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.sectionGap) {
            metricRow
            if let cs = m?.components, cs.count > 1 {
                XSection("구성", count: cs.count) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: XUI.gap, alignment: .top)], alignment: .leading, spacing: XUI.gap) {
                        ForEach(Array(cs.enumerated()), id: \.1.id) { i, c in ComponentCard(component: c, primary: i == 0) }
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: XUI.gap, alignment: .top)], alignment: .leading, spacing: XUI.gap) {
                UnreleasedCard(metrics: m, selection: $selection)
                InProgressCard(product: product, selection: $selection)
            }
            productAdvice
            if let r = m?.revenue, let daily = r.daily, !daily.isEmpty {
                XCard("최근 30일 수익", trailing: AnyView(
                    Button("수익 화면") { selection = .revenue }.buttonStyle(.link).font(.callout)
                )) {
                    RevenueBars(values: daily)
                        .frame(height: 140)
                }
            }
            if let sale = m?.sales, let daily = sale.daily, !daily.isEmpty {
                XCard("최근 30일 판매 · \(sale.currency)", trailing: AnyView(
                    Button("수익 화면") { selection = .revenue }.buttonStyle(.link).font(.callout)
                )) {
                    VStack(alignment: .leading, spacing: 8) {
                        RevenueBars(values: daily)
                            .frame(height: 140)
                        Text("30일 \(SalesSection.amount(sale.d30, sale.currency)) · 주문 \(sale.orders30 ?? 0)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if m?.vitals != nil || m?.reviews != nil {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: XUI.gap, alignment: .top)], alignment: .leading, spacing: XUI.gap) {
                    if let v = m?.vitals { VitalsCard(vitals: v) }
                    if let r = m?.reviews { ReviewsCard(reviews: r) }
                }
            }
            ExternalCards(product: product)
            if let repo = model.portfolioCard(product.id)?.repoPath, !repo.isEmpty {
                AgentSessionsCard(repo: (repo as NSString).expandingTildeInPath, product: product.id)
            }
        }
    }

    @ViewBuilder private var metricRow: some View {
        LazyVGrid(columns: XUI.metricColumns, spacing: XUI.gap) {
            XMetric(label: "버전", value: versionValue, detail: storeDetail, icon: "tag", tint: .accentColor)
            let r = m?.revenue
            if r == nil, let sale = m?.sales {
                // 광고가 없는 유료 판매 앱은 판매 추이
                let d = XUI.delta(sale.d7, sale.prev7)
                XMetric(label: "7일 판매", value: SalesSection.amount(sale.d7, sale.currency), detail: d?.0,
                        detailColor: d?.1 ?? .secondary, icon: "cart", tint: .green,
                        series: sale.daily.map { Array($0.suffix(14)) })
            } else {
                let d = XUI.delta(r?.d7, r?.prev7)
                XMetric(label: "7일 수익", value: XUI.money(r?.d7), detail: d?.0 ?? (r == nil ? "수익 기록 없음" : nil),
                        detailColor: d?.1 ?? .secondary, icon: "dollarsign.circle", tint: .green,
                        series: r?.daily.map { Array($0.suffix(14)) })
            }
            let v = m?.vitals
            XMetric(label: "크래시율", value: XUI.percent(v?.crashRate),
                    detail: v.map { $0.crashRate == nil ? ($0.error ?? $0.note ?? "집계 없음") : "ANR \(XUI.percent($0.anrRate))" + ($0.users.map { " · 하루 사용자 \($0)" } ?? "") } ?? "바이탈 정보 없음",
                    detailColor: (v?.crashRate ?? 0) >= 0.01 ? .red : .secondary,
                    icon: "waveform.path.ecg", tint: (v?.crashRate ?? 0) >= 0.01 ? .red : .teal)
            XMetric(label: "평점", value: ratingValue, detail: ratingDetail, icon: "star", tint: .yellow)
        }
    }

    private var versionValue: String {
        if let n = m?.local?.versionName { return n }
        if let c = m?.local?.versionCode { return "\(c)" }
        if let v = m?.store?.version { return v }
        let p = model.profile(product.id)["version"] ?? ""
        return p.isEmpty || p == "null" ? "—" : p
    }

    private var storeDetail: String {
        var parts: [String] = []
        if let c = m?.local?.versionCode { parts.append("빌드 \(c)") }
        if let p = m?.store?.production { parts.append("스토어 \(p)") }
        else if let v = m?.store?.version, m?.local?.versionName != nil { parts.append("스토어 \(v)") }
        if let e = m?.store?.error { parts.append(e) }
        return parts.isEmpty ? "스토어 정보 없음" : parts.joined(separator: " · ")
    }

    private var ratingValue: String {
        if let r = m?.store?.rating { return String(format: "%.1f", r) }
        if let r = m?.reviews?.avgRecent { return String(format: "%.1f", r) }
        return "—"
    }

    private var ratingDetail: String {
        if let n = m?.store?.ratings { return "평가 \(n)개" }
        if let n = m?.reviews?.recent?.count, n > 0 { return "최근 리뷰 \(n)개 평균" }
        return "리뷰 정보 없음"
    }

    /* 이 제품 제안 (변경)
     * 변경 전 정책: 옛 조언 목록에서 이 제품 것을 카드(할 일로 만들기·숨기기)로 보였다.
     * 변경 후 정책: 보고함의 결정할 것·처리 중·확인할 보고 중 이 제품 제안만 보고함과 같은 카드·같은 동작으로 보인다
     *   (제품 이름 링크는 빼고). 제품 분석 단추는 그대로.
     * 변경 이유: 보고함 (소유자 2026-11-13).
     * 영향 범위: 제품 화면 개요 탭. */
    @ViewBuilder private var productAdvice: some View {
        let d = model.desk
        let decide = ((d?.decide ?? []) + (d?.backlog ?? [])).compactMap(\.card).filter { $0.product == product.id }
        let list = ((d?.working ?? []) + (d?.reports ?? [])).compactMap(\.card).filter { $0.product == product.id }
        let count = list.count + (decide.isEmpty ? 0 : 1)
        XSection(title: "이 제품 제안", count: count == 0 ? nil : count) {
            AnalyzeButton(product: product.id)
        } content: {
            if count == 0 {
                XEmpty("이 제품에 대한 제안이 아직 없습니다 — 'AI 분석'으로 수익·기능·오류를 살펴봅니다", icon: "sparkles")
                    .padding(XUI.pad)
                    .xCardSurface()
            } else {
                VStack(spacing: XUI.gap) {
                    DeskDecideList(cards: decide)
                    ForEach(list) { c in DeskCardView(card: c, showProduct: false) }
                }
            }
        }
    }
}

/// 미배포: 스토어보다 앞선 빌드·커밋·출시 대기 할 일
struct UnreleasedCard: View {
    let metrics: ProductMetrics?
    @Binding var selection: AppModel.Selection?
    @State private var expanded = false

    var body: some View {
        XCard("미배포") {
            if let u = metrics?.unreleased {
                VStack(alignment: .leading, spacing: 10) {
                    Text(summary(u)).font(.callout).foregroundStyle(u.pending ? .primary : .secondary)
                        .lineSpacing(XUI.lineSpacing)
                    let commits = u.commits ?? []
                    if !commits.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(commits.prefix(expanded ? 30 : 5).enumerated()), id: \.offset) { _, c in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(c.hash.map { String($0.prefix(7)) } ?? "")
                                        .font(.caption.monospaced()).foregroundStyle(.tertiary)
                                    Text(c.title ?? "").font(.callout).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(c.date ?? "").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            if commits.count > 5 {
                                Button(expanded ? "접기" : "커밋 \(u.count ?? commits.count)개 모두 보기") { expanded.toggle() }
                                    .buttonStyle(.link).font(.callout)
                            }
                        }
                    }
                    let ready = u.readyChanges ?? []
                    if !ready.isEmpty {
                        Divider()
                        Text("출시 대기 할 일").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(ready) { c in
                            Button { selection = .change(c.id) } label: {
                                HStack {
                                    Image(systemName: "paperplane").foregroundStyle(.orange)
                                    Text(c.name ?? c.id).lineLimit(1)
                                    Spacer()
                                    if let s = c.status { Text(XUI.termStatus(s)).font(.caption).foregroundStyle(.secondary) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                XEmpty(metrics?.repoPath == nil ? "저장소 경로를 '정보'에 넣으면 미배포 변경을 찾습니다" : "아직 수집 전입니다", icon: "shippingbox")
            }
        }
    }

    private func summary(_ u: ProductMetrics.Unreleased) -> String {
        if let b = u.buildsAhead, b > 0 {
            return "스토어보다 빌드 \(b)개 앞서 있습니다. 새 커밋 \(u.count ?? 0)개가 사용자에게 아직 닿지 않았습니다."
        }
        if let n = u.count, n > 0 {
            let since: String
            switch u.basis {
            case "release": since = "마지막 출시(\(u.since ?? ""))"
            case "tag": since = "태그 \(u.since ?? "")"
            case "version_code": since = "스토어 빌드 \(u.since ?? "")"
            case "commit": since = "스토어 버전을 만든 커밋(\(u.since ?? ""))"
            default: since = "마지막 출시"
            }
            return "\(since) 이후 커밋 \(n)개가 아직 나가지 않았습니다."
        }
        if !(u.readyChanges ?? []).isEmpty { return "코드는 나갔고, 출시를 기다리는 할 일이 있습니다." }
        return "스토어와 같습니다. 내보낼 변경이 없습니다."
    }
}

/// 진행 중: 마일스톤 진행률 + 만드는 중·리뷰·출시 직전 할 일
struct InProgressCard: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var runs = RunStore.shared
    let product: AppModel.Item
    @Binding var selection: AppModel.Selection?
    /* 에이전트 기록도 볼지 — 할 일 화면 토글과 같은 열쇠 (2026-11-28, 사람 큐 규칙) */
    @AppStorage("xita.tasks.showAgent") private var showAgent = false

    var body: some View {
        let doing = model.changes(for: product.id).filter { ["BUILD", "REVIEW", "SHIP_READY"].contains($0.status) && (showAgent || !model.isAgentRecord($0)) }
        let focus = model.milestones(for: product.id).first(where: \.isFocus)
        XCard("진행 중") {
            VStack(alignment: .leading, spacing: 10) {
                if let f = focus {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: f.isOverdue ? "exclamationmark.triangle.fill" : "flag.fill")
                                .foregroundStyle(f.isOverdue ? Color.red : Color.accentColor)
                            Text(f.name).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer()
                            Text("\(f.progress)%").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(f.progress), total: 100)
                            .tint(f.isOverdue ? .red : .accentColor)
                        if let t = f.targetDate, !t.isEmpty {
                            Text("목표 \(String(t.prefix(10)))" + (f.isOverdue ? " · 기한 지남" : ""))
                                .font(.caption).foregroundStyle(f.isOverdue ? .red : .secondary)
                        }
                    }
                }
                if doing.isEmpty {
                    XEmpty("지금 진행 중인 작업이 없습니다", icon: "moon.zzz")
                } else {
                    ForEach(doing) { c in
                        Button { selection = .change(c.id) } label: {
                            HStack(spacing: 10) {
                                Circle().fill(XUI.statusColor(c.status)).frame(width: 8, height: 8)
                                Text(c.name).lineLimit(1)
                                Spacer()
                                Text(XUI.termStatus(c.status)).font(.caption).foregroundStyle(.secondary)
                                if let run = runs.run(for: c.id) {
                                    Button {
                                        runs.focus[product.id] = run.change
                                        WorkspaceStore.shared.modes[product.id] = .work
                                    } label: {
                                        Image(systemName: run.running ? "terminal.fill" : "terminal")
                                            .foregroundStyle(run.running ? Color.accentColor : .secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(run.running ? "작업 터미널 보기 (실행 중)" : "작업 터미널 보기 (끝남)")
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .task { await runs.refresh() }
    }
}

/// 크래시율·ANR·주요 오류
struct VitalsCard: View {
    let vitals: ProductMetrics.Vitals

    var body: some View {
        XCard("안정성") {
            VStack(alignment: .leading, spacing: 10) {
                if let e = vitals.error ?? vitals.note {
                    Text(e).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 24) {
                    stat("크래시율", XUI.percent(vitals.crashRate), bad: (vitals.crashRate ?? 0) >= 0.0109)
                    stat("ANR", XUI.percent(vitals.anrRate), bad: (vitals.anrRate ?? 0) >= 0.0047)
                    if let u = vitals.users { stat("사용자(28일)", "\(u)", bad: false) }
                }
                let issues = vitals.issues ?? []
                if !issues.isEmpty {
                    Divider()
                    ForEach(Array(issues.prefix(5).enumerated()), id: \.offset) { _, i in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.cause ?? "알 수 없는 오류").font(.callout).lineLimit(1)
                            Text([i.location, i.reports.map { "보고 \($0)건" }, i.users.map { "사용자 \($0)명" }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String, bad: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(bad ? .red : .primary)
        }
    }
}

/// 최근 리뷰
struct ReviewsCard: View {
    let reviews: ProductMetrics.Reviews

    var body: some View {
        XCard("최근 리뷰") {
            VStack(alignment: .leading, spacing: 12) {
                if let e = reviews.error { Text(e).font(.callout).foregroundStyle(.secondary) }
                let list = reviews.recent ?? []
                if list.isEmpty && reviews.error == nil {
                    XEmpty("최근 일주일 리뷰가 없습니다", icon: "text.bubble")
                }
                ForEach(Array(list.prefix(4).enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(String(repeating: "★", count: r.stars ?? 0) + String(repeating: "☆", count: max(0, 5 - (r.stars ?? 0))))
                                .font(.caption).foregroundStyle((r.stars ?? 5) <= 3 ? .orange : .yellow)
                            Spacer()
                            Text(r.date ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(r.text ?? "").font(.callout).lineSpacing(XUI.lineSpacing).lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// 일별 수익 막대 (오래된 것부터, 오늘이 마지막)
struct RevenueBars: View {
    let values: [Double]

    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let points: [(Date, Double)] = values.enumerated().map { i, v in
            (Calendar.current.date(byAdding: .day, value: i - (values.count - 1), to: today) ?? today, v)
        }
        Chart(points, id: \.0) { p in
            BarMark(x: .value("날짜", p.0, unit: .day), y: .value("수익", p.1))
                .foregroundStyle(Color.green.gradient)
                .cornerRadius(2)
        }
        .chartYAxis {
            AxisMarks(position: .leading) { v in
                AxisGridLine()
                AxisValueLabel { if let d = v.as(Double.self) { Text(XUI.money(d)) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
            }
        }
    }
}

// ---- 작업 --------------------------------------------------------------------

/* 작업 탭 — 보드(단계 흐름)와 계획(지금·다음·나중)을 한 탭에서 전환. 둘 다 같은 할 일 데이터. */
struct ProductWorkTab: View {
    @EnvironmentObject private var model: AppModel
    let product: AppModel.Item
    @Binding var selection: AppModel.Selection?
    @AppStorage("xita.work.mode") private var mode = "board"
    /* 에이전트 기록도 볼지 — 할 일 화면 토글과 같은 열쇠 (2026-11-28, 사람 큐 규칙) */
    @AppStorage("xita.tasks.showAgent") private var showAgent = false
    @State private var showMilestoneForm = false
    @State private var newMilestoneName = ""
    @State private var newMilestoneDate = ""
    @State private var newMilestoneDesc = ""

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.gap) {
            HStack(spacing: 12) {
                Picker("", selection: $mode) {
                    Label("보드", systemImage: "rectangle.split.3x1").tag("board")
                    Label("계획", systemImage: "calendar").tag("plan")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button { showMilestoneForm = true } label: { Label("마일스톤", systemImage: "flag") }
                    .controlSize(.small)
                    .popover(isPresented: $showMilestoneForm) { milestoneForm }
            }
            Text(mode == "board" ? "카드를 우클릭하면 단계를 옮깁니다. 아이디어 칸 아래에서 바로 추가합니다." : "지금 = 집중 중인 마일스톤, 다음 = 그다음 마일스톤들, 나중 = 아직 약속하지 않은 할 일")
                .font(.callout).foregroundStyle(.secondary)
            if mode == "board" { board } else { plan }
        }
    }

    @ViewBuilder private var board: some View {
        let stages = ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY"]
        let all = model.changes(for: product.id).filter { (stages.contains($0.status) || $0.status == "PAUSED") && (showAgent || !model.isAgentRecord($0)) }
        let ms = model.milestones(for: product.id)
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: XUI.gap) {
                ForEach(stages, id: \.self) { stage in
                    BoardColumn(
                        stage: stage,
                        changes: all.filter { $0.status == stage }
                            .sorted { (model.valueScore($0.id) ?? -99) > (model.valueScore($1.id) ?? -99) },
                        all: ms,
                        productId: stage == "IDEA" ? product.id : nil,
                        open: { selection = .change($0) }
                    )
                }
                if all.contains(where: { $0.status == "PAUSED" }) {
                    BoardColumn(stage: "PAUSED", changes: all.filter { $0.status == "PAUSED" }, all: ms,
                                open: { selection = .change($0) })
                }
            }
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder private var plan: some View {
        let ms = model.milestones(for: product.id).filter { $0.status != "done" }
        let focus = ms.first
        let nextMs = Array(ms.dropFirst())
        let un = model.unassignedChanges(product.id).filter { showAgent || !model.isAgentRecord($0) }
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: XUI.gap) {
                PlanLane(
                    title: "지금",
                    subtitle: focus.map { ($0.desc.isEmpty ? $0.name : $0.desc) + ($0.targetDate.map { " · \(String($0.prefix(10)))까지" } ?? "") } ?? "마일스톤을 만들면 여기에 모입니다",
                    count: focus?.changes.count ?? 0,
                    weeks: weeks(focus?.changes ?? []),
                    overdue: focus?.isOverdue ?? false,
                    done: focus.map { Double($0.progress) }
                ) {
                    ForEach(focus?.changes ?? []) { c in PlanChangeRow(change: c, milestones: ms) }
                    QuickAddChangeRow(productId: product.id, milestoneId: focus?.milestoneId)
                }
                PlanLane(
                    title: "다음",
                    subtitle: nextMs.isEmpty ? "다음 마일스톤이 없습니다" : nextMs.map(\.name).joined(separator: " → "),
                    count: nextMs.reduce(0) { $0 + $1.changes.count },
                    weeks: weeks(nextMs.flatMap(\.changes)),
                    overdue: nextMs.contains(where: \.isOverdue)
                ) {
                    ForEach(nextMs) { m in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 5) {
                                Image(systemName: "flag").font(.caption).foregroundStyle(m.isOverdue ? Color.red : Color.secondary)
                                Text(m.name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text("\(m.progress)%").font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                            }
                            ForEach(m.changes) { c in PlanChangeRow(change: c, milestones: ms) }
                        }
                    }
                }
                PlanLane(title: "나중", subtitle: "아직 약속하지 않은 할 일", count: un.count, weeks: weeks(un), overdue: false) {
                    ForEach(un) { c in PlanChangeRow(change: c, milestones: ms) }
                }
            }
            .padding(.bottom, 8)
        }
    }

    private func weeks(_ cs: [AppModel.Item]) -> Int {
        cs.reduce(0) { $0 + (Int(model.docFields(type: "change", id: $1.id)["appetite_weeks"] ?? "") ?? 0) }
    }

    private var milestoneForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("새 마일스톤").font(.headline)
            TextField("이름 (예: 첫 베타)", text: $newMilestoneName)
            TextField("무엇을 끝내면 지나는 단계인가", text: $newMilestoneDesc)
            TextField("목표일 2026-12-01 (선택)", text: $newMilestoneDate)
            HStack {
                Spacer()
                Button("추가") {
                    let n = newMilestoneName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    do {
                        try model.createMilestone(productId: product.id, name: n,
                                                  targetDate: newMilestoneDate.isEmpty ? nil : newMilestoneDate,
                                                  desc: newMilestoneDesc.isEmpty ? nil : newMilestoneDesc)
                    } catch { model.lastError = "마일스톤을 만들지 못했습니다 — \(error)" }
                    newMilestoneName = ""; newMilestoneDate = ""; newMilestoneDesc = ""; showMilestoneForm = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newMilestoneName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16).frame(width: 300)
    }
}

// ---- 출시 --------------------------------------------------------------------

struct ProductReleaseTab: View {
    @EnvironmentObject private var model: AppModel
    let product: AppModel.Item
    @Binding var selection: AppModel.Selection?
    @State private var newReleaseName = ""
    @State private var newReleaseNotes = ""
    @State private var rdyOverall: Int = -1
    @State private var rdyBlockers: [String] = []
    @State private var rdyGroups: [AppModel.Item] = []

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.sectionGap) {
            UnreleasedCard(metrics: model.metrics(product.id), selection: $selection)
            releases
            readiness
        }
        .onAppear(perform: reloadReadiness)
    }

    @ViewBuilder private var releases: some View {
        let rels = model.releases(for: product.id)
        XSection("출시", count: rels.count) {
            HStack(spacing: 8) {
                TextField("새 버전 (예: 1.6.0)", text: $newReleaseName).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                TextField("한 줄 메모 (선택)", text: $newReleaseNotes).textFieldStyle(.roundedBorder)
                Button("출시 계획 만들기") {
                    let n = newReleaseName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    do { try model.createRelease(productId: product.id, name: n, notes: newReleaseNotes) }
                    catch { model.lastError = "출시를 만들지 못했습니다 — \(error)" }
                    newReleaseName = ""
                    newReleaseNotes = ""
                }
                .disabled(newReleaseName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if rels.isEmpty {
                XEmpty("아직 출시 기록이 없습니다", icon: "paperplane")
            }
            ForEach(rels) { r in ReleaseRow(release: r, productId: product.id) }
        }
    }

    @ViewBuilder private var readiness: some View {
        XSection("출시 준비 체크", count: nil) {
            XCard {
                VStack(alignment: .leading, spacing: 10) {
                    if rdyOverall < 0 {
                        Text("스토어 출시 전에 챙길 것(개인정보처리방침·스토어 문구·심사 자료 등)을 체크 목록으로 만듭니다.")
                            .font(.callout).foregroundStyle(.secondary).lineSpacing(XUI.lineSpacing)
                        Button("체크 목록 만들기") {
                            let web = ["WEB", "SERVER"].contains((model.metrics(product.id)?.appType ?? "").uppercased())
                            do { _ = try model.applyShipTemplate(productId: product.id, type: web ? "WEB_SAAS" : "MOBILE_SAAS") }
                            catch { model.lastError = "체크 목록을 만들지 못했습니다 — \(error)" }
                            reloadReadiness()
                        }
                    } else {
                        HStack {
                            ProgressView(value: Double(rdyOverall), total: 100)
                            Text("\(rdyOverall)%").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Text("항목을 누를 때마다 대기 → 진행 → 완료로 바뀝니다").font(.caption).foregroundStyle(.secondary)
                        ForEach(rdyBlockers, id: \.self) { b in
                            Label(b, systemImage: "lock.fill").font(.callout).foregroundStyle(.red)
                        }
                        ForEach(rdyGroups) { g in
                            ReadinessGroupRow(productId: product.id, kind: g.kind.isEmpty ? g.name : g.kind) { reloadReadiness() }
                        }
                    }
                }
            }
        }
    }

    /* 출시 준비 읽기 (새)
     * 변경 전 정책: onAppear 에서 바로(메인 스레드) readinessSummary 를 불렀다 — 브릿지 파일 읽기라 탭을 열 때마다 창이 잠깐 멈췄다.
     * 변경 후 정책: 밑단(Task.detached)에서 읽어 메인은 결과만 받는다. 목록(rdyGroups)은 메모리라 그대로.
     * 변경 이유: 사이드바·탭 전환이 동기로 느껴진다 (소유자 2026-11-10).
     * 영향 범위: 출시 탭 첫 그림이 한 박자 늦게 채워질 뿐, 내용은 같다. */
    private func reloadReadiness() {
        rdyGroups = model.items.filter { $0.type == "readiness" && $0.product == product.id }
        let productId = product.id
        let dir = model.workspaceDir
        Task { @MainActor in
            let sum = await Task.detached { () -> XitaBridge.ReadinessSummary? in
                try? XitaBridge().readiness(path: dir, product: productId)
            }.value
            if let sum {
                rdyOverall = sum.overall
                rdyBlockers = sum.blockers
            } else {
                rdyOverall = -1
                rdyBlockers = []
            }
        }
    }
}

/// 출시 1건 — 상태·날짜·메모·포함 할 일
struct ReleaseRow: View {
    @EnvironmentObject private var model: AppModel
    let release: AppModel.Item
    let productId: String
    @State private var includeChange = ""

    var body: some View {
        let f = model.docFields(type: "release", id: release.id)
        let rr = model.releaseReadiness(release.id, productId: productId)
        let included = model.releaseChangeIds(release.id)
        XCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(release.name).font(.headline.monospaced())
                    XUI.statusChip(release.status)
                    if let d = (f["released_at"] ?? f["target_date"]).map({ String($0.prefix(10)) }), !d.isEmpty, d != "null" {
                        Text(d).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer()
                    Menu("상태") {
                        let states: [(String, String)] = [("PLANNED", "예정"), ("PREPARING", "준비 중"), ("READY", "제출 대기"),
                                                          ("SUBMITTED", "제출됨"), ("RELEASED", "나갔음"), ("ROLLED_BACK", "되돌림")]
                        ForEach(states, id: \.0) { pair in
                            Button(pair.1) {
                                do { try model.setReleaseStatus(id: release.id, status: pair.0) }
                                catch { model.lastError = "출시 상태를 바꾸지 못했습니다 — \(error)" }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                if let note = f["notes"], !note.isEmpty, note != "null" {
                    Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if rr.total > 0 || !rr.blockers.isEmpty {
                    Text("할 일 \(rr.shipped)/\(rr.total) 완료" + (rr.ready ? " · 출시 가능" : ""))
                        .font(.callout).foregroundStyle(rr.ready ? .green : .secondary)
                }
                ForEach(rr.blockers, id: \.self) { b in Label(b, systemImage: "lock.fill").font(.callout).foregroundStyle(.red) }
                ForEach(included, id: \.self) { cid in
                    let done = model.item("changes", cid)?.status == "SHIPPED"
                    Label(model.item("changes", cid)?.name ?? cid, systemImage: done ? "checkmark.circle.fill" : "circle")
                        .font(.callout).foregroundStyle(done ? .green : .primary)
                }
                if !["RELEASED", "ROLLED_BACK"].contains(release.status) {
                    HStack(spacing: 8) {
                        Picker("", selection: $includeChange) {
                            Text("할 일 넣기…").tag("")
                            ForEach(model.changes(for: productId).filter { !included.contains($0.id) }) { c in
                                Text(c.name).tag(c.id)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 260)
                        Button("넣기") {
                            guard !includeChange.isEmpty else { return }
                            do { try model.addChangeToRelease(releaseId: release.id, changeId: includeChange) }
                            catch { model.lastError = "넣지 못했습니다 — \(error)" }
                            includeChange = ""
                        }
                        .disabled(includeChange.isEmpty)
                    }
                }
            }
        }
    }
}

// ---- 기록 --------------------------------------------------------------------

struct ProductRecordsTab: View {
    @EnvironmentObject private var model: AppModel
    let product: AppModel.Item
    @Binding var selection: AppModel.Selection?
    @State private var decTitle = ""
    @State private var decDecision = ""
    @State private var decReason = ""
    @State private var insTitle = ""
    @State private var insKind = "OBSERVATION"
    @State private var insContent = ""
    @State private var newCapability = ""

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.sectionGap) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: XUI.gap, alignment: .top)], alignment: .leading, spacing: XUI.gap) {
                decisionsCard
                insightsCard
            }
            capabilitiesCard
            XCard("타임라인") { TimelineSection(productId: product.id) }
            documents
        }
    }

    private var decisionsCard: some View {
        let ds = model.decisions(for: product.id)
        let active = ds.filter { $0.status == "ACTIVE" }
        let superseded = ds.filter { $0.status == "SUPERSEDED" }
        return XCard("결정") {
            VStack(alignment: .leading, spacing: 10) {
                if active.isEmpty { XEmpty("기록한 결정이 없습니다", icon: "checkmark.seal") }
                ForEach(active) { d in
                    let f = model.docFields(type: "decision", id: d.id)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(f["title"] ?? d.name).font(.callout.weight(.medium))
                            Spacer()
                            if active.count > 1 {
                                Menu("대체") {
                                    ForEach(active.filter { $0.id != d.id }) { other in
                                        Button("이 결정으로 대체: \(other.name)") {
                                            do { try model.supersedeDecision(oldId: d.id, newId: other.id) }
                                            catch { model.lastError = "결정을 대체하지 못했습니다 — \(error)" }
                                        }
                                    }
                                }
                                .menuStyle(.borderlessButton).fixedSize().font(.caption)
                            }
                        }
                        if let text = f["decision"], !text.isEmpty {
                            Text(text).font(.callout).foregroundStyle(.secondary).lineSpacing(XUI.lineSpacing)
                        }
                        if let why = f["reason"], !why.isEmpty {
                            Text("이유 · \(why)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !superseded.isEmpty {
                    Text("대체된 결정 \(superseded.count)개").font(.caption).foregroundStyle(.tertiary)
                }
                Divider()
                TextField("무엇을 정했나 (제목)", text: $decTitle).textFieldStyle(.roundedBorder)
                TextField("결정 내용", text: $decDecision).textFieldStyle(.roundedBorder)
                HStack {
                    TextField("이유 (선택)", text: $decReason).textFieldStyle(.roundedBorder)
                    Button("기록") {
                        guard !decTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        do { try model.addDecision(productId: product.id, title: decTitle, decision: decDecision, reason: decReason) }
                        catch { model.lastError = "기록하지 못했습니다 — \(error)" }
                        decTitle = ""; decDecision = ""; decReason = ""
                    }
                    .disabled(decTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var insightsCard: some View {
        let ins = model.insights(for: product.id)
        return XCard("관찰") {
            VStack(alignment: .leading, spacing: 10) {
                if ins.isEmpty { XEmpty("사용자 반응·데이터에서 배운 것을 남기면 AI 분석의 근거가 됩니다", icon: "eye") }
                ForEach(ins) { i in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.name).font(.callout)
                            Text(XUI.termKind(model.docFields(type: "insight", id: i.id)["kind"] ?? "")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(XUI.termStatus(i.status)) {
                            do { try model.cycleInsightStatus(id: i.id) }
                            catch { model.lastError = "상태를 바꾸지 못했습니다 — \(error)" }
                        }
                        .buttonStyle(.borderless).font(.caption)
                        .foregroundStyle(i.status == "VALIDATED" ? Color.green : i.status == "OUTDATED" ? Color.secondary : Color.orange)
                        .help("누를 때마다 열림 → 검증됨 → 지난 것")
                    }
                }
                Divider()
                HStack {
                    TextField("무엇을 봤나", text: $insTitle).textFieldStyle(.roundedBorder)
                    Picker("", selection: $insKind) {
                        ForEach(["OBSERVATION", "INTERVIEW", "SECONDARY", "DERIVED", "RETRO", "OPPORTUNITY", "ASSUMPTION"], id: \.self) { k in
                            Text(XUI.termKind(k)).tag(k)
                        }
                    }
                    .labelsHidden().frame(width: 130)
                }
                HStack {
                    TextField("근거·내용", text: $insContent).textFieldStyle(.roundedBorder)
                    Button("남기기") {
                        do { try model.addInsight(productId: product.id, title: insTitle, kind: insKind, content: insContent) }
                        catch { model.lastError = "기록하지 못했습니다 — \(error)" }
                        insTitle = ""; insContent = ""
                    }
                    .disabled(insTitle.count < 2 || insContent.count < 4)
                }
            }
        }
    }

    /* 기능 — 실제 status 로 4묶음(되는 중·준비 중·실험·중단), 누를 때마다 상태 순환 */
    private var capabilitiesCard: some View {
        let caps = model.capabilities(for: product.id)
        let lanes: [(String, [String], Color)] = [
            ("되는 중", ["active", "shipped"], .green),
            ("준비 중", ["planned"], .blue),
            ("실험", ["experiment", "exploring"], .purple),
            ("중단", ["deprecated"], .secondary),
        ]
        return XCard("기능", trailing: AnyView(Text("\(caps.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary))) {
            VStack(alignment: .leading, spacing: 12) {
                if caps.isEmpty { XEmpty("아직 기능 목록이 없습니다 — 할 일이 출시되면 쌓입니다", icon: "square.stack.3d.up") }
                FlowLanes(lanes: lanes.map { lane in (lane.0, lane.2, caps.filter { lane.1.contains($0.status.lowercased()) }) }) { c in
                    do { try model.cycleCapability(productId: product.id, name: c.name) }
                    catch { model.lastError = "기능 상태를 바꾸지 못했습니다 — \(error)" }
                }
                HStack {
                    TextField("새 기능", text: $newCapability).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    Button("추가") {
                        let n = newCapability.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty else { return }
                        do { try model.addCapability(productId: product.id, name: n) }
                        catch { model.lastError = "기능을 추가하지 못했습니다 — \(error)" }
                        newCapability = ""
                    }
                }
            }
        }
    }

    /* 마케팅 콘텐츠는 문서 목록에서 뺀다 (변경, 2026-12-24)
     * 변경 전 정책: 제품에 붙은 artifact 는 모두 '문서·참조'에 보였다.
     * 변경 후 정책: 마케팅 콘텐츠·브리프(kind marketing·marketing-brief)는 빼고 마케팅 탭에서 본다.
     * 변경 이유: 콘텐츠가 쌓이면 문서 목록이 홍보 초안으로 가득 찬다.
     * 영향 범위: 기록 탭 '문서·참조' 목록 표시만. */
    @ViewBuilder private var documents: some View {
        let docs = model.items.filter {
            ["artifacts", "references"].contains($0.type) && $0.product == product.id
                && !["marketing", "marketing-brief"].contains($0.kind)
        }
        if !docs.isEmpty {
            XCard("문서·참조") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(docs) { r in
                        HStack {
                            Image(systemName: r.type == "artifacts" ? "doc.text" : "link").foregroundStyle(.secondary)
                            Text(r.name).lineLimit(1)
                            Spacer()
                            Text(XUI.termStatus(r.status)).font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        // 문서는 눌러서 본문을 읽는다 (참조는 그대로)
                        .onTapGesture { if r.type == "artifacts" { selection = .doc(r.id) } }
                    }
                }
            }
        }
    }
}

/// 기능 묶음: 묶음 이름 + 알약들 (누르면 상태 순환)
struct FlowLanes: View {
    let lanes: [(String, Color, [AppModel.Item])]
    let tap: (AppModel.Item) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(lanes.filter { !$0.2.isEmpty }, id: \.0) { lane in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle().fill(lane.1).frame(width: 7, height: 7)
                        Text(lane.0).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text("\(lane.2.count)").font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(lane.2) { c in
                            Button { tap(c) } label: {
                                Text(c.name).font(.callout).lineLimit(1)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(lane.1.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("누를 때마다 되는 중 → 준비 중 → 실험 → 중단")
                        }
                    }
                }
            }
        }
    }
}

/* 제품 삭제 시트 — 일반 삭제(제품만) / 완전 삭제(문서 + 프로젝트 폴더를 휴지통으로).
 * 완전 삭제를 켜면 폴더 상태를 먼저 보여 준다: 저장소 없음·폴더 없음은 경고, 지울 수 없는 폴더는 이유,
 * 커밋하지 않은 파일이 있으면 그 수. */
struct DeleteProductSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let product: AppModel.Item
    let deleted: () -> Void
    @State private var complete = false
    @State private var error: String?

    var body: some View {
        let removal = model.repoRemoval(for: product.id)
        let docs = model.items.filter { $0.type != "products" && $0.product == product.id }.count
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "trash").font(.title2).foregroundStyle(.red)
                Text("'\(product.name)' 제품 삭제").font(.title3.weight(.semibold))
            }
            Text(complete
                 ? "제품과 이 제품의 문서 \(docs)개(할 일·마일스톤·출시·결정·기록)를 지우고, 프로젝트 폴더를 휴지통으로 옮깁니다."
                 : "목록에서 제품만 지웁니다. 할 일·기록 문서와 프로젝트 폴더는 남습니다.")
                .font(.callout).foregroundStyle(.secondary).lineSpacing(XUI.lineSpacing)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $complete) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("완전 삭제").font(.callout.weight(.medium))
                    Text("문서와 프로젝트 폴더까지 지웁니다").font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            if complete { folderNote(removal) }
            if let error { ErrorBanner(text: error) }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(complete ? "완전 삭제" : "삭제", role: .destructive) { run() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    @ViewBuilder private func folderNote(_ r: AppModel.RepoRemoval) -> some View {
        switch r {
        case .none:
            warn("연결된 저장소가 없습니다 — 폴더는 지우지 않고 문서만 지웁니다", color: .orange)
        case let .missing(path):
            warn("저장소 폴더를 찾을 수 없습니다 — 문서만 지웁니다\n\(path)", color: .orange)
        case let .refused(path, reason):
            warn("\(reason) — 문서만 지웁니다\n\(path)", color: .orange)
        case let .trash(path):
            let dirty = model.metrics(product.id)?.local?.dirty ?? 0
            warn("휴지통으로 옮길 폴더\n\(path)" + (dirty > 0 ? "\n커밋하지 않은 파일 \(dirty)개가 함께 지워집니다" : ""), color: .red)
        }
    }

    private func warn(_ text: String, color: Color) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(color)
            .lineSpacing(XUI.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func run() {
        do {
            if complete { try model.deleteProductCompletely(id: product.id) } else { try model.deleteProduct(id: product.id) }
            model.loadPortfolio()
            dismiss()
            deleted()
        } catch {
            self.error = "삭제하지 못했습니다 — \(error.localizedDescription)"
        }
    }
}

/* 구성 카드 (모노레포·여러 저장소 제품)
 * 구성마다 종류·폴더·버전(로컬 → 스토어)·미배포 커밋 수를 보여 준다. 대표 구성(맨 위 지표의 기준)은 표시한다. */
struct ComponentCard: View {
    let component: ProductMetrics.Component
    let primary: Bool
    @State private var expanded = false

    var body: some View {
        let c = component
        XCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: XUI.appTypeIcon(c.appType))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name).font(.headline).lineLimit(1)
                        Text(XUI.appTypeLabel(c.appType) + ((c.package ?? c.bundleId).map { " · \($0)" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if primary { XPill("대표", color: .accentColor) }
                    if let p = c.path {
                        Button { NSWorkspace.shared.open(URL(fileURLWithPath: p, isDirectory: true)) } label: { Image(systemName: "folder") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help(p)
                    }
                }
                VersionLine(metrics: ProductMetrics(id: c.rel, name: c.name, local: c.local, store: c.store))
                if let u = c.unreleased {
                    let n = u.count ?? 0
                    Button { expanded.toggle() } label: {
                        Label(n > 0 ? "미배포 커밋 \(n)개" : "내보낼 변경 없음", systemImage: n > 0 ? "arrow.up.circle" : "checkmark.circle")
                            .font(.callout).foregroundStyle(n > 0 ? Color.orange : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(n == 0)
                    if expanded {
                        ForEach(Array((u.commits ?? []).prefix(8).enumerated()), id: \.offset) { _, cm in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(cm.hash.map { String($0.prefix(7)) } ?? "").font(.caption.monospaced()).foregroundStyle(.tertiary)
                                Text(cm.title ?? "").font(.callout).lineLimit(1)
                                Spacer(minLength: 0)
                                Text(cm.date ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}
