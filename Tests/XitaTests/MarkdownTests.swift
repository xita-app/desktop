import AppKit
import SwiftUI
import XCTest
@testable import XitaAgent

/// 답 마크다운: 블록 나누기와 그려진 모양
@MainActor
final class MarkdownTests: XCTestCase {
    static let sample = """
    ## 결과

    **굵게** 와 *기울임*, `code`
    둘째 줄

    - 하나
      - 겹침
    - [x] 끝남
    1. 첫째
    2. 둘째

    | 항목 | 값 |
    |---|---:|
    | a | 1 |

    > 인용

    ---

    ```rust
    fn main() {}
    ```

    ```html
    <b>hi</b>
    ```
    """

    func testParsesBlocks() {
        let b = Markdown.parse(Self.sample)
        XCTAssertEqual(b.first, .heading(2, "결과"))
        XCTAssertEqual(b[1], .paragraph("**굵게** 와 *기울임*, `code`\n둘째 줄"))
        guard case let .list(items) = b[2] else { return XCTFail("list \(b[2])") }
        XCTAssertEqual(items.map(\.depth), [0, 1, 0, 0, 0])
        XCTAssertEqual(items[2].checked, true)
        XCTAssertEqual(items[3].marker, "1.")
        XCTAssertEqual(b[3], .table(head: ["항목", "값"], align: [.leading, .trailing], rows: [["a", "1"]]))
        XCTAssertEqual(b[4], .quote([.paragraph("인용")]))
        XCTAssertEqual(b[5], .rule)
        XCTAssertEqual(b[6], .code(lang: "rust", text: "fn main() {}", closed: true))
        XCTAssertEqual(b[7], .code(lang: "html", text: "<b>hi</b>", closed: true))
        XCTAssertEqual(Markdown.parse("```html\n<b>"), [.code(lang: "html", text: "<b>", closed: false)], "응답 중 닫히지 않은 블록")
        XCTAssertEqual(Markdown.parse("![그림](/tmp/a.png)"), [.image(alt: "그림", src: "/tmp/a.png")])
    }

    /// 증분 파싱: 어떤 크기의 조각으로 이어 붙여도 전체 파싱과 결과가 같다 (스트리밍 재현)
    func testIncrementalParsingMatchesFullParse() {
        let chars = Array(Self.sample)
        for size in [1, 3, 11, 40, 500] {
            var resume: (line: Int, blocks: [MDBlock])?
            var text = ""
            for i in stride(from: 0, to: chars.count, by: size) {
                text += String(chars[i..<min(i + size, chars.count)])
                let (blocks, next) = Markdown.parseAll(text, resume: resume)
                XCTAssertEqual(blocks, Markdown.parse(text), "조각 \(size)자, \(text.count)자 시점에서 전체 파싱과 같아야 한다")
                resume = next
            }
            XCTAssertEqual(text, Self.sample, "조각을 다 붙이면 원문")
        }
    }

    /// 증분 파싱은 안정 블록을 다시 만들지 않는다 (빈 줄 경계로 재개 지점을 정한다)
    func testIncrementalResumeSkipsStableBlocks() {
        let first = "## 머리\n\n본문 한 줄"
        let (blocks, next) = Markdown.parseAll(first)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(next.line, 2, "마지막 블록(본문)이 시작한 줄")
        XCTAssertEqual(next.blocks, [blocks[0]], "안정 블록은 머리글 하나")
        // 본문이 이어 붙고 목록이 달려도 머리글(안정 블록)은 그대로 재사용된다
        let grown = "## 머리\n\n본문 한 줄 이어짐\n\n- 목록1\n- 목록2"
        let (blocks2, next2) = Markdown.parseAll(grown, resume: next)
        XCTAssertEqual(blocks2.first, blocks.first, "안정 블록 재사용")
        XCTAssertEqual(blocks2, Markdown.parse(grown), "전체 파싱과 같은 결과")
        XCTAssertEqual(next2.line, 4, "목록 블록이 시작한 줄")
        XCTAssertEqual(next2.blocks, Array(blocks2.dropLast()), "목록 앞까지 안정")
    }

