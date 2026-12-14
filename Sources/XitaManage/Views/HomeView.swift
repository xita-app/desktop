import SwiftUI
import AppKit
import XitaCoreBridge

/* 현황(홈) 화면 — 2026-10 화면 재정비, 2026-11-13 보고함 요약
 * 변경 전 정책: 요약 지표 4개(7일 수익·미배포·진행 중·결정 대기) → 내가 결정할 일(있을 때만) → 자동 정리 카드 →
 *   AI 제안 상위 3개(할 일로 만들기·숨기기) → 제품 카드 → 한 줄 메모.
 * 변경 후 정책: 요약 지표 4개 → 보고함 요약 카드 하나(결정할 것·처리 중·확인할 보고 숫자 +
 *   결정할 제안 상위 3개 + 보고함 열기) → 제품 카드 → 한 줄 메모. '결정 대기' 지표는 보고함 '결정할 것' 개수다. 승인·검토 줄은 뺐다(2026-11-20).
 *   '내가 결정할 일'의 줄과 승인 대화상자, '자동 정리'의 지금 정리·기록은 보고함으로 옮겼다.
 * 변경 이유: 소유자는 팀장 — 홈은 요약만, 결정·확인은 보고함에서 (소유자 2026-11-13).
 * 영향 범위: 홈 화면 표시. 메모 담기는 기존 op 그대로. */
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @State private var memo = ""
    @State private var memoSaved = false

    var body: some View {
        XPage(title: "현황", subtitle: subtitle) {
            if let err = model.portfolioError ?? model.lastError {
                ErrorBanner(text: err)
            }
            metrics
            DeskSummaryCard()
            productsSection
            memoField
        }
    }

    private var subtitle: String {
        let n = model.products.count
        if model.collecting { return "\(n)개 제품 · 스토어·수익을 모으는 중…" }
        if let ago = XUI.ago(model.overview?.collectedAt) { return "\(n)개 제품 · 마지막 수집 \(ago)" }
        return "\(n)개 제품 · 아직 스토어·수익을 모으지 않았습니다"
    }

    // ---- 요약 지표 ---------------------------------------------------------

    private var revenueSeries: [Double] {
        let rows = (model.overview?.products ?? []).compactMap { $0.revenue?.daily }.filter { !$0.isEmpty }
        guard let len = rows.map(\.count).max() else { return [] }
        return (0..<len).map { i in rows.reduce(0) { $0 + (i < $1.count ? $1[i] : 0) } }
    }

    @ViewBuilder private var metrics: some View {
        let t = model.overview?.totals
        let doing = model.items.filter { $0.type == "changes" && ["BUILD", "REVIEW", "SHIP_READY"].contains($0.status) && !model.isAgentRecord($0) }
        let unreleased = t?.unreleased ?? (model.overview?.products.filter { $0.unreleased?.pending ?? false }.count)
        LazyVGrid(columns: XUI.metricColumns, spacing: XUI.gap) {
            let d = XUI.delta(t?.revenue7d, t?.revenuePrev7d)
            XMetric(
                label: "최근 7일 수익", value: t?.revenue7d.map(XUI.money) ?? "—",
                detail: d?.0 ?? (model.overview?.connections?.admob == true ? nil : "AdMob 연결 전"),
                detailColor: d?.1 ?? .secondary, icon: "dollarsign.circle", tint: .green,
                series: Array(revenueSeries.suffix(14))
            )
            if let sale = t?.sales7d?.first {
                let sd = XUI.delta(sale.d7, sale.prev7)
                XMetric(label: "최근 7일 판매 · \(sale.currency)", value: SalesSection.amount(sale.d7, sale.currency),
                        detail: sd?.0, detailColor: sd?.1 ?? .secondary, icon: "cart", tint: .green)
            }
            XMetric(
                label: "미배포", value: unreleased.map { "\($0)개 제품" } ?? "—",
                detail: unreleased.map { $0 > 0 ? "스토어에 아직 안 나간 변경" : "모두 나갔습니다" },
                icon: "shippingbox", tint: .orange
            )
            XMetric(
                label: "진행 중", value: "\(t?.inProgress ?? doing.count)개 작업",
                detail: doing.isEmpty ? "쉬는 중" : "\(Set(doing.map(\.product)).count)개 제품에서",
                icon: "hammer", tint: .blue
            )
            // 결정 대기 = 보고함 '결정할 것' (제안) — 소유자 2026-11-13, 승인·검토 신호 제외 2026-11-20
            let decide = model.deskDecideCount
            XMetric(
                label: "결정 대기", value: "\(decide)건",
                detail: decide == 0 ? "괜찮습니다" : "보고함에서 결정해 주세요",
                detailColor: decide == 0 ? .secondary : .orange,
                icon: "hand.raised", tint: decide == 0 ? .secondary : .orange
            )
        }
    }

    // ---- 제품 카드 ---------------------------------------------------------

    @ViewBuilder private var productsSection: some View {
        let cards = model.portfolioCards.filter { !$0.archived }
        XSection("제품", count: cards.count) {
            if cards.isEmpty {
                XEmpty("아직 제품이 없습니다 — 툴바의 + 로 만드세요", icon: "plus.square.dashed")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: XUI.gap, alignment: .top)], spacing: XUI.gap) {
                    ForEach(cards) { c in
                        Button { selection = .product(c.id) } label: {
                            ProductTile(card: c, metrics: model.metrics(c.id))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // ---- 한 줄 메모 ---------------------------------------------------------

    private var memoField: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.and.pencil").foregroundStyle(.secondary)
            TextField("떠오른 것 한 줄 — Enter 로 메모함에 담기", text: $memo)
                .textFieldStyle(.plain)
                .onSubmit(saveMemo)
            if memoSaved {
                Label("담았습니다", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, XUI.pad)
        .padding(.vertical, 12)
        .xCardSurface()
        .animation(.easeOut(duration: 0.2), value: memoSaved)
    }

    private func saveMemo() {
        let t = memo.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        do { try model.capture(title: t, content: "") } catch {
            model.lastError = "메모를 담지 못했습니다 — \(error)"
            return
        }
        // applyMulti 는 REJECTED/CONFLICT 를 throw 대신 lastError 로 알린다 → 그때는 입력을 지우지 않는다
        guard model.lastError == nil else { return }
        memo = ""
        memoSaved = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { memoSaved = false }
    }
}

/// 제품 카드 1장 — 종류·상태·버전·수익 추이(한 행 전체)·하단 우측 진행/할 일/배포
struct ProductTile: View {
    let card: PortfolioCard
    let metrics: ProductMetrics?

    /* 카드 배치 (변경, 2026-11-19)
     * 변경 전 정책: 수익(7일 수익·추이선)과 진행·할 일·미배포 알약이 같은 한 행을 나눠 써서 수익이 왼쪽 반쪽에 갇혔다.
     * 변경 후 정책: 수익 행이 카드 한 행의 전체 너비를 쓴다(추이선이 남은 너비를 채움). 진행·할 일·배포 알약은 카드 하단 우측으로 모은다.
     * 변경 이유: 현황 제품 카드에서 수익이 잘려 보이고 상태 알약이 수익을 밀어낸다 (사용자 처리메모 3, 2026-11-19).
     * 영향 범위: 현황 화면 제품 카드 배치만. 값·계산·클릭 동작은 그대로. */
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: XUI.productTypeIcon(metrics))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 32)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.name).font(.headline).lineLimit(1)
                    Text(XUI.productTypeLabel(metrics) + (card.monetization.isEmpty ? "" : " · \(card.monetization)"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                let status = metrics?.status ?? (card.productionStatus.isEmpty ? nil : card.productionStatus)
                if let status, !status.isEmpty { XUI.statusChip(status) }
            }
            VersionLine(metrics: metrics, fallbackStore: card.storeProduction)
            if let r = metrics?.revenue {
                revenueLine("7일 수익", XUI.money(r.d7), daily: r.daily)
            } else if let sale = metrics?.sales {
                revenueLine("7일 판매", SalesSection.amount(sale.d7, sale.currency), daily: sale.daily)
            }
            if let attention = ProductAttention.of(metrics), attention.color == .red {
                Label(attention.label, systemImage: "exclamationmark.octagon.fill")
                    .font(.caption).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if let w = metrics?.work, w.inProgress > 0 {
                    XPill("진행 \(w.inProgress)", color: .blue, icon: "hammer")
                } else if card.activeChanges > 0 {
                    XPill("할 일 \(card.activeChanges)", color: .secondary, icon: "checklist")
                }
                if let u = metrics?.unreleased, u.pending {
                    XPill(u.buildsAhead.flatMap { $0 > 0 ? "빌드 \($0)개 앞섬" : nil } ?? ((u.count ?? 0) > 0 ? "미배포 커밋 \(u.count ?? 0)" : "출시 대기"),
                          color: .orange, icon: "arrow.up.circle")
                }
            }
        }
        .padding(XUI.pad)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .xCardSurface()
        .contentShape(RoundedRectangle(cornerRadius: XUI.cardRadius))
    }

    /// 수익 한 행 — 왼쪽 제목·금액, 오른쪽 추이선이 남은 너비를 전부 쓴다
    private func revenueLine(_ label: String, _ value: String, daily: [Double]?) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            }
            .fixedSize(horizontal: true, vertical: false)
            if let daily, daily.count > 1 {
                Sparkline(values: Array(daily.suffix(14)), color: .green)
                    .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "로컬 1.4.0 (105) → 스토어 104" 한 줄
struct VersionLine: View {
    let metrics: ProductMetrics?
    var fallbackStore: Int?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "tag").font(.caption).foregroundStyle(.tertiary)
            Text(text).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
    }

    private var text: String {
        var parts: [String] = []
        if let l = metrics?.local {
            let name = l.versionName ?? ""
            let code = l.versionCode.map { "(\($0))" } ?? ""
            let s = [name, code].filter { !$0.isEmpty }.joined(separator: " ")
            if !s.isEmpty { parts.append("로컬 \(s)") }
        }
        if let st = metrics?.store {
            if let p = st.production { parts.append("스토어 \(p)") }
            else if let v = st.version { parts.append("스토어 \(v)") }
            else if st.error != nil { parts.append("스토어 확인 실패") }
        } else if let fallbackStore {
            parts.append("스토어 \(fallbackStore)")
        }
        return parts.isEmpty ? "버전 정보 없음" : parts.joined(separator: "  →  ")
    }
}

