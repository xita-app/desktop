import SwiftUI
import Charts
import XitaCoreBridge

/* 수익 화면 (새 화면)
 * 변경 전 정책: 수익은 꺼진 xita 웹(TS 서버)에서만 보였다.
 * 변경 후 정책: 데몬이 모은 AdMob 일별 기록(`/v1/portfolio/revenue`)을 기간(7·30·90일)별 합계·이전 기간 대비·
 *   일별 막대·앱별 순위로 보여 준다. 앱 행을 누르면 그 제품으로 간다.
 * 변경 이유: 수익 관리를 xita 데스크탑에서 (사용자 요청).
 * 영향 범위: 읽기 전용. AdMob 연결 전이면 설정으로 안내한다. */
struct RevenueView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @AppStorage("xita.revenue.days") private var days = 30
    /// ads = 광고 수익, sales = 판매 수익
    @AppStorage("xita.revenue.kind") private var kind = "ads"
    @State private var report: RevenueReport?
    @State private var previous: RevenueReport?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        XPage(title: "수익", subtitle: kind == "ads" ? subtitle : "판매 수익 · Google Play 판매 보고서와 직접 적은 판매") {
            Picker("", selection: $kind) {
                Text("광고").tag("ads")
                Text("판매").tag("sales")
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 140)
            Picker("", selection: $days) {
                Text("7일").tag(7)
                Text("30일").tag(30)
                Text("90일").tag(90)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 200)
        } content: {
            if kind == "sales" {
                SalesSection(days: days, selection: $selection)
            } else {
                adsContent
            }
        }
        .task(id: days) { await load() }
    }

    @ViewBuilder private var adsContent: some View {
            if let error { ErrorBanner(text: error) }
            if model.overview?.connections?.admob == false {
                XCard {
                    HStack(spacing: 12) {
                        Image(systemName: "link.badge.plus").font(.title2).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("AdMob 이 아직 연결되지 않았습니다").font(.headline)
                            Text("설정 › 연결에서 AdMob 을 연결하면 앱별 광고 수익을 매일 모읍니다.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("설정 열기") { selection = .settings }
                    }
                }
            }
            summary
            XCard("일별 수익") {
                let daily = report?.daily ?? []
                if daily.isEmpty {
                    XEmpty(loading ? "불러오는 중…" : "이 기간에 기록이 없습니다", icon: "chart.bar")
                } else {
                    Chart(daily) { d in
                        BarMark(x: .value("날짜", AppModel.parseDateLoose(d.date) ?? Date(), unit: .day),
                                y: .value("수익", d.earnings ?? 0))
                            .foregroundStyle(Color.green.gradient)
                            .cornerRadius(2)
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading) { v in
                            AxisGridLine()
                            AxisValueLabel { if let x = v.as(Double.self) { Text(XUI.money(x)) } }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: days <= 7 ? 1 : days <= 30 ? 7 : 14)) { _ in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
                        }
                    }
                    .frame(height: 220)
                }
            }
            apps
    }

    private var subtitle: String {
        if let ago = XUI.ago(report?.updatedAt) { return "AdMob 광고 수익 · 마지막 기록 \(ago)" }
        return "AdMob 광고 수익"
    }

    @ViewBuilder private var summary: some View {
        let now = report?.total?.earnings
        let prev = previousTotal
        let d = XUI.delta(now, prev, than: "이전 \(days)일")
        LazyVGrid(columns: XUI.metricColumns, spacing: XUI.gap) {
            XMetric(label: "\(days)일 수익", value: XUI.money(now),
                    detail: d?.0, detailColor: d?.1 ?? .secondary,
                    icon: "dollarsign.circle", tint: .green)
            XMetric(label: "하루 평균", value: XUI.money(now.map { $0 / Double(max(days, 1)) }), icon: "calendar", tint: .teal)
            XMetric(label: "광고 노출", value: report?.total?.impressions.map { "\($0)회" } ?? "—",
                    detail: ecpm.map { "1,000회당 \(XUI.money($0))" }, icon: "eye", tint: .blue)
            XMetric(label: "수익 낸 앱", value: "\((report?.apps ?? []).filter { ($0.earnings ?? 0) > 0 }.count)개",
                    detail: "광고가 달린 앱 \((report?.apps ?? []).count)개", icon: "square.stack", tint: .purple)
        }
    }

    private var ecpm: Double? {
        guard let e = report?.total?.earnings, let i = report?.total?.impressions, i > 0 else { return nil }
        return e / Double(i) * 1000
    }

    /// 이전 같은 길이 기간 합계 (2배 기간에서 이번 기간을 뺀다)
    private var previousTotal: Double? {
        guard let all = previous?.total?.earnings, let now = report?.total?.earnings else { return nil }
        return max(all - now, 0)
    }

    @ViewBuilder private var apps: some View {
        let list = (report?.apps ?? []).sorted { ($0.earnings ?? 0) > ($1.earnings ?? 0) }
        XSection("앱별", count: list.count) {
            if list.isEmpty {
                XEmpty("앱별 기록이 없습니다", icon: "square.stack")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.1.id) { idx, a in
                        if idx > 0 { XRowDivider(inset: XUI.pad) }
                        Button {
                            if let p = a.product { selection = .product(p) }
                        } label: {
                            HStack(spacing: 14) {
                                Text("\(idx + 1)").font(.callout).monospacedDigit().foregroundStyle(.tertiary).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.label ?? a.appId).lineLimit(1)
                                    Text("노출 \(a.impressions ?? 0)회").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let daily = a.daily, daily.count > 1 {
                                    Sparkline(values: daily, color: .green).frame(width: 90, height: 22)
                                }
                                Text(XUI.money(a.earnings)).font(.callout.weight(.semibold)).monospacedDigit()
                                    .frame(width: 80, alignment: .trailing)
                            }
                            .padding(.horizontal, XUI.pad)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(a.product == nil)
                    }
                }
                .xCardSurface()
            }
        }
    }

    private func load() async {
        loading = true
        let n = days
        let bridge = XitaBridge()
        let r = await Task.detached { Result { try bridge.revenue(days: n) } }.value
        let p = await Task.detached { Result { try bridge.revenue(days: min(n * 2, 365)) } }.value
        loading = false
        switch r {
        case let .success(v):
            report = v
            error = nil
        case let .failure(e):
            error = "수익을 읽지 못했습니다 — \(e)"
        }
        previous = try? p.get()
    }
}

