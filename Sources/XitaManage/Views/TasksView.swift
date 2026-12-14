import SwiftUI
import XitaCoreBridge

/* 할 일 화면 (새 화면)
 * 변경 전 정책: 할 일은 제품 화면의 작업 탭에서만 보였다. 제안에서 '할 일로 만들기'를 누르면 어디에 생겼는지,
 *   어떻게 진행시키는지 알 수 없었다 (사용자 지적).
 * 변경 후 정책: 모든 제품의 할 일을 진행 중 / 다음 / 아이디어 / 멈춤 / 최근 끝남으로 묶어 보여 준다. 제품으로 거를 수 있다.
 *   행마다 '작업 시작'(제품 저장소에서 에이전트를 연다)과 '다음 단계'(갈 수 있는 상태만)를 두고, 누르면 할 일 화면으로 간다.
 *   어디서 왔는지(제안·GitHub·Linear)를 작게 표시한다.
 * 변경 이유: 만든 할 일을 확인하고 바로 진행시키기 위해 (사용자 요청).
 * 영향 범위: 표시와 기존 상태 이동·위임만. 데이터 규칙은 그대로. */
struct TasksView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    @AppStorage("xita.tasks.product") private var productFilter = ""
    /* 에이전트 작업 기록(origin=agent)도 볼지 (기본은 내 할일만, 2026-11-27). 웹과 동일. */
    @AppStorage("xita.tasks.showAgent") private var showAgent = false
    @State private var started: String?
    @State private var starting: AppModel.Item?

    private struct Group: Identifiable {
        let id: String
        let title: String
        let statuses: [String]
        let icon: String
        let color: Color
    }

    private let groups: [Group] = [
        Group(id: "doing", title: "진행 중", statuses: ["BUILD", "REVIEW", "SHIP_READY"], icon: "hammer", color: .blue),
        Group(id: "next", title: "다음", statuses: ["PLAN"], icon: "calendar", color: .purple),
        Group(id: "ideas", title: "아이디어", statuses: ["IDEA"], icon: "lightbulb", color: .orange),
        Group(id: "paused", title: "멈춤", statuses: ["PAUSED"], icon: "pause.circle", color: .secondary),
    ]

    private var all: [AppModel.Item] {
        // 에이전트 기록(origin=agent, 에이전트가 마친 리뷰·출시 직전)은 토글 뒤로 — isAgentRecord 하나로 웹 ownerTask 와 같은 규칙
        model.items.filter { $0.type == "changes" && (productFilter.isEmpty || $0.product == productFilter) && (showAgent || !model.isAgentRecord($0)) }
    }

    var body: some View {
        XPage(title: "할 일", subtitle: subtitle) {
            /* 할 일 자동정리 (새, 2026-11-19)
             * 변경 전 정책: 할 일 정리는 보고함 '지금 정리'(자가 관리 한 바퀴)에서만, 정해진 모델로 돌았다.
             * 변경 후 정책: 할 일 화면에서도 자동정리를 시킨다. 누르면 모델·effort(기본은 xita 기본값)와 추가 지시를 묻고,
             *   지금 제품 필터가 있으면 그 제품만 정리한다.
             * 변경 이유: 이미 구현·반영되어 처리할 게 없는 할 일을 에이전트에게 정리시키기 (사용자 처리메모 1, 2026-11-19).
             * 영향 범위: 할 일 화면 머리 동작 하나. 정리 결과는 보고함 '확인할 보고'에 쌓이고 되돌릴 수 있다.
             *
             * (변경, 2026-12-09) 묻지 않고 바로 정리
             * 변경 전 정책: 누르면 모델·effort·추가 지시 시트를 띄우고, 제품 필터가 있으면 그 제품만 정리했다.
             * 변경 후 정책: 시트 없이 바로 시작한다(xita 기본값, 모든 제품). 에이전트가 마친 할 일은 규칙으로 먼저 닫힌다.
             * 변경 이유: 마친 일은 규칙으로 닫으니 고를 것이 없다 (사용자 결정 2026-12-09). 웹과 같은 동작.
             * 영향 범위: 이 버튼. 진행 표시·끝 알림은 그대로. */
            Button { model.runTidy() } label: {
                Label(model.autopilotRunning ? "정리 중…" : "자동정리", systemImage: "wand.and.stars")
            }
            .controlSize(.small)
            .disabled(model.autopilotRunning)
            .help("에이전트가 마친 할 일을 닫고, 이미 끝났거나 필요 없어진 할 일을 찾아 정리합니다")
            Button { showAgent.toggle() } label: {
                Label(showAgent ? "에이전트 기록 숨기기" : "에이전트 기록 보기", systemImage: showAgent ? "eye.slash" : "eye")
            }
            .controlSize(.small)
            .help("에이전트가 기록한 작업 할 일을 목록에 포함할지 (기본은 내가 처리할 것만)")
            Picker("", selection: $productFilter) {
                Text("모든 제품").tag("")
                ForEach(model.products) { p in Text(p.name).tag(p.id) }
            }
            .labelsHidden()
            .frame(width: 200)
        } content: {
            if let err = model.lastError { ErrorBanner(text: err) }
            if let started {
                Label(started, systemImage: "terminal")
                    .font(.callout).foregroundStyle(.green)
            }
            ForEach(groups) { g in
                let rows = all.filter { g.statuses.contains($0.status) }
                    .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
                if !rows.isEmpty || g.id == "doing" {
                    XSection(g.title, count: rows.count) {
                        if rows.isEmpty {
                            XEmpty("지금 진행 중인 할 일이 없습니다 — 아래에서 '작업 시작'을 누르면 에이전트가 맡습니다", icon: "moon.zzz")
                                .padding(XUI.pad).xCardSurface()
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.1.id) { idx, c in
                                    if idx > 0 { XRowDivider(inset: 44) }
                                    TaskRow(change: c, icon: g.icon, color: g.color, open: { selection = .change(c.id) }) {
                                        starting = c
                                    }
                                }
                            }
                            .xCardSurface()
                        }
                    }
                }
            }
            let done = all.filter { $0.status == "SHIPPED" }
                .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            if !done.isEmpty {
                DisclosureGroup {
                    VStack(spacing: 0) {
                        ForEach(Array(done.prefix(20).enumerated()), id: \.1.id) { idx, c in
                            if idx > 0 { XRowDivider(inset: 44) }
                            TaskRow(change: c, icon: "checkmark.circle.fill", color: .green, open: { selection = .change(c.id) }, start: nil)
                        }
                    }
                    .xCardSurface()
                    .padding(.top, 8)
                } label: {
                    Text("최근 끝남 \(done.count)").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(item: $starting) { c in
            StartWorkSheet(change: c) { choice, instruction in start(c, choice: choice, instruction: instruction) }
        }
    }

    private var subtitle: String {
        let doing = all.filter { ["BUILD", "REVIEW", "SHIP_READY"].contains($0.status) }.count
        return "진행 중 \(doing) · 전체 \(all.filter { $0.status != "SHIPPED" && $0.status != "CANCELLED" }.count)"
    }

    private func start(_ c: AppModel.Item, choice: AppModel.RunChoice, instruction: String) {
        do {
            try model.startWork(c, choice: choice, instruction: instruction)
            started = "'\(c.name)' — 제품 화면 '만드는 중'에서 에이전트가 일을 시작했습니다 (\(model.effectiveAgentCmd() ?? "xita"))"
        } catch {
            model.lastError = AppModel.runLimitNote(error) ?? "작업을 시작하지 못했습니다 — \(error)"
        }
    }
}

