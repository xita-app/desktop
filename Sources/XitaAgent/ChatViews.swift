import SwiftUI
import UniformTypeIdentifiers

/// 에이전트 대화 화면 (환경에 `ChatSession` 이 있어야 한다). 머리줄에 대화 고르기, 입력창 아래에 권한 모드·모델·추론 강도.
public struct ChatView: View {
    @EnvironmentObject var model: ChatSession
    @State private var input = ""
    /// 입력창이 한 줄보다 높은가 (자동 줄바꿈 포함) — 단추 세로 정렬에 쓴다
    @State private var inputTall = false
    /// ↑↓ 로 이전 메시지를 보는 상태 (보내면 처음으로)
    @State private var recall = InputRecall()
    /// 긴 붙여넣기 토큰과 원문 (보내면 비운다) · 다음 토큰 번호
    @State private var pastes: [ChatRules.Pasted] = []
    @State private var pasteSeq = 0
    /// 자동완성 목록에서 고른 줄 · Esc 로 닫은 때의 입력 (입력이 바뀌면 다시 연다)
    @State private var completionPick = 0
    @State private var completionClosedFor: String?
    /// @ 경로 후보용 폴더 목록 (잠깐 기억)
    @State private var dirCache = DirListCache()
    /// 빈 대화에 보일 안내
    private let placeholder: String
    /// 머리줄 아래에 앱이 끼운 막대 (보고함 제안 막대 — ChatTopBar 주석 참고)
    @Environment(\.chatTopBar) private var topBar

    public init(placeholder: String = "무엇을 할까요? 자연어로 말하거나 / 로 명령을 씁니다.") {
        self.placeholder = placeholder
    }

    public var body: some View {
        VStack(spacing: 0) {
            // 머리줄 아래 선은 높이 안쪽 바닥에 겹쳐 그린다 — 오른쪽 패널 탭 줄과 같은 방식이라 두 머리줄 높이·선 위치가 같다
            ChatHeader()
                .overlay(alignment: .bottom) { Divider() }
            if let topBar { topBar.make(model) }
            // 대화 내역은 따로 둔 뷰 — 입력창 글자(input)에 묶이지 않아 글자를 칠 때 내역이 다시 그려지지 않는다
            ChatLog(placeholder: placeholder)
                /* 연결 끊김 표시 (새, 2026-11-14): 데몬 연결이 끊긴 동안 채팅 위에 작은 표시. 누름을 막지 않고,
                 *   다시 붙으면 사라진다. 그동안 보내기는 막고 입력 글은 그대로 둔다(canSend·submit). */
                /* 다시 맞추는 중 표시 (새, 2026-12-05): 끊긴 턴을 이어 받거나 놓친 이벤트가 있어 대화를 다시 맞추는 동안(resyncing)
                 *   같은 자리에 옅은 표시. 연결 끊김 표시가 우선이다. */
                .overlay(alignment: .top) {
                    if model.disconnected {
                        ConnectionBanner()
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    } else if model.resyncing {
                        ConnectionBanner(text: "대화를 다시 맞추는 중…")
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: model.disconnected)
                .animation(.easeOut(duration: 0.15), value: model.resyncing)
            Divider()
            if !model.ownerPending.isEmpty || !model.ownerRunning.isEmpty {
                OwnerBar()
            }
            if !model.attachments.isEmpty {
                AttachmentStrip()
            }
            if !model.queued.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if model.queueHeld {
                        /* 멈춘 대기열 (새, 2026-12-21) — 앞 턴이 취소·오류로 끝나 데몬이 멈춰 둔 상태: 계속·비우기
                         * 변경 전 정책: 멈추면 대기열을 입력창으로 되돌렸다.
                         * 변경 후 정책: 대기열은 데몬에 남고 멈춰 있다 — '계속'을 눌러야 다음 말을 보낸다(xita 웹과 같다).
                         * 변경 이유: 화면이 숨어도 진행되는 데몬 대기열로 바꾸면서 (소유자 2026-12-21).
                         * 영향 범위: 채팅 입력창 위 대기열 표시만. */
                        HStack(spacing: 8) {
                            Image(systemName: "pause.circle").foregroundStyle(.orange)
                            Text("대기열이 멈춰 있습니다 · 앞 작업이 취소·오류·재시작으로 끝났습니다")
                            Spacer(minLength: 8)
                            Button("계속") { model.continueQueue() }.buttonStyle(.borderedProminent).controlSize(.small)
                            Button("비우기") { model.clearQueue() }.buttonStyle(.bordered).controlSize(.small)
                        }
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.10)))
                    } else {
                        Text("대기열 \(model.queued.count)개 · 응답이 끝나면 차례로 보냅니다")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.queued) { QueuedRow(item: $0, edit: edit) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }
            /* 다음 말 제안 카드 (새) — 마지막 응답 뒤 CLI 와 같은 제안. 누르면 입력창에만 채워진다(보내지 않는다).
             * 응답 중이거나 입력창에 이미 글이 있으면 숨긴다(CLI 규칙). 말을 보내면 지워진다(ChatSession.send). */
            if let sug = model.suggestion, !model.busy,
               input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 8) {
                    Button {
                        input = sug
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.accentColor)
                            Text(sug)
                                .font(.callout)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("눌러서 입력창에 넣기 — 보내기는 직접")
                    Button {
                        model.suggestion = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("제안 지우기")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.accentColor.opacity(0.25)))
                // 위·아래 여백 — 대기열·첨부와 입력창 사이에서 숨 쉬게 (소유자 2026-11-13). 폭은 입력창과 같게 가운데
                .frame(maxWidth: ChatLayout.column + 16)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity)
            }
            /* 입력창 (안에 단추)
             * 변경 전 정책: 입력창은 둥근 상자이고 보내기·대기열·지금 반영·멈춤 단추는 그 오른쪽 바깥에 나란히 있었다.
             *   권한 모드·모델·추론 강도는 입력창 아래 별도 줄이었다.
             * 변경 후 정책: 단추를 입력창 안 오른쪽에 둔다 — 기본은 보내기(↑), 응답 중에는 멈춤·지금 반영·대기열로 바뀐다.
             *   모드·모델·추론 강도는 같은 상자 아래 왼쪽으로 들어간다.
             * 변경 이유: 보내기·즉시·큐 단추를 입력창 안 오른쪽에 배치 (소유자 2026-11-12).
             * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 입력창 모양·배치만. 단축키(⌘↩·⇧⌘↩·⌘.)는 그대로. */
            /* 도구 실행 확인은 입력창 자리에 (변경, 2026-11-13 — ApprovalCard 주석 참고)
             * 변경 전 정책: 확인 막대는 대화 아래·입력창 위에 따로 떴고 입력창도 그대로 있었다.
             * 변경 후 정책: 확인 요청이 있으면 입력창 대신 목록 카드가 같은 자리·같은 폭에 뜬다. 쓰던 글(`input`)은 그대로 두고,
             *   카드가 끝나면 입력창이 다시 생기며 글과 포커스가 돌아온다. 명령이 채워 달라는 글(draft)은 카드 중에도 받는다. */
            /* 질문 카드도 입력창 자리에 (새, 2026-11-14 — QuestionCard 주석 참고)
             * 변경 전 정책: 입력창 자리에는 확인 카드만 떴다.
             * 변경 후 정책: 확인 카드와 질문 카드 중 먼저 온 것(frontCard)을 같은 자리·같은 폭에 띄운다. 쓰던 글은 그대로 둔다.
             * 변경 이유: 확인 카드와 질문 카드를 입력창 자리에 같은 규격으로 띄우기 위해 (소유자 2026-11-14).
             * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 입력창 자리. */
            if let card = model.frontCard {
                Group {
                    switch card {
                    case let .approval(a):
                        ApprovalCard(approval: a, more: model.approvals.count - 1).id(a.id)
                    case let .question(q):
                        QuestionCard(question: q, more: model.questions.count - 1).id(q.id)
                    }
                }
                    .frame(maxWidth: ChatLayout.column + 16)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity)
            } else {
                HStack(alignment: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        /* 단추 세로 맞춤 (변경)
                         * 변경 전 정책: 단추는 늘 바닥에 붙었다 — 한 줄일 때도 아래로 처져 가운데가 어긋나 보였다.
                         * 변경 후 정책: 한 줄이면 수직 가운데, 줄이 늘어나(개행)면 바닥에 붙는다 (웹과 같은 규칙).
                         * 변경 이유: 입력창 좌우 단추들을 한 줄 기준 수직 중앙 정렬 (소유자 2026-11-12).
                         * 영향 범위: 입력창 안 단추 위치만. */
                        HStack(alignment: multiLine ? .bottom : .center, spacing: 4) {
                            Button {
                                pickImages()
                            } label: {
                                // 높이를 단추들(28)과 같게 정해 둬 여러 줄일 때 바닥 여백 하나로 정확히 맞춘다
                                Image(systemName: "paperclip")
                                    .frame(width: 24, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .help("그림 붙이기 (⌘V · 끌어 놓아도 됩니다)")
                            .padding(.leading, 5)
                            // 여러 줄일 때 마지막 글줄 가운데에 맞춘다 — 바닥 여백 10 + 반 줄 12 = 22, 단추 28 의 절반(14)을 빼 8 (2026-11-17 여백 19→10)
                            .padding(.bottom, multiLine ? 8 : 0)
                            ChatInput(
                                text: $input,
                                placeholder: model.busy
                                    ? "↩ 지금 반영(steer) · ⇧↩ 줄바꿈 · ⇧⌘↩ 대기열(queue)"
                                    : "메시지 · / 명령 · @경로 (↩ 보내기 · ⇧↩ 줄바꿈)",
                                onSubmit: submit,
                                onPasteImage: { model.attach($0) },
                                // ↑↓ 이전 메시지 — 기록은 지금 대화의 내 말, 상태(어디를 보는지·쓰던 글)는 이 화면이 든다
                                onRecall: { up, current in
                                    let sent = model.sentHistory
                                    return up ? recall.older(current, sent) : recall.newer(current, sent)
                                },
                                onKey: handleKey,
                                onPasteText: pasteToken
                            )
                            // 실제 높이로 여러 줄을 판단한다 (바뀔 때만 상태를 쓴다)
                            .background(GeometryReader { g in
                                let tall = g.size.height > ChatInput.oneLineHeight + 1
                                Color.clear
                                    .onAppear { inputTall = tall }
                                    .onChange(of: tall) { _, new in inputTall = new }
                            })
                            .padding(.leading, 2)
                            /* 상자 최소 높이 (새, 2026-11-17): 한 줄 공식(44)보다 큰 70을 바닥으로 깐다 — 글은 위쪽, 단추는 가운데.
                             * 공식 높이를 재는 GeometryReader 는 이 프레임 안쪽(입력창 자신)에 붙어 있어 여러 줄 판정이 최소 높이에 영향받지 않는다 (웹과 같은 규칙). */
                            .frame(minHeight: ChatInput.minHeight, alignment: .top)
                            composerButtons
                                .padding(.trailing, 7)
                                // 마지막 글줄 가운데(바닥에서 22)에 단추(28) 가운데를 맞춘다 — 여백 8 (2026-11-17)
                                .padding(.bottom, multiLine ? 8 : 0)
                        }
                        ComposerOptions()
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                    // 입력창 테두리 (배경이 창과 같은 흰색이라 경계가 안 보였다)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                    /* 자동완성 팝업 (새, 2026-11-14): 입력 맨 앞이 / 면 명령, 끝 낱말이 @ 면 작업 폴더 경로 후보를
                     *   입력창 바로 위에 띄운다. ↑↓ 고르기 · Tab/↩ 넣기 · Esc 닫기 (handleKey), 눌러도 넣는다. */
                    .overlay(alignment: .top) {
                        let list = completions
                        if !list.isEmpty {
                            CompletionList(items: list, pick: min(completionPick, list.count - 1), choose: applyCompletion)
                                .alignmentGuide(.top) { d in d[.bottom] + 6 }
                        }
                    }
                }
                // 입력창도 대화 칼럼 폭으로 가운데 — 넓은 창에서 내역과 같은 줄에 선다 (2026-11-13)
                .frame(maxWidth: ChatLayout.column + 16)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                // 하단 마진은 타이트하게 (소유자 2026-11-13)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity)
                .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
                    load(providers)
                    return true
                }
            }
            StatusBar()
        }
        // 명령이 입력창에 채워 달라는 글 — 입력창이 확인 카드에 가려 있어도 받도록 늘 있는 바깥에 둔다
        .onChange(of: model.draft) { _, new in
            if let new {
                input = new
                model.draft = nil
            }
        }
        // 답에서 고른 글을 "> " 인용으로 입력 끝에 붙인다 (우클릭 "입력창에 인용")
        .onChange(of: model.inputAppend) { _, new in
            if let new {
                input = ChatRules.appendingQuote(new, to: input)
                model.inputAppend = nil
            }
        }
        /* 입력 초안 보존 (새, 2026-11-14, ChatSession.saveDraft 주석 참고)
         * 글이 바뀔 때마다 지금 대화 초안으로 두고, 대화를 바꾸거나 화면이 다시 뜨면 그 대화 초안을 되살린다. 보내면 비어서 지워진다. */
        .onChange(of: input) { _, new in
            completionPick = 0
            model.saveDraft(new)
        }
        .onChange(of: model.sessionID) { old, _ in
            let saved = model.loadDraft()
            // 처음 열릴 때(대화가 없던 때) 이미 친 글은 덮지 않고 그 대화 초안으로 둔다
            if old == nil, saved.isEmpty {
                model.saveDraft(input)
                return
            }
            pastes = []
            recall.reset()
            input = saved
        }
        .onAppear {
            if input.isEmpty { input = model.loadDraft() }
        }
        // 응답의 셸 코드블록 "실행" 단추가 이 대화의 작업 폴더에서 돌고 결과를 에이전트에게 보내게 한다
        .environment(\.runCommand, { cmd in Task { await model.runCommandAndReport(cmd) } })
        // 답 속 파일 경로를 이 대화의 작업 폴더 기준으로 링크한다
        .environment(\.chatCwd, workDir)
        // 다이어그램 라이브러리는 이 대화의 데몬에서 받는다
        .environment(\.diagramLibrary, { await model.diagramLibrary() })
        .sheet(item: $model.pick) { PickSheet(pick: $0) }
        // 대화 객체가 바뀌면(저장소 폴더 변경으로 세션 교체 등) 다시 시작·연결한다 (actions 의 task(id:) 와 같은 규칙)
        .task(id: ObjectIdentifier(model)) { await model.start() }
        .task(id: ObjectIdentifier(model)) { await model.followOwner() }
    }

    private var canSend: Bool {
        !model.disconnected && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.attachments.isEmpty)
    }

    /// 이 대화의 작업 폴더 (경로 링크·@ 후보 기준)
    private var workDir: String? {
        let dir = model.cwd ?? model.status.cwd
        return dir.isEmpty ? nil : dir
    }

    /// 지금 입력의 자동완성 후보 (Esc 로 닫았으면 입력이 바뀔 때까지 없다)
    private var completions: [ChatRules.Completion] {
        guard completionClosedFor != input else { return [] }
        if let c = ChatRules.commandCompletions(input, model.commandHints) { return c }
        guard let dir = workDir else { return [] }
        return ChatRules.fileCompletions(input, cwd: dir, listing: dirCache.list) ?? []
    }

    private func applyCompletion(_ c: ChatRules.Completion) {
        input = c.replacement
        completionPick = 0
    }

    /* 입력창 키 (새, 2026-11-14)
     * 변경 전 정책: 응답 중 멈춤은 ⌘. (멈춤 단추)뿐이었다. 자동완성은 없었다.
     * 변경 후 정책: 자동완성 목록이 떠 있으면 ↑↓ 고르기 · Tab/↩ 넣기 · Esc 닫기. 목록이 없을 때 Esc 는 응답 중이고 선택 시트가
     *   없으면 멈춘다(⌘. 와 같은 취소). 확인 카드가 떠 있을 때는 입력창이 없어 카드의 Esc(거절)가 그대로다.
     * 변경 이유: 자동완성 키 조작과 Esc 응답 중단 지원 (소유자 2026-11-14).
     * 영향 범위: 채팅 입력창의 ↑↓·Tab·↩·Esc. 목록이 없으면 ↑↓(이전 메시지)·↩(보내기)는 전과 같다. */
    private func handleKey(_ key: ChatInput.Key) -> Bool {
        let list = completions
        if !list.isEmpty {
            let at = min(completionPick, list.count - 1)
            switch key {
            case .up: completionPick = (at + list.count - 1) % list.count
            case .down: completionPick = (at + 1) % list.count
            case .tab, .enter: applyCompletion(list[at])
            case .escape: completionClosedFor = input
            }
            return true
        }
        if key == .escape, model.busy, model.approvals.isEmpty, model.questions.isEmpty, model.pick == nil {
            model.cancel()
            return true
        }
        return false
    }

    /// 긴 붙여넣기(20줄·15,000자 이상)는 토큰으로 넣고 원문을 든다 (보낼 때 끝에 붙인다)
    private func pasteToken(_ text: String) -> String? {
        guard ChatRules.isLongPaste(text) else { return nil }
        pasteSeq += 1
        let token = ChatRules.pasteToken(pasteSeq, lines: ChatRules.lineCount(text))
        pastes.append(ChatRules.Pasted(n: pasteSeq, token: token, body: text))
        return token
    }

    /* 단추 정렬 기준 (변경, 2026-11-13 검토 · 2026-11-17 갱신)
     * 변경 전 정책: 글에 개행(\n)이 있으면 여러 줄로 봤다 — 개행 없이 자동 줄바꿈된 긴 문장은 한 줄로 쳐 단추가 가운데에 떴다.
     * 변경 후 정책: 입력창의 공식 높이(줄 수×24+여백)가 한 줄 높이(oneLineHeight)보다 크면 여러 줄 — 자동 줄바꿈도 바닥 정렬이 된다.
     *   상자 최소 높이(70)는 판정 뒤 바깥 프레임이 깔므로 한 줄 판정에 영향이 없다(웹 autosize 와 같은 규칙).
     * 변경 이유: 자동 줄바꿈 시 상자가 자라게 고치면서 같은 기준으로 맞춤 (오늘 작업 검토).
     * 영향 범위: 입력창 안 단추 세로 위치만. */
    /// 입력창이 두 줄 이상인가 — 단추를 바닥에 붙일지 가운데로 맞출지 정한다
    private var multiLine: Bool {
        inputTall
    }

    /// 입력창 안 오른쪽 단추들 — 응답 중이면 멈춤·지금 반영·대기열, 아니면 보내기.
    /// 비어 있으면 비활성(흐려짐) — 웹과 같은 규칙 (소유자 2026-11-12)
    @ViewBuilder private var composerButtons: some View {
        HStack(spacing: 2) {
            if model.busy {
                composerButton("stop.fill", tint: .red, help: "멈추기 (Esc · ⌘.)") { model.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                composerButton("bolt.fill", tint: .orange, help: "지금 반영 — 지금 응답의 다음 단계에 끼워 넣기 (⌘↩)", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                composerButton("hourglass", tint: .accentColor, help: "대기열 — 응답이 끝나면 보내기 (⇧⌘↩)", action: queue)
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(!canSend)
            } else {
                composerButton("arrow.up.circle.fill", tint: .accentColor, help: "보내기 (⌘↩)", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
            }
        }
    }

    /// 입력창 안에 쓰는 둥근 아이콘 단추 — 비활성이면 옅게 (plain 단추는 스스로 흐려지지 않아 환경값으로 직접 흐린다)
    private func composerButton(_ icon: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        ComposerIconButton(icon: icon, tint: tint, help: help, action: action)
    }

    /* 보내기 (변경, 2026-11-14)
     * 변경 전 정책: 입력 글을 그대로 보내고 비웠다.
     * 변경 후 정책: 연결이 끊긴 동안은 보내지 않고 글을 그대로 둔다. 남아 있는 붙여넣기 토큰의 원문을 끝에 <pasted #n> 블록으로 붙여
     *   보낸다(ChatRules.expandPastes). 지운 토큰의 원문은 버린다.
     * 변경 이유: 연결 끊김 시 입력 보존 및 긴 붙여넣기 토큰 원문 전개 지원 (소유자 2026-11-14).
     * 영향 범위: 보내기·대기열 넣기. */
    private func submit() {
        guard !model.disconnected else { return }
        let text = ChatRules.expandPastes(input, pastes)
        input = ""
        pastes = []
        recall.reset()
        model.send(text)
    }

    private func queue() {
        guard !model.disconnected else { return }
        let text = ChatRules.expandPastes(input, pastes)
        input = ""
        pastes = []
        recall.reset()
        model.enqueue(text)
    }

    /// 대기열의 말을 입력창으로 되돌린다 (쓰던 글이 있으면 그 앞에 붙인다)
    private func edit(_ id: UUID) {
        guard let text = model.takeQueued(id, restore: true) else { return }
        input = [text, input].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// 클립보드·끌어 놓기에서 그림을 읽는다 (그림 파일 URL 도)
    private func load(_ providers: [NSItemProvider]) {
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return }
                    Task { @MainActor in model.attach(data) }
                }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { img, _ in
                    guard let tiff = (img as? NSImage)?.tiffRepresentation else { return }
                    Task { @MainActor in model.attach(tiff) }
                }
            }
        }
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let data = try? Data(contentsOf: url) { model.attach(data) }
        }
    }
}

