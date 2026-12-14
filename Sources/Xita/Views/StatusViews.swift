import SwiftUI
import XitaAgent

/// 프로젝트 목록 + 고른 프로젝트의 작업 보드 (보기 전용. 바꾸는 일은 대화로)
struct ProjectsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HSplitView {
            List(model.projects, selection: Binding(get: { model.projectID }, set: { id in
                if let id { Task { await model.loadBoard(id) } }
            })) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.name ?? p.id).fontWeight(.medium)
                    HStack(spacing: 6) {
                        if let s = p.status { Text(Term.status(s)) }
                        if let s = p.production_status { Text("· \(Term.status(s))") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .tag(p.id)
                .padding(.vertical, 2)
            }
            .frame(minWidth: 220, idealWidth: 260, maxWidth: 320)
            Group {
                if let b = model.board {
                    BoardView(board: b)
                } else {
                    Text("프로젝트를 고르세요").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 400)
        }
        .navigationTitle("프로젝트")
        .toolbar {
            Button { Task { await model.refreshProjects() } } label: { Image(systemName: "arrow.clockwise") }
        }
    }
}

struct BoardView: View {
    let board: Board

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(board.name ?? board.product).font(.title2.weight(.semibold))
                if !board.milestones.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("마일스톤").font(.headline)
                        ForEach(board.milestones) { m in
                            HStack {
                                Text(m.name ?? m.id)
                                if let d = m.target_date { Text(d).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                ProgressView(value: Double(m.done), total: Double(max(m.total, 1))).frame(width: 120)
                                Text("\(m.done)/\(m.total)").font(.caption.monospacedDigit())
                            }
                        }
                    }
                }
                ForEach(columns, id: \.0) { status, changes in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(Term.status(status)) \(changes.count)").font(.headline)
                        ForEach(changes) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(c.title ?? c.id)
                                    if let p = c.priority { Text(p).font(.caption2).padding(.horizontal, 4).background(Capsule().fill(.quaternary)) }
                                }
                                if let n = c.note { Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
                        }
                    }
                }
                if board.changes.isEmpty {
                    Text("할 일이 없습니다. 대화에서 \"할 일 추가해줘\"처럼 말하면 됩니다.").foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 상태 흐름 순서, 모르는 상태는 뒤에
    private var columns: [(String, [Change])] {
        let grouped = Dictionary(grouping: board.changes, by: { $0.status.uppercased() })
        let known = Term.flow.compactMap { s in grouped[s].map { (s, $0) } }
        let rest = grouped.keys.filter { !Term.flow.contains($0) }.sorted().map { ($0, grouped[$0]!) }
        return known + rest
    }
}

/// 활동 기록 (최근 먼저) + 되돌리기
struct ActivityView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(model.activity) { a in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(a.title).fontWeight(.medium)
                    Spacer()
                    Text(a.ts.prefix(16).replacingOccurrences(of: "T", with: " "))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(a.eventType).font(.caption2.monospaced())
                    if let p = a.product { Text(p).font(.caption) }
                    if let s = a.summary { Text(s).font(.caption).lineLimit(1) }
                }
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
        .overlay {
            if model.activity.isEmpty { Text("아직 기록이 없습니다").foregroundStyle(.secondary) }
        }
        .navigationTitle("활동")
        .toolbar {
            Button("되돌리기") { Task { await model.undo() } }.help("마지막 작업 되돌리기 (⇧⌘Z)")
            Button { Task { await model.refreshActivity() } } label: { Image(systemName: "arrow.clockwise") }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            TextField("데몬 주소", text: model.$daemonURL)
            LabeledContent("토큰") { Text(Daemon.home().appendingPathComponent("daemon.token").path).textSelection(.enabled) }
            LabeledContent("xitad") { Text(AppModel.xitadPath() ?? "없음") }
            LabeledContent("버전") { Text(Bundle.main.object(forInfoDictionaryKey: "XitaRelease") as? String ?? "local build") }
            Button("다시 연결") { Task { await model.connect() } }
        }
        .padding(20)
        .frame(width: 460)
    }
}
