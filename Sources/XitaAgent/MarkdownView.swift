import AppKit
import SwiftUI
import WebKit

/* 답 마크다운 (새)
 * 변경 전 정책: 답은 인라인(굵게·기울임·코드·링크)만 꾸미고 나머지는 글 그대로 보였다 (제목·목록·표·코드 블록이 기호째 보임).
 * 변경 후 정책: 블록까지 그린다 — 제목·목록(겹침·번호·체크 상자)·표·인용·구분선·코드 블록(언어 표시·복사)·그림(http·https·이 맥의 파일).
 *   ```html·```svg 블록은 응답이 끝나면 미리보기로 그린다 (JavaScript 를 끈 WebView). 날 HTML 은 글로 보인다. xita 웹 채팅과 같은 범위다.
 * 변경 이유: 답을 글로만 보이지 말고 형식을 갖춰 보이게 (소유자 2026-11-04).
 * 영향 범위: 에이전트 대화 창·제품 화면 채팅의 답 표시. 대화 내용은 그대로. */
enum MDBlock: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case list([MDListItem])
    case quote([MDBlock])
    case code(lang: String, text: String, closed: Bool)
    case table(head: [String], align: [TextAlignment], rows: [[String]])
    case image(alt: String, src: String)
    case rule
}

struct MDListItem: Equatable {
    var depth: Int
    /// "•" 또는 "3." 같은 머리표. 체크 상자면 nil
    var marker: String?
    var checked: Bool?
    var text: String
}

enum Markdown {
    static let previewLangs: Set<String> = ["html", "svg", "mermaid"]

