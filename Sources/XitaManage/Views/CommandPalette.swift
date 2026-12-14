import SwiftUI
import AppKit
import XitaCoreBridge

/// XITA macOS — CommandPalette (ContentView 분해, 2026-09 구조 리팩토링)
/// 동작 변경 없음: 상위 선언 단위 이동만. 원본 이력은 git log ContentView.swift.


/// ⌘K 커맨드 팔레트 — 대상 직점프 + Ask 즉시 실행
struct CommandPalette: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: AppModel.Selection?
    let close: () -> Void
    @State private var q = ""
    @State private var cursor = 0
    @State private var answer: AppModel.AskResult?
    @FocusState private var focused: Bool

    private var results: [AppModel.Item] {
        let needle = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        return model.items.filter {
            $0.name.lowercased().contains(needle) || $0.id.lowercased().contains(needle)
        }.prefix(12).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("할 일 · 제품 · 메모 검색, 또는 질문 입력…", text: $q)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit(submit)
                    .onChange(of: q) { _, _ in cursor = 0; answer = nil }
                if looksLikeQuestion {
                    Button("Ask 실행 ↵") { askNow() }.buttonStyle(.borderedProminent).controlSize(.small)
                }
                Button("esc") { close() }.buttonStyle(.borderless).font(.caption)
            }
            .padding(12)
            /* ↑↓ 로 목록 이동 — 키보드만으로 도달 (Type Travel) */
            .background(
                Button("") { moveCursor(-1) }.keyboardShortcut(.upArrow, modifiers: []).opacity(0)
            )
            .background(
                Button("") { moveCursor(1) }.keyboardShortcut(.downArrow, modifiers: []).opacity(0)
            )
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if q.isEmpty {
                        paletteHint("⌘K — 이름으로 도약. 질문은 Enter 한 번으로.")
                    }
                    if let answer {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(answer.answer).font(.callout).lineSpacing(XUI.lineSpacing).textSelection(.enabled)
                            ForEach(answer.sources, id: \.id) { src in
                                Text("근거 · \(src.title)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(results.enumerated()), id: \.1.id) { idx, it in
                        Button { jump(it) } label: {
                            HStack {
                                Text(XUI.term(singular(it.type))).font(.caption2.monospaced())
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(.quaternary.opacity(0.5), in: Capsule())
                                Text(it.name)
                                Spacer()
                                Text(XUI.termStatus(it.status)).font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(idx == cursor ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if looksLikeQuestion {
                        Button { askNow() } label: {
                            HStack { Image(systemName: "sparkles"); Text("Ask: \"\(q)\"").italic() }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                        }.buttonStyle(.plain)
                    }
                    if !q.trimmingCharacters(in: .whitespaces).isEmpty && !looksLikeQuestion {
                        /* 전체 검색 — 이름(제목)에 없는 본문까지 찾는 검색 화면으로 (소유자 2026-11-16, 웹과 같은 검색) */
                        Button { searchAll() } label: {
                            HStack { Image(systemName: "text.magnifyingglass"); Text("전체 검색: \"\(q)\" — 제목·본문에서").italic() }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                        }.buttonStyle(.plain)
                        Button { memoNow() } label: {
                            HStack { Image(systemName: "square.and.pencil"); Text("메모 담기: \"\(q)\"").italic() }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(width: 560)
        .frame(maxHeight: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(radius: 24)
        .padding(.horizontal, 40)
        .onAppear { focused = true }
    }

    private var looksLikeQuestion: Bool {
        q.contains("?") || q.hasPrefix("왜") || q.contains("뭐") || q.count > 12
    }

    private func moveCursor(_ delta: Int) {
        guard !results.isEmpty else { return }
        cursor = min(max(cursor + delta, 0), results.count - 1)
    }

    private func submit() {
        if !results.isEmpty { jump(results[min(cursor, results.count - 1)]) }
        else if looksLikeQuestion { askNow() }
    }

    private func singular(_ type: String) -> String {
        type.hasSuffix("s") ? String(type.dropLast()) : type
    }

    private func paletteHint(_ t: String) -> some View {
        Text(t).font(.caption).foregroundStyle(.tertiary).padding(12)
    }

    private func jump(_ it: AppModel.Item) {
        switch it.type {
        case "products": selection = .product(it.id)
        case "changes": selection = .change(it.id)
        case "workbench": selection = .workbench(it.id)
        // 문서는 어느 제품 것이든 문서 화면에서 본문을 연다
        case "artifacts": selection = .doc(it.id)
        default:
            if let pid = model.docFields(type: singular(it.type), id: it.id)["product"], !pid.isEmpty {
                selection = .product(pid)
            }
        }
        close()
    }

    /// 질문은 팔레트 안에서 바로 답한다 (workspace 기록에서 찾는 로컬 답)
    private func askNow() {
        answer = model.askLocal(q)
    }

    /// 검색어를 검색 화면에 넘겨 본문까지 찾게 한다 (팔레트의 이름 도약으로 못 찾았을 때의 길)
    private func searchAll() {
        model.pendingSearchQuery = q.trimmingCharacters(in: .whitespaces)
        selection = .search
        close()
    }

    /// 캡처 무결정 원칙(Drafts): 제품 귀속은 승인 때 — 메모함(workbench)으로 즉시 담는다
    private func memoNow() {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        do { try model.capture(title: t, content: "") }
        catch { model.lastError = "메모를 담지 못했습니다 — \(error)" }
        close()
    }
}