/// 입력창 안 아이콘 단추 몸통 — isEnabled 를 읽어 비활성(빈 입력) 표시를 낸다 (plain 단추는 스스로 흐려지지 않는다)
private struct ComposerIconButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let icon: String
    let tint: Color
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isEnabled ? tint : Color.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(isEnabled ? tint.opacity(0.12) : Color.secondary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// 대기열 한 줄: 글 · 즉시 전송(steer) · 수정(입력창으로) · 삭제
struct QueuedRow: View {
    @EnvironmentObject var model: ChatSession
    let item: ChatSession.Queued
    let edit: (UUID) -> Void

    var body: some View {
        let canSteer = model.busy && item.images.isEmpty && !model.queueHeld
        HStack(spacing: 6) {
            Text(item.input)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(item.input)
            if !item.images.isEmpty {
                Text("그림 \(item.images.count)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button { model.steerQueued(item.id) } label: { Image(systemName: "bolt.fill") }
                .disabled(!canSteer)
                .help(canSteer ? "즉시 전송 (지금 응답의 다음 단계에 끼워 넣기)" : "그림이 붙은 말은 응답이 끝난 뒤 보냅니다")
            Button { edit(item.id) } label: { Image(systemName: "pencil") }
                .help("수정 (입력창으로)")
            Button { model.takeQueued(item.id, restore: false) } label: { Image(systemName: "xmark") }
                .help("대기열에서 삭제")
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

/// 도구 실행 확인의 선택지 한 줄 (번호는 고정 — 심각한 작업에서 3번을 숨겨도 4·5 는 그대로)
struct ApprovalChoice: Identifiable, Equatable {
    let number: Int
    let label: String
    let decision: String
    var id: Int { number }

    static let all = [
        ApprovalChoice(number: 1, label: "예, 이번만", decision: "allow"),
        ApprovalChoice(number: 2, label: "예, 이 세션 동안 같은 종류는 묻지 않기", decision: "always"),
        ApprovalChoice(number: 3, label: "예, 앞으로 항상 묻지 않기", decision: "remember"),
        ApprovalChoice(number: 4, label: "아니요", decision: "deny"),
        ApprovalChoice(number: 5, label: "아니요, 다르게 하라고 말하기", decision: "deny"),
    ]

    /// 심각한 작업 재확인인가 (데몬이 요약 앞에 '⚠ 다시 확인' 을 붙인다)
    static func isSevere(_ summary: String) -> Bool { summary.hasPrefix("⚠ 다시 확인") }

    /// 처음 보는 주소로 보내는 작업인가 — 한 번 허용하면 다시 묻지 않게 3번부터 고른다
    static func isNewHost(_ summary: String) -> Bool { summary.hasPrefix("⚠ 처음 보는 주소") }

    /// 카드에 붙일 경고 표시 (보통 작업은 없음)
    static func flag(_ summary: String) -> String? {
        isSevere(summary) ? "다시 확인" : isNewHost(summary) ? "처음 보는 주소" : nil
    }

    /// 이 요청에 보일 선택지 (심각한 작업은 '앞으로 항상'을 숨긴다)
    static func choices(for summary: String) -> [ApprovalChoice] {
        let severe = isSevere(summary)
        return all.filter { !(severe && $0.number == 3) }
    }

    /// 다시 묻는 작업의 요약을 (판정 이유·왜·감지 줄, 나머지 명령 요약)으로 나눈다. 아니면 머리 없이 그대로
    static func split(_ summary: String) -> (head: [String], body: String) {
        guard flag(summary) != nil else { return ([], summary) }
        var lines = summary.components(separatedBy: "\n")
        var head = [lines.removeFirst()]
        while let l = lines.first, l.hasPrefix("왜:") || l.hasPrefix("감지:") { head.append(lines.removeFirst()) }
        return (head, lines.joined(separator: "\n"))
    }

    /* 선택지 글자에 범위 붙이기 (새, 2026-11-14)
     * 변경 전 정책: 2번(이 세션 동안)·3번(앞으로 항상)은 "같은 종류" 라고만 적혀 무엇을 덮는지 보이지 않았다.
     * 변경 후 정책: 승인 요청에 범위(scope)가 오면 2·3번 글자 뒤에 " · {범위}" 를 붙인다(백틱 부분은 고정폭으로 그린다 — spans).
     *   범위가 없으면 글자 그대로. 심각한 작업에서 3번을 숨기는 규칙(choices)은 그대로다.
     * 변경 이유: 도구 승인 선택지에서 허용 범위를 명확히 안내하기 위해 (소유자 2026-11-14). xita cli·웹과 같은 글자.
     * 영향 범위: 확인 카드 2·3번 줄의 글자만. 보내는 decision 은 그대로. */
    func label(scope: String?) -> String {
        guard number == 2 || number == 3,
              let s = scope?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return label }
        return "\(label) · \(s)"
    }

    /// 글자 조각 (백틱으로 감싼 부분은 code)
    struct Span: Equatable {
        let text: String
        var code = false
    }

    /// 백틱으로 감싼 부분을 code 조각으로 나눈다. 백틱 짝이 안 맞으면 통째로 보통 글자
    static func spans(_ s: String) -> [Span] {
        let parts = s.components(separatedBy: "`")
        guard parts.count > 1, parts.count % 2 == 1 else { return [Span(text: s)] }
        return parts.enumerated().compactMap { i, p in p.isEmpty ? nil : Span(text: p, code: i % 2 == 1) }
    }

    /// 조각을 이어 그린다 (code 는 고정폭)
    static func styled(_ s: String) -> Text {
        spans(s).reduce(Text(verbatim: "")) { acc, sp in
            acc + (sp.code ? Text(verbatim: sp.text).font(.callout.monospaced()) : Text(verbatim: sp.text))
        }
    }
}

/// 확인 카드 목록의 키 처리 (화면과 떼어 둔다): ↑↓ 고르기(끝에서 돌아간다) · ↩ 고른 줄 · 숫자 바로 · Esc 는 4번
struct ApprovalPicker: Equatable {
    /// 카드 키 (← 이전 질문·Space 켜고 끄기는 질문 카드만 쓴다 — 확인 카드는 무시)
    enum Key: Equatable { case up, down, enter, escape, digit(Int), left, space }
    enum Effect: Equatable { case ignore, move, choose(Int) }

    /// 강조된 줄의 번호
    var pick = 1

    mutating func press(_ key: Key, among numbers: [Int]) -> Effect {
        guard !numbers.isEmpty else { return .ignore }
        let at = numbers.firstIndex(of: pick) ?? 0
        switch key {
        case .up:
            pick = numbers[(at + numbers.count - 1) % numbers.count]
            return .move
        case .down:
            pick = numbers[(at + 1) % numbers.count]
            return .move
        case .enter:
            return .choose(numbers[at])
        case .escape:
            return .choose(4)
        case let .digit(n):
            // 숨긴 번호(심각한 작업의 3번)는 받지 않는다
            guard numbers.contains(n) else { return .ignore }
            pick = n
            return .choose(n)
        case .left, .space:
            return .ignore
        }
    }
}

/* 도구 실행 확인 카드 (변경 — 예전 ApprovalBar)
 * 변경 전 정책: 입력창 위 노란 띠에 '허용 · 이 세션 동안 같은 종류 허용 · 항상 허용 · 거절' 단추 넷을 늘어놓았다. 키보드는 ⌘Y(허용)뿐이고,
 *   요약은 8줄에서 잘렸으며, 거절하면서 어떻게 하라고 말할 수 없었다. 심각한 작업도 같은 모양이었다.
 * 변경 후 정책: 입력창 자리에 목록 카드가 뜬다. 머리 '{도구} 실행을 허용할까요?' + 대기 수(+N 대기), 요약은 고정폭 블록(넘치면 스크롤·
 *   선택·복사), 번호 고정 선택지 1 예, 이번만 · 2 예, 이 세션 동안 같은 종류는 묻지 않기 · 3 예, 앞으로 항상 묻지 않기 · 4 아니요 ·
 *   5 아니요, 다르게 하라고 말하기. ↑↓ 고르기(고른 줄 강조)·↩ 확정·숫자 1–5 바로 확정·Esc 는 4, 마우스 클릭도 된다. ⌘Y 는 1번.
 *   5번은 카드 안 한 줄 칸('어떻게 다르게 할지 적어 주세요')을 열어 ↩ 로 거절 + 메모(빈 칸이면 그냥 거절), Esc 로 목록에 돌아간다.
 *   심각한 작업(요약이 '⚠ 다시 확인' 으로 시작)은 주황 경고 톤·'다시 확인' 표시·판정 이유와 왜 줄을 위에 두고 3번을 숨긴다(번호는 1·2·4·5).
 *   키는 카드 안 AppKit 키 받개(ApprovalKeyView)가 첫 응답자가 되어 받는다 — 입력창(NSTextView)이 빠지고 카드가 뜨는 순간 가져온다.
 *   답을 못 보내면 카드를 그대로 두고 오류를 보인다(ChatSession.answer).
 * 변경 이유: 도구 허용을 번호 선택 목록 카드로 제공 (소유자 2026-11-13). xita cli(tui)·xita 웹과 같은 번호·문구.
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 도구 실행 확인(ask 모드·심각한 작업 재확인). 소유자 승인(OwnerBar)은 그대로. */
struct ApprovalCard: View {
    @EnvironmentObject var model: ChatSession
    let approval: Approval
    let more: Int
    @State private var picker: ApprovalPicker
    /// 5번 메모 칸의 글 (nil = 목록을 고르는 중)
    @State private var note: String?

    init(approval: Approval, more: Int) {
        self.approval = approval
        self.more = more
        _picker = State(initialValue: ApprovalPicker(pick: ApprovalChoice.isNewHost(approval.summary) ? 3 : 1))
    }

    var body: some View {
        let severe = ApprovalChoice.isSevere(approval.summary)
        let parts = ApprovalChoice.split(approval.summary)
        let flag = ApprovalChoice.flag(approval.summary)
        let tone: Color = flag != nil ? .orange : .accentColor
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: flag != nil ? "exclamationmark.triangle.fill" : "checkmark.shield")
                    .foregroundStyle(tone)
                Text("\(approval.name) 실행을 허용할까요?")
                    .font(.headline)
                    .lineLimit(2)
                if let flag {
                    Text(flag)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.16)))
                }
                Spacer(minLength: 8)
                if more > 0 {
                    Text("+\(more) 대기").font(.caption).foregroundStyle(.secondary)
                }
            }
            // 다시 묻는 작업: 판정 이유(⚠ …)와 왜:·감지: 줄을 명령 요약보다 위에
            if !parts.head.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(parts.head.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(i == 0 ? .callout.weight(.semibold) : .callout)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !parts.body.isEmpty {
                ApprovalSummary(text: parts.body)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(ApprovalChoice.choices(for: approval.summary)) { c in
                    row(c, tone: tone)
                    if c.number == 5, note != nil {
                        ApprovalNoteField(text: Binding(get: { note ?? "" }, set: { note = $0 }),
                                          onSubmit: { model.answer(approval, "deny", note: $0) },
                                          onCancel: { note = nil })
                            .padding(.leading, 34)
                            .padding(.vertical, 2)
                    }
                }
            }
            if let f = model.approvalFailure, f.id == approval.id {
                Text(f.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(hint(severe: severe))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tone.opacity(severe ? 0.10 : 0.05)))
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tone.opacity(severe ? 0.6 : 0.4), lineWidth: 1))
        // 키 받개 — 목록을 고르는 동안 첫 응답자 (메모 칸이 열리면 그 칸에 넘긴다)
        .background(ApprovalKeys(active: note == nil, onKey: press))
    }

    private func hint(severe: Bool) -> String {
        if model.answering == approval.id { return "보내는 중…" }
        if note != nil { return "↩ 보내기 (빈 칸이면 그냥 거절) · Esc 목록으로" }
        return severe ? "↑↓ 고르기 · ↩ 확정 · 1·2·4·5 · Esc 거절" : "↑↓ 고르기 · ↩ 확정 · 1–5 · Esc 거절"
    }

    private func row(_ c: ApprovalChoice, tone: Color) -> some View {
        let on = picker.pick == c.number
        return Button { choose(c.number) } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tone)
                    .opacity(on ? 1 : 0)
                Text("\(c.number)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                ApprovalChoice.styled(c.label(scope: approval.scope))
                    .font(.callout)
                    .fontWeight(on ? .semibold : .regular)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? tone.opacity(0.16) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 예전 '허용' 단축키 그대로
        .keyboardShortcut(c.number == 1 ? KeyboardShortcut("y", modifiers: .command) : nil)
        .disabled(model.answering != nil)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func press(_ key: ApprovalPicker.Key) {
        guard model.answering == nil, note == nil else { return }
        let numbers = ApprovalChoice.choices(for: approval.summary).map(\.number)
        if case let .choose(n) = picker.press(key, among: numbers) { choose(n) }
    }

    private func choose(_ n: Int) {
        guard model.answering == nil,
              let c = ApprovalChoice.choices(for: approval.summary).first(where: { $0.number == n }) else { return }
        picker.pick = n
        if n == 5 {
            note = note ?? ""
            return
        }
        model.answer(approval, c.decision)
    }
}

