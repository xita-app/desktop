import XCTest
import WebKit
import AppKit
@testable import XitaCoreBridge
@testable import XitaManage

/// xita 웹 이름·아이콘 — 브리지 디코딩과 아이콘 그리기 (데몬 없이)
@MainActor
final class WebBrandArtTests: XCTestCase {
    func testDecodesBrandShapes() throws {
        let t = try XitaBridge.decodeWebBrand([
            "title": "내 웹", "icon": ["kind": "text", "text": "원", "color": "#FFCC00", "version": 1_763_000_000_000],
        ])
        XCTAssertEqual(t, WebBrand(title: "내 웹", icon: .init(kind: "text", text: "원", color: "#FFCC00", version: 1_763_000_000_000)))
        let d = try XitaBridge.decodeWebBrand(["title": "Xita", "icon": ["kind": "default", "version": 0]])
        XCTAssertEqual(d, WebBrand(icon: .init(kind: "default", version: 0)))
        XCTAssertNil(d.icon.text)
        XCTAssertThrowsError(try XitaBridge.decodeWebBrand(["enabled": true]), "다른 모양은 던진다")
    }

    func testColorsMatchTheWebRule() {
        XCTAssertEqual(WebIconArt.hex(WebIconArt.color(hex: "#0A84FF")!), "#0A84FF")
        XCTAssertNil(WebIconArt.rgb("#-12345"))
        XCTAssertTrue(WebIconArt.darkInk("#FFCC00"), "밝은 바탕엔 검은 글자")
        XCTAssertFalse(WebIconArt.darkInk("#102030"))
        XCTAssertFalse(WebIconArt.darkInk("#0A84FF"))
    }

    private func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> NSColor {
        rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) ?? .clear
    }

    private func inkPixels(_ rep: NSBitmapImageRep, dark: Bool) -> Int {
        var n = 0
        for x in stride(from: 140, to: 372, by: 4) {
            for y in stride(from: 140, to: 372, by: 4) {
                let c = pixel(rep, x, y)
                if dark ? c.redComponent < 0.3 && c.greenComponent < 0.3 : c.blueComponent > 0.9 && c.redComponent > 0.9 { n += 1 }
            }
        }
        return n
    }

    func testTextIconIsA512RoundedSquareWithCenteredInk() throws {
        let data = try XCTUnwrap(WebIconArt.png(WebIconArt.textRep("원", colorHex: "#FFCC00")))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual([rep.pixelsWide, rep.pixelsHigh], [512, 512])
        XCTAssertEqual(pixel(rep, 2, 2).alphaComponent, 0, accuracy: 0.01, "둥근 모서리 밖은 투명")
        // 브라우저가 읽는 바이트 그대로 #FFCC00 (원시 샘플값)
        var raw = [Int](repeating: 0, count: 4)
        rep.getPixel(&raw, atX: 256, y: 8)
        let chunks = ["iCCP", "sRGB", "gAMA", "cHRM"].filter { data.range(of: Data($0.utf8)) != nil }
        XCTAssertEqual(Array(raw.prefix(3)), [255, 204, 0], "배경 원시값 (PNG 색 청크: \(chunks), \(rep.colorSpace.localizedName ?? "-"))")
        XCTAssertGreaterThan(inkPixels(rep, dark: true), 30, "가운데에 검은 글자")
        // 두 글자·이모지도 가운데에 그려진다
        for t in ["AB", "😀"] {
            let r = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(WebIconArt.png(WebIconArt.textRep(t, colorHex: "#102030")))))
            var drawn = 0
            for x in stride(from: 140, to: 372, by: 4) {
                for y in stride(from: 140, to: 372, by: 4) {
                    let c = pixel(r, x, y)
                    if abs(c.redComponent - 0x10 / 255.0) > 0.1 || abs(c.blueComponent - 0x30 / 255.0) > 0.1 { drawn += 1 }
                }
            }
            XCTAssertGreaterThan(drawn, 30, "\(t) 가 가운데에 보인다")
        }
        let std = try XCTUnwrap(WebIconArt.standardRep(pixels: 512))
        XCTAssertEqual(pixel(std, 2, 2).alphaComponent, 0, accuracy: 0.01)
        XCTAssertGreaterThan(inkPixels(std, dark: false), 30, "기본 아이콘의 흰 X")
    }

    func testPhotosAreCroppedToASquareAndSvgFits() throws {
        let wide = try XCTUnwrap(WebIconArt.canvas(width: 300, height: 100) { r in
            NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
            r.fill()
        })
        let src = try XCTUnwrap(wide.representation(using: .png, properties: [:]))
        XCTAssertEqual(pixel(try XCTUnwrap(NSBitmapImageRep(data: src)), 150, 50).alphaComponent, 1, accuracy: 0.01, "원본은 꽉 찬 빨강")
        let cover = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(WebIconArt.squarePNG(src, fit: false))))
        XCTAssertEqual([cover.pixelsWide, cover.pixelsHigh], [512, 512])
        XCTAssertEqual(pixel(cover, 256, 2).alphaComponent, 1, accuracy: 0.01, "사진은 가운데를 잘라 꽉 채운다")
        let fit = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(WebIconArt.squarePNG(src, fit: true))))
        XCTAssertEqual(pixel(fit, 256, 2).alphaComponent, 0, accuracy: 0.01, "fit 은 위아래가 빈다")
        // SVG: NSImage 가 읽으면 PNG 를, 못 읽으면 nil (데몬이 SVG 를 그대로 쓴다)
        let svg = Data(##"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><rect width="20" height="20" fill="#00FF00"/></svg>"##.utf8)
        let png = WebIconArt.squarePNG(svg, fit: true)
        XCTAssertEqual(png != nil, NSImage(data: svg) != nil)
    }

    func testDaemonErrorsBecomePlainSentences() {
        let e = XitaBridgeError.daemon(#"HTTP 400 {"error":"아이콘 글자는 1~2자(또는 이모지 하나)까지입니다"}"#)
        XCTAssertEqual(WebIconArt.message(e), "아이콘 글자는 1~2자(또는 이모지 하나)까지입니다")
        XCTAssertEqual(WebIconArt.message(XitaBridgeError.invalidResponse), "xita-core: invalid bridge response")
    }
}