/* 판매 수익 (새 탭)
 * 변경 전 정책: 수익 화면은 AdMob 광고 수익만 보여 줬다.
 * 변경 후 정책: '판매' 탭 — Google Play 판매 보고서(데몬이 Cloud Storage 에서 받음)와 직접 적은 판매(홈페이지 등)를
 *   통화별 합계·이전 기간 대비·일별 막대·제품별 순위·적은 판매 목록으로 보여 주고, 판매를 적거나 지운다. 환율로 바꾸지 않는다.
 * 변경 이유: 광고 외 판매 수익 리포트 (사용자 요청).
 * 영향 범위: 읽기 + 직접 적은 판매(`revenue/manual-sales.json`)만 쓴다. */
struct SalesSection: View {
    @EnvironmentObject private var model: AppModel
    let days: Int
    @Binding var selection: AppModel.Selection?
    @State private var report: SalesReport?
    @State private var error: String?
    @State private var currency = ""
    @State private var showAdd = false

    var body: some View {
        VStack(alignment: .leading, spacing: XUI.sectionGap) {
            if let error { ErrorBanner(text: error) }
            if report?.connected == false {
                XCard {
                    HStack(spacing: 12) {
                        Image(systemName: "cart.badge.plus").font(.title2).foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Play 판매 보고서가 연결되지 않았습니다").font(.headline)
                            Text("설정 › 연결에 Play Console 의 판매 보고서 버킷(gs://pubsite_prod_rev_…)을 넣으면 유료 앱·인앱 판매를 매일 모읍니다. Play 밖에서 판 것은 아래에서 직접 적을 수 있습니다.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("설정 열기") { selection = .settings }
                    }
                }
            }
            ForEach(report?.errors ?? [], id: \.self) { ErrorBanner(text: $0) }
            totals
            chart
            products
            entries
        }
        .task(id: days) { await load() }
        .sheet(isPresented: $showAdd) { AddSaleSheet { Task { await load() } } }
    }

    private var currencies: [SalesReport.CurrencyTotal] { report?.currencies ?? [] }

    @ViewBuilder private var totals: some View {
        if currencies.isEmpty {
            XCard { XEmpty("이 기간에 판매 기록이 없습니다", icon: "cart") }
        } else {
            LazyVGrid(columns: XUI.metricColumns, spacing: XUI.gap) {
                ForEach(currencies) { c in
                    let d = XUI.delta(c.total, c.prevTotal, than: "이전 \(days)일")
                    XMetric(label: "\(days)일 판매 · \(c.currency)", value: Self.amount(c.total, c.currency),
                            detail: (d?.0).map { "\($0) · 주문 \(c.orders ?? 0)건" } ?? "주문 \(c.orders ?? 0)건",
                            detailColor: d?.1 ?? .secondary, icon: "cart", tint: .green,
                            series: c.daily.map { Array($0.suffix(14)) })
                }
            }
        }
    }

    @ViewBuilder private var chart: some View {
        if let c = currencies.first(where: { $0.currency == currency }) ?? currencies.first, let daily = c.daily, daily.contains(where: { $0 != 0 }) {
            XCard("일별 판매", trailing: currencies.count > 1 ? AnyView(
                Picker("", selection: $currency) { ForEach(currencies) { Text($0.currency).tag($0.currency) } }
                    .labelsHidden().frame(width: 90)
            ) : nil) {
                let dates = report?.dates ?? []
                Chart(Array(daily.enumerated()), id: \.offset) { i, v in
                    BarMark(x: .value("날짜", AppModel.parseDateLoose(i < dates.count ? dates[i] : "") ?? Date(), unit: .day),
                            y: .value("판매", v))
                        .foregroundStyle(Color.green.gradient)
                        .cornerRadius(2)
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { v in
                        AxisGridLine()
                        AxisValueLabel { if let x = v.as(Double.self) { Text(Self.amount(x, c.currency)) } }
                    }
                }
                .frame(height: 200)
            }
        }
    }

    @ViewBuilder private var products: some View {
        let list = report?.products ?? []
        if !list.isEmpty {
            XSection("제품별", count: list.count) {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.1.id) { idx, p in
                        if idx > 0 { XRowDivider(inset: XUI.pad) }
                        Button {
                            if p.known == true { selection = .product(p.product) }
                        } label: {
                            HStack(spacing: 14) {
                                Text("\(idx + 1)").font(.callout).monospacedDigit().foregroundStyle(.tertiary).frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.label ?? p.product).lineLimit(1)
                                    Text("주문 \(p.orders ?? 0)건").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let d = p.daily, d.count > 1 { Sparkline(values: d, color: .green).frame(width: 90, height: 22) }
                                Text(Self.amount(p.total, p.currency ?? "")).font(.callout.weight(.semibold)).monospacedDigit()
                                    .frame(width: 110, alignment: .trailing)
                            }
                            .padding(.horizontal, XUI.pad).padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .xCardSurface()
            }
        }
    }

    private var entries: some View {
        let list = report?.entries ?? []
        return XSection(title: "직접 적은 판매", count: list.isEmpty ? nil : list.count) {
            Button { showAdd = true } label: { Label("판매 적기", systemImage: "plus") }.controlSize(.small)
        } content: {
            if list.isEmpty {
                XEmpty("홈페이지·다른 스토어처럼 Play 밖에서 판 것을 적어 두면 여기 함께 셉니다", icon: "square.and.pencil")
                    .padding(XUI.pad).xCardSurface()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.1.id) { idx, e in
                        if idx > 0 { XRowDivider(inset: XUI.pad) }
                        HStack(spacing: 12) {
                            Text(e.date ?? "").font(.callout).monospacedDigit().foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.label ?? e.product ?? "").lineLimit(1)
                                let meta = [e.source, e.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                                if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer()
                            Text(Self.amount(e.amount, e.currency ?? "")).font(.callout.weight(.semibold)).monospacedDigit()
                            Button { remove(e) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("지우기")
                        }
                        .padding(.horizontal, XUI.pad).padding(.vertical, 10)
                    }
                }
                .xCardSurface()
            }
        }
    }

