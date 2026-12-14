import AppKit
import XCTest
@testable import XitaAgent

/// 답의 표 — 실제로 그려 경계선마다 굵기(픽셀)를 잰다. 모두 같아야 한다 (가끔 굵은 선이 보이던 문제, 2026-11-13)
/// 일반(1배) 화면과 Retina(2배) 화면 모두 본다 — 1배에서는 소수점 위치의 1pt 선이 두 픽셀로 번져 굵어 보인다
@MainActor
final class TableRenderTests: XCTestCase {
    private struct Render {
        let rep: NSBitmapImageRep
        let text: NSAttributedString
        let lm: NSLayoutManager
        let tc: NSTextContainer
        let scale: CGFloat
    }

    private func render(_ blocks: [MDBlock], width: CGFloat, scale: CGFloat) throws -> Render {
        let text = MDRich.build(blocks, scale: 1)
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.drawsBackground = false
        tv.textStorage?.setAttributedString(text)
        let lm = try XCTUnwrap(tv.layoutManager), tc = try XCTUnwrap(tv.textContainer)
        lm.ensureLayout(for: tc)
        let h = ceil(lm.usedRect(for: tc).height)
        tv.frame.size.height = h
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(h * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: width, height: h)
        tv.cacheDisplay(in: tv.bounds, to: rep)
        return Render(rep: rep, text: text, lm: lm, tc: tc, scale: scale)
    }

    private func runs(_ count: Int, _ alpha: (Int) -> CGFloat) -> [Int] {
        var out: [Int] = []
        var run = 0
        for i in 0..<count {
            if alpha(i) > 0.05 { run += 1 } else if run > 0 { out.append(run); run = 0 }
        }
        if run > 0 { out.append(run) }
        return out
    }

    /// 세로 경계선 — 본문 첫 행(배경 없음) 글자 위 안쪽 여백 높이의 가로줄을 훑는다 (머리 행은 배경이 칠해져 있다)
    private func columnLines(_ r: Render) -> [Int] {
        let probe = (r.text.string as NSString).range(of: "짧음").location
        let glyph = r.lm.boundingRect(forGlyphRange: r.lm.glyphRange(forCharacterRange: NSRange(location: probe, length: 1), actualCharacterRange: nil), in: r.tc)
        let y = Int(((glyph.minY - 2) * r.scale).rounded())
        return runs(r.rep.pixelsWide) { r.rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0 }
    }

    /// 행 사이 가로선 — 첫 칸 왼쪽 안쪽 여백(글자 없음) 세로줄을 훑는다. 첫 구간은 머리 행(배경)
    private func rowLines(_ r: Render) -> [Int] {
        let x = Int((5 * r.scale).rounded())
        return Array(runs(r.rep.pixelsHigh) { r.rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0 }.dropFirst())
    }

    private let table = MDBlock.table(
        head: ["이름", "설명이 긴 칸", "값", "비고"],
        align: [.leading, .leading, .trailing, .center],
        rows: [["a", "짧음", "1", "-"]] + (0..<6).map { ["항목 \($0)", String(repeating: "설명 ", count: $0 + 1), "\($0 * 7)", "ok"] }
    )

    /// 실제 답처럼 — 긴 설명이 여러 줄로 접히고 굵게·코드 꾸밈이 섞여 행마다 높이가 다르다
    private let realistic = MDBlock.table(
        head: ["항목", "설명", "상태"],
        align: [.leading, .leading, .center],
        rows: [
            ["입력창", "짧음", "`ok`"],
            ["**스크롤**", "위로 올려 읽는 중엔 응답이 늘어도 끌려가지 않고, 맨 아래면 따라 내려간다. 사람 스크롤만 판정에 쓴다", "완료"],
            ["터미널", "끄는 동안 폭을 묶고 놓을 때 한 번 맞춘다 (`SIGWINCH` 한 번)", "**검증**"],
            ["표", "선 굵기", "-"],
            ["코드 `inline` 칸", "여러 줄로 접히는 아주 긴 설명이 들어가서 이 행만 높이가 훨씬 높아진다. 다음 행 선의 위치가 소수점이 된다", "진행"],
            ["끝", "마지막 행", "✓"],
        ]
    )

