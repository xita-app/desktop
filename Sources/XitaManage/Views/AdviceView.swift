import SwiftUI
import XitaAgent
import XitaCoreBridge

/* 제안 화면 조각 (변경 — 화면 자체는 보고함 DeskView 로 바뀌었다)
 * 변경 전 정책: AdviceView 가 조언을 종류별 카드로 보이고(할 일로 만들기·숨기기), 분석 모델 고르기·AI 분석 단추와
 *   '근거가 된 신호' 목록을 한 화면에 두었다.
 * 변경 후 정책: 카드·동작은 보고함(DeskView)이 맡는다. 여기에는 보고함이 그대로 다시 쓰는 두 조각만 남긴다 —
 *   분석 모델 고르기(AdviceModelMenu, 설정 advice_provider/model 저장)와 근거가 된 신호(AdviceSignalsSection, 기본은 접힘).
 * 변경 이유: '제안' 화면을 보고함으로 바꾸면서 기존 분석 메뉴·신호 목록은 유지 (소유자 2026-11-13).
 * 영향 범위: 보고함 화면 머리(분석 모델)·아래(신호). 데이터·저장은 전과 같다. */

/// 분석 모델 고르기 — 고르면 설정(advice_provider/model)에 저장된다
struct AdviceModelMenu: View {
    @EnvironmentObject private var model: AppModel
    @State private var providers = ProviderList()
    @State private var adviceModel: (String, String)?

    /* 공용 선택기로 교체 (변경, 2026-12-24)
     * 변경 전 정책: 이 자리에서 provider 별 메뉴를 직접 그렸다(체크·키 없음 표시 없음).
     * 변경 후 정책: 공용 `ModelMenu` 를 쓴다. 기본 줄은 두지 않고(전처럼), 고르면 바로 설정에 저장한다.
     * 변경 이유: 모든 모델 선택 화면을 같은 선택기로 (소유자 요청 2026-12-24).
     * 영향 범위: 보고함 머리의 분석 모델 메뉴 모양. 저장 값(advice_provider/model)은 같다. */
    private var selection: Binding<String> {
        Binding(
            get: { adviceModel.map { "\($0.0)/\($0.1)" } ?? "" },
            set: { v in
                let parts = v.split(separator: "/", maxSplits: 1).map(String.init)
                if parts.count == 2 { setAdviceModel(parts[0], parts[1]) }
            })
    }

    var body: some View {
        ModelMenu(selection: selection, groups: providers.modelGroups, defaultLabel: nil) { _ in
            Label(currentModel, systemImage: "cpu")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("AI 분석에 쓸 모델")
        .task { await loadProviders() }
    }

    private var currentModel: String {
        if let (p, m) = adviceModel { return "\(p)/\(m)" }
        if let d = providers.default, let p = d.provider, let m = d.model { return "\(p)/\(m) (기본)" }
        return "분석 모델"
    }

    private func setAdviceModel(_ provider: String, _ m: String) {
        do {
            try XitaBridge().savePortfolioSettings(["advice_provider": provider, "advice_model": m])
            adviceModel = (provider, m)
        } catch {
            model.portfolioError = "분석 모델을 저장하지 못했습니다 — \(error)"
        }
    }

    private func loadProviders() async {
        let bridge = XitaBridge()
        let list = await Task.detached { try? bridge.providers() }.value
        let settings = await Task.detached { try? bridge.portfolioSettings() }.value
        if let list { providers = list }
        if let s = settings?.0, let p = s.adviceProvider, let m = s.adviceModel, !p.isEmpty, !m.isEmpty {
            adviceModel = (p, m)
        }
    }
}

/// 근거가 된 신호 — 기본은 접어 둔다 (보고함 맨 아래)
struct AdviceSignalsSection: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @AppStorage("xita.desk.signalsOpen") private var open = false

    var body: some View {
        let list = model.adviceReport?.signals ?? []
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: XUI.gap) {
                Button {
                    withAnimation(.snappy(duration: 0.15)) { open.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 14)
                        XSectionHeader("근거가 된 신호", count: list.count)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "접기" : "펼치기")
                if open { rows(list) }
            }
        }
    }

    private func rows(_ list: [AdviceReport.Signal]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.1.id) { idx, s in
                if idx > 0 { XRowDivider(inset: 40) }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Circle().fill(XUI.severityColor(s.severity)).frame(width: 8, height: 8)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title ?? "").font(.callout)
                        if let d = s.detail, !d.isEmpty {
                            Text(d).font(.caption).foregroundStyle(.secondary).lineSpacing(2)
                        }
                    }
                    Spacer()
                    if let p = s.product, let name = model.item("products", p)?.name {
                        Button(name) { selection = .product(p) }.buttonStyle(.link).font(.caption)
                    }
                }
                .padding(.horizontal, XUI.pad)
                .padding(.vertical, 10)
            }
        }
        .xCardSurface()
    }
}
