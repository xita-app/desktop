import SwiftUI
import XitaAgent

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.connection == .ok {
            NavigationSplitView {
                Sidebar()
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            } detail: {
                switch model.section {
                case .chat: ChatView().environmentObject(model.chat)
                case .projects: ProjectsView()
                case .activity: ActivityView()
                }
            }
        } else {
            ConnectView()
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("현황") {
                row("프로젝트", "square.grid.2x2", .projects)
                row("활동", "clock.arrow.circlepath", .activity)
            }
            Section {
                ForEach(model.chat.sessions) { s in
                    Button {
                        model.section = .chat
                        Task { await model.chat.openSession(s.id) }
                    } label: {
                        Text(s.title.isEmpty ? s.id : s.title)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    .listRowBackground(
                        model.section == .chat && model.chat.sessionID == s.id ? Color.accentColor.opacity(0.18) : Color.clear
                    )
                }
            } header: {
                HStack {
                    Text("대화")
                    Spacer()
                    Button {
                        model.section = .chat
                        Task { await model.chat.openSession(nil) }
                    } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.borderless)
                        .help("새 대화 (⌘N)")
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ icon: String, _ s: AppModel.Section) -> some View {
        Button {
            model.section = s
        } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .listRowBackground(model.section == s ? Color.accentColor.opacity(0.18) : Color.clear)
    }
}

/// 데몬에 붙지 못했을 때
struct ConnectView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.horizontal.circle").font(.system(size: 44)).foregroundStyle(.secondary)
            switch model.connection {
            case .checking:
                ProgressView("xitad 에 연결하는 중")
            case .noToken, .down:
                Text(model.connection == .noToken ? "xitad 를 아직 등록하지 않았습니다" : "xitad 가 응답하지 않습니다")
                    .font(.title3.weight(.semibold))
                Text("Xita 는 이 맥의 xitad 데몬에 연결해 동작합니다.\n아래 버튼은 데몬을 등록하고 띄웁니다 (앱 밖 xitad 는 터미널의 `xitad install` 과 같습니다).")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("데몬 등록하고 띄우기") { Task { await model.installDaemon() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(AppModel.xitadPath() == nil)
                    Button("다시 연결") { Task { await model.connect() } }
                }
                if AppModel.xitadPath() == nil {
                    Text("xitad 가 없습니다: brew install --cask xita-app/core/xita")
                        .font(.callout).foregroundStyle(.orange)
                }
            case .ok:
                EmptyView()
            }
            if let e = model.lastError {
                Text(e).font(.callout.monospaced()).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
