import SwiftUI
import AppKit
import XitaCoreBridge

/// XITA macOS — ProductComponents (ContentView 분해, 2026-09 구조 리팩토링)
/// 동작 변경 없음: 상위 선언 단위 이동만. 원본 이력은 git log ContentView.swift.


/// Aha scorecard — 5메트릭(0-10) 채점. 총점은 파생, 원시값만 저장된다.
/// "가장 높은 점수가 곧 다음 일은 아니다" (Aha 문서) → 점수는 정렬 근거일 뿐 판단은 사람.
struct ScoreEditorMenu: View {
    let changeId: String
    @State private var show = false
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button("채점") { show = true }
            .buttonStyle(.borderless)
            .popover(isPresented: $show, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Value Scorecard").font(.headline)
                    scoreSlider("도달 범위 (Population)", key: "s_pop")
                    scoreSlider("긴급성 (Need)", key: "s_need")
                    scoreSlider("전략 적합 (Strategy)", key: "s_strat")
                    scoreSlider("노력 (Effort, 낮을수록 저렴)", key: "s_effort")
                    scoreSlider("확신 (Confidence)", key: "s_conf")
                    if let sc = model.valueScore(changeId) {
                        Text("파생 점수: \(String(format: "%.1f", sc)) · (P+N+S−E)×C")
                            .font(.caption.monospaced())
                    }
                    HStack {
                        Button("저장") { save(); show = false }
                        Button("취소") { show = false }
                    }
                }
                .padding(12)
                .frame(width: 320)
            }
    }

    private func scoreSlider(_ label: String, key: String) -> some View {
        HStack {
            Text(label).font(.caption).frame(width: 180, alignment: .leading)
            Slider(value: binding(key), in: 0...10, step: 1)
            Text("\(Int(binding(key).wrappedValue))").font(.caption.monospaced()).frame(width: 20)
        }
    }

    private func binding(_ key: String) -> Binding<Double> {
        if cache[key] == nil {
            cache[key] = Double(model.docFields(type: "change", id: changeId)[key] ?? "5") ?? 5
        }
        return Binding(get: { cache[key] ?? 5 }, set: { cache[key] = $0 })
    }

    @State private var cache: [String: Double] = [:]

    private func save() {
        do {
            try model.scoreChange(
                changeId: changeId,
                pop: Int(cache["s_pop"] ?? 5), need: Int(cache["s_need"] ?? 5),
                strat: Int(cache["s_strat"] ?? 5), effort: Int(cache["s_effort"] ?? 5),
                conf: Int(cache["s_conf"] ?? 5)
            )
        } catch {
            model.lastError = "점수를 저장하지 못했습니다 — \(error)"
        }
    }
}

// ---- 보드 구성품 (research synthesis: Shape Up betting × Linear stage flow) ----

struct BoardColumn: View {
    @EnvironmentObject private var model: AppModel
    let stage: String
    let changes: [AppModel.Item]
    let all: [AppModel.MilestoneInfo]
    /// 있으면 칸 아래에 빠른 추가 (아이디어 칸)
    var productId: String? = nil
    /// 카드를 누르면 할 일 화면으로
    var open: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(XUI.statusColor(stage)).frame(width: 8, height: 8)
                Text(XUI.termStatus(stage)).font(.callout.weight(.semibold))
                Text("\(changes.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                /* 베팅 용량: 이 열에 쌓인 주수 합 — Shape Up "같은 사이클에 다 넣으면 죽는다" */
                let weeks = changes.reduce(0) { $0 + (Int(model.docFields(type: "change", id: $1.id)["appetite_weeks"] ?? "") ?? 0) }
                if weeks > 0 {
                    Text("\(weeks)주").font(.caption).monospacedDigit()
                        .foregroundStyle(weeks > 6 ? Color.red : Color.secondary)
                        .help("이 칸에 건 주 수 합계 — 6주를 넘으면 너무 많이 건 것")
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
            if changes.isEmpty && productId == nil {
                Text("비어 있음")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            ForEach(changes) { c in
                BoardCard(change: c, milestones: all)
                    .onTapGesture { open?(c.id) }
            }
            if let productId {
                QuickAddChangeRow(productId: productId, milestoneId: nil)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 236, alignment: .top)
        .padding(10)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: XUI.cardRadius, style: .continuous))
    }
}

struct BoardCard: View {
    @EnvironmentObject private var model: AppModel
    let change: AppModel.Item
    let milestones: [AppModel.MilestoneInfo]