    /// 선마다 가장 진한 픽셀의 불투명도 — 반투명 선이 두 번 겹쳐 그려지면 더 진하다
    private func lineDarkness(_ count: Int, _ alpha: (Int) -> CGFloat) -> [CGFloat] {
        var out: [CGFloat] = []
        var peak: CGFloat = 0
        for i in 0..<count {
            let a = alpha(i)
            if a > 0.05 { peak = max(peak, a) } else if peak > 0 { out.append(peak); peak = 0 }
        }
        if peak > 0 { out.append(peak) }
        return out
    }

    func testTableLinesHaveEqualDarkness() throws {
        _ = NSApplication.shared
        let r = try render([table], width: 517, scale: 2)
        let probe = (r.text.string as NSString).range(of: "짧음").location
        let glyph = r.lm.boundingRect(forGlyphRange: r.lm.glyphRange(forCharacterRange: NSRange(location: probe, length: 1), actualCharacterRange: nil), in: r.tc)
        let y = Int(((glyph.minY - 2) * r.scale).rounded())
        let cols = lineDarkness(r.rep.pixelsWide) { r.rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0 }
        let x = Int((5 * r.scale).rounded())
        let rows = Array(lineDarkness(r.rep.pixelsHigh) { r.rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0 }.dropFirst())
        let all = cols + rows
        XCTAssertLessThan((all.max() ?? 0) - (all.min() ?? 0), 0.04,
                          "선 진하기가 모두 같아야 한다 — 세로 \(cols.map { String(format: "%.2f", $0) }) · 가로 \(rows.map { String(format: "%.2f", $0) })")
    }

    /// 표 바로 다음 글은 표와 붙지 않는다 — 표 맨 아래와 다음 문단 사이 여백
    func testParagraphAfterTableHasMargin() throws {
        _ = NSApplication.shared
        let small = MDBlock.table(head: ["a", "b"], align: [.leading, .leading], rows: [["1", "2"]])
        let text = MDRich.build([small, .paragraph("표 다음 줄")], scale: 1)
        let storage = NSTextStorage(attributedString: text)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 500, height: 10_000))
        tc.lineFragmentPadding = 0
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        let s = text.string as NSString
        let lastCell = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: s.range(of: "2").location), effectiveRange: nil)
        // 다음 문단은 실제 글자 위치로 잰다 — 문단 위 간격은 줄 조각 안에 들어가고 글자가 그만큼 내려앉는다
        let next = lm.boundingRect(forGlyphRange: NSRange(location: lm.glyphIndexForCharacter(at: s.range(of: "표 다음 줄").location), length: 1), in: tc)
        // 칸 줄 조각 아래로 칸 안쪽 여백(5)·선(1)이 더 있다 — 그 아래에서 다음 글자까지 12pt 이상
        let tableBottom = lastCell.maxY + 5 + 1
        XCTAssertGreaterThanOrEqual(next.minY - tableBottom, 12, "표 아래 여백 (지금 \(next.minY - tableBottom)pt)")
    }

    func testRealisticTableLinesHaveEqualThickness() throws {
        _ = NSApplication.shared
        for scale: CGFloat in [1, 2] {
            for width: CGFloat in [380, 451, 517, 603] {
                let r = try render([realistic], width: width, scale: scale)
                let x = Int((5 * r.scale).rounded())
                let rows = Array(runs(r.rep.pixelsHigh) { r.rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0 }.dropFirst())
                XCTAssertEqual(Set(rows).count, 1, "가로선 굵기가 모두 같아야 한다 (\(scale)배 폭 \(width): 픽셀 \(rows))")
            }
        }
    }

    func testTableLinesHaveEqualThicknessOnEveryScreen() throws {
        _ = NSApplication.shared
        for scale: CGFloat in [1, 2] {
            for width: CGFloat in [420, 517, 603] {
                let r = try render([table], width: width, scale: scale)
                let cols = columnLines(r), rows = rowLines(r)
                XCTAssertGreaterThanOrEqual(cols.count, 5, "세로선이 보여야 한다 (\(scale)배 폭 \(width): \(cols))")
                XCTAssertGreaterThanOrEqual(rows.count, 7, "가로선이 보여야 한다 (\(scale)배 폭 \(width): \(rows))")
                XCTAssertEqual(Set(cols).count, 1, "세로선 굵기가 모두 같아야 한다 (\(scale)배 폭 \(width): 픽셀 \(cols))")
                XCTAssertEqual(Set(rows).count, 1, "가로선 굵기가 모두 같아야 한다 (\(scale)배 폭 \(width): 픽셀 \(rows))")
            }
        }
    }
}