/// 확인 요약 — 고정폭 블록. 짧으면 글 높이만큼, 길면 최대 높이에서 스크롤. 선택·복사된다
private struct ApprovalSummary: View {
    let text: String

    var body: some View {
        let block = Text(text)
            .font(.system(size: 12, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
        ViewThatFits(in: .vertical) {
            block
            ScrollView { block }
        }
        .frame(maxHeight: 180)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
    }
}

/// 확인 카드의 키 받개 (보이지 않는 AppKit 뷰). 카드가 뜨면 첫 응답자가 되고, 메모 칸이 닫히면 다시 가져온다
struct ApprovalKeys: NSViewRepresentable {
    var active: Bool
    var onKey: (ApprovalPicker.Key) -> Void
    /// 값이 바뀌면 키를 다시 가져온다 — 선택 가능한 글을 눌러 그 글 뷰가 첫 응답자가 된 뒤 (질문 카드의 선택지 줄)
    var ticket = 0

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ApprovalKeyView {
        let v = ApprovalKeyView()
        v.onKey = onKey
        v.active = active
        return v
    }

    func updateNSView(_ v: ApprovalKeyView, context: Context) {
        v.onKey = onKey
        // 메모 칸이 닫혀 목록으로 돌아올 때만 다시 가져온다 (화면이 다시 그려질 때마다 포커스를 뺏지 않게)
        let back = active && !v.active
        let again = ticket != context.coordinator.ticket
        context.coordinator.ticket = ticket
        v.active = active
        if back || again { v.claim() }
    }

    final class Coordinator {
        var ticket = 0
    }
}

/// 선택지 줄이 차지하는 자리 (보이지 않는다) — 줄 번호를 가지고 있다. 어디가 몇 번 줄인지는 글 뷰가 이벤트를 받아도 이 자리로 따진다
struct OptionRowArea: NSViewRepresentable {
    var number: Int

    func makeNSView(context: Context) -> OptionRowAreaView {
        let v = OptionRowAreaView()
        v.number = number
        return v
    }

    func updateNSView(_ v: OptionRowAreaView, context: Context) {
        v.number = number
    }
}

final class OptionRowAreaView: NSView {
    var number = 0
}

/// 질문 카드의 선택지 누름 판정 (보이지 않는 AppKit 뷰, 2026-11-25)
/* 변경 전 정책: 줄이 Button 이라 줄의 누름은 단추가 받았다.
 * 변경 후 정책: 앱 이벤트 감시(local monitor)로 이 창의 왼쪽 누름을 본다 — 누른 곳이 선택지 줄 안이고, 놓을 때까지 4pt 안 넘게 움직였고,
 *   같은 줄 안에서 놓으면 그 줄을 고른다. 끌면(글을 고르는 중) 누름으로 보지 않는다. 이벤트는 그대로 흘려 보낸다(글 뷰가 선택에 쓴다).
 * 변경 이유: 선택 가능한 SwiftUI 글(AppKitTextInteractionView) 이 마우스를 자기가 받아 부모의 탭 제스처는 받지 못했다. 감시는 어떤 뷰가
 *   받기 전에 지나가므로 글 위·여백 어디를 누르든 같다.
 * 영향 범위: 카드가 든 창의 왼쪽 마우스 이벤트만 보고, 판정만 한다. 다른 창·다른 단추는 보지 않는다. */
struct OptionClicks: NSViewRepresentable {
    var onChoose: (Int) -> Void

    func makeNSView(context: Context) -> OptionClickView {
        let v = OptionClickView()
        v.onChoose = onChoose
        return v
    }

    func updateNSView(_ v: OptionClickView, context: Context) {
        v.onChoose = onChoose
    }
}

final class OptionClickView: NSView {
    var onChoose: ((Int) -> Void)?
    private var monitor: Any?
    /// 누른 줄과 창 좌표 (끌기로 지워진다)
    private var press: (row: Int, at: NSPoint)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
                MainActor.assumeIsolated { self?.see(e) }
                return e
            }
        } else {
            stop()
        }
    }

    deinit {
        stop()
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        press = nil
    }

    private func see(_ e: NSEvent) {
        guard let w = window, e.window === w else { return }
        switch e.type {
        case .leftMouseDown:
            let r = row(at: e.locationInWindow)
            press = r > 0 ? (r, e.locationInWindow) : nil
        case .leftMouseDragged:
            // 끌기 — 글을 고르는 중이다. 누름이 아니다
            if let p = press, hypot(e.locationInWindow.x - p.at.x, e.locationInWindow.y - p.at.y) > 4 { press = nil }
        case .leftMouseUp:
            if let p = press, row(at: e.locationInWindow) == p.row { onChoose?(p.row) }
            press = nil
        default:
            break
        }
    }

    /// 창 좌표 지점이 몇 번 선택지 줄 안인가 (0 = 줄 밖)
    private func row(at point: NSPoint) -> Int {
        var found = 0
        func walk(_ v: NSView) {
            if let a = v as? OptionRowAreaView, !a.isHiddenOrHasHiddenAncestor,
               a.convert(a.bounds, to: nil).contains(point) {
                found = a.number
            }
            for s in v.subviews { walk(s) }
        }
        if let c = window?.contentView { walk(c) }
        return found
    }
}

final class ApprovalKeyView: NSView {
    var onKey: ((ApprovalPicker.Key) -> Void)?
    var active = true

    override var acceptsFirstResponder: Bool { active }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        claim()
    }

    /// 첫 응답자가 된다 (입력창이 빠지는 것과 같은 갱신 안에서 부르므로 다음 차례에)
    func claim() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active, let w = self.window, w.firstResponder !== self else { return }
            w.makeFirstResponder(self)
        }
    }

    // 카드 빈 곳을 누르면 키를 다시 카드로
    override func mouseDown(with event: NSEvent) {
        if active { window?.makeFirstResponder(self) }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard active, let k = Self.key(event) else { return super.keyDown(with: event) }
        onKey?(k)
    }

    /// 키 → 카드 키 (⌘·⌥·⌃ 를 같이 누르면 받지 않는다 — ⌘Y 등 단축키로 간다)
    static func key(_ e: NSEvent) -> ApprovalPicker.Key? {
        guard e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return nil }
        switch e.keyCode {
        case 126: return .up
        case 125: return .down
        case 36, 76: return .enter
        case 53: return .escape
        case 123: return .left
        case 49: return .space
        default: break
        }
        // 한글 자판이어도 숫자는 숫자로 온다 (이 뷰는 글 입력기를 쓰지 않아 조합도 없다)
        guard let c = e.charactersIgnoringModifiers, c.count == 1, let n = Int(c), (1...5).contains(n) else { return nil }
        return .digit(n)
    }
}