    /// 배포 요청 블록(ship)을 한 줄 글로 (웹 shipLine 과 같은 문구)
    static func shipLine(_ json: String, closed: Bool) -> String {
        guard closed else { return "배포 요청을 적는 중…" }
        guard let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            return "배포 요청을 읽지 못했습니다"
        }
        func on(_ k: String) -> Bool { o[k] as? Bool == true }
        var want: [String] = []
        if on("push"), !on("deploy") { want.append("푸시") }
        if on("listing") { want.append("스토어 문구") }
        if on("deploy") { want.append("푸시·앱 배포") }
        return want.isEmpty ? "xita 에 맡긴 배포 없음" : "xita 에 맡긴 것: " + want.joined(separator: " · ")
    }

    static func parse(_ src: String) -> [MDBlock] {
        parseAll(src).blocks
    }

    /* 증분 파싱 (새)
     * 변경 전 정책: 답이 자랄 때마다(스트리밍 중 60ms 몰아 그리기 기준 초당 수십 번) 글 전체를 처음부터 다시 파싱해
     *   블록을 다시 만들었다. 답이 길어지면 파싱·블록 뷰 재생성이 메인 스레드를 채워 앱이 잠겼다.
     * 변경 후 정책: 파싱이 끝나면 뒤에서부터 안정 경계를 정한다 — 마지막 블록은 늘 다시 파싱하고, 그 앞 줄이 빈 줄이
     *   아닌 블록(빈 줄 없이 이어져 뒤 내용에 따라 합쳐질 수 있는 것: 목록·표에 이어 붙는 항목 등)도 같이 다시 파싱한다.
     *   그 앞의 안정 블록은 그대로 쓴다(nextResume). 즉 매번 다시 읽는 것은 끝의 몇 블록뿐이다(포맷은 그대로 보인다).
     * 변경 이유: 스트리밍 중 ChatView 리렌더 루프로 앱이 100% CPU — 근본 원인(전체 재파싱) 제거 (소유자 2026-11-10).
     * 영향 범위: 마크다운 파싱 비용만. 파싱 결과는 전체 파싱과 같다(같은 입력·같은 규칙). */
    static func parseAll(
        _ src: String, resume: (line: Int, blocks: [MDBlock])? = nil
    ) -> (blocks: [MDBlock], nextResume: (line: Int, blocks: [MDBlock])) {
        let lines = src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [MDBlock] = resume?.blocks ?? []
        var i = resume?.line ?? 0
        /// 이번에 새로 파싱한 블록들의 시작 줄 (안정 경계 계산용)
        var starts: [Int] = []
        func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
        func isRule(_ l: String) -> Bool {
            let t = trimmed(l).replacingOccurrences(of: " ", with: "")
            return t.count >= 3 && (Set(t) == ["-"] || Set(t) == ["*"] || Set(t) == ["_"])
        }
        func isTableSep(_ l: String) -> Bool {
            let t = trimmed(l)
            guard t.contains("-") else { return false }
            return t.allSatisfy { "|:- ".contains($0) } && t.filter({ $0 == "-" }).count >= 2
        }
        func cells(_ l: String) -> [String] {
            var t = trimmed(l)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|") { t.removeLast() }
            return t.components(separatedBy: "|").map(trimmed)
        }
        func fence(_ l: String) -> (mark: String, lang: String)? {
            let t = trimmed(l)
            for m in ["```", "~~~"] where t.hasPrefix(m) {
                return (m, String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces).lowercased())
            }
            return nil
        }
        func listItem(_ l: String) -> MDListItem? {
            let indent = l.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
            let t = l.drop { $0 == " " || $0 == "\t" }
            var marker: String
            var rest: Substring
            if let f = t.first, "-*+".contains(f), t.dropFirst().first == " " {
                marker = "•"
                rest = t.dropFirst(2)
            } else {
                let digits = t.prefix { $0.isNumber }
                let after = t.dropFirst(digits.count)
                guard !digits.isEmpty, digits.count < 10, let p = after.first, p == "." || p == ")", after.dropFirst().first == " " else { return nil }
                marker = "\(digits)."
                rest = after.dropFirst(2)
            }
            var item = MDListItem(depth: indent / 2, marker: marker, checked: nil, text: String(rest))
            if rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") {
                item.checked = !rest.hasPrefix("[ ]")
                item.marker = nil
                item.text = String(rest.dropFirst(4))
            }
            return item
        }
        func heading(_ l: String) -> (Int, String)? {
            let hashes = l.prefix { $0 == "#" }
            guard (1...6).contains(hashes.count), l.dropFirst(hashes.count).first == " " else { return nil }
            return (hashes.count, String(l.dropFirst(hashes.count + 1)).trimmingCharacters(in: .whitespaces))
        }
        func image(_ l: String) -> (String, String)? {
            let t = trimmed(l)
            guard t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "](") else { return nil }
            return (String(t[t.index(t.startIndex, offsetBy: 2)..<mid.lowerBound]), String(t[mid.upperBound..<t.index(before: t.endIndex)]))
        }
        func startsBlock(_ k: Int) -> Bool {
            let l = lines[k]
            return fence(l) != nil || heading(l) != nil || trimmed(l).hasPrefix(">") || listItem(l) != nil || isRule(l)
                || image(l) != nil || (l.contains("|") && k + 1 < lines.count && isTableSep(lines[k + 1]))
        }
        while i < lines.count {
            let blockStart = i
            let l = lines[i]
            if trimmed(l).isEmpty { i += 1; continue }
            if let f = fence(l) {
                var body: [String] = []
                i += 1
                while i < lines.count, !trimmed(lines[i]).hasPrefix(f.mark) { body.append(lines[i]); i += 1 }
                let closed = i < lines.count
                i += 1
                // 데몬에 넘기는 배포 요청은 원문 대신 한 줄 글로 (2026-12-23, 웹 mdBlocks 와 같다)
                out.append(f.lang == "ship" ? .paragraph(shipLine(body.joined(separator: "\n"), closed: closed))
                           : .code(lang: f.lang, text: body.joined(separator: "\n"), closed: closed))
                starts.append(blockStart)
                continue
            }
            if let h = heading(l) { out.append(.heading(h.0, h.1)); starts.append(blockStart); i += 1; continue }
            if isRule(l) { out.append(.rule); starts.append(blockStart); i += 1; continue }
            if let img = image(l) { out.append(.image(alt: img.0, src: img.1)); starts.append(blockStart); i += 1; continue }
            if l.contains("|"), i + 1 < lines.count, isTableSep(lines[i + 1]) {
                let head = cells(l)
                let align: [TextAlignment] = cells(lines[i + 1]).map { c in
                    c.hasPrefix(":") && c.hasSuffix(":") ? .center : c.hasSuffix(":") ? .trailing : .leading
                }
                i += 2
                var rows: [[String]] = []
                while i < lines.count, lines[i].contains("|"), !trimmed(lines[i]).isEmpty { rows.append(cells(lines[i])); i += 1 }
                out.append(.table(head: head, align: align, rows: rows))
                starts.append(blockStart)
                continue
            }
            if trimmed(l).hasPrefix(">") {
                var q: [String] = []
                while i < lines.count, trimmed(lines[i]).hasPrefix(">") {
                    var t = trimmed(lines[i]).dropFirst()
                    if t.first == " " { t = t.dropFirst() }
                    q.append(String(t))
                    i += 1
                }
                out.append(.quote(parse(q.joined(separator: "\n"))))
                starts.append(blockStart)
                continue
            }
            if listItem(l) != nil {
                var items: [MDListItem] = []
                while i < lines.count {
                    if let it = listItem(lines[i]) {
                        items.append(it)
                    } else if !items.isEmpty, lines[i].hasPrefix("  "), !trimmed(lines[i]).isEmpty {
                        items[items.count - 1].text += "\n" + trimmed(lines[i])
                    } else {
                        break
                    }
                    i += 1
                }
                out.append(.list(items))
                starts.append(blockStart)
                continue
            }
            var para: [String] = []
            while i < lines.count, !trimmed(lines[i]).isEmpty, para.isEmpty || !startsBlock(i) { para.append(lines[i]); i += 1 }
            out.append(.paragraph(para.joined(separator: "\n")))
            starts.append(blockStart)
        }
        // 안정 경계: 마지막 블록은 늘 다시 파싱한다. 그 앞 줄이 빈 줄이 아닌 블록(뒤 내용과 합쳐질 수 있는 것)도 같이 다시 파싱한다.
        let base = out.count - starts.count
        var k = out.count - 1
        while k > base, !trimmed(lines[starts[k - base] - 1]).isEmpty { k -= 1 }
        if k < 0 { return (out, (0, [])) }
        return (out, (starts[k - base], Array(out[..<k])))
    }

    /* 인라인 꾸밈은 ChatRendering.swift MDRich.inline 이 맡는다 — 코드 조각은 고정폭 + 색으로만 구분(배경 음영 없음,
     * 소유자 2026-11-12 규칙 유지). 예전 SwiftUI Text 용 inline 은 서식 글(TextKit)로 옮기며 뺐다 (2026-11-13). */

    /* 대화 드래그 선택 (새)
     * 변경 전 정책: 제목·문단·목록·인용을 각각 SwiftUI Text 로 그렸다. textSelection 은 Text 하나가 선택 영역이라
     *   답 안에서도 단락 단위로만 긁혔고, 마크다운 렌더링 때문에 통째로 드래그할 수 없었다 (소유자 2026-11-10 지적).
     * 변경 후 정책: 텍스트성 블록(제목·문단·목록·인용)은 연속 구간마다 하나의 AttributedString(Text)로 합쳐 그린다.
     *   그 흐름 안은 마우스로 통째로 긁힌다. 코드블록·표·그림·구분선은 예전 블록 렌더를 유지해 그 부분만 선택이 끊긴다
     *   (코드블록에는 복사 단추가 있다). HTML 문서 단위로 긁히는 것과 같은 연속 선택 경험을 SwiftUI 에서 내는 길이다.
     * 변경 이유: 대화 내역을 마우스로 쭉 긁어 복사하고 싶다 (소유자 2026-11-10).
     * 영향 범위: 답 렌더링 모양(제목·목록·인용이 텍스트 스타일로 근사). 파싱·증분 갱신은 그대로. */

    /* 표도 선택 흐름에 (변경, 2026-11-13)
     * 변경 전 정책: 표를 고정폭 문자 표로 흐름(SwiftUI Text)에 넣었다 — 긁히긴 했지만 칸·머리 구분이 약했다.
     * 변경 후 정책: 흐름은 TextKit 서식 글(ChatRendering.swift MDRich)이다. 표는 진짜 표(NSTextTable: 머리 행 굵게·옅은 배경·
     *   칸 경계선·칸 정렬)로 흐름에 들어가 여전히 드래그 한 번에 같이 긁힌다. 목록 내어쓰기·인용 막대·제목 위계도 이 흐름에서 그린다.
     * 변경 이유: 응답 서식의 가독성과 구조 표현 개선 (소유자 2026-11-13).
     * 영향 범위: 답·문서의 텍스트 블록 모양. 파싱·데이터는 그대로. */
    /// 하나의 선택 흐름에 넣는 블록인가
    static func isTextual(_ b: MDBlock) -> Bool {
        switch b {
        case .heading, .paragraph, .list, .quote, .table: true
        case .code, .image, .rule: false
        }
    }
}

