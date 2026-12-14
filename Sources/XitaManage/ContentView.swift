import SwiftUI
import AppKit
import XitaCoreBridge

/// XITA 본 창 — 사이드바(현황·제안·수익·메모함·제품) + 본문.
public struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var runStore = RunStore.shared
    @ObservedObject private var agents = AgentActivityStore.shared
    @ObservedObject private var updates = UpdateCenter.shared
    @State private var selection: AppModel.Selection? = .home
    @State private var showNewProduct = false
    @State private var newProductName = ""
    @State private var showPalette = false
    @AppStorage("xita.sidebar.archivedExpanded") private var archivedExpanded = false
    /// 사이드바 폭 (구분선 손잡이로 조절)
    @AppStorage("xita.sidebar.width") private var sidebarWidth: Double = 248
    /// 지나온 화면 (뒤로·앞으로)
    @State private var history = NavHistory()
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some View {
        /* 사이드바 구분선 — 우리가 그린다 (변경)
         * 변경 전 정책: NavigationSplitView 가 사이드바 column 선과 툴바(상단 헤더)의 재질 경계를 각각 그렸다.
         *   두 선이 미묘하게 어긋나 보였고, 지우거나 맞출 손이 없었다 (여러 차례 제보).
         * 변경 후 정책: HStack + 우리가 그린 1px 구분선(PaneDivider) 하나로 통일한다. 선이 하나뿐이라 어긋날 대상이 없다.
         *   폭 조절(드래그)은 제품 화면 오른쪽 패널과 같은 손잡이로 유지한다(200~340px, 저장).
         * 변경 이유: 사이드바와 상단 헤더의 구분선이 차이 나 보인다 — 근본 수정 요청 (소유자 2026-11-10).
         * 영향 범위: 본 창 틀. 사이드바 내용(설정 바 포함)·본문·툴바 버튼·⌘K 등은 그대로. */
        HStack(spacing: 0) {
            sidebar
                .frame(width: sidebarWidth)
                .frame(maxHeight: .infinity)
            detail
                .toolbar { toolbar }
                .background(Color(nsColor: .windowBackgroundColor))
        }
        /* 사이드바 | 본문 구분선 — 두 판 위에 얹은 AppKit 잡는 자리 (ProductWorkspace PaneDivider 주석 참고).
         * 경계 양쪽으로 5px 씩 잡히고 레이아웃 폭은 잡지 않는다. 끄는 동안 채팅·터미널은 놓을 때 한 번만 다시 배치한다. */
        .paneDivider(width: $sidebarWidth, range: 200...340, fromLeft: true)
        /* ⌘K 커맨드 팔레트 — 모든 객체로 곧장 + 질문은 그 자리에서 답 */
        .overlay(alignment: .top) {
            if showPalette {
                CommandPalette(selection: $selection, close: { showPalette = false })
                    .padding(.top, 72)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if let n = model.notice {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(n.text).font(.callout).lineLimit(2)
                    if let t = n.target {
                        Button("보기") {
                            selection = t
                            model.notice = nil
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                    Button { model.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: n.at) {
                    try? await Task.sleep(for: .seconds(8))
                    if model.notice == n { model.notice = nil }
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: model.notice)
        .background(
            Button("") { showPalette.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0)
        )
        .animation(.snappy(duration: 0.18), value: showPalette)
        .sheet(isPresented: $showNewProduct) {
            NewProductSheet(prefill: $newProductName)
        }
        .onAppear {
            model.loadPortfolio()
            agents.startIfNeeded()
            updates.startPolling()
        }
        .task {
            // 사이드바 '작업 보드' 배지 (데몬이 띄운 작업 터미널 수)
            while !Task.isCancelled {
                await runStore.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: selection) { old, new in history.moved(from: old, to: new) }
        .onReceive(NotificationCenter.default.publisher(for: .xitaNavigate)) { note in
            if let s = note.object as? AppModel.Selection { selection = s }
        }
        /* xita://session deep link (새, 2026-12-07) — 에이전트 대화 창을 열고 그 세션으로.
         * 변경 전 정책: 세션 deep link 처리 경로가 없었다 (URL 은 xita://notify 만 받았다).
         * 변경 후 정책: 본 창이 .xitaOpenDeepLink(.session) 를 받으면 에이전트 대화 창을 열고
         *   .xitaOpenAgentSession 으로 세션 표시를 맡긴다 (XitaApp 본 창 핸들러가 공유 대화 모델을 바꾼다).
         * 변경 이유: 외부 앱이 `xita://session?id=…` 로 세션을 바로 열게 (소유자 2026-12-07).
         * 영향 범위: 본 창 + 에이전트 대화 창 열기. terminal·run 은 WorkspaceStore·RunStore 가 직접 처리한다. */
        .onReceive(NotificationCenter.default.publisher(for: .xitaOpenDeepLink)) { note in
            guard let link = note.object as? TerminalNotifier.DeepLink, case .session(let id) = link else { return }
            openWindow(id: "agent")
            NotificationCenter.default.post(name: .xitaOpenAgentSession, object: id)
        }
        .alert("새 그룹으로 이동", isPresented: Binding(get: { movingProduct != nil }, set: { if !$0 { movingProduct = nil } })) {
            TextField("그룹 이름", text: $newGroupName)
            Button("이동") {
                if let c = movingProduct, !newGroupName.trimmingCharacters(in: .whitespaces).isEmpty {
                    moveProduct(c, to: newGroupName.trimmingCharacters(in: .whitespaces))
                }
                movingProduct = nil
            }
            Button("취소", role: .cancel) { movingProduct = nil }
        } message: { Text("제품을 옮길 새 그룹 이름을 적어 주세요.") }
    }

    // ---- Sidebar -----------------------------------------------------------

    /* 사이드바 구조 (2026-10 화면 재정비)
     * 변경 전 정책: 홈 · 내가 결정할 일(행 전부 나열) · 제품 · 할 일(접힘) · 에이전트 · 메모함(전부 나열) · 설정 섹션이
     *   한 목록에 이어져 길고 복잡했다.
     * 변경 후 정책: 위에 고정 4개(현황·제안·수익·메모함, 각자 개수 배지), 아래 제품 목록(종류 아이콘 + 상태 점,
     *   portfolio 별 묶음, 보관된 것은 접힌 '보관됨'), 맨 아래 설정. 결정할 일·진행 중 작업은 현황 화면이 요약해 보여 준다.
     *   새 제품은 툴바 + 버튼.
     * 변경 이유: 사람은 요약·현황·결과만 보면 되게 — 목록 대신 개수, 상세는 본문에서 (사용자 요청).
     * 영향 범위: 사이드바 표시·선택만. 에이전트 위임 화면은 현황의 '에이전트가 기다림' 행과 ⌘K 로 간다. */
    private var sidebar: some View {
        List(selection: $selection) {
            /* 기본 메뉴 — 아이콘 색 (변경)
             * 변경 전 정책: 기본 메뉴 아이콘은 시스템 기본 단색(옅은 회색)이었다.
             * 변경 후 정책: 항목마다 제 색을 넣는다(현황 파랑·할 일 초록·작업 보드 남색·제안 주황·수익 청록·메모함 노랑·문서 갈색).
             *   개수 배지도 같은 색의 옅은 알약으로 알아본다 (macOS 시스템 설정 사이드바 감각).
             * 변경 이유: 좌측 사이드바 기본 메뉴 아이콘에 색상 넣기 (소유자 2026-11-12).
             * 영향 범위: 사이드바 기본 메뉴 표시만. 선택 동작·배지 개수는 그대로. */
            /* '제안' → '보고함' (변경)
             * 변경 전 정책: '제안'(옛 조언 개수 배지), '현황' 배지는 needsYouCount(내가 결정할 일).
             * 변경 후 정책: '보고함'(배지 = 결정할 것 + 확인할 보고). 내가 결정할 일이 보고함으로 옮겨 가 '현황'은 배지를 달지 않는다.
             * 변경 이유: 보고함 화면 (소유자 2026-11-13).
             * 영향 범위: 사이드바 이름·배지. 선택 값(.advice)은 그대로라 ⌘K·뒤로 기록이 깨지지 않는다. */
            Section {
                navRow("현황", icon: "square.grid.2x2", color: .blue, tag: .home, badge: 0)
                navRow("할 일", icon: "checklist", color: .green, tag: .tasks, badge: openTasks)
                navRow("작업 보드", icon: "rectangle.split.3x1", color: .indigo, tag: .board, badge: runStore.runs.filter(\.running).count)
                navRow("기획", icon: "lightbulb", color: .cyan, tag: .plan(""), badge: 0)
                navRow("보고함", icon: "envelope.open", color: .orange, tag: .advice, badge: model.deskBadge)
                navRow("수익", icon: "chart.bar.xaxis", color: .teal, tag: .revenue, badge: 0)
                navRow("메모함", icon: "tray", color: .yellow, tag: .inbox, badge: openMemos)
                navRow("문서", icon: "doc.text", color: .brown, tag: .docs, badge: 0)
                navRow("활동", icon: "clock.arrow.circlepath", color: .purple, tag: .activity, badge: 0)
                /* 'AI 사용량' 메뉴 (새)
                 * 변경 전 정책: 연결된 모델 제공자의 사용량을 볼 메뉴가 없었다.
                 * 변경 후 정책: '활동' 아래에 'AI 사용량' 을 둔다 (UsageView).
                 * 변경 이유: 사이드바에 'AI 사용량' 메뉴 (소유자 2026-11-26).
                 * 영향 범위: 사이드바 줄 하나와 선택 값(.usage) 뿐. */
                navRow("AI 사용량", icon: "gauge.with.dots.needle.50percent", color: .mint, tag: .usage, badge: 0)
                navRow("검색", icon: "magnifyingglass", color: .pink, tag: .search, badge: 0)
                /* '전역 채팅' 줄 (새)
                 * 변경 전 정책: 제품 전체를 관리하는 대화(폴더 없는 세션 — 워크스페이스에서 일함)는 '에이전트' 메뉴의
                 *   별도 창으로만 열 수 있었다.
                 * 변경 후 정책: 사이드바에 '전역 채팅' 줄을 두고, 누르면 에이전트 대화 창을 연다. 그 창의 세션은
                 *   작업 폴더 없이 열려 데몬이 워크스페이스 루트에서 일하게 한다(워크스페이스 폴더에서 xita 실행과 같다).
                 * 변경 이유: 앱·웹에서 제품 전체를 관리하는 전역 채팅 진입점 (소유자 요청).
                 * 영향 범위: 사이드바 줄 하나와 창 열기뿐. 세션·대화 동작, 다른 메뉴는 그대로. */
                Button { openWindow(id: "agent") } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .foregroundStyle(Color.blue)
                            .frame(width: 20)
                        Text("전역 채팅")
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("제품 전체를 관리하는 대화 — 워크스페이스에서 일하는 에이전트 창을 엽니다")
            }
            agentSection
            productSections
        }
        .listStyle(.sidebar)
        /* 사이드바 배경 — 시스템 재질 대신 단색 (변경)
         * 변경 전 정책: List(.sidebar) 가 반투명 사이드바 재질(vibrancy)을 그렸다. 재질의 오른쪽 끝단이 본문 배경과
         *   만나는 지점이 선처럼 보여, 우리가 그린 구분선과 겹쳐 선이 두 개 있는 것처럼 보였다.
         * 변경 후 정책: 시스템 재질을 끄고(scrollContentBackground hidden) 창 배경색과 같은 단색을 깐다(1차는
         *   underPageBackgroundColor 를 썼다가 너무 어두웠다 — 2026-11-11). 경계는 우리 구분선(1px) 하나뿐이다.
         * 변경 이유: 사이드바 자체에도 선이 있어 보인다 — 패널 divider 와 겹치지 않게 (소유자 2026-11-11).
         * 영향 범위: 본 창 사이드바 배경만. 항목·선택 표시·하단 설정 바는 그대로. */
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            /* 설정 줄 높이 (변경)
             * 변경 전 정책: 설정 줄은 세로 여백 10px 를 가져 채팅 하단 상태 줄보다 컸다 — 나란히 놓면 아래 변이 어긋났다.
             * 변경 후 정책: 높이를 28 로 채팅 상태 줄과 똑같이 맞춘다.
             * 변경 이유: 좌측 사이드바 설정 부분 높이를 채팅 하단 상태바 높이와 맞춤 (소유자 2026-11-12).
             * 영향 범위: 사이드바 맨 아래 설정 줄 높이만. */
            HStack(spacing: 12) {
                Button { selection = .settings } label: {
                    Label("설정", systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .foregroundStyle(selection == .settings ? Color.accentColor : .primary)
                Spacer()
                if model.collecting {
                    ProgressView().controlSize(.small)
                        .help("스토어·수익을 모으는 중")
                }
                /* 새 버전 알림 단추 (새) — 설정 줄 오른쪽 끝
                 * 변경 전 정책: 새 버전이 있어도 설정 화면에 들어가 확인을 누르기 전까지 알 수 없었다.
                 * 변경 후 정책: 새 버전이 있으면(앱이 뜬 뒤 20초·그후 4시간마다 스스로 확인) 이 단추가 뜬다.
                 *   누르면 받아 설치하고 앱을 새 버전으로 다시 띄운다(앱을 바꾸는 업데이트일 때). 없으면 자리를 안 쓴다.
                 * 변경 이유: 새 업데이트가 있으면 설정 오른쪽 끝 알림 단추로 바로 자동 업데이트·재시작 (소유자 2026-11-12).
                 * 영향 범위: 사이드바 설정 줄 표시와 업데이트 실행. 확인 주기·릴리스 규칙은 UpdateCenter 참고. */
                if updates.updating {
                    ProgressView().controlSize(.small)
                        .help("새 버전을 받아 설치하는 중…")
                } else if updates.updatable {
                    Button { updates.runUpdate() } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .overlay(alignment: .topTrailing) {
                                Circle().fill(Color.orange).frame(width: 6, height: 6)
                                    .offset(x: 1.5, y: -0.5)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("새 버전 \(updates.latestLabel ?? "사용 가능") · 누르면 받아서 새 버전으로 다시 시작")
                } else if let err = updates.lastError {
                    /* 실패 알림 (새) — 업데이트가 실패해도 알릨 단추 자리에 바로 보이게 한다 (설정에만 숨어 있으면 "반응 없음"으로 보였다).
                     * 누르면 설정 화면으로 — 자세한 이유가 상태 줄에 있다. */
                    Button { selection = .settings } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.orange)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("업데이트하지 못했습니다 — \(err) · 눌러서 설정에서 자세히")
                }
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .frame(height: 28)
            .background(.bar)
        }
    }

    /* 활동 중 에이전트 섹션 (새) — muxy 식 에이전트 대시보드
     * 변경 전 정책: 사이드바에 활동 중 에이전트가 없었다.
     * 변경 후 정책: 활동 중인 에이전트(세션)를 보여 준다. 점은 데몬이 알려준 실제 실행 상태 — 도는 중이면 초록, 쉬는 중이면 주황.
     *   도는 중인 세션은 대화 시각과 무관하게 남고, 쉬는 세션은 5분 안에 움직인 것만 보인다(옛 데몬은 시각으로 견적).
     *   누르면 그 저장소에 이어진 제품의 채팅으로 곧장 간다(없으면 에이전트 위임 화면). 활동이 끝나면 저절로 사라진다.
     * 변경 이유: 각 채팅 에이전트의 현황을 한번에 볼 수 있는 섹션 (소유자 2026-11-12).
     * 영향 범위: 본 창 사이드바 표시만. 세션 자체는 건드리지 않는다. */
    @ViewBuilder private var agentSection: some View {
        if !agents.active.isEmpty {
            Section {
                ForEach(agents.active) { a in
                    Button { openAgent(a) } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(a.hot ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(a.title).lineLimit(1)
                                // 답을 기다리는 대화는 그 사실을 먼저 보인다 (C8+D2, 웹과 같은 문구)
                                if let wait = a.waitingLabel {
                                    Text("\(wait) · \(a.folder) · \(ago(a.updated))")
                                        .font(.caption2).foregroundStyle(Color.orange).lineLimit(1)
                                } else {
                                    Text("\(a.folder) · \(ago(a.updated))")
                                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(a.folder) 에서 일하는 에이전트 — 누르면 그 제품 채팅으로")
                }
            } header: {
                Text("에이전트 \(agents.active.count)")
                    .padding(.bottom, 4) // 머리 아래 여백 — 제품 묶음 머리와 같은 손길 (2026-11-16)
            }
        }
    }

    private func ago(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }

    private func openAgent(_ a: AgentActivityStore.Active) {
        /* 클릭한 세션을 그대로 연다 (변경, 2026-11-27)
         * 변경 전 정책: 세션 id를 쓰지 않고 cwd로 제품만 매칭해 그 제품 채팅을 열었다 — 캐시된 다른 대화·
         *   대기 중인 제3의 대화가 대신 열리고, 폴더 접두사 오탐으로 엉뚱한 제품으로 가기도 했다.
         * 변경 후 정책: 매칭된 제품 채팅에서 클릭한 세션(a.id)을 reveal한다(보고함 openSession과 같은 패턴).
         *   제품이 없으면 에이전트 대화 창에서 그 세션을 연다.
         * 변경 이유: 사이드바 채팅을 누르면 엉뚱한 대화가 나옴 (소유자 2026-11-27).
         * 영향 범위: 사이드바 활동 세션 클릭 진입만. 제품 매칭 규칙은 그대로(가장 구체적 저장소). */
        if let c = AgentActivityStore.productMatch(cwd: a.cwd, cards: model.portfolioCards) {
            let root = c.repoPath.isEmpty ? nil : (c.repoPath as NSString).expandingTildeInPath
            let chat = WorkspaceStore.shared.chat(product: c.id, root: root)
            WorkspaceStore.shared.modes[c.id] = .chat
            Task { await chat.reveal(a.id) }
            selection = .product(c.id)
        } else {
            NotificationCenter.default.post(name: .xitaOpenAgentSession, object: a.id)
            selection = .agents
        }
    }

    /// 진행 중 + 다음 + 아이디어 (끝났거나 멈춘 것 제외). 에이전트 자기 기록은 사람 큐 숫자에 넣지 않는다 (2026-11-28)
    private var openTasks: Int {
        model.items.filter { $0.type == "changes" && ["BUILD", "REVIEW", "SHIP_READY"].contains($0.status) && !model.isAgentRecord($0) }.count
    }

    /// 열린 메모 수 — 메모함 목록과 같은 기준: 에이전트 메모(origin=agent)·제품 아이디어(현황에서 본다)는 세지 않는다 (2026-12-12, 웹 사이드바와 같다)
    private var openMemos: Int {
        model.workbenchItems.filter {
            $0.kind != "product-idea" && !model.isAgentRecord($0) && !["promoted", "archived", "discarded"].contains($0.status.lowercased())
        }.count
    }

    private func navRow(_ title: String, icon: String, color: Color, tag: AppModel.Selection, badge: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 20)
            Text(title)
            Spacer(minLength: 0)
            if badge > 0 {
                Text("\(badge)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(color.opacity(0.15)))
            }
        }
        .tag(tag)
    }

    /* 제품 목록 접기 (변경)
     * 변경 전 정책: 제품 묶음 머리에는 새 제품 + 단추만 있고 접을 수 없었다(보관됨만 시스템 접기 표시 — 마우스를 대야 보였다).
     * 변경 후 정책: 머리 오른쪽에 접기 단추(∨)를 늘 보이게 두고 눌러 묶음을 접고 편친다. 접힌 머리에는 제품 개수가 붙는다.
     * 변경 이유: 제품 섹션 우측의 접기 버튼을 항상 노출 (소유자 2026-11-12).
     * 영향 범위: 사이드바 제품 목록 표시만. 제품 선택·새 제품 단추는 그대로. */
    /* 시스템 접기 끄기 (변경, 2026-11-15)
     * 변경 전 정책: 제품 묶음 머리에 우리가 그린 접기 단추(∨)와 별개로, 사이드바 목록이 기본으로 붙이는 시스템 접기 화살표가
     *   마우스를 대면 하나 더 떴다. 두 화살표는 접힘 상태도 따로 가졌다.
     * 변경 후 정책: 제품 묶음 섹션(제품·묶음별·보관됨)은 시스템 접기를 끈다(`.collapsible(false)`). 접기는 머리의 우리 단추 하나로만 한다.
     * 변경 이유: 그룹 머리에 마우스를 올리면 접기 단추가 두 개로 보인다는 제보 (소유자 2026-11-15).
     * 영향 범위: 사이드바 제품 묶음 머리의 hover 표시·접기만. 에이전트 섹션·제품 행·+ 단추는 그대로. */
    /* 머리를 Section 헤더가 아닌 보통 줄로 (변경, 2026-11-16)
     * 변경 전 정책: 제품 묶음 머리를 Section 의 header 로 넣고 `.collapsible(false)` 로 시스템 접기를 껐다.
     * 변경 후 정책: 묶음 머리를 Section 안의 보통 목록 줄(첫 줄)로 넣는다. Section 이 머리를 가지지 않으니 시스템이 붙이는
     *   hover 접기 화살표·시스템 접힘 상태가 원천적으로 생기지 않는다. 접기는 그 줄의 우리 단추 하나뿐이다.
     * 변경 이유: macOS 27(베타 앱 확인 환경)이 `.collapsible(false)` 를 무시하고 머리 hover 시 시스템 화살표를 여전히 하나 더
     *   그린다 — beta.22 확인 제보 "접기 버튼 hover 시 중복" (소유자 2026-11-16). OS 동작과 무관하게 구조로 끝낸다.
     * 영향 범위: 사이드바 제품·묶음별·보관됨 머리의 생김새(헤더 글꼴을 우리가 직접 입힌다)·hover·접기. 에이전트 섹션은
     *   시스템 머리 그대로(단추가 없어 중복이 아님). 제품 행·+ 단추는 그대로. */
    @ViewBuilder private var productSections: some View {
        let groups = PortfolioLogic.groups(model.portfolioCards)
        let live = groups.filter { $0.name != PortfolioLogic.archivedGroup }
        let archived = groups.first { $0.name == PortfolioLogic.archivedGroup }?.cards ?? []
        if live.count <= 1 {
            Section {
                productHeader("제품", count: live.first?.cards.count ?? 0, add: true, expanded: $productsExpanded)
                if productsExpanded {
                    ForEach(live.first?.cards ?? []) { c in productRow(c) }
                }
            }
        } else {
            ForEach(live, id: \.name) { g in
                Section {
                    productHeader(g.name, count: g.cards.count, add: g.name == live.first?.name,
                                  expanded: Binding(
                                    get: { groupExpanded[g.name] ?? true },
                                    set: { groupExpanded[g.name] = $0 }
                                  ))
                    if groupExpanded[g.name] ?? true {
                        ForEach(g.cards) { c in productRow(c) }
                    }
                }
            }
        }
        if !archived.isEmpty {
            Section {
                productHeader("보관됨", count: archived.count, add: false, expanded: $archivedExpanded)
                if archivedExpanded {
                    ForEach(archived) { c in productRow(c) }
                }
            }
        }
    }

    @State private var productsExpanded = true
    @State private var groupExpanded: [String: Bool] = [:]
    @State private var movingProduct: PortfolioCard?
    @State private var newGroupName = ""

    /* 제품 목록 머리 + 단추 (새) — 접기 단추는 늘 보인다
     * 변경 전 정책: 머리에 새 제품 + 단추만 있었다.
     * 변경 후 정책: 머리 오른쪽에 접기 단추(∨/∧)를 항상 보이게 둔다. 묶음이 여럿이면 첫 묶음 머리에 + 단추.
     * 변경 이유: 새 제품은 목록에서 바로 추가 + 접기 단추 항상 노출 (소유자 2026-11-04 · 2026-11-12).
     * 영향 범위: 사이드바 표시만. 만드는 과정(NewProductSheet)은 그대로. */
    /* 머리가 보통 줄이 된 뒤 글꼴 직접 (변경, 2026-11-16)
     * 변경 전 정책: 머리가 Section header 였을 때는 목록이 헤더 글꼴(작고 semibold · 보조색)을 자동으로 입혔다.
     * 변경 후 정책: 머리가 보통 목록 줄이므로 제목에 같은 글꼴을 직접 넣는다(caption2 semibold · 보조색).
     * 변경 이유: 헤더 슬롯을 없앤 대가 — 생김새는 그대로 유지 (2026-11-16 구조 변경 참고).
     * 영향 범위: 제품·묶음별·보관됨 머리 제목 표시만. */
    /* 머리 아래 여백 (변경, 2026-11-16)
     * 변경 전 정책: 머리가 보통 목록 줄이라 아래 제품 행과 기본 행 간격만 떨어져 목록이 타이틀에 붙어 보였다.
     * 변경 후 정책: 머리 줄 내용에 아래 여백 4pt 를 넣어 다음 행과 살짝 벌어지게 한다(웹 .nav-label 6→10px 와 같은 손길).
     * 변경 이유: 목록이 섹션 타이틀에 너무 붙어 있다 (소유자 2026-11-16).
     * 영향 범위: 사이드바 섹션 머리(제품·묶음별·보관됨·에이전트) 아래 여백만. 행 내용·선택·접기는 그대로. */
    private func productHeader(_ title: String, count: Int, add: Bool, expanded: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if !expanded.wrappedValue {
                Text("\(count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            if add {
                Button { showNewProduct = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("새 제품")
            }
            Button {
                withAnimation(.snappy(duration: 0.18)) { expanded.wrappedValue.toggle() }
            } label: {
                Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded.wrappedValue ? "접기" : "펼치기")
        }
        .padding(.bottom, 4)
    }

    private func productRow(_ c: PortfolioCard) -> some View {
        let m = model.metrics(c.id)
        let attention = ProductAttention.of(m)
        return HStack(spacing: 8) {
            Image(systemName: XUI.productTypeIcon(m))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(c.name).lineLimit(1)
            Spacer(minLength: 4)
            if let attention {
                Circle().fill(attention.color).frame(width: 7, height: 7)
                    .help(attention.label)
            }
        }
        .tag(AppModel.Selection.product(c.id))
        /* 제품을 다른 그룹(포트폴리오)으로 자유롭게 이동 — 우클릭 메뉴 (소유자 2026-11-27) */
        .contextMenu {
            Menu("그룹 이동") {
                ForEach(moveTargets(for: c), id: \.self) { g in
                    Button(g) { moveProduct(c, to: g) }
                }
                Divider()
                Button("새 그룹…") { newGroupName = ""; movingProduct = c }
            }
        }
    }

    /* 이동 대상 그룹: 기존 그룹 + 기타(현재 그룹 제외) */
    private func moveTargets(for c: PortfolioCard) -> [String] {
        var names = PortfolioLogic.groups(model.portfolioCards).map(\.name)
        if !names.contains(PortfolioLogic.otherGroup) { names.append(PortfolioLogic.otherGroup) }
        return names.filter { $0 != PortfolioLogic.archivedGroup && $0 != c.portfolio }
    }

    private func moveProduct(_ c: PortfolioCard, to group: String) {
        let value = group == PortfolioLogic.otherGroup ? "" : group
        do { try model.updateProduct(id: c.id, fields: [AppModel.KV("portfolio", value)]); try model.refresh() }
        catch { model.lastError = "그룹 이동 실패: \(error.localizedDescription)" }
    }

    // ---- Toolbar -----------------------------------------------------------

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        /* 뒤로·앞으로 — 지나온 화면을 오간다 (⌘[ · ⌘]) */
        ToolbarItemGroup(placement: .navigation) {
            Button { selection = history.back(from: selection) ?? selection } label: {
                Label("뒤로", systemImage: "chevron.left")
            }
            .disabled(!history.canGoBack)
            .keyboardShortcut("[", modifiers: .command)
            .help("뒤로 (⌘[)")
            Button { selection = history.forward(from: selection) ?? selection } label: {
                Label("앞으로", systemImage: "chevron.right")
            }
            .disabled(!history.canGoForward)
            .keyboardShortcut("]", modifiers: .command)
            .help("앞으로 (⌘])")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { showPalette = true } label: {
                Label("찾기", systemImage: "magnifyingglass")
            }
            .help("찾기·질문 (⌘K)")
            Button { model.collectNow() } label: {
                Label("지금 수집", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.collecting)
            .help("스토어 버전·수익·크래시·리뷰를 지금 모읍니다")
            Button { openWeb() } label: {
                Label("웹에서 열기", systemImage: "safari")
            }
            .help("같은 화면을 브라우저에서 엽니다")
            Button { showNewProduct = true } label: {
                Label("새 제품", systemImage: "plus")
            }
            .help("새 제품")
        }
    }

    /// 설정에서 xita 웹을 꺼 두었으면 열지 않고 알린다
    private func openWeb() {
        Task {
            let bridge = XitaBridge()
            let on = await Task.detached { (try? bridge.webEnabled()) ?? true }.value
            guard on else {
                model.notice = AppModel.Notice(text: "xita 웹이 꺼져 있습니다 — 설정 › xita 웹에서 켜세요", target: .settings)
                return
            }
            guard let url = XitaBridge.webConsoleURL(), NSWorkspace.shared.open(url) else {
                model.lastError = "xita 웹을 열지 못했습니다"
                return
            }
        }
    }

    // ---- Detail ------------------------------------------------------------

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case let .product(id)?:
            if let p = model.item("products", id) {
                ProductDetailView(product: p, selection: $selection).id(id)
            } else {
                /* 아직 목록에 없는 제품 (기획 확정 직후·에이전트 생성 중) — '삭제됨' 대신 불러오는 중.
                 * 변경 전 정책: 목록에 없으면 바로 '삭제됨'을 보였다.
                 * 변경 후 정책: 없으면 목록을 다시 읽고 '불러오는 중'을 보인다(생성 중 경쟁 완화).
                 * 변경 이유: 기획에서 만든 제품 링크를 누르면 삭제됨/항목 없음이 뜸 (소유자 2026-11-27).
                 * 영향 범위: 제품 상세 빈 상태만. */
                ProductLoadingPlaceholder().task { await model.reloadItems() }
            }
        case let .change(id)?:
            if let c = model.item("changes", id) {
                ChangeDetailView(change: c).id(id)
            } else {
                DeletedPlaceholder()
            }
        case let .workbench(id)?:
            if let w = model.item("workbench", id) {
                WorkbenchDetailView(item: w).id(id)
            } else {
                DeletedPlaceholder()
            }
        case .tasks?:
            TasksView(selection: $selection)
        case .board?:
            WorkBoardView(selection: $selection)
        case .advice?:
            DeskView(selection: $selection)
        case .revenue?:
            RevenueView(selection: $selection)
        case .inbox?:
            InboxView(selection: $selection)
        case .docs?:
            DocsView()
        case let .doc(id)?:
            DocsView(initial: id).id(id)
        case .activity?:
            ActivityView()
        case .usage?:
            UsageView(selection: $selection)
        case .search?:
            SearchView(selection: $selection)
        case .plan("")?:
            PlanningListView(selection: $selection)
        case let .plan(id)?:
            PlanningDetailView(id: id, selection: $selection).id(id)
        case .agents?:
            AgentsDashboardView()
        case .settings?:
            SettingsView()
        case .home?, nil:
            HomeView(selection: $selection)
        }
    }
}

/* 화면 이동 기록 (뒤로·앞으로)
 * 변경 전 정책: 다른 화면으로 가면 돌아갈 길이 사이드바뿐이었다.
 * 변경 후 정책: 화면을 옮길 때마다 지나온 화면을 쌓고, 툴바 뒤로·앞으로(⌘[ · ⌘])로 오간다. 새로 이동하면 앞으로 기록은 지운다
 *   (브라우저와 같다). 최대 100개.
 * 변경 이유: 메뉴를 오가며 보다가 이전 화면으로 쉽게 돌아가게 (사용자 요청).
 * 영향 범위: 본 창 선택 상태만. */
struct NavHistory {
    private(set) var backStack: [AppModel.Selection] = []
    private(set) var forwardStack: [AppModel.Selection] = []
    /// 뒤로·앞으로로 옮긴 직후의 선택 변화는 기록하지 않는다
    private var jumping: AppModel.Selection?

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    mutating func moved(from old: AppModel.Selection?, to new: AppModel.Selection?) {
        if let j = jumping, j == new {
            jumping = nil
            return
        }
        guard let old, old != new else { return }
        backStack.append(old)
        if backStack.count > 100 { backStack.removeFirst() }
        forwardStack.removeAll()
    }

    mutating func back(from current: AppModel.Selection?) -> AppModel.Selection? {
        guard let target = backStack.popLast() else { return nil }
        if let current { forwardStack.append(current) }
        jumping = target
        return target
    }

    mutating func forward(from current: AppModel.Selection?) -> AppModel.Selection? {
        guard let target = forwardStack.popLast() else { return nil }
        if let current { backStack.append(current) }
        jumping = target
        return target
    }
}

extension Notification.Name {
    /// 화면 어디서든 본 창 선택을 바꾼다 (object: AppModel.Selection)
    static let xitaNavigate = Notification.Name("xita.navigate")
    /// xita:// deep link (새, 2026-12-07): URL 핸들러가 보낸다 (object: TerminalNotifier.DeepLink).
    /// 본 창이 세션 deep link 만 받아 에이전트 대화 창을 열고 세션을 보여 준다 (나머지는 핸들러가 각자 처리).
    static let xitaOpenDeepLink = Notification.Name("xita.openDeepLink")
}

/// 제품 목록·카드에 찍는 '봐야 할 것' 표시 하나 (가장 급한 것)
struct ProductAttention {
    let label: String
    let color: Color

    static func of(_ m: ProductMetrics?) -> ProductAttention? {
        guard let m else { return nil }
        if let c = m.vitals?.crashRate, c >= 0.01 { return .init(label: "크래시율 \(XUI.percent(c))", color: .red) }
        if let a = m.vitals?.anrRate, a >= 0.0047 { return .init(label: "ANR \(XUI.percent(a))", color: .red) }
        if let u = m.unreleased, u.pending {
            return .init(label: "미배포 변경이 있습니다", color: .orange)
        }
        if m.work?.inProgress ?? 0 > 0 { return .init(label: "진행 중인 작업이 있습니다", color: .blue) }
        return nil
    }
}

private struct DeletedPlaceholder: View {
    var body: some View {
        ContentUnavailableView("삭제됨", systemImage: "tray", description: Text("선택한 항목이 더 이상 없습니다."))
    }
}

/* 기획 확정 직후·에이전트 생성 중처럼 제품이 아직 목록에 없을 때 — 삭제됨 대신 불러오는 중 */
private struct ProductLoadingPlaceholder: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("제품을 불러오는 중…").font(.callout).foregroundStyle(.secondary)
            Text("방금 만든 제품이라면 잠시 후 나타납니다.").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 마일스톤 이동 공용 — 실패를 조용히 묻지 않고 안내한다
@MainActor
func trySetMilestone(_ model: AppModel, _ changeId: String, _ milestoneId: String?) {
    do { try model.setMilestone(changeId: changeId, milestoneId: milestoneId) }
    catch { model.lastError = "옮기지 못했습니다 — \(error)" }
}

/// 대기 중(나를 기다림/결과 확인/실패)이 맨 위 — 사람이 볼 순서
func dispatchBoardOrder(_ ds: [AppModel.Item]) -> [AppModel.Item] {
    let rank: [String: Int] = ["AWAITING_INPUT": 0, "RESULT_READY": 1, "FAILED": 2]
    return ds.sorted { (rank[$0.status.uppercased()] ?? 3, $0.id) < (rank[$1.status.uppercased()] ?? 3, $1.id) }
}
