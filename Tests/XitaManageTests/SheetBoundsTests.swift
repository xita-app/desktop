import AppKit
import SwiftUI
import XCTest
import XitaCoreBridge
@testable import XitaAgent
@testable import XitaManage

/* 시트·모달이 경계 밖으로 나가지 않는지 (새, 2026-12-01)
 * 변경 전 정책: 시트 크기를 코드에 박아 둔 값만 보고 판단했다. 제품 정보 시트가 높이를 680으로 고정해
 *   관리 화면 최소 창(높이 640)에서 부모 창 아래로 40px 삐져나갔고, 작업 시작 시트는 긴 모델 이름이 460pt 폭을 밀었다.
 *   둘 다 실제 창·뷰의 좌표를 재야 드러난다.
 * 변경 후 정책: 앱의 모든 시트를 실제 `.sheet` 로 띄워 세 가지를 잰다 —
 *   ① 시트 창 frame 이 부모 창 frame 안에 있는가 ② 시트 안 요소가 시트 경계 안에 있는가
 *   ③ 시트 오른쪽 여백에 내용이 침범하지 않았는가(픽셀).
 *   시트가 아닌 모달(명령 팔레트·보고함 삭제 폼)은 직접 렌더해 ②만 잰다.
 * 변경 이유: 앱 모달 경계 밖 넘침 전수 확인·고정 (소유자 2026-12-01).
 * 영향 범위: 테스트만. 화면 동작은 그대로.
 *
 * ③을 더한 이유 (실측): SwiftUI 가 직접 그리는 요소(Menu 라벨 등)는 시트 창 폭을 바꾸지 않아 ①로는 안 보이고,
 *   ②는 AppKit 뷰로 남는 부분만 본다. 픽셀로 여백 침범을 직접 재면 그 틈을 메운다.
 *   시트 창을 비트맵으로 그려, 같은 행의 왼쪽 여백 픽셀을 그 행의 배경색으로 삼아 오른쪽 여백 10pt 를 비교한다
 *   (배경은 세로 그라데이션이라 가로로는 균일하다). 실측: 작업 시작 시트를 `.fixedSize()` 로 되돌리면
 *   ②가 포커스 링 103px, ③이 508픽셀을 잡는다. 고친 상태에서는 전 시트 ②③ 모두 0.
 *   화면 캡처가 안 되는 환경에서는 ③만 건너뛴다(①②는 그대로 돈다). */
@MainActor
final class SheetBoundsTests: DaemonCase {
    /// 관리 화면 최소 창 (XitaApp 의 minWidth 980 · minHeight 640)
    private let manageWindow = NSSize(width: 980, height: 640)
    /// 에이전트 대화 최소 창 (minWidth 760 · minHeight 520)
    private let agentWindow = NSSize(width: 760, height: 520)

    // ---- 측정 ----------------------------------------------------------------

    /// 넘침 측정 결과
    private struct Bounds {
        /// 시트 창이 부모 창 밖으로 나간 px
        var outsideWindow: CGFloat
        /// 시트 안 요소가 시트 경계 밖으로 나간 px 목록 (설명, px)
        var outsideSheet: [(String, CGFloat)]
        /// 오른쪽 여백 10pt 안에 있는 내용 픽셀 수 (nil = 화면 캡처를 못 해 검사 생략)
        var paddingPixels: Int?
    }