/// 할 일 한 줄 — 상태·제품·이유·출처, 다음 단계·작업 시작
struct TaskRow: View {
    @EnvironmentObject private var model: AppModel
    let change: AppModel.Item
    let icon: String
    let color: Color
    let open: () -> Void
    let start: (() -> Void)?
    @State private var confirmDelete = false

    /* 할 일 삭제 (할 일 목록에서)
     * 변경 전 정책: 할 일은 할 일 화면에 들어가 '…' 메뉴로만 지울 수 있었다.
     * 변경 후 정책: 목록 줄마다 휴지통 버튼과 우클릭 '삭제…'를 두고, 확인을 받은 뒤 지운다 (기존 delete op).
     * 변경 이유: 목록에서 바로 정리하기 위해 (사용자 요청).
     * 영향 범위: 그 할 일 문서 하나. 되돌리기는 없어 확인 창을 띄운다. */
    var body: some View {
        let f = model.docFields(type: "change", id: change.id)
        let parts: [String?] = [
            model.item("products", change.product)?.name ?? change.product,
            XUI.termStatus(change.status),
            f["intent"].flatMap { $0 == "null" ? nil : $0 },
            XUI.modifiedLabel(change.updatedISO),
        ]
        let detail = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 20)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(change.name).lineLimit(1)
                    Text(detail)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(XUI.stamp(change.updatedISO).map { "마지막 수정 \($0)" } ?? "")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let src = Self.origin(f["source_url"]) {
                XPill(src, color: .secondary, icon: "link")
            }
            if let start {
                Menu {
                    ForEach(model.validTransitions(from: change.status).filter {
                        ["IDEA", "PLAN", "BUILD", "REVIEW", "SHIP_READY", "SHIPPED", "PAUSED", "CANCELLED"].contains($0)
                    }, id: \.self) { to in
                        Button(XUI.termStatus(to)) {
                            do { try model.setStage(itemId: change.id, targetType: "changes", status: to) }
                            catch { model.lastError = "옮기지 못했습니다 — \(error)" }
                        }
                    }
                } label: {
                    Text("다음 단계")
                }
                .menuStyle(.borderlessButton).fixedSize().font(.callout)
                Button(action: start) { Label("작업 시작", systemImage: "play.fill") }
                    .controlSize(.small)
                    .help("제품 저장소에서 터미널을 열고 에이전트에게 이 할 일을 맡깁니다")
            }
            Button { confirmDelete = true } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("삭제")
        }
        .padding(.horizontal, XUI.pad)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu {
            Button("열기", action: open)
            Divider()
            Button("삭제…", role: .destructive) { confirmDelete = true }
        }
        .confirmationDialog("'\(change.name)' 할 일을 삭제할까요?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("삭제", role: .destructive) {
                do {
                    try model.deleteChange(id: change.id)
                    model.notice = AppModel.Notice(text: "'\(change.name)' 할 일을 삭제했습니다", target: nil)
                } catch {
                    model.lastError = "삭제하지 못했습니다 — \(error)"
                }
            }
        } message: {
            Text("되돌릴 수 없습니다.")
        }
    }

    /// 어디서 온 할 일인가 (이슈 주소로 판단)
    static func origin(_ url: String?) -> String? {
        guard let url, !url.isEmpty, url != "null" else { return nil }
        if url.contains("github.com") { return "GitHub" }
        if url.contains("linear.app") { return "Linear" }
        return "링크"
    }
}
