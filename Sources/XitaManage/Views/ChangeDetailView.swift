import SwiftUI
import AppKit
import XitaCoreBridge

/// XITA macOS — ChangeDetailView (ContentView 분해, 2026-09 구조 리팩토링)
/// 동작 변경 없음: 상위 선언 단위 이동만. 원본 이력은 git log ContentView.swift.


// ---- Change detail -----------------------------------------------------------

struct ChangeDetailView: View {
    @EnvironmentObject private var model: AppModel
    let change: AppModel.Item
    @State private var title = ""
    @State private var intent = ""
    @State private var goal = ""
    @State private var context = ""
    @State private var scope = ""
    @State private var acceptance = ""
    @State private var priority = "normal"
    @State private var transitions: [String] = []
    @State private var handoffMarkdown = ""
    @State private var agents: [String] = []
    @State private var confirmDelete = false
    @State private var loaded = false

    @State private var showDispatch = false

    /* 할 일 화면 — 2026-10 화면 재정비
     * 변경 전 정책: 제목줄 · 상태 전이 메뉴 · 세부 내용 폼(라벨 140pt + 한 줄 입력 6개) · 제안 · 리뷰 패키지 ·
     *   위임 폼 · Agent Handoff 가 같은 무게로 세로 나열. 영어 라벨(Review Packages·Destination·Instruction) 노출.
     * 변경 후 정책: 큰 제목 + 제품·상태 한 줄, 오른쪽에 '다음 단계' 메뉴(갈 수 있는 상태만). 그 아래
     *   결과(에이전트가 낸 리뷰 결과·승인) → 결정 대기 제안 → 요구사항(왜·목표·범위·완료 기준, 여러 줄 입력, 저장) →
     *   에이전트에게 맡기기(접힘: 위임 문서·전달). 문구는 한국어.
     * 변경 이유: 사람은 결과를 보고 결정하고, 요구사항은 쉽게 고친다 (사용자 요청).
     * 영향 범위: 표시·배치만. 저장 필드·op 는 그대로. */
    var body: some View {
        XPage(title: change.name, subtitle: subtitle) {
            Menu {
                ForEach(transitions, id: \.self) { t in
                    Button(XUI.termStatus(t)) {
                        do { try model.setStage(itemId: change.id, targetType: "changes", status: t) }
                        catch { model.lastError = "옮기지 못했습니다 — \(error)" }
                    }
                }
                if transitions.isEmpty { Text("더 갈 단계가 없습니다") }
            } label: {
                Label("다음 단계", systemImage: "arrow.right.circle")
            }
            .fixedSize()
            Menu {
                Button("할 일 삭제…", role: .destructive) { confirmDelete = true }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
        } content: {
            if let err = model.lastError { ErrorBanner(text: err) }
            conflictBanner
            if !model.reviews(for: change.id).isEmpty { reviewsCard }
            if !model.proposals(for: change.id).isEmpty { proposalsCard }

            XSection(title: "요구사항", count: nil) {
                Button("본문 편집") { bodyEditor() }.buttonStyle(.link)
            } content: {
                XCard {
                    VStack(alignment: .leading, spacing: 14) {
                        field("제목", $title)
                        field("왜 만드나", $intent, lines: 2)
                        field("끝나면 무엇이 달라지나", $goal, lines: 2)
                        field("배경", $context, lines: 3)
                        field("범위", $scope, lines: 3)
                        field("완료 기준", $acceptance, lines: 3)
                        HStack {
                            Picker("중요도", selection: $priority) {
                                Text("나중").tag("low")
                                Text("보통").tag("normal")
                                Text("높음").tag("high")
                                Text("최우선").tag("critical")
                            }
                            .pickerStyle(.segmented).frame(maxWidth: 360)
                            Spacer()
                            Button("저장") { save() }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut("s", modifiers: .command)
                        }
                    }
                }
            }

            DisclosureGroup(isExpanded: $showDispatch) {
                VStack(alignment: .leading, spacing: XUI.gap) {
                    buildThisCard
                    XCard("위임 문서") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button("위임 문서 만들기") { generate() }
                                Button("클립보드에 복사") {
                                    let pb = NSPasteboard.general
                                    pb.clearContents()
                                    pb.setString(handoffMarkdown, forType: .string)
                                }.disabled(handoffMarkdown.isEmpty)
                                Spacer()
                                if !agents.isEmpty {
                                    Text("이 맥의 에이전트:").font(.caption).foregroundStyle(.secondary)
                                    ForEach(agents, id: \.self) { a in XPill(a, color: .blue) }
                                }
                            }
                            if !handoffMarkdown.isEmpty {
                                ScrollView {
                                    Text(handoffMarkdown)
                                        .font(.system(.callout, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 260)
                            }
                        }
                    }
                }
                .padding(.top, 8)
            } label: {
                Text("에이전트에게 맡기기").font(.title3.weight(.semibold))
            }
        }
        .confirmationDialog("할 일 '\(change.name)'을(를) 삭제할까요?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("삭제", role: .destructive) {
                do { try model.deleteChange(id: change.id) }
                catch { model.lastError = "삭제하지 못했습니다 — \(error)" }
            }
        }
        .onAppear(perform: load)
        .onChange(of: change.status) { _, _ in reloadTransitions() }
        .onChange(of: change.revision) { _, _ in load() }
    }

    private var subtitle: String {
        let pn = model.item("products", change.product)?.name ?? change.product
        return [pn, XUI.termStatus(change.status)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private var conflictBanner: some View {
        let related = model.conflicts.filter { $0.targetId == change.id }
        if !related.isEmpty {
            XCard("확인 필요 — 동기화 충돌") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(related) { c in
                        Text("두 곳에서 동시에 바뀌었습니다 — 내 기준 \(c.baseRevision) vs 현재 \(c.canonicalRevision)")
                            .font(.caption)
                    }
                    HStack {
                        Button("Mac 버전 유지") {
                            do { try model.resolveConflictKeepCanonical(targetId: change.id) }
                            catch { model.lastError = "충돌을 정리하지 못했습니다 — \(error)" }
                        }
                        Menu("내 상태 반영…") {
                            ForEach(["PLAN", "BUILD", "REVIEW", "SHIPPED"], id: \.self) { s in
                                Button(XUI.termStatus(s)) {
                                    if let c = related.first {
                                        do { try model.resolveConflictApplyMine(conflict: c, status: s) }
                                        catch { model.lastError = "충돌을 정리하지 못했습니다 — \(error)" }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @State private var destPath = "~/Desktop"
    @State private var instruction = ""
    @State private var branch = ""
    @State private var dispatchedFile: String?
    @State private var choosing = false
    @State private var destGit: XitaBridge.GitInfo?

    private func decide(_ id: String, _ status: String) {
        do { try model.resolveProposal(id: id, status: status) }
        catch { model.lastError = "제안을 처리하지 못했습니다 — \(error)" }
    }

    private var proposalsCard: some View {
        let mine = model.proposals(for: change.id)
        let pending = mine.filter { $0.status == "pending" }
        let decided = mine.filter { $0.status != "pending" }.sorted { $0.revision > $1.revision }
        return XCard("제안 — 결정 대기 (\(pending.count))") {
            VStack(alignment: .leading, spacing: 6) {
                if pending.isEmpty {
                    Text("대기 중인 제안 없음").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(decided.prefix(3)) { pr in
                    HStack {
                        Image(systemName: pr.status == "approved" ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(pr.status == "approved" ? Color.green : Color.secondary)
                        Text(pr.name).font(.caption).strikethrough(pr.status == "rejected")
                        Spacer()
                        Text(XUI.termStatus(pr.status)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                ForEach(pending) { pr in
                    if let doc = model.doc(type: "proposal", id: pr.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(doc.fields["name"] ?? pr.name).font(.headline)
                                Text(XUI.termKind(doc.fields["kind"] ?? "DIRECTION")).font(.caption2)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(.orange.opacity(0.18), in: Capsule())
                                Spacer()
                                Text(doc.fields["severity"] ?? "").font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(doc.fields["proposal"] ?? "").font(.callout)
                            if let r = doc.fields["reason"], !r.isEmpty {
                                Text("사유: \(r)").font(.caption).foregroundStyle(.secondary)
                            }
                            HStack(spacing: 8) {
                                Button("승인") { decide(pr.id, "approved") }
                                    .buttonStyle(.borderedProminent).controlSize(.small)
                                Button("수정 지시") { decide(pr.id, "modified") }
                                    .controlSize(.small)
                                Button("거절") { decide(pr.id, "rejected") }
                                    .buttonStyle(.borderless).tint(.red).controlSize(.small)
                            }
                        }
                        .padding(12)
                        .xCardSurface(radius: 10)
                    }
                }
            }
        }
    }

    /* 목록 필드 읽기 (변경, 2026-11-19, D4)
     * 변경 전 정책: JSON 배열 텍스트를 곧바로 파싱했다. 옛 데몬은 YAML 따옴표를 벗기지 않아 값이
     *   '["a","b"]' 처럼 따옴표째 와서 파싱이 실패하고 목록이 빈 채로 보였다.
     * 변경 후 정책: 제품 스토어 트랙을 읽는 방식(Portfolio.parseStoreTracks)과 같이 겹따옴표·홑따옴표를
     *   먼저 벗기고 파싱한다. 데몬이 벗겨 주는 지금도 옛 데몬과의 호환으로 남겨 둔다.
     * 변경 이유: C7 이 남긴 검증·변경 파일 목록이 화면에 실제로 보여야 한다 (분석 D4).
     * 영향 범위: 이 화면의 목록 표시만. 따옴표가 없는 값은 전과 같이 읽힌다. */
    private func stringList(_ raw: String?) -> [String] {
        ReviewFields.stringList(raw)
    }

    private var reviewsCard: some View {
        let revs = model.reviews(for: change.id)
        return XCard("에이전트 결과 (\(revs.count))") {
            VStack(alignment: .leading, spacing: 6) {
                if revs.isEmpty {
                    Text("에이전트가 낸 결과가 아직 없습니다").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(revs) { r in
                    if let doc = model.doc(type: "review", id: r.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(doc.fields["name"] ?? r.name).font(.headline)
                                Spacer()
                                Text(doc.fields["assessment"] ?? "").font(.caption2).foregroundStyle(.secondary)
                                Text(XUI.termStatus(r.status)).font(.caption2.monospaced())
                            }
                            let delivered = stringList(doc.fields["delivered"])
                            let notDelivered = stringList(doc.fields["not_delivered"])
                            if !delivered.isEmpty {
                                Text("해낸 것").font(.caption.bold()).foregroundStyle(.green)
                                ForEach(delivered, id: \.self) { Text("  ✓ \($0)").font(.caption) }
                            }
                            if !notDelivered.isEmpty {
                                Text("못 한 것").font(.caption.bold()).foregroundStyle(.orange)
                                ForEach(notDelivered, id: \.self) { Text("  ○ \($0)").font(.caption) }
                            }
                            let tests = stringList(doc.fields["tests"])
                            if !tests.isEmpty {
                                Text("확인: \(tests.joined(separator: " · "))").font(.caption2).foregroundStyle(.secondary)
                            }
                            /* diff 보기 제거 (변경, 2026-11-20)
                             * 변경 전 정책: 변경 합계·바뀐 파일 목록·기준→현재 커밋·diff 본문을 보여 줬다(D4).
                             * 변경 후 정책: diff 보기를 뺀다. 결과 요약(해낸 것·못 한 것·검증)과 승인/재작업만 남긴다.
                             * 변경 이유: 앱·웹은 제품 관리 전용 — CLI 실행 결과(diff)는 앱에서 볼 필요 없다 (사용자 2026-11-20).
                             * 영향 범위: 이 카드의 표시만. 승인·재작업 동작은 그대로다. */
                            if r.status == "ready_for_review" {
                                HStack {
                                    Button("승인하고 기능에 반영") {
                                        do { try model.approveChange(id: change.id) }
                                        catch { model.lastError = "승인 조건이 안 됩니다 — 검토 중인 할 일만 승인할 수 있습니다" }
                                    }
                                        .buttonStyle(.borderedProminent).controlSize(.small)
                                    Button("재작업 요청") {
                                        do { try model.requestChangesOn(id: change.id) }
                                        catch { model.lastError = "요청을 기록하지 못했습니다 — \(error)" }
                                    }
                                        .controlSize(.small)
                                }
                            }
                        }
                        .padding(12)
                        .xCardSurface(radius: 10)
                    }
                }
            }
        }
    }

    private var buildThisCard: some View {
        XCard("저장소로 보내기") {
            VStack(spacing: 6) {
                HStack {
                    Text("보낼 폴더").font(.caption).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                    TextField("~/Desktop", text: $destPath).textFieldStyle(.roundedBorder)
                        .onChange(of: destPath) { _, v in destGit = model.gitInfo(dir: v) }
                    Button("...") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let u = panel.url {
                            destPath = u.path
                            destGit = model.gitInfo(dir: u.path)
                        }
                    }
                }
                if let g = destGit, g.isRepo {
                    HStack(spacing: 10) {
                        Label(g.branch ?? "detached", systemImage: "arrow.triangle.branch").font(.caption2)
                        if let r = g.remote { Text(r).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1) }
                        if let h = g.head { Text(String(h.prefix(8))).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                    }
                    .foregroundStyle(.green)
                }
                HStack {
                    Text("새 브랜치").font(.caption).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                    TextField("(선택) feat/…", text: $branch).textFieldStyle(.roundedBorder)
                }
                HStack(alignment: .top) {
                    Text("지시").font(.caption).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                    TextField("에이전트에게 줄 지시", text: $instruction).textFieldStyle(.roundedBorder)
                }
                Text("문서만 보내기: 위임 문서를 폴더에 둡니다. 보내고 에이전트 시작: 거기에 더해 모델·effort 를 고르면 xita 가 설정의 실행 명령(기본 xita)으로 이 할 일을 맡기고, 제품 화면 '만드는 중'에서 터미널을 보여 줍니다.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("문서만 보내기") { dispatch(start: false) }
                    Button("보내고 에이전트 시작") { choosing = true }
                        .sheet(isPresented: $choosing) {
                            StartWorkSheet(change: change, start: { choice, _ in
                                dispatch(start: true, choice: choice)
                            }, showInstruction: false)
                        }
                        .buttonStyle(.borderedProminent)
                    if let f = dispatchedFile {
                        Text("→ \(f)").font(.caption2.monospaced()).foregroundStyle(.green).lineLimit(1)
                    }
                }
            }
        }
    }

    private func dispatch(start: Bool, choice: AppModel.RunChoice = AppModel.RunChoice()) {
        do {
            let file = try model.dispatchChange(
                change: change, destPath: destPath, instruction: instruction,
                branch: branch.isEmpty ? nil : branch, startAgent: start, choice: choice
            )
            dispatchedFile = file
            model.lastError = nil
        } catch {
            /* 실행이 겹쳐 막힌 것은 경로 문제가 아니다 (변경, 2026-11-19, C6)
             * 변경 전 정책: 어떤 실패든 "경로와 쓰기 권한을 확인하세요" 로 안내했다. 데몬이 같은 폴더의
             *   중복 실행을 409 로 막으면 엉뚱한 안내가 나갔다.
             * 변경 후 정책: 실행 제한 안내면 그 이유와 다음 행동을 보여 준다(웹과 같은 말). 그 밖은 지금처럼.
             * 변경 이유: 같은 폴더에서 작업이 겹쳐 막힌 경우를 정확히 알린다 (분석 C6).
             * 영향 범위: 이 화면의 오류 문구만. */
            model.lastError = AppModel.runLimitNote(error) ?? "위임 실패: \(error) — 경로와 쓰기 권한을 확인하세요"
        }
    }

    private func load() {
        transitions = model.validTransitions(from: change.status)
        agents = model.availableAgents()
        if !loaded { destPath = model.defaultDestination(for: change) }
        destGit = model.gitInfo(dir: destPath)
        guard !loaded else { return }
        loaded = true
        guard let doc = model.doc(type: "change", id: change.id) else { return }
        title = doc.fields["name"] ?? change.name
        intent = doc.fields["intent"] ?? ""
        goal = doc.fields["goal"] ?? ""
        context = doc.fields["context"] ?? ""
        scope = doc.fields["scope"] ?? ""
        acceptance = doc.fields["acceptance"] ?? ""
        priority = doc.fields["priority"] ?? "normal"
    }

    private func reloadTransitions() {
        transitions = model.validTransitions(from: change.status)
    }

    private func field(_ label: String, _ text: Binding<String>, lines: Int = 1) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            TextField(label, text: text, axis: .vertical)
                .lineLimit(1...max(lines, 1) + 3)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func save() {
        do { try saveInner() } catch { model.lastError = "저장하지 못했습니다 — \(error)" }
    }
    private func saveInner() throws {
        try model.updateChange(id: change.id, fields: [
            .init("name", title), .init("intent", intent), .init("goal", goal),
            .init("context", context), .init("scope", scope),
            .init("acceptance", acceptance), .init("priority", priority),
        ])
    }

    private func bodyEditor() {
        let doc = model.doc(type: "change", id: change.id)
        let alert = NSAlert()
        alert.messageText = "할 일 본문 (markdown 서술)"
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let tv = NSTextView(frame: scroll.bounds)
        tv.isRichText = false
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.string = doc?.body ?? ""
        tv.isAutomaticQuoteSubstitutionEnabled = false
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        if alert.runModal() == .alertFirstButtonReturn {
            do { try model.saveBody(type: "change", id: change.id, body: tv.string) }
            catch { model.lastError = "본문을 저장하지 못했습니다 — \(error)" }
        }
    }

    private func generate() {
        guard !change.product.isEmpty else {
            model.lastError = "제품 연결이 없습니다 — 제품 정보에서 할 일을 만드세요"
            return
        }
        do {
            handoffMarkdown = try model.handoff(product: change.product, change: change.id)
        } catch {
            model.lastError = "\(error)"
        }
    }
}

/// review 문서의 목록 필드(delivered·not_delivered·tests)를 읽는 헬퍼.
/// diff 본문 보기는 뺐다(플래너 인박스, 2026-11-20) — 할 일 상세에는 결과 요약·승인/재작업만 남긴다.
enum ReviewFields {
    /// 목록 필드를 읽는다. 지금 데몬은 YAML 따옴표를 벗겨 주지만(yaml-2), 앱과 데몬은 따로 업데이트되므로
    /// 옛 데몬이 보내는 '["a","b"]' 도 읽게 남겨 둔다 — 제품 스토어 트랙(Portfolio.parseStoreTracks)과 같은 방식.
    static func stringList(_ raw: String?) -> [String] {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return [] }
        if s.count >= 2, let f = s.first, let l = s.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
            s = String(s.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        }
        guard let data = s.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return arr
    }
}