    /* 오른쪽 여백 침범 (픽셀)
     * 시트 배경은 세로 그라데이션이라 가로로는 균일하다. 그래서 "같은 행의 왼쪽 여백(x=3)"이 그 행의 배경색이다.
     * 오른쪽 여백 strip 의 픽셀이 그 배경과 크게 다르면 내용이 여백까지 밀고 들어온 것이다.
     * 둥근 모서리(알파 < 250)와 위아래 24pt 는 빼고, 캡처가 안 되거나 빈 이미지면 nil 로 검사 자체를 건너뛴다.
     *
     * 스크롤바는 캡처하는 동안만 숨긴다 (2026-12-08)
     * 변경 전 정책: 시트를 있는 그대로 찍었다. 스크롤 뷰가 나타날 때 overlay 스크롤바가 잠깐 그려지는데
     *   (오른쪽 끝 6pt 안쪽 회색 막대), 그게 여백 strip 에 찍혀 제품 정보 시트가 3424픽셀로 실패했다.
     *   12-06 의 frame 안정화 대기는 시트 애니메이션만 기다려 이걸 못 막았다 (릴리스 beta.83 desktop 에서 재현).
     * 변경 후 정책: 캡처 직전 시트 안 NSScroller 를 숨기고 다시 그린 뒤 찍고, 끝나면 원래대로 되돌린다.
     * 변경 이유: 스크롤바는 시스템 크롬이지 내용이 아니다 — ③은 "내용이 여백을 침범했나"를 잰다.
     * 영향 범위: ③ 픽셀 검사만. ①②는 스크롤바까지 그대로 잰다. 화면 동작은 그대로. */
    private func paddingIntrusion(_ win: NSWindow, strip: Int = 10) -> Int? {
        var scrollers: [NSScroller] = []
        func collect(_ v: NSView) { if let s = v as? NSScroller, !s.isHidden { scrollers.append(s) }; v.subviews.forEach(collect) }
        if let cv = win.contentView { collect(cv) }
        scrollers.forEach { $0.isHidden = true }
        defer { scrollers.forEach { $0.isHidden = false } }
        win.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let cg = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(win.windowNumber), [.boundsIgnoreFraming]) else { return nil }
        let w = Int(win.frame.width), h = Int(win.frame.height)
        guard w > strip + 8, h > 60 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        func px(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let i = (y * w + x) * 4
            return (Int(buf[i]), Int(buf[i + 1]), Int(buf[i + 2]), Int(buf[i + 3]))
        }
        var count = 0, opaque = 0
        for y in 24..<(h - 24) {
            let ref = px(3, y)
            if ref.a < 250 { continue }
            for x in (w - strip)..<(w - 2) {
                let c = px(x, y)
                if c.a < 250 { continue }
                opaque += 1
                if abs(c.r - ref.r) + abs(c.g - ref.g) + abs(c.b - ref.b) > 30 { count += 1 }
            }
        }
        // 캡처는 됐지만 시트가 안 그려진(권한 없음 등) 빈 이미지면 판단하지 않는다
        return opaque > 100 ? count : nil
    }

    /* 경계 밖으로 나간 요소 찾기
     * 다른 창 소속 뷰(포커스 헬퍼 KeyViewProxy·메뉴 팝업)는 좌표가 무의미하므로 빼고,
     * 스크롤·클리핑 조상에게 잘리는 요소(Form·List 의 내부 문서)는 화면 밖으로 보이는 게 아니므로 뺀다. */
    private func elementsOutside(_ root: NSView, in bounds: NSRect, window: NSWindow) -> [(String, CGFloat)] {
        func clipped(_ v: NSView) -> Bool {
            var p = v.superview
            while let cur = p, cur !== root {
                if cur is NSScrollView || cur is NSClipView || cur.clipsToBounds {
                    let cb = cur.convert(cur.bounds, to: root)
                    let fb = v.convert(v.bounds, to: root)
                    if fb.maxX > cb.maxX + 1 || fb.maxY > cb.maxY + 1 || fb.minX < cb.minX - 1 || fb.minY < cb.minY - 1 { return true }
                }
                p = cur.superview
            }
            return false
        }
        var out: [(String, CGFloat)] = []
        func walk(_ v: NSView) {
            let name = String(describing: type(of: v))
            if v !== root, v.window === window, !v.isHidden, v.alphaValue > 0,
               !name.contains("KeyViewProxy"), !clipped(v) {
                let f = v.convert(v.bounds, to: root)
                let over = max(0, f.maxX - bounds.maxX, f.maxY - bounds.maxY, bounds.minX - f.minX, bounds.minY - f.minY)
                if over > 1, f.width > 0, f.height > 0 { out.append((name, over)) }
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        return out
    }

    /// 실제 `.sheet` 로 띄워 잰다. 시트가 붙지 않으면 nil
    private func present<C: View>(size: NSSize, @ViewBuilder _ content: @escaping () -> C) -> Bounds? {
        let host = NSHostingView(rootView: AnyView(SheetProbeHost(content: content)))
        host.frame = NSRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.orderOut(nil); win.close() }
        // 시트가 붙을 때까지 기다린다 (고정 sleep 대신 폴링 — 이미 빨라도 곧바로 지나간다)
        var sheet: NSWindow?
        for _ in 0..<60 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let s = win.attachedSheet { sheet = s; break }
        }
        guard let sheet else { return nil }
        defer { sheet.close() }
        /* 애니메이션이 끝난 뒤에 잰다 (안정화 2026-12-06)
         * 변경 전: 시트가 붙으면 고정 0.4초를 기다렸다 — 기계가 바쁘면 시트가 내려오는 애니메이션 중간에 화면을 찍어
         *   여백 침범이 수천 픽셀로 나왔다 (릴리스 테스트에서 간헐 실패: 제품 정보 시트 3424px).
         * 변경 후: 시트 frame 이 연속으로 같아질 때까지 기다린다 (이미 멈춰 있으면 곧바로 지나간다). */
        var last = sheet.frame
        var stable = 0
        for _ in 0..<60 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let f = sheet.frame
            if f == last { stable += 1 } else { stable = 0; last = f }
            if stable >= 3 { break }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let (p, s) = (win.frame, sheet.frame)
        let outside = max(0, p.minX - s.minX, s.maxX - p.maxX, p.minY - s.minY, s.maxY - p.maxY)
        var inside: [(String, CGFloat)] = []
        if let cv = sheet.contentView {
            cv.layoutSubtreeIfNeeded()
            inside = elementsOutside(cv, in: cv.bounds, window: sheet)
        }
        return Bounds(outsideWindow: outside, outsideSheet: inside, paddingPixels: paddingIntrusion(sheet))
    }

    /// 시트가 아닌 모달(오버레이·팝오버 내용)을 직접 렌더해 내부 요소 넘침만 잰다
    private func render<C: View>(_ view: C, room: NSSize) -> [(String, CGFloat)] {
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = NSRect(origin: .zero, size: room)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: room), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        defer { win.orderOut(nil); win.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        // 모달이 요구한 크기로 창을 맞춘다 — 그래야 호스트 경계 = 모달 경계가 된다
        let fit = host.fittingSize
        win.setContentSize(fit)
        host.frame = NSRect(origin: .zero, size: fit)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        return elementsOutside(host, in: host.bounds, window: win)
    }

    private func assertBounds(_ b: Bounds?, _ label: String, file: StaticString = #file, line: UInt = #line) throws {
        let b = try XCTUnwrap(b, "\(label) 시트가 붙지 않았다", file: file, line: line)
        XCTAssertLessThanOrEqual(b.outsideWindow, 1, "\(label) 시트가 창 밖으로 \(Int(b.outsideWindow))px 나갔다", file: file, line: line)
        XCTAssertTrue(b.outsideSheet.isEmpty,
                      "\(label) 시트 안 요소가 경계 밖: \(b.outsideSheet.prefix(3).map { "\($0.0) \(Int($0.1))px" }.joined(separator: ", "))",
                      file: file, line: line)
        // 여백 침범은 0 이어야 한다. 안티에일리어싱 잡음 몇 픽셀만 허용 (되돌린 작업 시작 시트는 508 이었다)
        if let px = b.paddingPixels {
            XCTAssertLessThanOrEqual(px, 8, "\(label) 시트 오른쪽 여백에 내용이 \(px)픽셀 침범했다", file: file, line: line)
        }
    }

    // ---- 재료 ----------------------------------------------------------------

    private func model() -> AppModel {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xita-sheet-\(UUID().uuidString.prefix(6))").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        scratch.append(dir)
        return AppModel(workspaceDir: dir)
    }

    /// 테스트가 만든 임시 작업 폴더 (끝나면 지운다)
    private var scratch: [String] = []

    override func tearDown() async throws {
        for d in scratch { try? FileManager.default.removeItem(atPath: d) }
        scratch = []
        try await super.tearDown()
    }

    private func item(_ id: String, _ type: String, _ name: String) -> AppModel.Item {
        AppModel.Item(id: id, type: type, revision: 1, name: name, status: "PLAN", product: "p1", kind: "", updatedAt: nil)
    }

    private func presets() -> [ProviderList.Preset] {
        let json = """
        [{"id":"openai","label":"OpenAI","key":"required","baseUrl":"https://api.openai.com/v1","api":"openai-chat"},
         {"id":"openrouter","label":"OpenRouter","key":"required","baseUrl":"https://openrouter.ai/api/v1","api":"openai-chat"}]
        """
        return (try? JSONDecoder().decode([ProviderList.Preset].self, from: Data(json.utf8))) ?? []
    }

    private func longPick() -> Pick {
        Pick(title: "모델 고르기", command: "/models", items: (0..<12).map {
            PickItem(value: "m\($0)",
                     label: "openrouter-very-long-provider-identifier/anthropic/claude-sonnet-4-5-20250929-\($0)",
                     detail: "아주 긴 설명 문장입니다", current: $0 == 0, group: "g")
        })
    }

    // ---- 확인 ----------------------------------------------------------------

    /// 관리 화면 최소 창에서 앱의 모든 시트가 창·시트 경계 안에 들어온다
    func testManageSheetsStayInsideBounds() throws {
        // 긴 provider/model id 를 실제 데몬 설정에 깐다 — 작업 시작 시트의 모델 칸이 폭을 밀지 않는 조건
        let cfg = """
        default_provider = "openrouter-very-long-provider-identifier"
        default_model = "anthropic/claude-sonnet-4-5-20250929"

        [[providers]]
        id = "openrouter-very-long-provider-identifier"
        base_url = "http://127.0.0.1:9/v1"
        models = ["anthropic/claude-sonnet-4-5-20250929"]
        timeout_secs = 10
        """
        try cfg.write(toFile: home + "/config.toml", atomically: true, encoding: .utf8)
        // 설정이 실제로 먹혔는지 먼저 확인한다 — 안 먹히면 긴 모델 조건이 사라져 검사가 헛돈다
        let loaded = try XitaBridge().providers()
        XCTAssertEqual(loaded.default?.provider, "openrouter-very-long-provider-identifier",
                       "긴 모델 조건이 걸리지 않았다 (config 가 데몬에 반영되지 않음)")
        let m = model()
        let product = item("p1", "products", "데모 제품")
        // 공백 없는 긴 토큰이 섞인 제목 — 가로 넘침을 유발하는 실제 조건
        let change = item("c1", "changes", "아주 긴 할 일 제목 https://example.com/very/long/unbreakable/path/aaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let w = manageWindow

        try assertBounds(present(size: w) { ProductInfoSheet(product: product).environmentObject(m) }, "제품 정보")
        try assertBounds(present(size: w) { StartWorkSheet(change: change, start: { _, _ in }).environmentObject(m) }, "작업 시작")
        try assertBounds(present(size: w) { StartWorkSheet(change: change, start: { _, _ in }, showInstruction: false).environmentObject(m) }, "작업 시작(지침 없음)")
        try assertBounds(present(size: w) { ImportIssuesSheet(product: product, service: "github", onStart: { _ in }).environmentObject(m) }, "이슈 가져오기")
        try assertBounds(present(size: w) { GitHubStatusSheet(product: product) }, "GitHub 상태")
        try assertBounds(present(size: w) { NewProductSheet(prefill: .constant("")).environmentObject(m) }, "새 제품")
        try assertBounds(present(size: w) { DeleteProductSheet(product: product, deleted: {}).environmentObject(m) }, "제품 삭제")
        try assertBounds(present(size: w) { AddSaleSheet(saved: {}).environmentObject(m) }, "판매 적기")
        let providerPresets = presets()
        try assertBounds(present(size: w) { ProviderConnectSheet(presets: providerPresets, done: {}) }, "provider 연결")
    }

    /// 에이전트 대화 최소 창(더 작다)에서 모델 고르기 시트가 들어온다
    func testChatPickSheetStaysInsideBounds() throws {
        let chat = ChatSession(cwd: "/tmp") { nil }
        let pick = longPick()
        try assertBounds(present(size: agentWindow) { PickSheet(pick: pick).environmentObject(chat) }, "모델 고르기(에이전트 창)")
        try assertBounds(present(size: manageWindow) { PickSheet(pick: pick).environmentObject(chat) }, "모델 고르기(관리 창)")
    }

    /// 시트가 아닌 모달 — 명령 팔레트 오버레이와 보고함 삭제 폼
    func testNonSheetModalsStayInsideBounds() {
        let m = model()
        let palette = render(CommandPalette(selection: .constant(nil), close: {}).environmentObject(m), room: NSSize(width: 700, height: 620))
        XCTAssertTrue(palette.isEmpty, "명령 팔레트 요소가 경계 밖: \(palette.prefix(3).map { "\($0.0) \(Int($0.1))px" }.joined(separator: ", "))")
        let deskForm = render(DeskDeleteForm(delete: { _, _ in }, cancel: {}), room: NSSize(width: 340, height: 420))
        XCTAssertTrue(deskForm.isEmpty, "보고함 삭제 폼 요소가 경계 밖: \(deskForm.prefix(3).map { "\($0.0) \(Int($0.1))px" }.joined(separator: ", "))")
    }
}

/// 시트를 곧바로 띄우는 그릇 (테스트 전용)
private struct SheetProbeHost<Content: View>: View {
    @State private var show = true
    @ViewBuilder let content: () -> Content
    var body: some View {
        Color.clear.sheet(isPresented: $show) { content() }
    }
}