/// 답 하나. `live` 면 응답 중이라 html·svg 미리보기를 미룬다
public struct MarkdownView: View {
    let text: String
    var live = false
    /* 채팅 글자 크기 (새)
     * 변경 전 정책: 대화 글자 크기는 고정이었다.
     * 변경 후 정책: 머리줄 ± 버튼이 xita.chat.fontScale(0.8~1.6, 0.1 단계)을 저장하고 답 렌더가 그 배율을 따른다.
     * 변경 이유: 채팅 내역 글자 크기를 버튼으로 조절하게 (소유자 2026-11-10).
     * 영향 범위: 대화 표시만. 입력창·머리줄·상태 줄은 그대로. */
    @AppStorage("xita.chat.fontScale") private var fontScale: Double = 1.0
    /// 스트리밍 중 앞 블록 재사용 상태 (이전 글 · 안정 블록 · 마지막 블록이 시작한 줄)
    @State private var incremental = IncrementalState()
    /// 답 속 파일 경로를 풀 기준 폴더 (채팅만 심는다 — 있으면 실제 파일 경로가 링크가 된다, 2026-11-14)
    @Environment(\.chatCwd) private var cwd

    public init(text: String, live: Bool = false) {
        self.text = text
        self.live = live
    }

    public var body: some View {
        let parts = nextParts()
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case let .rich(s):
                    RichText(text: s)
                case let .block(b):
                    MDBlockView(block: b, live: live, scale: fontScale)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /* 답 렌더 파트 (변경)
     * 변경 전 정책: 끝난 답도 그릴 때마다 처음부터 파싱·변환했다. 응답 중에는 안정 구간과 끝 구간을 한 흐름으로 이어 붙여
     *   글자가 올 때마다 답 전체 흐름을 다시 만들었다.
     * 변경 후 정책: 끝난 답은 RichCache(글 내용+글자 배율)에서 꺼낸다 — 같은 답은 다시 파싱하지 않는다. 응답 중에는 안정 구간
     *   파트를 블록 수가 늘 때만 다시 만들고, 늘어나는 끝 구간은 따로 그린다(끝 구간만 다시 재고 그린다). 응답이 끝나면 캐시
     *   경로로 넘어가 한 장으로 합쳐진다.
     * 변경 이유: 입력·스트리밍·폭 조절 때 보이는 답을 모두 재파싱해 버벅였다 (소유자 2026-11-13 성능).
     * 영향 범위: 답·문서 렌더 시점만. 파싱 결과·모양은 같다. 응답 중에는 안정 구간과 끝 구간 사이에서 드래그 선택이 끊긴다. */
    private func nextParts() -> [RichPart] {
        // 이어 붙는 글이면 안정 블록 뒤에서 이어 파싱하고, 아니면(응답 끝·대화 바꿈) 새로 시작한다
        if live, !text.isEmpty, text.hasPrefix(incremental.prev) {
            let (blocks, next) = Markdown.parseAll(text, resume: (incremental.lastStart, incremental.stable))
            incremental.prev = text
            incremental.stable = next.blocks
            incremental.lastStart = next.line
            return partsCached(blocks)
        }
        incremental.reset()
        guard live else { return RichCache.shared.parts(text, scale: fontScale, base: cwd) }
        let (blocks, next) = Markdown.parseAll(text)
        incremental.prev = text
        incremental.stable = next.blocks
        incremental.lastStart = next.line
        return partsCached(blocks)
    }

    /// 안정 블록의 파트는 블록 수·글자 배율이 바뀔 때만 다시 만들고, 끝 구간만 매번 변환한다
    private func partsCached(_ blocks: [MDBlock]) -> [RichPart] {
        let n = min(incremental.stable.count, blocks.count)
        if incremental.partsCount != n || incremental.partsScale != fontScale {
            incremental.partsCount = n
            incremental.partsScale = fontScale
            incremental.parts = Markdown.richParts(Array(blocks.prefix(n)), scale: fontScale, base: cwd)
        }
        return incremental.parts + Markdown.richParts(Array(blocks.dropFirst(n)), scale: fontScale, base: cwd)
    }
}

/// 증분 파싱 상태. 참조형으로 둬 body 실행 중 갱신해도 화면 재평가를 일으키지 않게 한다
final class IncrementalState {
    var prev = ""
    var stable: [MDBlock] = []
    var lastStart = 0
    /// 안정 블록의 렌더 파트 캐시(키는 안정 블록 수와 글자 크기)
    var partsCount = -1
    var partsScale: Double = 0
    var parts: [RichPart] = []

