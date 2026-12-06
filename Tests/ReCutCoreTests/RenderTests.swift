import XCTest
import CoreImage
import CoreGraphics
@testable import ReCutCore

final class RenderTests: XCTestCase {
    func assertRect(_ r: CGRect, _ e: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.minX, e.minX, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(r.minY, e.minY, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(r.width, e.width, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(r.height, e.height, accuracy: 0.01, file: file, line: line)
    }

    func testOutputFormatSizes() {
        XCTAssertEqual(OutputFormat.vertical.renderSize(source: CGSize(width: 1920, height: 1080)), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(OutputFormat.square.renderSize(source: .zero), CGSize(width: 1080, height: 1080))
        XCTAssertEqual(OutputFormat.portrait.renderSize(source: .zero), CGSize(width: 1080, height: 1350))
        let original = OutputFormat.original.renderSize(source: CGSize(width: 3840, height: 2160))
        XCTAssertEqual(original, CGSize(width: 1920, height: 1080))
        let odd = OutputFormat.original.renderSize(source: CGSize(width: 721, height: 1279))
        XCTAssertEqual(Int(odd.width) % 2, 0)
        XCTAssertEqual(Int(odd.height) % 2, 0)
    }

    func testPortraitPhoneVideoFillsExactly() {
        // iPhone portrait video: stored 1920x1080 with a 90 degree rotation.
        let natural = CGSize(width: 1920, height: 1080)
        let rot = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        XCTAssertEqual(ReframeMath.orientedSize(natural: natural, preferred: rot), CGSize(width: 1080, height: 1920))
        let t = ReframeMath.transform(natural: natural, preferred: rot, render: CGSize(width: 1080, height: 1920), reframe: Reframe())
        assertRect(CGRect(origin: .zero, size: natural).applying(t), CGRect(x: 0, y: 0, width: 1080, height: 1920))
    }

    func testLandscapeIntoVerticalCropsCenter() {
        let natural = CGSize(width: 1920, height: 1080)
        let t = ReframeMath.transform(natural: natural, preferred: .identity, render: CGSize(width: 1080, height: 1920), reframe: Reframe())
        let r = CGRect(origin: .zero, size: natural).applying(t)
        let s = 1920.0 / 1080.0
        assertRect(r, CGRect(x: (1080 - 1920 * s) / 2, y: 0, width: 1920 * s, height: 1920))
    }

    func testZoomPanAndMirror() {
        let natural = CGSize(width: 1080, height: 1920)
        let render = CGSize(width: 1080, height: 1920)
        var rf = Reframe()
        rf.zoom = 2
        let zoomed = CGRect(origin: .zero, size: natural).applying(ReframeMath.transform(natural: natural, preferred: .identity, render: render, reframe: rf))
        assertRect(zoomed, CGRect(x: -540, y: -960, width: 2160, height: 3840))
        rf.panX = 1   // look at the right edge
        let panned = CGRect(origin: .zero, size: natural).applying(ReframeMath.transform(natural: natural, preferred: .identity, render: render, reframe: rf))
        XCTAssertEqual(panned.maxX, 1080, accuracy: 0.01)
        var m = Reframe()
        m.mirror = true
        let t = ReframeMath.transform(natural: natural, preferred: .identity, render: render, reframe: m)
        let p = CGPoint(x: 100, y: 50).applying(t)
        XCTAssertEqual(p.x, 980, accuracy: 0.01)
        XCTAssertEqual(p.y, 50, accuracy: 0.01)
    }

    func testCoreImageTransformFlipsOrigin() {
        let t = CGAffineTransform(translationX: 10, y: 20)
        let ci = ReframeMath.coreImageTransform(t, sourceHeight: 100, renderHeight: 200)
        // Top-left pixel (0,0) in UIKit space is (0,100) in CI space; it lands at (10,20) UIKit = (10,180) CI.
        let p = CGPoint(x: 0, y: 100).applying(ci)
        XCTAssertEqual(p.x, 10, accuracy: 1e-9)
        XCTAssertEqual(p.y, 180, accuracy: 1e-9)
    }

    func testLooksAreVisible() {
        let src = CIImage(color: CIColor(red: 0.8, green: 0.3, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let base = Fixtures.pixel(src, x: 2, y: 2)
        var look = Look()
        XCTAssertEqual(Fixtures.pixel(LookRenderer.apply(look, to: src), x: 2, y: 2), base)
        look.filter = .mono
        look.intensity = 1
        let mono = Fixtures.pixel(LookRenderer.apply(look, to: src), x: 2, y: 2)
        XCTAssertLessThanOrEqual(abs(Int(mono[0]) - Int(mono[1])), 3)
        XCTAssertLessThanOrEqual(abs(Int(mono[1]) - Int(mono[2])), 3)
        for f in LookFilter.allCases where f != .none {
            look.filter = f
            let out = LookRenderer.apply(look, to: src)
            XCTAssertEqual(out.extent, src.extent, "\(f)")
            let px = Fixtures.pixel(out, x: 4, y: 4)
            let diff = zip(px, base).map { abs(Int($0) - Int($1)) }.reduce(0, +)
            XCTAssertGreaterThan(diff, 6, "\(f) should visibly change the color")
        }
    }

    func testTextRendererAllStyles() {
        for style in TextStyle.allCases {
            let img = TextRenderer.render(text: "Wait for it... this is a long caption line", style: style, fontSize: 60, maxWidth: 900)
            XCTAssertNotNil(img, "\(style)")
            XCTAssertLessThanOrEqual(img?.width ?? 9999, 900 + 8, "\(style)")
            XCTAssertGreaterThan(img?.height ?? 0, 60, "\(style)")
        }
        XCTAssertNil(TextRenderer.render(text: "   ", style: .bold, fontSize: 60, maxWidth: 900))
    }

    func testRecipeDrawsHookOnlyWhileShown() {
        let size = CGSize(width: 200, height: 400)
        let textImage = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 40))
        let hook = OverlayImage(image: textImage, centerX: 0.5, centerY: 0.25, start: 0, end: 2, motion: .hook)
        let recipe = RenderRecipe(renderSize: size, ciTransform: .identity, look: Look(), overlays: [hook])
        let source = CIImage(color: CIColor(red: 0, green: 0, blue: 0.5)).cropped(to: CGRect(origin: .zero, size: size))
        let during = recipe.compose(source: source, time: 1.0)
        XCTAssertEqual(during.extent, CGRect(origin: .zero, size: size))
        // Hook centre: x = 100, 25% from top = y 300 in CI coordinates.
        let on = Fixtures.pixel(during, x: 100, y: 300)
        XCTAssertGreaterThan(on[0], 240)
        let after = Fixtures.pixel(recipe.compose(source: source, time: 2.5), x: 100, y: 300)
        XCTAssertLessThan(after[0], 15)
    }
}