/* 옛 AI 제안 카드(AdviceCard: 할 일로 만들기·숨기기)는 보고함 카드(DeskCardView, DeskView.swift)로 바뀌었다 (소유자 2026-11-13). */

/// AI 분석 버튼 (분석 중이면 진행 표시). product nil = 전체
struct AnalyzeButton: View {
    @EnvironmentObject private var model: AppModel
    let product: String?

    var body: some View {
        let busy = model.analyzing == (product ?? "")
        Button { model.analyze(product: product) } label: {
            HStack(spacing: 6) {
                if busy { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles") }
                Text(busy ? "분석 중…" : "AI 분석")
            }
        }
        .controlSize(.small)
        .disabled(model.analyzing != nil)
        .help("수익·기능·오류·출시 제안을 AI 로 새로 만듭니다 (설정의 분석 모델 사용)")
    }
}

/// 누르면 다른 화면으로 가는 목록 행
struct NavRow: View {
    let icon: String
    var color: Color = .secondary
    let title: String
    var detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, XUI.pad)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 화면 위 오류 띠 — 숨기지 않고 보이게
struct ErrorBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .lineLimit(3)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/* 옛 '자동 정리' 카드(AutopilotCard)는 보고함으로 옮겼다 (소유자 2026-11-13) — 기록 줄은 DeskRecordRow(확인할 보고),
 * '지금 정리'·켜짐 설명은 AutopilotControl, 지금 정리 진행은 AppModel.runAutopilot (DeskView.swift·AppModel.swift). */