    private var fields: [String: String] { model.docFields(type: "change", id: change.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(change.name).font(.callout.weight(.medium)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let why = fields["intent"], !why.isEmpty {
                Text(why).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 6) {
                if let score = model.valueScore(change.id) {
                    XPill(String(format: "%.1f", score), color: .green)
                }
                if let app = fields["appetite"], !app.isEmpty {
                    XPill(app.lowercased() + (fields["appetite_weeks"].map { " \($0)주" } ?? ""))
                }
                if let mid = fields["milestone_id"], let hit = milestones.first(where: { $0.milestoneId == mid }) {
                    Label(hit.name, systemImage: hit.isOverdue ? "exclamationmark.triangle" : "flag")
                        .font(.caption).lineLimit(1)
                        .foregroundStyle(hit.isOverdue ? Color.red : Color.secondary)
                }
                Spacer(minLength: 0)
                if let days = model.staleDays("change", change.id), days > 30 {
                    Image(systemName: "hourglass").font(.caption).foregroundStyle(.orange)
                        .help("\(days)일째 이 단계에 머물러 있습니다")
                }
            }
            if ["BUILD", "REVIEW", "SHIP_READY"].contains(change.status),
               (fields["intent"] ?? "").isEmpty && (fields["goal"] ?? "").isEmpty {
                Label("이유가 비었습니다", systemImage: "questionmark.diamond")
                    .font(.caption).foregroundStyle(XUI.caution)
                    .help("만드는 중 이상인데 이유가 비면 '내가 결정할 일'로 올라옵니다")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(XUI.cardStroke))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .contextMenu {
            /* 유효 전이만 노출 — Rust lifecycle 단일소스와 동일 검증 */
            ForEach(model.validTransitions(from: change.status).filter { ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY", "SHIPPED", "PAUSED", "CANCELLED"].contains($0) }, id: \.self) { to in
                Button("→ \(XUI.termStatus(to))") {
                    do { try model.setStage(itemId: change.id, targetType: "changes", status: to) }
                    catch { model.lastError = "옮기지 못했습니다 — \(error)" }
                }
            }
            Divider()
            Menu("마일스톤") {
                Button("해제") { trySetMilestone(model, change.id, nil) }
                ForEach(milestones.filter { $0.status != "done" }) { m in
                    Button(m.name) { trySetMilestone(model, change.id, m.milestoneId) }
                }
            }
            Menu("우선순위") {
                ForEach([("critical", "최우선"), ("high", "높음"), ("normal", "보통"), ("low", "나중")], id: \.0) { p in
                    Button(p.1) {
                        do { try model.setPriority(changeId: change.id, priority: p.0) }
                        catch { model.lastError = "우선순위를 바꾸지 못했습니다 — \(error)" }
                    }
                }
            }
        }
    }
}

// ---- 계획(Plan) 3레인 구성품 — 레인 헤더 · 빈 레인 안내 · 빠른 추가 ----

struct PlanLane<Content: View>: View {
    let title: String
    let subtitle: String
    let count: Int
    let weeks: Int
    let overdue: Bool
    var done: Double? = nil
    @ViewBuilder let rows: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.callout.weight(.semibold))
                    Text("\(count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    if weeks > 0 {
                        Text("\(weeks)주").font(.caption).monospacedDigit()
                            .foregroundStyle(weeks > 8 ? Color.red : Color.secondary)
                            .help("이 칸에 건 주 수 합계 — 8주를 넘으면 너무 많이 건 것")
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(overdue ? Color.red : .secondary).lineLimit(2)
                if let d = done {
                    ProgressView(value: d, total: 100).tint(overdue ? .red : .accentColor)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 4)

            if count == 0 {
                Text("아직 없습니다")
                    .font(.caption).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            rows()
        }
        .frame(width: 300, alignment: .top)
        .padding(10)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: XUI.cardRadius, style: .continuous))
    }
}

/// 계획 레인 안의 할 일 행 — 클릭 1회당 액션이 인라인 (화면 이동 없음)
struct PlanChangeRow: View {
    @EnvironmentObject private var model: AppModel
    let change: AppModel.Item
    let milestones: [AppModel.MilestoneInfo]

    private var fields: [String: String] { model.docFields(type: "change", id: change.id) }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: change.status == "SHIPPED" ? "checkmark.circle.fill" : "circle")
                .font(.caption)
                .foregroundStyle(change.status == "SHIPPED" ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(change.name).font(.callout).lineLimit(1)
                HStack(spacing: 4) {
                    Text(XUI.termStatus(change.status)).font(.caption2).foregroundStyle(.secondary)
                    if let score = model.valueScore(change.id) {
                        Text(String(format: "%.1f", score)).font(.caption2.monospaced()).foregroundStyle(.green)
                    }
                    if let why = fields["intent"], !why.isEmpty {
                    Text(String(why.prefix(22))).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
                if let app = fields["appetite"], !app.isEmpty {
                        Text(app.lowercased() + (fields["appetite_weeks"].map { "/\($0)w" } ?? ""))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer()
        }
        .padding(10)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.9), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(XUI.cardStroke))
        .contentShape(Rectangle())
        .contextMenu {
            Button("완료 표시") {
                do { try model.setStage(itemId: change.id, targetType: "changes", status: "SHIPPED") }
                catch { model.lastError = "지금 상태에서는 완료로 옮길 수 없습니다" }
            }
            Button("여기서 잠시 멈춤") {
                do { try model.setStage(itemId: change.id, targetType: "changes", status: "PAUSED") }
                catch { model.lastError = "옮기지 못했습니다 — \(error)" }
            }
            Divider()
            Menu("마일스톤 옮기기") {
                Button("나중(Later)으로") { trySetMilestone(model, change.id, nil) }
                ForEach(milestones) { m in
                    Button(m.name) { trySetMilestone(model, change.id, m.milestoneId) }
                }
            }
        }
    }
}

/// 빠른 추가 원칙: "타이틀 입력 + Enter 즉시 생성, 나중에 다듬기" — 모달/폼 강제 없음
struct QuickAddChangeRow: View {
    @EnvironmentObject private var model: AppModel
    let productId: String
    let milestoneId: String?
    @State private var text = ""

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus").font(.caption).foregroundStyle(.tertiary)
            TextField("할 일 추가 — Enter", text: $text)
                .textFieldStyle(.plain).font(.callout)
                .accessibilityLabel("할 일 추가")
                .onSubmit {
                    let t = text.trimmingCharacters(in: .whitespaces)
                    guard t.count >= 2 else { return }
                    do {
                        let id = try model.createChange(productId: productId, title: t)
                        if let m = milestoneId { trySetMilestone(model, id, m) }
                        text = ""
                    } catch {
                        model.lastError = "할 일을 만들지 못했습니다 — \(error)"
                    }
                }
        }
        .padding(10)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
