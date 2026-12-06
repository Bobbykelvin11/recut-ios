import Foundation
import CoreGraphics
import CoreText

/// Draws caption / hook / overlay text into a transparent image with Core Text (works on iOS and macOS).
public enum TextRenderer {
    struct Palette {
        var fill: CGColor
        var stroke: CGColor?
        var background: CGColor?
        var glow: CGColor?
        var shadow: Bool
        var pill: Bool
    }

    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }

    static func palette(_ style: TextStyle) -> Palette {
        switch style {
        case .bold:
            return Palette(fill: rgb(1, 1, 1), stroke: rgb(0, 0, 0), background: nil, glow: nil, shadow: false, pill: false)
        case .box:
            return Palette(fill: rgb(0.05, 0.05, 0.05), stroke: nil, background: rgb(1, 0.86, 0.1), glow: nil, shadow: false, pill: false)
        case .pill:
            return Palette(fill: rgb(1, 1, 1), stroke: nil, background: rgb(0, 0, 0, 0.62), glow: nil, shadow: false, pill: true)
        case .neon:
            return Palette(fill: rgb(1, 0.92, 0.98), stroke: nil, background: nil, glow: rgb(1, 0.2, 0.75), shadow: false, pill: false)
        case .classic:
            return Palette(fill: rgb(1, 1, 1), stroke: nil, background: nil, glow: nil, shadow: true, pill: false)
        }
    }

    static func font(size: CGFloat) -> CTFont {
        if let f = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) {
            if let heavy = CTFontCreateCopyWithSymbolicTraits(f, size, nil, .traitBold, .traitBold) { return heavy }
            return f
        }
        return CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    static func attributed(_ text: String, font: CTFont, color: CGColor, strokeWidth: CGFloat?, strokeColor: CGColor?) -> NSAttributedString {
        var alignment = CTTextAlignment.center
        let paragraph: CTParagraphStyle = withUnsafePointer(to: &alignment) { ptr in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: ptr)
            return CTParagraphStyleCreate(&setting, 1)
        }
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        if let w = strokeWidth, let c = strokeColor {
            attrs[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: Double(w))
            attrs[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = c
        }
        return NSAttributedString(string: text, attributes: attrs)
    }

    /// Renders `text` centered, wrapped to `maxWidth` pixels. Returns nil for empty text.
    public static func render(text: String, style: TextStyle, fontSize: CGFloat, maxWidth: CGFloat) -> CGImage? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || fontSize < 4 || maxWidth < 20 { return nil }
        let p = palette(style)
        let f = font(size: fontSize)
        let boxed = p.background != nil
        let pad: CGFloat = boxed ? fontSize * 0.45 : fontSize * 0.35
        let fillText = attributed(clean, font: f, color: p.fill, strokeWidth: nil, strokeColor: nil)
        let setter = CTFramesetterCreateWithAttributedString(fillText)
        let limit = CGSize(width: max(10, maxWidth - pad * 2), height: CGFloat.greatestFiniteMagnitude)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, limit, nil)
        let textW: CGFloat = ceil(suggested.width) + 4
        let textH: CGFloat = ceil(suggested.height) + 4
        let width = Int(textW + pad * 2)
        let height = Int(textH + pad * 2)
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let canvas = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        if let bg = p.background {
            let wanted: CGFloat = p.pill ? fontSize * 0.9 : fontSize * 0.25
            let radius: CGFloat = max(0, min(wanted, canvas.height / 2 - 0.5, canvas.width / 2 - 0.5))
            let path = CGPath(roundedRect: canvas, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(bg)
            ctx.fillPath()
        }

        let textRect = CGRect(x: pad, y: pad, width: textW, height: textH)
        let path = CGPath(rect: textRect, transform: nil)

        func draw(_ s: NSAttributedString) {
            let fs = CTFramesetterCreateWithAttributedString(s)
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
        }

        if let stroke = p.stroke {
            // Thick outline first, then the fill on top: the classic short-video caption look.
            draw(attributed(clean, font: f, color: stroke, strokeWidth: 16, strokeColor: stroke))
        }
        if let glow = p.glow {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: fontSize * 0.55, color: glow)
            draw(fillText)
            draw(fillText)
            ctx.restoreGState()
        }
        if p.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.06), blur: fontSize * 0.22, color: rgb(0, 0, 0, 0.85))
        }
        draw(fillText)
        return ctx.makeImage()
    }
}