/// 5번 메모 칸 — 한 줄. ↩ 는 보내기(한글 조합 중이면 입력기가 먼저), Esc 는 목록으로. 뜨면 바로 글을 받는다
struct ApprovalNoteField: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: (String) -> Void
    var onCancel: () -> Void
    /// 빈 칸 안내·접근성 이름 (질문 카드의 직접 입력 칸이 바꿔 쓴다)
    var placeholder = "어떻게 다르게 할지 적어 주세요"
    var accessibilityName = "어떻게 다르게 할지"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: text)
        f.placeholderString = placeholder
        f.delegate = context.coordinator
        f.bezelStyle = .roundedBezel
        f.font = .systemFont(ofSize: NSFont.systemFontSize)
        f.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.setAccessibilityLabel(accessibilityName)
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        let composing = (f.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if f.stringValue != text, !composing { f.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ApprovalNoteField

        init(_ parent: ApprovalNoteField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            parent.text = f.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // 한글 조합 중이면 입력기가 먼저 받는다
            if textView.hasMarkedText() { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.text = textView.string
                parent.onSubmit(textView.string)
                return true
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}

/// 질문 카드의 키 처리 (화면과 떼어 둔다). 줄 번호는 선택지 1…k, k+1 은 "직접 입력"
struct QuestionPicker: Equatable {
    typealias Answer = ChatSession.QuestionAnswer.Item
    enum Effect: Equatable { case ignore, move, send([Answer]), dismiss }

    /// 지금 질문 (0부터)
    var index = 0
    /// 강조된 줄 번호 (1부터)
    var pick = 1
    /// 여러 개 고르기에서 켠 줄 번호
    var checked: Set<Int> = []
    /// 직접 입력 칸의 글 (nil = 목록을 고르는 중)
    var custom: String?
    /// 확정한 답 (질문 번호 → 답). ← 로 돌아가면 다시 채운다
    var answers: [Int: Answer] = [:]

    /// 카드 머리: "질문", 둘 이상이면 "질문 2/3"
    static func title(index: Int, count: Int) -> String {
        count > 1 ? "질문 \(index + 1)/\(count)" : "질문"
    }

    /// 카드 안내 줄
    static func hint(multi: Bool, typing: Bool, sending: Bool) -> String {
        if sending { return "보내는 중…" }
        if typing { return "↩ 확정 · Esc 목록으로" }
        return multi ? "↑↓ 고르기 · Space 켜고 끄기 · ↩ 확정 · 숫자 · Esc 답하지 않기" : "↑↓ 고르기 · ↩ 확정 · 숫자 · Esc 답하지 않기"
    }

    private func item(_ q: AskQuestion) -> AskQuestion.Item? {
        q.items.indices.contains(index) ? q.items[index] : nil
    }

    mutating func press(_ key: ApprovalPicker.Key, in q: AskQuestion) -> Effect {
        guard let it = item(q) else { return .ignore }
        let rows = it.options.count + 1
        switch key {
        case .up:
            pick = (pick + rows - 2) % rows + 1
            return .move
        case .down:
            pick = pick % rows + 1
            return .move
        case .left:
            guard index > 0 else { return .ignore }
            enter(index - 1, in: q)
            return .move
        case .escape:
            return .dismiss
        case let .digit(n):
            guard (1...rows).contains(n) else { return .ignore }
            return choose(n, in: q)
        case .space:
            guard it.multiSelect else { return .ignore }
            return choose(pick, in: q)
        case .enter:
            if pick == rows { return choose(rows, in: q) }
            if it.multiSelect {
                // 하나도 안 켰으면 확정하지 않는다
                let labels = it.options.indices.filter { checked.contains($0 + 1) }.map { it.options[$0].label }
                return labels.isEmpty ? .ignore : commit(Answer(selected: labels), in: q)
            }
            return commit(Answer(selected: [it.options[pick - 1].label]), in: q)
        }
    }

    /// 줄 하나를 고른다 (숫자·클릭·Space): 직접 입력이면 칸을 열고, 하나 고르기면 확정, 여러 개 고르기면 켜고 끈다
    mutating func choose(_ n: Int, in q: AskQuestion) -> Effect {
        guard let it = item(q), (1...(it.options.count + 1)).contains(n) else { return .ignore }
        pick = n
        if n == it.options.count + 1 {
            custom = custom ?? answers[index]?.text ?? ""
            return .move
        }
        custom = nil
        if it.multiSelect {
            if checked.contains(n) { checked.remove(n) } else { checked.insert(n) }
            return .move
        }
        return commit(Answer(selected: [it.options[n - 1].label]), in: q)
    }

    /* 카드 단추 (새, 2026-12-19)
     * 변경 전 정책: 여러 개 고르기 확정·직접 입력 확정은 ↩, 답하지 않기는 Esc, 이전 질문은 ← 로만 됐다.
     * 변경 후 정책: 카드 아래 [이전](두 번째 질문부터)·[답하지 않기]·[확정], 직접 입력 중엔 [목록으로]·[확정]. 확정은 ↩ 와 같고,
     *   여러 개 고르기는 하나 이상 켰을 때만, 직접 입력은 글이 있을 때만 누를 수 있다.
     * 변경 이유: xita 웹(폰)은 키보드가 없어 확정할 수 없었다 — 앱도 같은 단추를 둔다 (소유자 2026-12-19).
     * 영향 범위: 질문 카드 아래 단추 줄. 키 규칙·답 형식은 그대로. xita 웹 qButtons 와 같다. */
    /// [확정] 을 누를 수 있나
    func canConfirm(in q: AskQuestion) -> Bool {
        guard let it = item(q) else { return false }
        if let c = custom { return !c.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !it.multiSelect || !checked.isEmpty
    }

    /// [확정]: 직접 입력 중이면 그 글로, 아니면 ↩ 와 같다
    mutating func confirm(in q: AskQuestion) -> Effect {
        guard canConfirm(in: q) else { return .ignore }
        if let c = custom { return submit(c, in: q) }
        return press(.enter, in: q)
    }

    /// 직접 입력 칸에서 ↩: 글이 있으면 이 질문의 답(selected 는 빈 배열), 비었으면 칸을 닫고 목록으로
    mutating func submit(_ text: String, in q: AskQuestion) -> Effect {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            custom = nil
            return .move
        }
        return commit(Answer(selected: [], text: t), in: q)
    }

    /// 이 질문을 확정한다. 다음 질문이 있으면 넘어가고, 마지막이면 모은 답을 질문 순서대로 보낸다
    private mutating func commit(_ a: Answer, in q: AskQuestion) -> Effect {
        answers[index] = a
        if index + 1 < q.items.count {
            enter(index + 1, in: q)
            return .move
        }
        return .send(q.items.indices.map { answers[$0] ?? Answer(selected: []) })
    }

    /// 질문 번호로 옮긴다. 전에 확정한 답이 있으면 고른 줄·켠 줄을 다시 채운다
    private mutating func enter(_ i: Int, in q: AskQuestion) {
        index = i
        pick = 1
        checked = []
        custom = nil
        guard let it = item(q), let a = answers[i] else { return }
        if let t = a.text, !t.isEmpty {
            pick = it.options.count + 1
            return
        }
        let rows = it.options.indices.filter { a.selected.contains(it.options[$0].label) }.map { $0 + 1 }
        if it.multiSelect { checked = Set(rows) }
        pick = rows.first ?? 1
    }
}

/* 질문 카드 (새, 2026-11-14)
 * 변경 전 정책: 에이전트가 소유자에게 물을 도구가 없어 질문 카드도 없었다.
 * 변경 후 정책: 확인 카드와 같은 자리·폭·모양으로 뜬다. 머리 "질문"(둘 이상이면 " 2/3") + header 칩 + 대기 수, 본문은 질문 글,
 *   선택지 1…k(이름 굵게 + 설명 옅게, 여러 개 고르기면 체크 표시) 다음 k+1 "직접 입력" — 고르면 한 줄 칸이 열려 ↩ 로 이 질문의 답이 된다
 *   (빈 칸이면 목록으로, Esc 도 목록으로). ↑↓ 고르기·↩ 확정·숫자 바로·← 이전 질문·Esc 답하지 않기(닫기), 여러 개 고르기는
 *   숫자·Space·클릭으로 켜고 끄고 ↩ 로 확정(하나도 없으면 확정 안 함). 한 질문을 확정하면 다음 질문, 마지막이면 보낸다.
 *   키는 확인 카드의 키 받개(ApprovalKeys)가 받는다 — 한글 자판이어도 숫자는 숫자로 오고, 직접 입력 칸은 한글 조합을 입력기가 먼저 받는다.
 *   못 보내면 카드를 두고 카드 안에 오류를 보인다(ChatSession.answerQuestion).
 * 변경 이유: 대화 중 에이전트 질문에 번호·클릭으로 빠르게 답할 수 있게 (소유자 2026-11-14). xita cli·웹과 같은 번호·문구.
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 질문 도구 호출. 확인 카드는 그대로. */
struct QuestionCard: View {
    @EnvironmentObject var model: ChatSession
    let question: AskQuestion
    let more: Int
    @State private var picker = QuestionPicker()
    /// 선택지 줄을 마우스로 누른 뒤 키 받개가 첫 응답자를 다시 가져오게 하는 표식 (값이 바뀔 때마다)
    @State private var keyTicket = 0

    var body: some View {
        let i = min(max(picker.index, 0), question.items.count - 1)
        let item = question.items[i]
        let rows = item.options.count + 1
        let tone = Color.accentColor
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "questionmark.bubble")
                    .foregroundStyle(tone)
                Text(QuestionPicker.title(index: i, count: question.items.count))
                    .font(.headline)
                    .textSelection(.enabled)
                if let header = item.header {
                    Text(header)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                if more > 0 {
                    Text("+\(more) 대기").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Text(item.question)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(item.options.enumerated()), id: \.offset) { n, o in
                    row(n + 1, label: o.label, detail: o.description, check: item.multiSelect ? picker.checked.contains(n + 1) : nil,
                        bold: true, tone: tone, rec: n == (item.options.firstIndex(where: \.recommended) ?? 0))
                }
                row(rows, label: "직접 입력", detail: nil, check: nil, bold: false, tone: tone)
                if picker.custom != nil {
                    ApprovalNoteField(text: Binding(get: { picker.custom ?? "" }, set: { picker.custom = $0 }),
                                      onSubmit: { act(picker.submit($0, in: question)) },
                                      onCancel: { picker.custom = nil },
                                      placeholder: "답을 직접 적어 주세요",
                                      accessibilityName: "직접 입력")
                        .padding(.leading, 34)
                        .padding(.vertical, 2)
                }
            }
            if let f = model.questionFailure, f.id == question.id {
                Text(f.message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .center, spacing: 8) {
                Text(QuestionPicker.hint(multi: item.multiSelect, typing: picker.custom != nil,
                                         sending: model.answeringQuestion == question.id))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                buttons
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tone.opacity(0.05)))
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tone.opacity(0.4), lineWidth: 1))
        // 키 받개 — 목록을 고르는 동안 첫 응답자 (직접 입력 칸이 열리면 그 칸에 넘긴다)
        .background(ApprovalKeys(active: picker.custom == nil, onKey: press, ticket: keyTicket))
        // 선택지 누름 — 글을 끌어 고르는 것과 가른다 (선택 가능한 글 뷰가 마우스를 받아 제스처는 못 쓴다)
        .background(OptionClicks(onChoose: { n in
            choose(n)
            keyTicket += 1
        }))
    }

    /* 선택지 줄 — 단추 대신 누름 감시 (변경, 2026-11-25)
     * 변경 전 정책: 줄 전체가 Button 이었고 이름·설명이 그 안에 있었다. 단추 안 글은 선택을 지원하지 않아(Apple 문서) 드래그 복사가 안 됐다.
     * 변경 후 정책: 줄은 HStack 이고 이름·설명은 선택 가능한 Text 다 — 드래그는 글을 고른다. 누름(4pt 안 움직이고 놓음)은 줄마다 깔린
     *   OptionRowArea 의 범위와 앱 이벤트 감시(OptionClicks)로 판정한다. 선택 가능한 글 뷰가 마우스를 자기가 받아 SwiftUI 제스처는 못 받는다.
     *   보내는 중에는 흐리게만 보이고 choose 가 막는다. 누른 뒤에는 키 받개가 첫 응답자를 다시 가져온다(keyTicket).
     * 변경 이유: 소유자 2026-11-25 "질문창에 표시되는 것들도 드래그 복사 가능 하도록". xita 웹 질문 카드도 같은 변경.
     * 영향 범위: 질문 카드의 선택지 줄(에이전트 대화 창·제품 화면 채팅). 확인 카드 줄은 그대로 단추다. */
    private func row(_ n: Int, label: String, detail: String?, check: Bool?, bold: Bool, tone: Color, rec: Bool = false) -> some View {
        let on = picker.pick == n
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tone)
                .opacity(on ? 1 : 0)
            Text("\(n)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 12)
            if let check {
                Image(systemName: check ? "checkmark.square.fill" : "square")
                    .foregroundStyle(check ? tone : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(label)
                        .font(.callout)
                        .fontWeight(bold || on ? .semibold : .regular)
                        .textSelection(.enabled)
                    if rec {
                        Text("추천")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(tone.opacity(0.16)))
                            .foregroundStyle(tone)
                    }
                }
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? tone.opacity(0.16) : Color.clear))
        .background(OptionRowArea(number: n))
        .opacity(model.answeringQuestion != nil ? 0.6 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(on || check == true ? .isSelected : [])
        .accessibilityAction { choose(n) }
    }

    /// 카드 아래 단추 (QuestionPicker.canConfirm 주석)
    @ViewBuilder private var buttons: some View {
        let sending = model.answeringQuestion != nil
        HStack(spacing: 6) {
            if picker.custom != nil {
                Button("목록으로") { picker.custom = nil; keyTicket += 1 }
            } else {
                if picker.index > 0 {
                    Button("이전") { press(.left); keyTicket += 1 }
                }
                Button("답하지 않기") { press(.escape) }
            }
            Button("확정") {
                guard !sending else { return }
                act(picker.confirm(in: question))
                keyTicket += 1
            }
            .buttonStyle(.borderedProminent)
            .disabled(!picker.canConfirm(in: question))
        }
        .controlSize(.small)
        .disabled(sending)
    }

    private func press(_ key: ApprovalPicker.Key) {
        guard model.answeringQuestion == nil, picker.custom == nil else { return }
        act(picker.press(key, in: question))
    }

    private func choose(_ n: Int) {
        guard model.answeringQuestion == nil else { return }
        act(picker.choose(n, in: question))
    }

    private func act(_ e: QuestionPicker.Effect) {
        switch e {
        case let .send(answers): model.answerQuestion(question, answers)
        case .dismiss: model.answerQuestion(question, nil)
        case .ignore, .move: break
        }
    }
}

/// 이 제품의 소유자 승인 요청 (출시·배포). 승인하면 데몬이 바로 실행한다
struct OwnerBar: View {
    @EnvironmentObject var model: ChatSession
    @State private var confirm: OwnerRequest?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.ownerRunning, id: \.request.id) { r in
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("실행 중 · \(r.request.label)").font(.headline).lineLimit(1)
                        Text(r.last).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.12)))
            }
            ForEach(model.ownerPending) { a in
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("승인 요청 · \(a.label)").font(.headline).lineLimit(1)
                        if let d = a.detail {
                            Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(d)
                        }
                    }
                    Spacer()
                    Button("거절", role: .destructive) { Task { await model.decide(a, approve: false) } }
                    Button("승인하고 실행") { confirm = a }.buttonStyle(.borderedProminent)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .confirmationDialog(
            confirm?.action == "deploy" && confirm?.track == "production"
                ? "프로덕션 배포를 승인합니다. 지금 빌드하고 Play 에 올립니다."
                : confirm?.action == "store.listing"
                    ? "스토어 등록정보 업로드를 승인합니다. 검토 뒤 스토어에 반영됩니다." : "승인하면 바로 실행합니다.",
            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            presenting: confirm
        ) { a in
            Button("승인하고 실행") { Task { await model.decide(a, approve: true) } }
            Button("취소", role: .cancel) {}
        }
    }
}

/* 다시 누르면 닫히는 상자 단추 (새)
 * 변경 전 정책: 상자가 열린 채 그 단추를 다시 누르면 바깥 누름으로 닫혔다가 단추 동작으로 바로 다시 열렸다.
 * 변경 후 정책: 상자가 막 닫힌 직후(0.3초 안)의 단추 누름은 다시 열지 않는다 — 한 번 더 누르면 닫힌다.
 * 변경 이유: 메트릭·브랜치·경로 상자를 토글로 (소유자 2026-11-04).
 * 영향 범위: 채팅 상태 줄의 상자 단추들. 바깥 누름·Esc 로 닫히는 것은 그대로. */
struct PopoverButton<Label: View, Content: View>: View {
    let help: String
    @ViewBuilder let label: () -> Label
    /// 인자는 상자를 닫는 함수
    @ViewBuilder let content: (_ close: @escaping () -> Void) -> Content
    @State private var open = false
    @State private var closedAt = Date.distantPast

    var body: some View {
        Button {
            if Date().timeIntervalSince(closedAt) > 0.3 { open.toggle() }
        } label: { label() }
        .buttonStyle(.borderless)
        .help(help)
        .popover(isPresented: $open, arrowEdge: .top) { content { open = false } }
        .onChange(of: open) { _, now in if !now { closedAt = Date() } }
    }
}

/// 상태 줄의 메트릭 단추 (컨텍스트 링). 누르면 턴 메트릭·컨텍스트·모델을 모두 보인다
struct MetricsButton: View {
    @EnvironmentObject var model: ChatSession

    var body: some View {
        let s = model.status
        let pct = s.ctx_window > 0 ? Int(s.ctx_used * 100 / s.ctx_window) : nil
        PopoverButton(help: "\(pct.map { "컨텍스트 \($0)% · " } ?? "")메트릭 (시간 · TTFT · TPS · 토큰 · 캐시)") {
            ContextRing(percent: pct)
        } content: { _ in
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                MetricsView(turn: model.turn, status: s, now: ctx.date)
            }
        }
    }
}