/// xita 웹 이름·아이콘 — 실제 데몬과 xita 웹 설정 카드 (데몬 바이너리 `core/target/debug/xitad`)
@MainActor
final class WebBrandDaemonTests: DaemonCase {
    private func until(_ seconds: Double = 8, _ ok: () async -> Bool) async throws -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await ok() { return true }
            try await Task.sleep(for: .milliseconds(200))
        }
        return await ok()
    }

    private func get(_ path: String) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(URL(string: XitaBridge.base.absoluteString + path))
        let (d, r) = try await URLSession.shared.data(from: url)
        return (d, try XCTUnwrap(r as? HTTPURLResponse))
    }

    func testBridgeRoundTripAndPublicIcon() async throws {
        let bridge = XitaBridge()
        XCTAssertEqual(try bridge.webBrand(), WebBrand(title: "Xita", icon: .init(kind: "default", version: 0)))
        let png = try XCTUnwrap(WebIconArt.png(WebIconArt.textRep("원", colorHex: "#FFCC00")))
        let saved = try bridge.setWebBrand(title: "  내 관리판 ", icon: .text("원", color: "#FFCC00", png: png))
        XCTAssertEqual(saved.title, "내 관리판")
        XCTAssertEqual(saved.icon, .init(kind: "text", text: "원", color: "#FFCC00", version: saved.icon.version))
        XCTAssertEqual(try bridge.webBrand(), saved)
        // 홈 화면 아이콘은 토큰 없이, 앱이 그린 PNG 그대로
        let (body, resp) = try await get("/app/icon.png?v=\(saved.icon.version ?? 0)")
        XCTAssertEqual(resp.statusCode, 200)
        XCTAssertEqual(resp.value(forHTTPHeaderField: "Content-Type"), "image/png")
        XCTAssertEqual(body, png)
        let (_, fav) = try await get("/favicon.ico")
        XCTAssertEqual(fav.value(forHTTPHeaderField: "Content-Type"), "image/svg+xml", "파비콘은 데몬이 그린 글자 SVG")
        // JPEG 이미지 (앱이 정사각형 PNG 를 같이 보낸다)
        let photo = try XCTUnwrap(WebIconArt.textRep("J", colorHex: "#336699", pixels: 64)?.representation(using: .jpeg, properties: [:]))
        let s2 = try bridge.setWebBrand(title: saved.title, icon: .image(mime: "image/jpeg", data: photo, png: WebIconArt.squarePNG(photo, fit: false)))
        XCTAssertEqual(s2.icon.kind, "image")
        XCTAssertGreaterThan(s2.icon.version ?? 0, saved.icon.version ?? 0)
        // 틀린 값은 데몬이 거절하고 읽을 수 있는 문장이 온다. 저장된 값은 그대로
        XCTAssertThrowsError(try bridge.setWebBrand(title: nil, icon: .text("ABC", color: "#000000", png: nil))) { e in
            XCTAssertTrue(WebIconArt.message(e).contains("1~2자"), "\(e)")
        }
        XCTAssertThrowsError(try bridge.setWebBrand(title: nil, icon: .image(mime: "image/png", data: Data(count: PickedWebIcon.maxBytes + 1), png: nil)))
        XCTAssertEqual(try bridge.webBrand(), s2)
        // 기본으로
        let d = try bridge.setWebBrand(title: nil, icon: .standard)
        XCTAssertEqual(d.title, "Xita")
        XCTAssertEqual(d.icon.kind, "default")
    }

    /// xita 웹 설정 카드의 실제 클릭 경로: 글자 아이콘을 골라 저장하면 canvas 가 그린 512 PNG 가 데몬에 가고 탭 제목·파비콘·사이드바가 바뀐다
    func testWebSettingsCardSavesTextIcon() async throws {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: """
            window.__errs = [];
            window.addEventListener('error', e => window.__errs.push(String(e.message)));
            window.addEventListener('unhandledrejection', e => window.__errs.push(String(e.reason)));
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: cfg)
        web.load(URLRequest(url: XitaBridge.base.appendingPathComponent("app/")))
        let js: (String) async -> Any? = { try? await web.evaluateJavaScript($0) }
        let loaded = try await until { await js("!!document.querySelector('#nav a, #nav button, #nav .nav-item')") as? Bool ?? false }
        XCTAssertTrue(loaded, "xita 웹이 뜨지 않았다")
        _ = await js("location.hash = '#/settings'")
        let card = try await until { await js("!!document.querySelector('form[data-brand-form]')") as? Bool ?? false }
        XCTAssertTrue(card, "설정에 '웹 이름·아이콘' 카드가 없다")
        let cardText = await js("document.querySelector('form[data-brand-form]').innerText") as? String ?? ""
        XCTAssertTrue(cardText.contains("웹 이름·아이콘") && cardText.contains("기본으로 되돌리기"), cardText)
        _ = await js("""
            (() => { const f = document.querySelector('form[data-brand-form]');
              f.elements.title.value = '웹 테스트';
              f.querySelector('[data-brand-kind="text"]').click();
              f.elements.icon_text.value = '원';
              f.elements.icon_color.value = '#ffcc00';
              f.elements.icon_text.dispatchEvent(new Event('input', { bubbles: true }));
              f.requestSubmit() })()
            """)
        let bridge = XitaBridge()
        let saved = try await until { (try? bridge.webBrand())?.icon.kind == "text" }
        XCTAssertTrue(saved, "웹 카드에서 저장되지 않았다")
        let b = try bridge.webBrand()
        XCTAssertEqual(b.title, "웹 테스트")
        XCTAssertEqual(b.icon.text, "원")
        XCTAssertEqual(b.icon.color, "#FFCC00")
        // canvas 가 그린 512 PNG 가 홈 화면 아이콘이 된다
        let (png, resp) = try await get("/app/icon.png?v=\(b.icon.version ?? 0)")
        XCTAssertEqual(resp.value(forHTTPHeaderField: "Content-Type"), "image/png")
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png), "PNG 를 읽지 못했다")
        XCTAssertEqual([rep.pixelsWide, rep.pixelsHigh], [512, 512])
        XCTAssertEqual(rep.colorAt(x: 2, y: 2)?.alphaComponent ?? 1, 0, accuracy: 0.01, "canvas 도 둥근 모서리")
        // 탭 제목·파비콘·사이드바 (저장 뒤 다시 그린 설정 화면까지 기다린다)
        let v = b.icon.version ?? 0
        let want = "웹 테스트|/app/icon?v=\(v)|/app/icon.png?v=\(v)|웹 테스트|/app/icon?v=\(v)"
        let probe = """
            [document.title, document.querySelector('link[rel="icon"]')?.getAttribute('href'),
             document.querySelector('link[rel="apple-touch-icon"]')?.getAttribute('href'),
             document.querySelector('#brand-name')?.textContent, document.querySelector('#brand-mark')?.getAttribute('src')].join('|')
            """
        _ = try await until { await js(probe) as? String == want }
        let state = await js(probe) as? String
        XCTAssertEqual(state, want)
        // 새로 여는 index 에는 데몬이 이름·아이콘 주소를 넣어 준다
        let (html, _) = try await get("/app/")
        let page = String(decoding: html, as: UTF8.self)
        XCTAssertTrue(page.contains("<title>웹 테스트</title>") && page.contains("href=\"/app/icon?v=\(v)\""), String(page.prefix(600)))
        let toasts = await js("[...document.querySelectorAll('#toasts .toast.error')].map(t=>t.innerText).join(' | ')") as? String ?? ""
        XCTAssertEqual(toasts, "")
        let errs = await js("window.__errs.join(' | ')") as? String ?? "?"
        XCTAssertEqual(errs, "")
    }
}