    func reset() {
        prev = ""
        stable = []
        lastStart = 0
        partsCount = -1
        parts = []
    }
}

private struct MDBlockView: View {
    let block: MDBlock
    let live: Bool
    /// 채팅 글자 크기 배율 (머리줄 ± 버튼)
    var scale: Double = 1.0

    var body: some View {
        switch block {
        case .heading, .paragraph, .list, .quote, .table:
            // 텍스트 블록·표는 richParts 가 서식 글(TextKit)로 묶는다. 따로 오면 한 장짜리 서식 글로 그린다
            RichText(text: MDRich.build([block], scale: scale))
        case let .code(lang, text, closed):
            // 문법 강조는 닫힌 블록만 — 응답 중 늘어나는 블록을 글자마다 다시 칠하지 않게
            MDCodeBlock(lang: lang, code: text, live: live, preview: !live && closed && Markdown.previewLangs.contains(lang),
                        colored: closed, scale: scale)
        case let .image(alt, src):
            MDImage(alt: alt, src: src)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }
}

/* 코드블록 (재꾸밈 + 실행)
 * 변경 전 정책: 언어 이름·복사 단추가 있고 본문보다 아주 옅은 카드였다. 셸 명령은 사람이 터미널로 옮겨 쳤다.
 * 변경 후 정책: 머리 줄(언어 chip·복사)과 본문이 갈라진 한 장의 카드로 갖춘다. 셸 코드블록
 *   (sh·bash·zsh·shell·console, 또는 "$ " 한 줄)에는 "실행" 단추가 붙는다 — 누르면 ChatSession 이 그 폴더에서
 *   돌리고 결과를 대화에 보여 주며 에이전트에게 보낸다(사람이 누를 때만).
 * 변경 이유: 응답 비주얼 강화 + 터미널 명령 직접 실행 (소유자 2026-11-12).
 * 영향 범위: 답의 코드블록 모양·실행 단추. html·svg 미리보기는 그대로. */
private struct MDCodeBlock: View {
    let lang: String
    let code: String
    /// 응답 중(스트리밍)이면 실행 단추를 안 보인다
    var live = false
    let preview: Bool
    /// 문법 강조 (닫힌 블록만)
    var colored = false
    var scale: Double = 1.0
    @State private var showCode = false
    /// 실행 단추 — ChatView 가 심어 준다 (없으면 실행 없이 본다)
    @Environment(\.runCommand) private var runCommand
    @State private var running = false
    @State private var sent = false
    /// 코드 복사 눌렀다는 표시
    @State private var copied = false