/// 채팅 폴더에서 git 을 바로 부른다 (xita 데스크탑은 git 을 앱 안에서 직접 쓴다)
private func chatGit(_ dir: String, _ args: [String]) -> (ok: Bool, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["git", "-C", dir] + args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (false, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

/* 브랜치 고르기 (새)
 * 변경 전 정책: 상태 줄 브랜치는 이름만 보였다.
 * 변경 후 정책: 누르면 그 폴더 저장소의 로컬 브랜치 목록. 지금 브랜치는 ✓ 와 강조색, 다른 브랜치를 누르면 git switch 한다.
 *   git 이 거절하면 (커밋 안 한 변경이 덮이는 경우 등) 그 출력을 상자에 보이고 브랜치는 그대로다. 응답 중에는 바꾸지 않는다.
 * 변경 이유: 상태 줄에서 브랜치를 보고 바로 바꾸게 (소유자 2026-11-04).
 * 영향 범위: 이 채팅 폴더 저장소의 HEAD·작업 트리. 원격·새 브랜치 만들기는 하지 않는다. xita 웹과 같은 동작. */
struct BranchButton: View {
    @EnvironmentObject var model: ChatSession

    var body: some View {
        PopoverButton(help: "git 브랜치 (눌러서 바꾸기)") {
            Label {
                Text(model.status.branch).foregroundStyle(.primary)
            } icon: {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.accentColor)
            }
            .lineLimit(1)
        } content: { close in
            BranchList(cwd: model.status.cwd, close: close)
        }
    }
}

private struct BranchList: View {
    @EnvironmentObject var model: ChatSession
    let cwd: String
    let close: () -> Void
    @State private var current = ""
    @State private var branches: [String] = []
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.busy ? "응답 중에는 브랜치를 바꾸지 않습니다" : "브랜치 바꾸기")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 2)
            if branches.isEmpty {
                Text(note ?? "불러오는 중…").font(.callout).foregroundStyle(.secondary).padding(8)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(branches, id: \.self) { b in
                        Button { switchTo(b) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark").opacity(b == current ? 1 : 0)
                                Text(b).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .fontWeight(b == current ? .semibold : .regular)
                            .foregroundStyle(b == current ? Color.accentColor : .primary)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(b == current || model.busy)
                    }
                }
            }
            .frame(maxHeight: 320)
            if let note, !branches.isEmpty {
                Text(note).font(.caption).foregroundStyle(.red).padding(8).frame(maxWidth: 320, alignment: .leading)
            }
        }
        .padding(8)
        .frame(minWidth: 220)
        .task { load() }
    }

    private func load() {
        let dir = cwd
        Task.detached {
            let cur = chatGit(dir, ["rev-parse", "--abbrev-ref", "HEAD"])
            let list = chatGit(dir, ["branch", "--format=%(refname:short)"]).out.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("(") }
            await MainActor.run {
                current = cur.ok ? cur.out.trimmingCharacters(in: .whitespacesAndNewlines) : ""
                branches = list
                if list.isEmpty { note = cur.ok ? "로컬 브랜치가 없습니다" : "git 저장소가 아닙니다" }
            }
        }
    }

    private func switchTo(_ b: String) {
        guard !model.busy else { return }
        let dir = cwd
        Task.detached {
            let r = chatGit(dir, ["switch", b])
            await MainActor.run {
                if r.ok {
                    model.status.branch = b
                    close()
                } else {
                    note = "바꾸지 못했습니다 — \(r.out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))"
                }
            }
        }
    }
}

/// 상태 줄 경로: 누르면 전체 경로 상자, 상자를 누르면 복사
struct PathButton: View {
    @EnvironmentObject var model: ChatSession

    var body: some View {
        let cwd = model.status.cwd
        PopoverButton(help: "전체 경로 보기") {
            Label {
                Text(cwd).foregroundStyle(.primary.opacity(0.85)).lineLimit(1).truncationMode(.head)
            } icon: {
                Image(systemName: "folder").foregroundStyle(Color.secondary)
            }
        } content: { close in
            PathCopy(path: cwd) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(cwd, forType: .string)
                close()
            }
        }
    }
}

/// 경로 상자 내용: 전체 경로 + "눌러서 복사"
struct PathCopy: View {
    let path: String
    let copy: () -> Void

    /* 경로 상자 크기 (변경, 2026-11-19)
     * 변경 전 정책: 폭 480 에 줄 수 제한이 없어, 긴 경로는 상자가 가로로 넓고 세로로 길게 떴다.
     * 변경 후 정책: 폭 360, 경로는 최대 두 줄(가운데 줄임). 전체 경로는 도움말과 복사에 그대로 남는다.
     * 변경 이유: 채팅 하단 경로 popover 가 너무 크다 (사용자 처리메모 9, 2026-11-19).
     * 영향 범위: 이 상자 표시만. 복사 값은 원문 경로 그대로. */
    var body: some View {
        Button(action: copy) {
            VStack(alignment: .leading, spacing: 4) {
                Text(path).font(.callout.monospaced())
                    .lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Text("눌러서 복사").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 360, alignment: .leading)
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(path)
    }
}

/* 컨텍스트 링 (새)
 * 변경 전 정책: 상태 줄에 모델·API 글자와 게이지 아이콘 + "ctx N%" 글자를 보였다.
 * 변경 후 정책: 컨텍스트를 채운 만큼 원형 진행 링 하나. 60% 미만 초록, 80% 미만 노랑, 그 위 빨강. 모르면 빈 링.
 * 변경 이유: 입력창 아래는 아이콘만으로 충분하다 (소유자 2026-11-04).
 * 영향 범위: 채팅 상태 줄. 메트릭 상자는 그대로 (링을 누르면 뜬다). */
struct ContextRing: View {
    let percent: Int?

    var body: some View {
        let p = Double(min(max(percent ?? 0, 0), 100)) / 100
        let color: Color = percent == nil ? .secondary : p >= 0.8 ? .red : p >= 0.6 ? .yellow : .green
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.3), lineWidth: 2)
            Circle().trim(from: 0, to: p).stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 13, height: 13)
        .padding(2)
        .contentShape(Rectangle())
    }
}

struct MetricsView: View {
    let turn: TurnMetrics?
    let status: Status
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(turn == nil ? "아직 턴이 없습니다" : turn!.running ? "지금 턴" : "마지막 턴").font(.headline)
            ForEach(Array((turn?.rows(now: now) ?? []).enumerated()), id: \.offset) { _, r in row(r.0, r.1) }
            Divider()
            if status.ctx_window > 0 {
                row("컨텍스트", "\(status.ctx_used * 100 / status.ctx_window)% · \(TurnMetrics.commas(status.ctx_used)) / \(TurnMetrics.commas(status.ctx_window))")
                Divider()
            }
            row("모델", status.provider.isEmpty ? "없음" : "\(status.provider) › \(status.model)")
            row("API", status.api.isEmpty ? "-" : status.api)
            row("추론 강도", status.effort)
        }
        .font(.callout)
        .padding(12)
        .frame(minWidth: 260)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(.secondary)
            Spacer(minLength: 16)
            Text(v).monospacedDigit()
        }
    }
}

/// 붙인 그림 미리보기 (누르면 뺀다)
struct AttachmentStrip: View {
    @EnvironmentObject var model: ChatSession

    var body: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(model.attachments) { a in
                    if let data = Data(base64Encoded: a.data), let img = NSImage(data: data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .topTrailing) {
                                Button {
                                    model.attachments.removeAll { $0 == a }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.borderless)
                            }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
    }
}

/* 대화 내역 (분리·정리, 2026-11-13)
 * 변경 전 정책: 내역이 ChatView 안에 있어 입력창 글자(input)가 바뀔 때마다 보이는 줄이 모두 다시 평가·재파싱됐다. 줄은 창 왼쪽
 *   기준 최대 860 폭이었고, 말을 보낸 뒤 첫 글자가 오기 전(도구 실행 중 포함)에는 내역에 아무 표시가 없었다.
 *   맨 아래로 단추는 오른쪽 아래 구석에 갑자기 나타났다.
 * 변경 후 정책: 내역을 따로 뷰(ChatLog)로 둬 대화(model)가 바뀔 때만 다시 그린다. 줄은 최대 760 폭 가운데 칼럼으로
 *   배치한다. 응답을 기다리는 동안 맨 끝에 세 점 '생각 중' 표시가 뜬다. 맨 아래로 단추는 칼럼 가운데 아래에 부드럽게 뜨고 진다.
 * 변경 이유: 채팅 UI/UX 완성도와 렌더링 성능 개선 (소유자 2026-11-13).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 내역 배치·표시. 따라 내려가기 규칙(맨 아래 80pt 안이면 따라감 · 내가 보낸 말이면
 *   늘 내려감)은 그대로. */
struct ChatLog: View {
    @EnvironmentObject var model: ChatSession
    /// 빈 대화에 보일 안내
    let placeholder: String
    /// 맨 아래를 보고 있는가 — 응답이 늘어날 때 따라 내려갈지 정한다 (위로 올려 읽는 중이면 끌어내리지 않는다)
    @State private var atBottom = true
    /// 줄의 '다시 쓰기' 단추가 부르는 동작 묶음 — 한 번 만든 같은 객체라 줄을 다시 그리게 만들지 않는다
    @State private var actions = ChatActions()
    /// 앱이 준 경로 링크 열 곳 (한 번 읽어 동작 묶음에 넘긴다 — 줄마다 읽지 않는다)
    @Environment(\.chatOpenFile) private var openFileHandler
    /// 앱이 준 링크 열 곳 (사이드바 브라우저)
    @Environment(\.chatOpenURL) private var openURLHandler