    /// 통화 기호와 자릿수 (KRW 는 소수점 없이)
    static func amount(_ v: Double?, _ currency: String) -> String {
        guard let v else { return "—" }
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = currency.isEmpty ? "USD" : currency
        f.locale = Locale(identifier: "ko_KR")
        if ["KRW", "JPY"].contains(currency) { f.maximumFractionDigits = 0 }
        return f.string(from: NSNumber(value: v)) ?? "\(v) \(currency)"
    }

    private func remove(_ e: SalesReport.Entry) {
        do { try XitaBridge().removeSale(e.id) } catch { self.error = "지우지 못했습니다 — \(error)" }
        Task { await load() }
    }

    private func load() async {
        let n = days
        let bridge = XitaBridge()
        switch await Task.detached(operation: { Result { try bridge.sales(days: n) } }).value {
        case let .success(v):
            report = v
            error = nil
            if currency.isEmpty || !(v.currencies ?? []).contains(where: { $0.currency == currency }) {
                currency = v.currencies?.first?.currency ?? ""
            }
        case let .failure(e):
            error = "판매 수익을 읽지 못했습니다 — 데몬이 최신인지 확인하세요 (\(e))"
        }
    }
}

/// 판매 한 건 적기
struct AddSaleSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let saved: () -> Void
    @State private var date = Date()
    @State private var product = ""
    @State private var amount = ""
    @State private var currency = "KRW"
    @State private var source = ""
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("판매 적기").font(.title3.weight(.semibold)).padding(.horizontal, 24).padding(.top, 20)
            Form {
                DatePicker("날짜", selection: $date, displayedComponents: .date)
                Picker("제품", selection: $product) {
                    Text("고르세요").tag("")
                    ForEach(model.products) { Text($0.name).tag($0.id) }
                }
                HStack {
                    TextField("금액", text: $amount, prompt: Text("13000"))
                    Picker("", selection: $currency) {
                        ForEach(["KRW", "USD", "EUR", "JPY"], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 90)
                }
                TextField("어디서", text: $source, prompt: Text("예: 홈페이지, Gumroad, 직접 판매"))
                TextField("메모", text: $note, prompt: Text("선택"))
            }
            .formStyle(.grouped)
            HStack {
                if let error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("적기") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(product.isEmpty || Double(amount.replacingOccurrences(of: ",", with: "")) == nil)
            }
            .padding(.horizontal, 24).padding(.bottom, 20)
        }
        .frame(width: 440)
    }

    private func save() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let a = Double(amount.replacingOccurrences(of: ",", with: "")) else { return }
        do {
            try XitaBridge().addSale(date: f.string(from: date), product: product, amount: a, currency: currency, source: source, note: note)
            saved()
            dismiss()
        } catch {
            self.error = "적지 못했습니다 — \(error)"
        }
    }
}