    /// 텍스트 블록·표·인용은 한 장의 서식 글(TextKit)로 합쳐지고(드래그 한 번 선택), 코드·그림·구분선은 끊는다
    func testRichPartsMergeTextBlocksIntoOneFlow() {
        let parts = Markdown.richParts(Markdown.parse(Self.sample), scale: 1)
        // 샘플 순서: heading, paragraph, list, table, quote | rule | code, code → 서식 글 1개 + 블록 3개
        XCTAssertEqual(parts.count, 4, "\(parts)")
        guard case let .rich(head) = parts[0] else { return XCTFail("첫 파트는 서식 글이어야 한다") }
        let s = head.string as NSString
        XCTAssertTrue(s.contains("결과"), "제목 포함: \(s)")
        XCTAssertTrue(s.contains("굵게"), "문단 포함")
        XCTAssertTrue(s.contains("•\t하나"), "목록은 머리표 + 탭(내어쓰기)")
        XCTAssertTrue(s.contains("◦\t겹침"), "겹친 목록은 다른 머리표")
        XCTAssertTrue(s.contains("☑\t끝남"), "체크 항목")
        XCTAssertTrue(s.contains("1.\t첫째\n2.\t둘째"), "번호 목록이 한 줄씩")
        XCTAssertTrue(s.contains("인용"), "인용까지 같은 흐름")
        func style(_ word: String) -> NSParagraphStyle? {
            head.attribute(.paragraphStyle, at: s.range(of: word).location, effectiveRange: nil) as? NSParagraphStyle
        }
        XCTAssertGreaterThan(style("하나")?.headIndent ?? 0, 0, "목록 둘째 줄부터 머리표 뒤에 맞춘다")
        XCTAssertTrue(style("항목")?.textBlocks.first is NSTextTableBlock, "표는 진짜 표(NSTextTable)로 흐름에 들어간다")
        XCTAssertFalse(style("인용")?.textBlocks.isEmpty ?? true, "인용은 왼쪽 막대 블록")
        // 남은 파트는 블록(구분선·코드 2)
        for p in parts.dropFirst() {
            guard case .block = p else { return XCTFail("블록 파트여야 한다: \(p)") }
        }
    }

    /// 끝난 답은 같은 글이면 다시 파싱하지 않는다 (렌더 캐시)
    func testRichCacheReusesParts() {
        let cache = RichCache()
        guard case let .rich(x) = cache.parts("# 제목\n\n본문", scale: 1).first,
              case let .rich(y) = cache.parts("# 제목\n\n본문", scale: 1).first,
              case let .rich(z) = cache.parts("# 제목\n\n본문", scale: 1.2).first else { return XCTFail("서식 글") }
        XCTAssertTrue(x === y, "같은 글·배율이면 같은 객체")
        XCTAssertFalse(x === z, "배율이 바뀌면 다시 만든다")
    }

    /// 문법 강조 — 예약어·문자열·주석에 색이 붙고, 모르는 언어는 그대로
    func testCodeHighlightColorsTokens() {
        typealias FG = AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute
        let a = CodeHighlight.highlight("let s = \"hi\" // note", lang: "swift", size: 12)
        let colored = a.runs.filter { $0[FG.self] != nil }.map { String(a[$0.range].characters) }
        XCTAssertEqual(colored, ["let", "\"hi\"", "// note"])
        let plain = CodeHighlight.highlight("let s = 1", lang: "unknownlang", size: 12)
        XCTAssertTrue(plain.runs.allSatisfy { $0[FG.self] == nil })
        XCTAssertEqual(String(plain.characters), "let s = 1")
    }

    /// 큰 답변에 조각이 붙을 때 증분 재파싱은 전체 재파싱보다 싸다 (스트리밍 부하의 본체가 사라졌는지 확인)
    func testIncrementalParsingIsCheapOnLargeInput() {
        let big = (0..<400).map { "문단 \($0) 번째 내용입니다. 조금 길게 써서 파싱 비용을 만든다." }.joined(separator: "\n\n")
        let grown = big + "\n\n마지막 조각"
        let (_, next) = Markdown.parseAll(big)
        var fullTime = 0.0
        var incTime = 0.0
        for _ in 0..<20 {
            let t0 = Date()
            _ = Markdown.parse(grown)
            fullTime += Date().timeIntervalSince(t0)
            let t1 = Date()
            _ = Markdown.parseAll(grown, resume: next)
            incTime += Date().timeIntervalSince(t1)
        }
        XCTAssertLessThan(incTime * 3, fullTime, "증분(합계 \(incTime))은 전체(합계 \(fullTime))의 1/3보다 싸야 한다")
    }

    /// XITA_MD_SNAPSHOT=<png 경로> 면 그린 모양을 저장한다 (눈으로 확인용)
    func testRendersWithoutCollapsing() throws {
        let v = NSHostingView(rootView: MarkdownView(text: Self.sample).frame(width: 520).padding())
        v.frame.size = v.fittingSize
        XCTAssertGreaterThan(v.fittingSize.height, 300, "blocks stacked")
        guard let path = ProcessInfo.processInfo.environment["XITA_MD_SNAPSHOT"] else { return }
        v.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
        v.cacheDisplay(in: v.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