    /* 턴 과정 접기·변경 파일·진행 줄 (새, 2026-11-14)
     * 변경 전 정책: 대화 줄을 모두 그대로 늘어놓았다. 응답을 기다리는 동안은 끝에 세 점만 떴다(도구·생각이 끝에 있을 때).
     * 변경 후 정책: 그릴 때 턴 배치(ChatRules.turnPlan)를 한 번 만든다 — 턴의 첫 과정 항목 앞에 과정 머리("작업 중 · {dur}" /
     *   "{dur} 작업함" / "작업 과정", 누르면 열고 닫음), 접힌 과정 항목은 숨기고, 끝난 턴의 마지막 답 아래에 변경 파일 줄을 둔다.
     *   응답 중이고 확인 카드가 없으면 맨 아래에 "작업 중 · m:ss"(1초마다)를 둔다(첫 글자 전·도구 중이면 세 점과 함께).
     *   미니맵은 보이는 줄만 표시한다.
     * 변경 이유: 긴 작업 과정을 접어 두고 변경 파일과 진행 시간을 한눈에 볼 수 있게 (소유자 2026-11-14).
     * 영향 범위: 대화 내역 배치. 대화 데이터·따라 내려가기 규칙은 그대로. */
    var body: some View {
        let plan = ChatRules.turnPlan(model.items, busy: model.busy, overrides: model.turnOpen)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.items.isEmpty, !model.loadingTranscript {
                        Text(placeholder)
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach($model.items) { $item in
                        if let h = plan.headers[item.id] {
                            TurnHeaderRow(header: h) { model.turnOpen[h.key] = !h.open }
                                .chatColumn()
                        }
                        if !plan.hidden.contains(item.id) {
                            ChatRow(item: $item,
                                    live: model.busy && item.id == model.items.last?.id,
                                    last: item.id == model.items.last?.id,
                                    turnCopy: plan.turnCopy.contains(item.id),
                                    canFork: plan.fork == item.id,
                                    canRetry: plan.retry == item.id)
                                .id(item.id)
                        }
                        if let changes = plan.changes[item.id] {
                            ChangedFilesRow(changes: changes).chatColumn()
                        }
                    }
                    // 확인·질문 카드가 떠 있으면 진행 줄을 숨긴다 (카드가 기다림을 보인다)
                    if model.busy, model.approvals.isEmpty, model.questions.isEmpty {
                        WorkingLine(since: model.turn?.started ?? Date(), waiting: waiting).chatColumn()
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.top, 18)
                .padding(.bottom, 12)
                /* 맨 아래 판정 — 실제 스크롤 뷰에서 읽는다 (재변경, 2026-11-13)
                 * 변경 전 정책: 내용 GeometryReader 의 preference(내용 맨 아래 좌표)로 판정했다. macOS ScrollView 는 스크롤해도 그 값을
                 *   다시 보내지 않아(확인: 처음 한 번 0 만 옴) 판정이 처음 값에 묶였다 — 위로 올려도 ↓ 단추가 안 떴고, 응답 중엔 계속 따라 내려갔다.
                 * 변경 후 정책: ScrollBottomReader 가 NSScrollView 에서 맨 아래까지 남은 거리와 '사람이 스크롤했나'를 직접 준다.
                 *   사람이 올리거나 내렸으면 80pt 안인지로 다시 판정한다(올리면 ↓ 단추가 뜨고 따라가기를 멈춘다). 사람이 아닌 변화(응답이
                 *   늘어남·줄 높이 추정이 바뀜·따라가기 스크롤)는 판정을 끄지 않는다 — 맨 아래에 붙어 있었으면 다시 맨 아래로 붙이고,
                 *   떨어져 있었는데 내용이 줄어 맨 아래가 보이면 붙은 것으로 본다.
                 * 변경 이유: 위로 스크롤해도 ↓ 단추가 안 뜬다 (소유자 2026-11-13).
                 * 영향 범위: 대화 내역 따라 내려가기·↓ 단추 판정만. */
                .background(ScrollBottomReader { distance, byUser in
                    switch ChatLog.follow(distance: distance, byUser: byUser, atBottom: atBottom) {
                    case .setAtBottom(let bottom): atBottom = bottom
                    case .stickToEnd: proxy.scrollTo("end", anchor: .bottom)
                    case .none: break
                    }
                })
            }
            .onChange(of: scrollKey) { _, _ in
                // 맨 아래를 보고 있을 때만 따라 내려간다. 내가 방금 보낸 말이면 늘 내려간다
                // 애니메이션 없이 — 글 조각(60ms)마다 애니메이션이 겹치면 화면이 출렁인다 (예전 규칙 그대로)
                if model.items.last?.kind == .user {
                    /* 보낸 말은 한 번 더 내려 붙는다 (변경, 2026-11-30)
                     * 변경 전 정책: 한 번만 scrollTo 했다. LazyVStack 은 새 줄의 높이를 늦게 정하므로, 긴 말을 보내면
                     *   그 줄이 자리 잡기 전 위치로 내려가 방금 보낸 말이 화면 아래로 남을 수 있었다.
                     * 변경 후 정책: 대화를 열 때와 같은 toEnd 를 쓴다(즉시 + 0.15초 뒤 한 번 더).
                     * 변경 이유: 채팅을 보내면 맨 아래로 이동하게 (소유자 2026-11-30).
                     * 영향 범위: 내가 보낸 말이 끝에 왔을 때의 스크롤만. 응답이 흐르는 동안은 아래 규칙 그대로. */
                    toEnd(proxy)
                } else if atBottom {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            // 채팅에 들어올 때·대화를 바꿀 때는 맨 아래(최신 응답)로 (예전 규칙 그대로)
            .onChange(of: model.sessionID) { toEnd(proxy) }
            .onAppear { toEnd(proxy) }
            /* 내역을 읽어 오는 동안 진행 표시 (새, 2026-11-30) — 웹과 같은 자리·같은 뜻.
             * 빈 대화에 안내 문구만 보여 멈춘 것처럼 보이던 문제를 없앤다. 누름을 막지 않는다. */
            .overlay(alignment: .top) {
                if model.loadingTranscript {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("대화 불러오는 중…")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.loadingTranscript)
            .overlay(alignment: .bottom) {
                if !atBottom {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                            .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor)))
                            .shadow(color: .black.opacity(0.14), radius: 4, y: 1)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("맨 아래로")
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            // ↓ 단추만 부드럽게 뜨고 진다 (판정 바꿈 전체에 애니메이션을 걸면 내역 배치까지 출렁였다)
            .animation(.easeOut(duration: 0.15), value: atBottom)
            .overlay(alignment: .trailing) {
                if model.items.count > 4 {
                    // 오른쪽 끝 5px 은 패널 분리선 잡는 자리(ProductWorkspace PaneDivider, 경계 양쪽 5px) — 미니맵이 그 밑에 깔리지 않게
                    // 비켜 둔다. 미니맵 안쪽 여백 5 + 여기 4 = 가장자리에서 9 부터 (글 칼럼 여백 20 과는 겹침을 최소로)
                    // 높이는 대화 영역만큼만 준다 — 미니맵이 영역 밖으로 넘쳐 잘리지 않게 (처리메모 13)
                    GeometryReader { geo in
                        ChatMinimap(items: plan.hidden.isEmpty ? model.items : model.items.filter { !plan.hidden.contains($0.id) },
                                    proxy: proxy, available: geo.size.height)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .frame(width: 26)
                    .padding(.trailing, 4)
                }
            }
        }
        .environment(\.chatActions, actions)
        // 대화 객체가 바뀌면(제품 전환 등) 다시 연결한다 — onAppear 한 번만 걸면 옛 대화에 채워질 수 있다
        .task(id: ObjectIdentifier(model)) {
            let session = model
            actions.fillInput = { [weak session] text in session?.draft = text }
            actions.turnText = { [weak session] id in session?.turnAnswers(of: id) ?? "" }
            actions.fork = { [weak session] in session?.fork() }
            actions.retry = { [weak session] in session?.retryLast() }
            actions.quote = { [weak session] text in session?.quote(text) }
            // 앱이 준 곳은 고정된 화면(제품 화면 탐색기)을 부르므로 한 번 넘기면 된다
            actions.openFile = openFileHandler
            actions.openURL = openURLHandler
        }
    }

    /// 스크롤 읽기 결과로 할 일
    enum FollowAction: Equatable {
        case none
        /// 맨 아래 판정을 바꾼다 (↓ 단추·따라가기)
        case setAtBottom(Bool)
        /// 맨 아래에 붙어 있었는데 떨어졌다 — 다시 맨 아래로 붙인다
        case stickToEnd
    }

    /// 맨 아래까지 남은 거리·사람 스크롤 여부·지금 판정으로 할 일을 정한다 (위 '맨 아래 판정' 주석의 규칙)
    static func follow(distance: CGFloat, byUser: Bool, atBottom: Bool) -> FollowAction {
        let bottom = distance < 80
        if byUser { return bottom != atBottom ? .setAtBottom(bottom) : .none }
        if atBottom { return distance > 1 ? .stickToEnd : .none }
        return bottom ? .setAtBottom(true) : .none
    }

    /// 응답을 기다리는 중인가 — 보낸 뒤 첫 글자 전, 또는 도구·생각이 끝에 있을 때 (답 글이 흐르면 글이 곧 진행 표시)
    private var waiting: Bool {
        guard model.busy else { return false }
        guard let last = model.items.last else { return true }
        return last.kind != .assistant || last.text.isEmpty
    }

    /// 항목 수 + 마지막 항목 글 길이 + 응답 중 — 새 줄·흐르는 응답·생각 중 표시가 모두 바꾼다
    /// (대화 전체를 비교하지 않는다. utf8 길이는 글자 수 세기와 달리 바로 나온다)
    private var scrollKey: [Int] {
        [model.items.count, model.items.last?.text.utf8.count ?? 0, model.busy ? 1 : 0]
    }

    /// 맨 아래로 — 그린 뒤 한 번 더 (대화가 늦게 채워지거나 줄 높이가 늦게 정해져도)
    private func toEnd(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("end", anchor: .bottom)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { proxy.scrollTo("end", anchor: .bottom) }
    }
}

/// 응답을 기다리는 동안 내역 맨 끝에 뜨는 세 점 '생각 중' 표시
struct TypingIndicator: View {
    @State private var on = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 6, height: 6)
                    .opacity(on ? 0.9 : 0.25)
                    .animation(.easeInOut(duration: 0.55).repeatForever().delay(Double(i) * 0.18), value: on)
            }
        }
        .padding(.vertical, 6)
        .onAppear { on = true }
        .accessibilityLabel("응답 기다리는 중")
    }
}

struct ChatRow: View {
    @Binding var item: ChatItem
    /// 응답 중인 마지막 답 (html·svg 미리보기를 미룬다)
    var live = false
    /// 대화의 마지막 줄 — 답의 복사 단추를 마우스 없이도 항상 보인다
    var last = false
    /// 답이 둘 이상인 턴의 마지막 답 — 턴 복사 단추를 단다
    var turnCopy = false
    /// 대화의 마지막 답(응답 중 아님) — 갈라치기 단추를 단다
    var canFork = false
    /// 마지막 턴을 끝낸 오류 — 다시 시도·복사 단추를 단다
    var canRetry = false
    @Environment(\.chatActions) private var actions
    /// 줄에 마우스가 올라와 있는가 — 복사·다시 쓰기 단추를 보인다
    @State private var hovered = false
    @State private var copied = false
    @State private var turnCopied = false
    /* 채팅 글자 크기 (새)
     * 변경 전 정책: 대화 글자 크기는 고정이었다.
     * 변경 후 정책: 머리줄 ± 버튼이 xita.chat.fontScale(0.8~1.6)을 저장하고 대화 내역이 그 배율을 따른다.
     * 변경 이유: 채팅 내역 글자 크기를 버튼으로 조절하게 (소유자 2026-11-10).
     * 영향 범위: 대화 표시만. 입력창·머리줄·상태 줄은 그대로. */
    @AppStorage("xita.chat.fontScale") private var fontScale: Double = 1.0

    /* 줄 모양 (변경, 2026-11-13)
     * 변경 전 정책: 줄은 창 왼쪽 기준 최대 860 폭. 내 말은 13pt 말풍선, 답 복사는 우클릭 메뉴에만 있었다. 생각·안내·오류는 옅은
     *   글 한 줄(오류는 빨간 글)이었다.
     * 변경 후 정책: 가운데 760 칼럼. 내 말은 14pt 말풍선(칼럼의 80% 까지) 아래에 [복사 · 다시 쓰기], 답 아래에 [복사] 단추가
     *   마우스를 올리면 뜬다(마지막 답은 늘 보인다, 단추 자리는 늘 비워 둬 흔들리지 않는다). 다시 쓰기는 그 말을 입력창에 채운다
     *   (보내지 않는다). 생각은 '생각' 접힘 + 왼쪽 가는 선, 도구 묶음은 아이콘(실패가 있으면 경고), 안내는 i 아이콘, 오류는 옅은
     *   빨간 판에 경고 아이콘.
     * 변경 이유: 채팅 UI/UX 가독성과 조작성 개선 (소유자 2026-11-13).
     * 영향 범위: 대화 줄 표시와 줄 단추만. 대화 데이터·도구 묶음 규칙은 그대로. */
    /* 줄 머리·단추 (변경, 2026-11-14)
     * 변경 전 정책: 생각 머리는 늘 "생각". 오류 카드에는 단추가 없었다. 답 아래는 [복사] 만, 우클릭 메뉴는 글 상자 기본뿐이었다.
     * 변경 후 정책: 생각 머리는 응답 중 "생각 중 — {마지막 줄 앞 60자}", 끝나면 "{dur} 생각함", 시간을 모르면 "생각".
     *   마지막 턴을 끝낸 오류 카드에 [다시 시도 · 복사]. 답이 둘 이상인 턴의 마지막 답에 [턴 복사], 대화의 마지막 답에 [이 대화 갈라치기].
     *   답을 우클릭하면 "입력창에 인용"(답 전체 — 글을 고른 채 서식 글 위에서 누르면 고른 글만, RichText 메뉴).
     * 변경 이유: 턴 복사·다시 시도·갈라치기·인용 등 턴 단위 조작을 바로 실행할 수 있게 (소유자 2026-11-14).
     * 영향 범위: 대화 줄 표시·줄 단추. 대화 데이터는 그대로. */
    var body: some View {
        switch item.kind {
        case .user:
            VStack(alignment: .trailing, spacing: 4) {
                Text(item.text)
                    .font(.system(size: 14 * fontScale))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                    )
                    .frame(maxWidth: ChatLayout.column * 0.8, alignment: .trailing)
                rowActions(edit: true)
            }
            .chatColumn(.trailing)
            .onHover { hovered = $0 }
        case .assistant:
            VStack(alignment: .leading, spacing: 4) {
                MarkdownView(text: item.text, live: live)
                rowActions(edit: false)
            }
            .chatColumn()
            .onHover { hovered = $0 }
            .contextMenu {
                Button("입력창에 인용") { actions?.quote(item.text) }
            }
        case .reasoning:
            DisclosureGroup {
                Text(item.text)
                    .font(.system(size: 12.5 * fontScale))
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 2)
                    }
                    .padding(.top, 4)
            } label: {
                Label(ChatRules.reasoningTitle(item.text, live: live, durationMs: item.durationMs), systemImage: "brain")
                    .font(.system(size: 12 * fontScale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .chatColumn()
        case .notice:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle")
                Text(item.text).textSelection(.enabled)
            }
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(.secondary)
            .chatColumn()
        case .error:
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(item.text).foregroundStyle(.primary).textSelection(.enabled)
                }
                if canRetry {
                    HStack(spacing: 12) {
                        Button { actions?.retry() } label: { Label("다시 시도", systemImage: "arrow.clockwise") }
                            .help("이 턴의 내 말을 다시 보냅니다 (그림 없이)")
                        Button { copy(item.text) } label: {
                            Label(copied ? "복사함" : "복사", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .help("오류 내용 복사")
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12 * fontScale))
                    .padding(.leading, 22)
                }
            }
            .font(.system(size: 13 * fontScale))
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.red.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.red.opacity(0.25)))
            .chatColumn()
        case .tool:
            toolContent.chatColumn()
        }
    }

    /// 줄 아래 작은 단추들 — 자리는 늘 비워 두고(흔들림 없음) 마우스를 올리거나 마지막 답이면 보인다. 응답 중인 답에는 안 보인다.
    /// 시각은 늘 보인다 (단추와 달리 hover 게이트 밖) — 나중에 봐도 언제 쓴 말인지 알게
    @ViewBuilder private func rowActions(edit: Bool) -> some View {
        let show = !live && (hovered || copied || turnCopied || (last && !edit))
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                RowActionButton(icon: copied ? "checkmark" : "doc.on.doc", help: copied ? "복사됨" : "복사", tint: copied ? .green : nil) {
                    copy(item.text)
                }
                if edit {
                    RowActionButton(icon: "pencil", help: "다시 쓰기 — 이 말을 입력창에 채웁니다 (보내지는 않습니다)") {
                        actions?.fillInput(item.text)
                    }
                }
                if !edit, turnCopy {
                    RowActionButton(icon: turnCopied ? "checkmark" : "square.on.square", help: turnCopied ? "복사됨" : "턴 복사 — 이 턴의 답을 모두 복사",
                                    tint: turnCopied ? .green : nil) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(actions?.turnText(item.id) ?? item.text, forType: .string)
                        turnCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { turnCopied = false }
                    }
                }
                if !edit, canFork {
                    RowActionButton(icon: "arrow.triangle.branch", help: "이 대화 갈라치기 — 지금까지를 새 대화로 복사해 거기서 이어갑니다") {
                        actions?.fork()
                    }
                }
            }
            .frame(height: 22)
            .opacity(show ? 1 : 0)
            .allowsHitTesting(show)
            .animation(.easeOut(duration: 0.12), value: show)
            if let at = item.at {
                Text(ChatRules.when(at))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 글을 클립보드로 (잠깐 "복사됨" 표시)
    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
    }

    @ViewBuilder private var toolContent: some View {
        switch item.kind {
        case .tool:
            /* 도구 묶음 (이식): 연속 도구를 "도구 N개 · M개 실패" 한 줄로 접고 펼치면 옅은 줄들이 나온다 (CLI 와 같다).
             *   낱줄(옛 형식)은 그대로 옅게만 보인다. 긴 결과는 줄 안에서 또 펼쳐 본다. */
            if item.children.isEmpty {
                Text(item.text).font(.system(size: 10 * fontScale, design: .monospaced)).foregroundStyle(.secondary)
            } else {
                DisclosureGroup(isExpanded: $item.open) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach($item.children) { $child in
                            ToolLine(item: $child, fontScale: fontScale)
                        }
                    }
                    .padding(.leading, 6)
                    .padding(.vertical, 2)
                } label: {
                    Label {
                        Text(item.text)
                    } icon: {
                        Image(systemName: toolFailed ? "exclamationmark.triangle" : "wrench.and.screwdriver")
                            .foregroundStyle(toolFailed ? Color.orange : Color.secondary)
                    }
                    .font(.system(size: 12 * fontScale))
                    .foregroundStyle(.secondary)
                }
            }
        default:
            EmptyView()
        }
    }

    /// 묶음 안에 실패한 도구가 있는가
    private var toolFailed: Bool {
        item.children.contains { $0.kind == .error }
    }
}

/// 줄 아래 작은 아이콘 단추 (복사 · 다시 쓰기)
private struct RowActionButton: View {
    let icon: String
    let help: String
    var tint: SwiftUI.Color?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? (hover ? Color.primary : Color.secondary))
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hover ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

