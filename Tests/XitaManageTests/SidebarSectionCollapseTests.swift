import AppKit
import SwiftUI
import XCTest
@testable import XitaManage

/// 사이드바 제품 묶음 머리 — 시스템 hover 접기 화살표가 우리 단추 옆에 하나 더 뜨는지 (2026-11-16)
/// 구조는 ContentView.productSections 와 같다: List(.sidebar) + Section(머리 없음) + 머리를 보통 줄로 + 항상 보이는 접기 단추.
/// 검증은 기능으로 한다(hover 레이어는 cacheDisplay 에 안 잡힘): 머리 어디를 눌러도 시스템 접기가 없고, 우리 단추만 접는다.
@MainActor
final class SidebarSectionCollapseTests: XCTestCase {

    struct GroupHeader: View {
        @Binding var expanded: Bool
        var body: some View {
            HStack(spacing: 6) {
                Text("제품")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if !expanded {
                    Text("3").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// ContentView.productSections 의 새 구조 — Section 은 머리를 갖지 않고, 머리가 첫 줄이다
    struct SidebarRepro: View {
        @State var expanded = true
        @State var sel: Int? = nil
        var body: some View {
            List(selection: $sel) {
                Section {
                    GroupHeader(expanded: $expanded)
                    if expanded {
                        Text("행 1").tag(1)
                        Text("행 2").tag(2)
                        Text("행 3").tag(3)
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func screenshot(_ host: NSHostingView<some View>, _ name: String) throws -> Data {
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), "\(name) render failed")
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: "/tmp/xita-sidebar-\(name).png"))
        return png
    }

    /// 두 그림의 다른 픽셀 수 — 행이 사라지면 수백 px 이상
    private func pixelDiff(_ a: Data, _ b: Data) throws -> Int {
        let ra = try XCTUnwrap(NSBitmapImageRep(data: a)), rb = try XCTUnwrap(NSBitmapImageRep(data: b))
        XCTAssertEqual(ra.pixelsWide, rb.pixelsWide); XCTAssertEqual(ra.pixelsHigh, rb.pixelsHigh)
        var count = 0
        for y in 0..<ra.pixelsHigh {
            for x in 0..<ra.pixelsWide {
                let pa = ra.colorAt(x: x, y: y) ?? .black, pb = rb.colorAt(x: x, y: y) ?? .black
                let d = abs(pa.redComponent - pb.redComponent) + abs(pa.greenComponent - pb.greenComponent) + abs(pa.blueComponent - pb.blueComponent)
                if d > 0.25 { count += 1 }
            }
        }
        return count
    }

    // synthetic mouseEntered 는 이 List 조합에서 크래시를 내니 쓰지 않는다. 클릭은 창에 직접 보낸다.
    /// 창에 직접 전달하는 synthetic 클릭 — 실제 CGEvent 클릭은 활성 app 의 전역 z-order 에 밀려 이 창에 안 닿을 수 있다
    private func synthClick(_ win: NSWindow, x: CGFloat, y: CGFloat) {
        let events: [(NSEvent.EventType, Int, Float)] = [(.leftMouseDown, 1, 1), (.leftMouseUp, 1, 0)]
        for (t, click, pressure) in events {
            guard let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: click, pressure: pressure) else { continue }
            win.sendEvent(e)
        }
    }

    /// 그림에서 표시 영역(머리 위쪽 70px)의 어두운 글리프 덩어리 상자와 배율(레티나 2배 보정용) — 오른쪽 끝 것이 우리 접기 화살표
    private func glyphBoxes(_ png: Data, hostWidth: CGFloat) throws -> (boxes: [NSRect], scale: CGFloat) {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        let maxY = min(70, rep.pixelsHigh), minX = rep.pixelsWide - 70
        var on: Set<Int> = []
        for y in 0..<maxY {
            for x in minX..<rep.pixelsWide {
                let c = rep.colorAt(x: x, y: y) ?? .black
                if (c.redComponent + c.greenComponent + c.blueComponent) / 3 < 0.55 { on.insert(y * rep.pixelsWide + x) }
            }
        }
        var boxes: [NSRect] = []
        var seen: Set<Int> = []
        for p in on where !seen.contains(p) {
            var stack = [p]; var r = NSRect(x: CGFloat(p % rep.pixelsWide), y: CGFloat(p / rep.pixelsWide), width: 1, height: 1)
            while let q = stack.popLast() {
                guard !seen.contains(q) else { continue }
                seen.insert(q)
                let qx = q % rep.pixelsWide, qy = q / rep.pixelsWide
                r = r.union(NSRect(x: CGFloat(qx), y: CGFloat(qy), width: 1, height: 1))
                for dy in -1...1 { for dx in -1...1 {
                    let nx = qx + dx, ny = qy + dy
                    guard nx >= minX, nx < rep.pixelsWide, ny >= 0, ny < maxY else { continue }
                    let n = ny * rep.pixelsWide + nx
                    if on.contains(n), !seen.contains(n) { stack.append(n) }
                } }
            }
            boxes.append(r)
        }
        return (boxes, hostWidth > 0 ? CGFloat(rep.pixelsWide) / hostWidth : 1)
    }

    func testOnlyOurButtonCollapses() async throws {
        _ = NSApplication.shared
        NSApp.activate(ignoringOtherApps: true)
        let host = NSHostingView(rootView: SidebarRepro().frame(width: 240, height: 420))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .aqua)
        win.setFrameOrigin(NSPoint(x: 240, y: 320))
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.close() }
        try await Task.sleep(for: .milliseconds(600))

        // 머리 위쪽의 글리프들 — 오른쪽 끝 것이 우리 ∨ 단추. 위치를 그림에서 직접 찾는다(비트맵 픽셀 → 포인트 보정)
        let base = try screenshot(host, "base")
        let (boxes, scale) = try glyphBoxes(base, hostWidth: host.bounds.width)
        print("[glyphs] scale=\(scale) \(boxes.map { "(\(Int($0.minX)),\(Int($0.minY)))~(\(Int($0.maxX)),\(Int($0.maxY)))" })")
        let chevron = try XCTUnwrap(boxes.max(by: { $0.maxX < $1.maxX }), "머리에 화살표 글리프가 없다")
        let cx = chevron.midX / scale, cy = 420 - chevron.midY / scale
        print("[chevron] 창 좌표 (\(cx), \(cy))")

        // 1) 펼친 상태에서 머리 가운데를 눌러도 시스템 접기가 없으니 아무것도 변하지 않는다
        synthClick(win, x: 60, y: cy)
        synthClick(win, x: 120, y: cy)
        try await Task.sleep(for: .milliseconds(500))
        let mid = try screenshot(host, "mid-click")
        let midDiff = try pixelDiff(base, mid)
        XCTAssertEqual(midDiff, 0, "머리 가운데를 눌렀을 뿐인데 변했다(\(midDiff)px) — 시스템 접기가 살아 있다")

        // 2) 우리 단추(∨)를 누르면 우리 상태로 접힌다 — 클릭 전달 증명(단추가 움직였다)이기도 하다
        synthClick(win, x: cx, y: cy)
        try await Task.sleep(for: .milliseconds(500))
        let after = try screenshot(host, "btn-click")
        let diff = try pixelDiff(base, after)
        print("[our button] diff=\(diff)px")
        XCTAssertTrue(diff > 300, "우리 접기 단추를 눌렀는데 접히지 않는다 — 단추가 목록 줄 안에서 작동하지 않는다")

        // 3) 접힌 상태에서 머리 가운데를 눌러도 시스템이 펼치지 않는다 (시스템 접기 부재 확인)
        synthClick(win, x: 60, y: cy)
        synthClick(win, x: 120, y: cy)
        try await Task.sleep(for: .milliseconds(500))
        let still = try screenshot(host, "mid-click-collapsed")
        let diff2 = try pixelDiff(after, still)
        XCTAssertEqual(diff2, 0, "접힌 뒤 머리 가운데 클릭에 변했다(\(diff2)px) — 시스템 접기가 살아 있다")
    }
}