    /// 셸 명령 블록인가 (실행 단추를 다는 근거)
    private var shellLike: Bool {
        let l = lang.lowercased()
        if ["sh", "bash", "zsh", "shell", "console", "terminal"].contains(l) { return true }
        if l.isEmpty, code.hasPrefix("$ ") || code.hasPrefix("$\u{00a0}") { return true }
        return false
    }

    /// 앞의 "$ " 표시는 떼고 실행한다
    private var command: String {
        code.split(separator: "\n", omittingEmptySubsequences: false)
            .map { l in l.hasPrefix("$ ") ? String(l.dropFirst(2)) : String(l) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(lang.isEmpty ? "code" : lang)
                    .font(.system(size: 10.5 * scale, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                Spacer()
                if !live, shellLike, let runCommand {
                    if running {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button {
                            running = true
                            sent = false
                            runCommand(command)
                            running = false
                            sent = true
                        } label: {
                            if sent {
                                Label("보냄", systemImage: "checkmark")
                            } else {
                                Label("실행", systemImage: "play.fill")
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11 * scale))
                        .foregroundStyle(Color.accentColor)
                        .help("이 대화의 작업 폴더에서 실행하고 결과를 에이전트에게 보냅니다")
                    }
                }
                if preview {
                    Button(showCode ? "미리보기" : "코드") { showCode.toggle() }.buttonStyle(.borderless).font(.system(size: 11 * scale))
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    // 복사됨 표시 — 눌렀는지 알 수 있게 잠깐 바뀐다 (소유자 2026-11-12)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        copied = false
                    }
                } label: {
                    if copied {
                        Label("복사됨", systemImage: "checkmark")
                    } else {
                        Text("복사")
                    }
                }
                .buttonStyle(.borderless).font(.system(size: 11 * scale))
                .foregroundStyle(copied ? Color.green : Color.secondary)
            }
            .padding(.leading, 12).padding(.trailing, 8)
            .frame(height: 30)
            .background(SwiftUI.Color(nsColor: MDColors.codeHeader))
            if preview && !showCode {
                if lang == "mermaid" {
                    MermaidPreview(code: code)
                } else {
                    HTMLPreview(html: lang == "svg"
                                ? "<!doctype html><html style=\"height:100%\"><body style=\"margin:0;height:100%;display:grid;place-items:center\">\(code)</body></html>"
                                : code)
                        .frame(height: 320)
                }
            } else {
                /* 코드 본문 (변경)
                 * 변경 전 정책: 한 가지 색 고정폭 글(12pt), 배경은 대화 바탕색과 같은 흰색이라 블록 경계가 흐렸다.
                 * 변경 후 정책: 언어별 문법 강조(닫힌 블록만, Xcode 기본 색 라이트·다크) · 12.5pt · 줄간격 3 · 옅은 회색 판.
                 * 변경 이유: 코드블록의 가독성과 경계 구분 개선 (소유자 2026-11-13).
                 * 영향 범위: 답·문서의 코드블록 모양만. 복사·실행 동작은 그대로. */
                ScrollView(.horizontal) {
                    Group {
                        if colored {
                            Text(CodeHighlight.highlight(code, lang: lang, size: 12.5 * scale))
                        } else {
                            Text(code).font(.system(size: 12.5 * scale, design: .monospaced))
                        }
                    }
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .fixedSize()
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SwiftUI.Color(nsColor: MDColors.codeBackground)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/* 응답 안 명령 실행 환경값 — ChatView 가 심고 코드블록(MDCodeBlock)이 읽는다 */
private struct RunCommandKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}
extension EnvironmentValues {
    var runCommand: ((String) -> Void)? {
        get { self[RunCommandKey.self] }
        set { self[RunCommandKey.self] = newValue }
    }
}

/* 다이어그램 라이브러리 받는 법 — ChatView 가 심고 mermaid 미리보기가 읽는다.
 * 심지 않은 화면에서는 기본 데몬 주소·토큰으로 직접 받는다 */
private struct DiagramLibraryKey: EnvironmentKey {
    static let defaultValue: @Sendable () async -> String? = {
        let d = Daemon(base: Daemon.defaultURL, token: Daemon.readToken() ?? "")
        return try? await d.assetText("app/vendor/mermaid.min.js")
    }
}
extension EnvironmentValues {
    var diagramLibrary: @Sendable () async -> String? {
        get { self[DiagramLibraryKey.self] }
        set { self[DiagramLibraryKey.self] = newValue }
    }
}

/// ```html·```svg 미리보기. JavaScript 를 끄고, 쿠키·저장소를 남기지 않는다. 링크는 기본 브라우저로 연다
private struct HTMLPreview: NSViewRepresentable {
    let html: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = context.coordinator
        v.loadHTMLString(html, baseURL: nil)
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {}
}

/// ```mermaid 다이어그램 (새, 2026-11-18)
/// 변경 전 정책: 미리보기는 html·svg 뿐이고 JavaScript 를 끈 WKWebView 로만 그렸다. mermaid 는 코드 글자로만 보였다.
/// 변경 후 정책: 다이어그램틀에서만 JS 를 켠다. 라이브러리는 데몬이 내장한 자산을 전용 스킴(xita-diagram://)으로 주고,
///   http·https 요청은 규칙으로 막는다(오프라인·외부 유출 없음). 쿠키·저장소는 남기지 않는다(nonPersistent).
/// 변경 이유: 설계·도메인맵 다이어그램을 앱에서도 읽는다 (소유자 승인 2026-11-18). html·svg 미리보기의 JS 끄기 정책은 그대로다.
/// 영향 범위: mermaid 코드블록 표시만. 그림 높이는 틀이 알려준 값으로 맞춘다.
struct MermaidPreview: View {
    let code: String
    @Environment(\.diagramLibrary) private var library
    @State private var height: CGFloat = 220

    /// 라이브러리 원문은 한 번만 받아 둔다 (데몬이 내장하고 있다)
    nonisolated(unsafe) fileprivate static var cached: String?
    fileprivate static let lock = NSLock()

    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler, WKScriptMessageHandler {
        var onHeight: ((CGFloat) -> Void)?
        var library: String?

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            let url = task.request.url
            let body = (url?.lastPathComponent == "mermaid.js") ? (library ?? "") : ""
            let res = URLResponse(url: url ?? URL(string: "xita-diagram://local/")!, mimeType: "text/javascript",
                                  expectedContentLength: body.utf8.count, textEncodingName: "utf-8")
            task.didReceive(res)
            task.didReceive(Data(body.utf8))
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "diagram", let h = message.body as? Double, h.isFinite {
                onHeight?(CGFloat(max(80, min(900, h + 16))))
            }
        }

        // 틀 안에서의 이동은 막는다 (링크 클릭도 포함)
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let scheme = action.request.url?.scheme ?? ""
            decisionHandler(scheme == "xita-diagram" || scheme == "about" ? .allow : .cancel)
        }
    }

    /// 자산과 외부 차단 규칙을 준비한 뒤 그린다 (차단이 먼저 걸리게, 수신은 메인 스레드 밖에서)
    static func load(_ v: WKWebView, _ coord: Coordinator, code: String, fetch: @escaping @Sendable () async -> String?) {
        let html = page(code)
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        guard let store = WKContentRuleListStore.default() else { return }
        store.compileContentRuleList(forIdentifier: "xita-diagram-offline", encodedContentRuleList: rules) { list, _ in
            DispatchQueue.main.async {
                if let list { v.configuration.userContentController.add(list) }
            }
            Task {
                lock.lock()
                var lib = cached
                lock.unlock()
                if lib == nil {
                    lib = await fetch()
                    lock.lock()
                    cached = lib
                    lock.unlock()
                }
                await MainActor.run {
                    coord.library = lib
                    if lib == nil {
                        v.loadHTMLString("<body style='font:13px -apple-system;color:#c0392b;padding:12px'>다이어그램 자산을 데몬에서 가져오지 못했습니다</body>", baseURL: nil)
                    } else {
                        v.loadHTMLString(html, baseURL: URL(string: "xita-diagram://local/"))
                    }
                }
            }
        }
    }

    static func page(_ code: String) -> String {
        let safe = code.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>
        body { margin:0; padding:8px; background:#fff; color:#111; font:13px -apple-system, system-ui, sans-serif; }
        @media (prefers-color-scheme: dark) { body { background:#1b1b1f; color:#eee; } }
        svg { max-width:100%; height:auto; }
        .err { color:#c0392b; white-space:pre-wrap; font-family:ui-monospace, monospace; font-size:12px; }
        </style></head><body><pre class="mermaid">\(safe)</pre>
        <script src="xita-diagram://local/mermaid.js"></script>
        <script>
        (async () => {
          const fit = () => window.webkit.messageHandlers.diagram.postMessage(document.body.scrollHeight)
          try {
            const dark = matchMedia('(prefers-color-scheme: dark)').matches
            mermaid.initialize({ startOnLoad:false, securityLevel:'strict', theme: dark ? 'dark' : 'neutral' })
            await mermaid.run({ querySelector: '.mermaid' })
          } catch (e) {
            document.body.innerHTML = '<div class="err">다이어그램을 그리지 못했습니다\\n' + String(e && e.message || e) + '</div>'
          }
          fit(); setTimeout(fit, 120)
        })()
        </script></body></html>
        """
    }

    var body: some View {
        MermaidWeb(code: code, height: $height, fetch: library).frame(height: height)
    }
}

/// 다이어그램을 그리는 웹뷰 본체 (높이는 그린 뒤 알려준다)
private struct MermaidWeb: NSViewRepresentable {
    let code: String
    @Binding var height: CGFloat
    let fetch: @Sendable () async -> String?

    func makeCoordinator() -> MermaidPreview.Coordinator { MermaidPreview.Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.setURLSchemeHandler(context.coordinator, forURLScheme: "xita-diagram")
        let ctl = WKUserContentController()
        ctl.add(context.coordinator, name: "diagram")
        cfg.userContentController = ctl
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = context.coordinator
        context.coordinator.onHeight = { h in DispatchQueue.main.async { height = h } }
        MermaidPreview.load(v, context.coordinator, code: code, fetch: fetch)
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {}
}

/// 그림: http(s) 주소는 내려받고, 이 맥의 파일(절대 경로·file://)은 바로 연다
private struct MDImage: View {
    let alt: String
    let src: String

    var body: some View {
        if let url = URL(string: src), url.scheme == "http" || url.scheme == "https" {
            AsyncImage(url: url) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFit()
                } else if phase.error != nil {
                    Label(alt.isEmpty ? src : alt, systemImage: "photo").foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: 520, maxHeight: 420, alignment: .leading)
        } else if let img = NSImage(contentsOfFile: src.hasPrefix("file://") ? (URL(string: src)?.path ?? src) : src) {
            Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 520, maxHeight: 420, alignment: .leading)
        } else {
            Label(alt.isEmpty ? src : alt, systemImage: "photo").foregroundStyle(.secondary)
        }
    }
}