/* 대화 미니맵 — 오른쪽 얇은 표시 줄. 표시를 누르면 그 메시지로 간다
 * 표시: 내 말 강조색(길게) · 답 회색 · 오류 빨강 · 도구 주황 · 생각 보라. 대화가 길면 건너뛰어 최대 40개만.
 * 표시에 마우스를 대면 그 메시지 미리보기(종류 · 첫 세 줄)가 옆에 뜬다 (소유자 2026-11-12). */
struct ChatMinimap: View {
    let items: [ChatItem]
    let proxy: ScrollViewProxy
    /// 미니맵이 쓸 수 있는 높이(대화 영역). 모르면 예전처럼 고정 줄 높이를 쓴다
    var available: CGFloat = .infinity
    @State private var hovered: UUID?

    private struct Mark: Identifiable {
        let id: UUID
        let kind: ChatItem.Kind
        let color: Color
        let height: CGFloat
        let tip: String
        /// 미리보기에 보일 본문 (첫 세 줄)
        let preview: String
    }

    /// 표시 하나의 기본 줄 높이 — 미리보기 위치를 계산하는 데도 쓴다
    private static let rowH: CGFloat = 16
    private static let gap: CGFloat = 3

    /* 미니맵 높이 맞춤 (새, 2026-11-19)
     * 변경 전 정책: 표시마다 고정 16pt 줄 + 3pt 간격이라 40개면 767pt — 대화 영역보다 길면 위아래로 넘쳐 잘렸다.
     * 변경 후 정책: 가용 높이를 받아 (1) 누를 수 있는 최소 자리(7pt)로 들어가는 개수만큼만 표시를 고르고
     *   (2) 그래도 넘치면 줄 높이·간격을 비율로 줄인다. 미리보기 위치도 같은 값을 쓴다.
     * 변경 이유: 미니맵이 길어지면 채팅 응답 영역을 벗어나 잘린다 (사용자 처리메모 13, 2026-11-19).
     * 영향 범위: 미니맵 표시 개수·크기만. 누르면 그 메시지로 가는 동작과 색 규칙은 그대로. */
    /// 가용 높이에 맞는 표시 수·줄 높이·간격·캡슐 비율
    static func layout(count: Int, available: CGFloat) -> (limit: Int, rowH: CGFloat, gap: CGFloat, scale: CGFloat) {
        let pad: CGFloat = 10
        let minSlot: CGFloat = 7 // 표시 하나가 눌릴 수 있는 최소 자리(줄 6 + 간격 1)
        guard available.isFinite, count > 0 else { return (min(count, 40), rowH, gap, 1) }
        let room = max(minSlot, available - pad)
        let limit = max(1, min(40, min(count, Int(room / minSlot))))
        let baseNeed = CGFloat(limit) * (rowH + gap) - gap
        if baseNeed <= room { return (limit, rowH, gap, 1) }
        let unit = room / CGFloat(limit)
        let g = min(gap, max(1, unit * 0.16))
        let row = max(2, unit - g)
        return (limit, row, g, row / rowH)
    }

    /* 표시 만들기 (성능, 2026-11-13 검토)
     * 변경 전 정책: 그릴 때마다 모든 메시지의 글 전체를 줄로 두 번씩 나눠 표시를 만들었고, 한 번 그리는 데 3~4번 다시 만들었다 —
     *   응답 조각(60ms)마다 대화 전체 길이만큼 일했다. 툴팁 첫 줄도 80자로 안 잘렸다(prefix 가 빈 글에만 걸렸다).
     * 변경 후 정책: 한 번 그릴 때 한 번만 만든다. limit 개로 먼저 고른 뒤 고른 것만, 글 앞 600자 안에서 줄 몇 개만 뽑는다.
     * 영향 범위: 미니맵 계산 비용·툴팁 길이만. 표시 규칙(대화만, 최대 40개)은 그대로. */
    private func marks(limit: Int) -> [Mark] {
        /* 대화에만 표시 (변경) — 도구 출력은 잦고 길어 표시가 의미 없다 (소유자 2026-11-12). */
        var picked = items.filter { $0.kind != .tool }
        if picked.count > limit {
            let stride = Double(picked.count) / Double(limit)
            picked = (0..<limit).map { picked[Int(Double($0) * stride)] }
        }
        return picked.map { it in
            let head = Self.headLines(it.text, 3)
            return Mark(
                id: it.id,
                kind: it.kind,
                color: it.kind == .user ? .accentColor : it.kind == .error ? .red : it.kind == .reasoning ? .purple : Color.primary.opacity(0.35),
                height: it.kind == .user ? 11 : it.kind == .assistant ? 9 : it.kind == .error ? 7 : 4,
                tip: String((head.first { !$0.isEmpty } ?? "").prefix(80)),
                preview: head.joined(separator: "\n")
            )
        }
    }

    /// 글 앞쪽 줄 몇 개만 — 앞 600자 안에서만 찾는다 (긴 답 전체를 쪼개지 않는다)
    private static func headLines(_ s: String, _ n: Int) -> [Substring] {
        var out: [Substring] = []
        var rest = Substring(s.prefix(600))
        while out.count < n, !rest.isEmpty {
            guard let i = rest.firstIndex(of: "\n") else {
                out.append(rest)
                break
            }
            out.append(rest[..<i])
            rest = rest[rest.index(after: i)...]
        }
        return out
    }

    private func hoveredMark(in marks: [Mark]) -> (Int, Mark)? {
        guard let h = hovered, let i = marks.firstIndex(where: { $0.id == h }) else { return nil }
        return (i, marks[i])
    }

    var body: some View {
        let fit = Self.layout(count: items.filter { $0.kind != .tool }.count, available: available)
        let marks = marks(limit: fit.limit)
        VStack(spacing: fit.gap) {
            ForEach(marks) { m in
                Button {
                    // 표시 지점이 화면 맨 위에 딱 붙지 않게 살짝 아래에 뜨게 한다 (소유자 2026-11-12)
                    withAnimation { proxy.scrollTo(m.id, anchor: UnitPoint(x: 0.5, y: 0.12)) }
                } label: {
                    Capsule()
                        .fill(m.color.opacity(hovered == m.id ? 1 : 0.55))
                        .frame(width: hovered == m.id ? 4 : 3, height: max(2, m.height * fit.scale))
                }
                .buttonStyle(.plain)
                .frame(width: 16, height: fit.rowH)
                .contentShape(Rectangle())
                .help(m.tip)
                .onHover { h in hovered = h ? m.id : nil }
            }
        }
        .padding(.vertical, 5)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.07)))
        /* 마우스 대면 미리보기 (새) — 표시 옆(왼쪽)에 종류와 첫 세 줄을 보여 준다. 위치는 표시의 줄 위치를 따라간다.
         * 변경 전 정책: 시스템 툴팁(help) 한 줄만 보였다.
         * 변경 이유: 미니맵에 마우스 가져다대면 미리보기 popover 로 표시 (소유자 2026-11-12). */
        .overlay(alignment: .trailing) {
            if let (i, m) = hoveredMark(in: marks) {
                let rows = CGFloat(marks.count)
                let y = 5 + CGFloat(i) * (fit.rowH + fit.gap) + fit.rowH / 2 - (rows * (fit.rowH + fit.gap) + 10) / 2
                MinimapPreview(kind: m.kind, text: m.preview)
                    .frame(maxWidth: 300, alignment: .trailing)
                    .fixedSize()
                    .offset(x: -22, y: y)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .padding(.trailing, 5)
        .zIndex(1)
    }
}

/// 미니맵 미리보기 카드 — 종류 · 첫 세 줄
private struct MinimapPreview: View {
    let kind: ChatItem.Kind
    let text: String

    private var label: (String, Color) {
        switch kind {
        case .user: return ("내 말", .accentColor)
        case .assistant: return ("응답", .secondary)
        case .reasoning: return ("생각", .purple)
        case .tool: return ("도구", .orange)
        case .error: return ("오류", .red)
        case .notice: return ("안내", .secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle().fill(label.1).frame(width: 6, height: 6)
                Text(label.0).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(text.isEmpty ? "(빈 메시지)" : text)
                .font(.system(size: 11))
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }
}

/* 묶음 안의 도구 줄 하나 (변경, 2026-11-14)
 * 변경 전 정책: 줄 글 + 결과 미리보기(detail, 앞 40줄)를 펼쳐 보는 것만 있었다 (도구마다 같은 모양).
 * 변경 후 정책: 도구별로 보인다 — shell 결과는 마지막 5줄이 보이는 고정 높이 상자(스크롤로 위를 봄), edit_file·write_file 결과는
 *   첫 줄의 경로·+a −d 를 칩으로 두고 펼치면 diff(+ 줄 초록, - 줄 빨강, +++/--- 머리는 빼고). 실패한 결과는 "실패" 라벨과 복사 단추.
 *   그 밖은 전처럼 줄 글 + 미리보기 펼침. 이어가기 줄(원문 없음)도 전처럼.
 * 변경 이유: 도구별 실행 결과와 파일 diff 를 읽기 쉽게 표시하기 위해 (소유자 2026-11-14).
 * 영향 범위: 도구 묶음을 펼쳤을 때의 줄 표시만. */
struct ToolLine: View {
    @Binding var item: ChatItem
    var fontScale: Double
    @Environment(\.chatActions) private var actions
    @Environment(\.chatCwd) private var cwd
    @State private var copied = false

    private var name: String { item.tool ?? ChatRules.toolName(item.text) }
    private var isResult: Bool { item.text.hasPrefix("← ") }
    private var failed: Bool { item.kind == .error }

    var body: some View {
        if isResult, name == "shell", let out = item.output {
            VStack(alignment: .leading, spacing: 3) {
                head
                ShellTail(text: out, fontScale: fontScale)
            }
        } else if isResult, !failed, ChatRules.toolKind(name) == .edit, let change = item.change {
            if let out = item.output, out.contains("\n") {
                DisclosureGroup(isExpanded: $item.open) {
                    DiffLines(text: out, fontScale: fontScale)
                } label: {
                    editChips(change)
                }
            } else {
                editChips(change)
            }
        } else if let detail = item.detail, !detail.isEmpty {
            DisclosureGroup(isExpanded: $item.open) {
                Text(detail)
                    .font(.system(size: 10 * fontScale, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 6)
            } label: {
                head
            }
        } else {
            head
        }
    }

    /// 줄 글 — 실패한 결과면 "실패" 라벨과 복사 단추를 붙인다
    @ViewBuilder private var head: some View {
        if failed, isResult {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.text)
                    .font(.system(size: 10 * fontScale, design: .monospaced))
                    .foregroundStyle(Color.red)
                    .textSelection(.enabled)
                Text("실패")
                    .font(.system(size: 9.5 * fontScale, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.red.opacity(0.12)))
                RowActionButton(icon: copied ? "checkmark" : "doc.on.doc", help: copied ? "복사됨" : "실패 내용 복사", tint: copied ? .green : nil) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.output ?? item.detail ?? item.text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                }
                Spacer(minLength: 0)
            }
        } else {
            lineText(item.text)
        }
    }

    private func lineText(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 10 * fontScale, design: .monospaced))
            .foregroundStyle(item.kind == .error ? AnyShapeStyle(Color.red) : AnyShapeStyle(Color.secondary))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 수정 결과 칩: 도구 이름 · 경로(누르면 열기) · +a · −d
    private func editChips(_ c: ChatRules.FileChange) -> some View {
        HStack(spacing: 6) {
            Text("← \(name)")
                .font(.system(size: 10 * fontScale, design: .monospaced))
                .foregroundStyle(.secondary)
            Button {
                openChatFile(c.path, line: nil, actions?.openFile)
            } label: {
                chip(shortPath(c.path), color: .primary)
            }
            .buttonStyle(.plain)
            .help(c.path)
            chip("+\(c.added)", color: .green)
            chip("\u{2212}\(c.deleted)", color: .red)
            Spacer(minLength: 0)
        }
    }

    private func chip(_ s: String, color: Color) -> some View {
        Text(s)
            .font(.system(size: 10 * fontScale, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.head)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.10)))
    }

    /// 작업 폴더 안이면 그 기준 상대 경로로 짧게
    private func shortPath(_ p: String) -> String {
        guard let cwd, !cwd.isEmpty else { return p }
        let root = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return p.hasPrefix(root) ? String(p.dropFirst(root.count)) : p
    }
}

/// shell 결과 — 마지막 5줄이 보이는 고정 높이 상자 (스크롤로 위를 본다)
private struct ShellTail: View {
    let text: String
    var fontScale: Double

    var body: some View {
        let font = NSFont.monospacedSystemFont(ofSize: 10 * fontScale, weight: .regular)
        let line = ceil(font.ascender - font.descender + font.leading)
        let rows = CGFloat(min(max(ChatRules.lineCount(text), 1), 5))
        ScrollView(.vertical) {
            Text(text)
                .font(.system(size: 10 * fontScale, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: rows * line + 10)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SwiftUI.Color(nsColor: MDColors.codeBackground)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5)))
    }
}

/// 수정 결과의 diff 줄 (첫 줄 머리는 칩에 있으니 뺀다) — + 초록 · - 빨강 · 나머지 옅게, 80줄까지
private struct DiffLines: View {
    let text: String
    var fontScale: Double

    var body: some View {
        Text(Self.colored(text))
            .font(.system(size: 10 * fontScale, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
    }

    static func colored(_ text: String) -> AttributedString {
        var out = AttributedString()
        for (i, l) in text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().prefix(80).enumerated() {
            var s = AttributedString((i > 0 ? "\n" : "") + l)
            switch ChatRules.diffTone(l) {
            case .added: s.foregroundColor = .green
            case .removed: s.foregroundColor = .red
            case .context: s.foregroundColor = .secondary
            }
            out += s
        }
        return out
    }
}

/// 턴 과정 머리 — 누르면 그 턴의 과정을 열고 닫는다. 응답 중이면 1초마다 시간을 고친다
struct TurnHeaderRow: View {
    let header: ChatRules.TurnHeader
    let toggle: () -> Void
    @AppStorage("xita.chat.fontScale") private var fontScale: Double = 1.0

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * fontScale, weight: .semibold))
                    .rotationEffect(.degrees(header.open ? 90 : 0))
                if header.running {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(ChatRules.turnTitle(header, now: ctx.date))
                    }
                } else {
                    Text(ChatRules.turnTitle(header, now: Date()))
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(header.open ? "작업 과정 접기" : "작업 과정 펼치기")
    }
}

/// 턴이 고친 파일 — 접힌 줄 "파일 n개 변경 · +A −D", 펼치면 경로마다 "{경로} +a −d" (누르면 그 파일을 연다)
struct ChangedFilesRow: View {
    let changes: [ChatRules.FileChange]
    @State private var open = false
    @Environment(\.chatActions) private var actions
    @AppStorage("xita.chat.fontScale") private var fontScale: Double = 1.0

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(changes, id: \.path) { c in
                    Button {
                        openChatFile(c.path, line: nil, actions?.openFile)
                    } label: {
                        HStack(spacing: 6) {
                            Text(c.path).foregroundStyle(.primary).lineLimit(1).truncationMode(.head)
                            Text("+\(c.added)").foregroundStyle(.green)
                            Text("\u{2212}\(c.deleted)").foregroundStyle(.red)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(ChatRules.changeRow(c))
                }
            }
            .font(.system(size: 11 * fontScale, design: .monospaced))
            .padding(.leading, 6)
            .padding(.top, 2)
        } label: {
            Label(ChatRules.changeHeader(changes), systemImage: "doc.text")
                .font(.system(size: 12 * fontScale))
                .foregroundStyle(.secondary)
        }
    }
}

/// 응답 중 맨 아래 진행 줄 "작업 중 · m:ss" (1초마다). 첫 글자 전·도구 중이면 세 점도
struct WorkingLine: View {
    let since: Date
    let waiting: Bool

    var body: some View {
        HStack(spacing: 8) {
            if waiting { TypingIndicator() }
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(ChatRules.workingLine(ctx.date.timeIntervalSince(since)))
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, waiting ? 0 : 6)
    }
}

/// 데몬 연결이 끊겼을 때(또는 대화를 다시 맞추는 동안) 채팅 위 작은 표시
struct ConnectionBanner: View {
    var text = "데몬 연결이 끊겼습니다 · 다시 연결하는 중…"

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(text)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.orange.opacity(0.5)))
        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
    }
}

/// 입력창 위 자동완성 목록 (/ 명령 · @ 경로). 고른 줄 강조, 누르면 넣는다
struct CompletionList: View {
    let items: [ChatRules.Completion]
    let pick: Int
    let choose: (ChatRules.Completion) -> Void

    private static let rowHeight: CGFloat = 26

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                        Button { choose(c) } label: {
                            HStack(spacing: 10) {
                                Text(c.label)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(i == pick ? Color.accentColor : Color.primary)
                                    .lineLimit(1)
                                if !c.detail.isEmpty {
                                    Text(c.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: Self.rowHeight)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(i == pick ? Color.accentColor.opacity(0.14) : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(c.id)
                    }
                }
                .padding(4)
            }
            .frame(height: CGFloat(min(items.count, 8)) * Self.rowHeight + 8)
            .onChange(of: pick) { _, p in
                if items.indices.contains(p) { proxy.scrollTo(items[p].id) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// @ 경로 후보용 폴더 목록 — 같은 폴더는 2초 동안 다시 읽지 않는다 (글자를 칠 때마다 폴더를 읽지 않게)
final class DirListCache {
    private var dir: String?
    private var names: [String] = []
    private var at = Date.distantPast

    func list(_ path: String) -> [String] {
        if path == dir, Date().timeIntervalSince(at) < 2 { return names }
        dir = path
        names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        at = Date()
        return names
    }
}

/* 상태 줄 (아래)
 * 변경 전 정책: 글자·아이콘을 secondary(옅은 회색)로만 두었다 — 밝은 배경에서 너무 옅어 잘 안 보였다.
 * 변경 후 정책: 글자는 본문 색(primary)으로, 아이콘은 브랜치 강조색·경로 회색 대신 색을 넣어 또렷하게. 높이는 28 로 본 창
 *   사이드바 아래 설정 줄과 같게 맞춘다.
 * 변경 이유: 하단 상태바 글자·아이콘이 너무 옅어 잘 안 보인다 (소유자 2026-11-12).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 상태 줄 표시만. */
struct StatusBar: View {
    @EnvironmentObject var model: ChatSession

    var body: some View {
        let s = model.status
        HStack(spacing: 10) {
            // 모델·권한 모드는 입력창 아래 고르기에 있으니 상태 줄에는 두지 않는다
            MetricsButton()
            if !s.branch.isEmpty { BranchButton() }
            Spacer()
            if !s.cwd.isEmpty { PathButton() }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
    }

}

/// 추론 강도 색 (xita 웹과 같은 차례)
func effortColor(_ e: String) -> Color {
    switch e {
    case "none": return .blue
    case "low": return .green
    case "medium": return .yellow
    case "high": return .orange
    case "xhigh", "max": return .red
    case "ultra": return .purple
    default: return .secondary
    }
}

/// 명령이 돌려준 선택지 (/models, /resume, /effort …). 묶음이 있으면 묶음별로.
struct PickSheet: View {
    @EnvironmentObject var model: ChatSession
    @Environment(\.dismiss) private var dismiss
    let pick: Pick
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pick.title).font(.headline)
            TextField("거르기", text: $filter).textFieldStyle(.roundedBorder)
            List {
                ForEach(groups, id: \.self) { g in
                    let rows = visible.filter { ($0.group ?? "") == g }
                    if !rows.isEmpty {
                        Section(g.isEmpty ? "" : header(g)) {
                            ForEach(rows) { item in
                                Button {
                                    model.choose(item, in: pick)
                                } label: {
                                    HStack {
                                        Image(systemName: item.current ? "largecircle.fill.circle" : "circle")
                                            .foregroundStyle(item.current ? Color.accentColor : .secondary)
                                        VStack(alignment: .leading) {
                                            Text(item.label)
                                            if !item.detail.isEmpty {
                                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 520)
    }

    private var visible: [PickItem] {
        let f = filter.lowercased()
        return f.isEmpty ? pick.items : pick.items.filter { "\($0.label) \($0.detail) \($0.group ?? "")".lowercased().contains(f) }
    }

    private var groups: [String] {
        var seen: [String] = []
        for i in pick.items where !seen.contains(i.group ?? "") { seen.append(i.group ?? "") }
        return seen
    }

    private func header(_ g: String) -> String {
        let d = pick.groups?.first { $0.id == g }?.detail ?? ""
        return d.isEmpty ? g : "\(g) · \(d)"
    }
}

/* 입력창 아래 권한 모드·모델·effort 고르기 (입력창 상자 안)
 * 변경 전 정책: 권한 모드는 채팅 머리줄 오른쪽, 모델·effort 는 입력창 아래 별도 줄에 있었다 (2026-11-03 통합 후 별도 줄).
 * 변경 후 정책: 세 가지 모두 입력창 상자 안 아래 왼쪽에 둔다 — 보내기 전에 보는 자리에서 모두 고른다.
 * 변경 이유: 입력창 안 단추 배치 개선과 함께 한 상자로 (소유자 2026-11-12).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 배치만. 바꾸는 명령(/mode·/models·/effort)은 그대로. */
struct ComposerOptions: View {
    @EnvironmentObject var model: ChatSession

    var body: some View {
        HStack(spacing: 12) {
            Menu {
                Button("auto · 묻지 않고 실행") { Task { await model.command("/mode auto") } }
                Button("ask · 수정·명령 전에 묻기") { Task { await model.command("/mode ask") } }
                Button("plan · 읽기만, 계획 먼저") { Task { await model.command("/mode plan") } }
            } label: {
                Label(model.status.mode, systemImage: "checkmark.shield")
                    .foregroundStyle(model.status.mode == "plan" ? .purple : model.status.mode == "auto" ? .secondary : .orange)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("도구 권한 (/mode)")
            /* 공용 선택기로 교체 (변경, 2026-12-24)
             * 변경 전 정책: 세션이 주는 `provider/model` 목록을 한 줄씩 평면 메뉴로 그렸다.
             * 변경 후 정책: 공용 `ModelMenu`·`EffortMenu` 를 쓴다. 모델은 provider 별 하위 메뉴로 묶이고, 고르면 전처럼 `/models`·`/effort` 를 보낸다.
             * 변경 이유: 모든 모델 선택 화면을 같은 선택기로 (소유자 요청 2026-12-24).
             * 영향 범위: 에이전트 대화 창·제품 화면 채팅 입력창의 메뉴 모양. 보내는 명령은 같다. */
            ModelMenu(
                selection: Binding(
                    get: { model.status.provider.isEmpty ? model.status.model : "\(model.status.provider)/\(model.status.model)" },
                    set: { v in Task { await model.command("/models \(v)") } }),
                groups: ModelGroup.grouped(model.models), defaultLabel: nil
            ) { _ in
                Label(model.status.model.isEmpty ? "모델 없음" : model.status.model, systemImage: "cpu")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("모델 바꾸기 (/models)")
            EffortMenu(
                selection: Binding(
                    get: { model.status.effort.isEmpty ? "default" : model.status.effort },
                    set: { v in Task { await model.command("/effort \(v)") } }),
                efforts: ChatSession.efforts, defaultLabel: nil
            ) { _ in
                // 뇌 아이콘만으로 추론 강도다 ('effort' 글자 없이 값만)
                Label(model.status.effort, systemImage: "brain")
                    .foregroundStyle(effortColor(model.status.effort))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("추론 강도 (/effort)")
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        // 모드·모델 행 상하 여백 — 숨 쉴 공간 (소유자 2026-11-13)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.05)).frame(height: 0.5).padding(.horizontal, 6)
        }
    }
}

/// 대화 머리줄: 대화 고르기(이 폴더) · 새 대화 · 글자 크기 · 대화 복사
struct ChatHeader: View {
    @EnvironmentObject var model: ChatSession
    @State private var copied = false
    @AppStorage("xita.chat.fontScale") private var fontScale: Double = 1.0
    /// 이름 바꾸기 입력 상자
    @State private var renaming = false
    @State private var newTitle = ""

    /* 대화 이름 바꾸기 (새, 2026-11-14)
     * 변경 전 정책: 대화 이름은 첫 메시지였다. 바꾸려면 입력창에 /rename <제목> 을 쳐야 했다.
     * 변경 후 정책: 머리 대화 메뉴의 "이름 바꾸기…" 가 이름을 받아 /rename <제목> 을 명령 API 로 보내고 목록을 새로 읽는다.
     *   응답 중이거나 대화가 없으면 고를 수 없다.
     * 변경 이유: 대화 메뉴에서 바로 대화 이름을 바꿀 수 있게 (소유자 2026-11-14).
     * 영향 범위: 머리줄 대화 메뉴. 대화 고르기·새 대화·복사는 그대로. */
    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Button { Task { await model.openSession(nil) } } label: { Label("새 대화", systemImage: "square.and.pencil") }
                Button {
                    newTitle = currentTitle == "새 대화" ? "" : currentTitle
                    renaming = true
                } label: { Label("이름 바꾸기…", systemImage: "pencil") }
                    .disabled(model.sessionID == nil || model.busy || model.disconnected)
                if !model.sessions.isEmpty { Divider() }
                // 목록을 아직 못 받았으면 빈 메뉴 대신 읽는 중임을 보인다 (2026-11-30)
                if model.loadingSessions, model.sessions.isEmpty {
                    Text("대화 목록 불러오는 중…").foregroundStyle(.secondary)
                }
                ForEach(model.sessions.prefix(30)) { s in
                    Button {
                        Task { await model.openSession(s.id) }
                    } label: {
                        let name = clipped(s.title.isEmpty ? s.id : s.title, 48)
                        if s.id == model.sessionID { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            } label: {
                /* 대화 제목 — 글자 수로 자르지 않고 가진 폭 안에서 자연스럽게 … 처리 (소유자 2026-11-13) */
                Label {
                    Text(currentTitle).lineLimit(1).truncationMode(.tail)
                } icon: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                }
            }
            .help(currentTitle)
            .menuStyle(.borderlessButton)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 목록을 읽는 동안 제목 옆에 작은 진행 표시 (2026-11-30) — 메뉴를 열지 않아도 읽는 중임을 알게
            if model.loadingSessions {
                ProgressView().controlSize(.mini).fixedSize()
            }
            // 오른쪽 단추들 — 제목이 아무리 길어도 잘리지 않게 폭을 먼저 확보한다 (제목은 남는 폭에서 … 처리, 소유자 2026-11-13)
            Group {
                Button { Task { await model.openSession(nil) } } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.borderless)
                    .help("새 대화")
                /* 채팅 글자 크기 ± (새)
                 * 변경 전 정책: 대화 글자 크기는 고정이었다.
                 * 변경 후 정책: 머리줄 − / + 단추로 대화 내역 글자 크기를 0.8~1.6 배(0.1 단위)로 조절한다. 값은 저장돼 다음에도 그대로다.
                 * 변경 이유: 채팅 내역 글자 크기를 버튼으로 조절하게 (소유자 2026-11-10).
                 * 영향 범위: 대화 내역 표시만. 입력창·머리줄·상태 줄은 그대로. */
                Button {
                    fontScale = max(0.8, ((fontScale * 10).rounded() - 1) / 10)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                }
                .buttonStyle(.borderless)
                .help("글자 크기 줄이기")
                .disabled(fontScale <= 0.8)
                Button {
                    fontScale = min(1.6, ((fontScale * 10).rounded() + 1) / 10)
                } label: {
                    Image(systemName: "textformat.size.larger")
                }
                .buttonStyle(.borderless)
                .help("글자 크기 키우기")
                .disabled(fontScale >= 1.6)
                /* 대화 복사 (새)
                 * 변경 전 정책: 대화를 가져가려면 마우스로 긁어야 했는데, 마크다운 렌더링 때문에 단락 단위로만 선택돼 전체를 한 번에 복사할 수 없었다.
                 * 변경 후 정책: 머리줄 오른쪽 단추로 대화 전체(내 말·답·안내)를 클립보드에 넣는다. 누르면 잠깐 "복사함"으로 바뀐다.
                 * 변경 이유: 대화 내역 전체 복사 (소유자 2026-11-09).
                 * 영향 범위: 이 대화 화면의 복사 동작뿐. 대화 내용·세션 기록은 그대로. */
                Button {
                    let text = model.transcriptText()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copied = false
                    }
                } label: {
                    Label(copied ? "복사함" : "대화 복사", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("대화 전체를 클립보드로 복사")
                .disabled(model.items.isEmpty)
            }
            .fixedSize()
            .layoutPriority(1)
        }
        .font(.callout)
        .padding(.horizontal, 14)
        // 머리줄 높이 고정 — 제품 채팅 오른쪽 패널의 탭 머리와 같은 공용 높이 (소유자 2026-11-12·13)
        .frame(height: ChatLayout.headerHeight)
        .alert("대화 이름 바꾸기", isPresented: $renaming) {
            TextField("새 이름", text: $newTitle)
            Button("바꾸기") {
                let title = newTitle
                Task { await model.rename(title) }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("대화 목록과 머리줄에 이 이름이 보입니다.")
        }
    }

    /// 긴 대화 제목은 n 글자에서 자르고 … (머리줄을 밀지 않게, 전체는 툴팁)
    private func clipped(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n)).trimmingCharacters(in: .whitespaces) + "…" : s
    }

    /// 제목이 여러 줄이면 첫 줄만 머리줄에 보인다 (전체는 목록·툴팁에서, 소유자 2026-11-13) — 알림과 같은 글(ChatSession.conversationTitle)
    private var currentTitle: String {
        model.conversationTitle
    }
}
