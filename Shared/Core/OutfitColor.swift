import Foundation
import CoreGraphics

// MARK: - Model

public struct RGBColor: Codable, Equatable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// Rec. 709 luma of gamma-encoded values.
    public var luma: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    public var saturation: Double {
        let mx = max(r, g, b)
        let mn = min(r, g, b)
        return mx > 0 ? (mx - mn) / mx : 0
    }
}

public struct OutfitSwatch: Identifiable, Equatable, Sendable {
    public var name: String
    public var color: RGBColor
    public var id: String { name }

    /// Natural fabric tones (an off-white rather than pure white, a soft black rather than pure black).
    public static let all: [OutfitSwatch] = [
        OutfitSwatch(name: "White", color: RGBColor(0.93, 0.92, 0.89)),
        OutfitSwatch(name: "Black", color: RGBColor(0.07, 0.07, 0.08)),
        OutfitSwatch(name: "Red", color: RGBColor(0.70, 0.10, 0.12)),
        OutfitSwatch(name: "Blue", color: RGBColor(0.15, 0.35, 0.75)),
        OutfitSwatch(name: "Green", color: RGBColor(0.15, 0.50, 0.25)),
        OutfitSwatch(name: "Navy", color: RGBColor(0.10, 0.14, 0.30)),
        OutfitSwatch(name: "Gray", color: RGBColor(0.50, 0.50, 0.50)),
        OutfitSwatch(name: "Beige", color: RGBColor(0.82, 0.74, 0.60)),
    ]
}

/// Luma statistics of the garment, measured once on the frame the user tapped (keeps the result steady over time).
public struct GarmentStats: Codable, Equatable, Sendable {
    public var low: Double
    public var high: Double
    public var mean: Double
    public init(low: Double, high: Double, mean: Double) {
        self.low = low
        self.high = high
        self.mean = mean
    }
}

public struct OutfitItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    /// Lab color of the tapped fabric.
    public var seedLab: [Double]
    public var tolerance: Double = 0.45
    public var target: RGBColor
    public var targetName: String
    public var strength: Double = 1.0
    public var stats: GarmentStats
    /// Average color of the whole frame (used to match the scene's white balance).
    public var sceneAverage: RGBColor
    /// Off when the clothing itself is skin-colored (then only the face area is excluded).
    public var excludeSkin: Bool
    public var seedPoint: CGPoint
    public var seedSourceTime: Double

    public init(name: String, seedLab: [Double], target: RGBColor, targetName: String, stats: GarmentStats,
                sceneAverage: RGBColor, excludeSkin: Bool, seedPoint: CGPoint, seedSourceTime: Double, tolerance: Double = 0.45) {
        self.name = name
        self.seedLab = seedLab
        self.target = target
        self.targetName = targetName
        self.stats = stats
        self.sceneAverage = sceneAverage
        self.excludeSkin = excludeSkin
        self.seedPoint = seedPoint
        self.seedSourceTime = seedSourceTime
        self.tolerance = tolerance
    }
}

public enum OutfitQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case fast, best
    public var id: String { rawValue }
    public var label: String { self == .fast ? "Preview (fast)" : "Best (slower)" }
    /// Long side of the frame used for the mask.
    public var workingSide: Int { self == .fast ? 360 : 960 }
}

public struct OutfitSettings: Codable, Equatable, Sendable {
    public var items: [OutfitItem] = []
    public var exportQuality: OutfitQuality = .best
    public init() {}
    public static let maxItems = 2
}

// MARK: - Color math

public enum ColorMath {
    public static func srgbToLinear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    public static func linearToSrgb(_ c: Double) -> Double {
        let v = max(0, c)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    static func f(_ t: Double) -> Double {
        t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116.0
    }

    /// Gamma sRGB (0...1) -> CIE Lab (D65).
    public static func lab(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let lr = srgbToLinear(r)
        let lg = srgbToLinear(g)
        let lb = srgbToLinear(b)
        let x = (0.4124 * lr + 0.3576 * lg + 0.1805 * lb) / 0.95047
        let y = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
        let z = (0.0193 * lr + 0.1192 * lg + 0.9505 * lb) / 1.08883
        let fx = f(x)
        let fy = f(y)
        let fz = f(z)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }
}

/// 64x64x64 lookup of Lab values for 8-bit sRGB (fast per-pixel masks).
public final class LabLUT: @unchecked Sendable {
    public static let shared = LabLUT()
    let table: [Float]

    init() {
        var t = [Float](repeating: 0, count: 64 * 64 * 64 * 3)
        for r in 0..<64 {
            for g in 0..<64 {
                for b in 0..<64 {
                    let lab = ColorMath.lab((Double(r) + 0.5) / 64, (Double(g) + 0.5) / 64, (Double(b) + 0.5) / 64)
                    let i = ((r * 64 + g) * 64 + b) * 3
                    t[i] = Float(lab.0)
                    t[i + 1] = Float(lab.1)
                    t[i + 2] = Float(lab.2)
                }
            }
        }
        table = t
    }

    @inline(__always)
    public func lab(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (Float, Float, Float) {
        let i = ((Int(r >> 2) * 64 + Int(g >> 2)) * 64 + Int(b >> 2)) * 3
        return (table[i], table[i + 1], table[i + 2])
    }
}

public enum ColorMask {
    /// Lightness counts less than hue, so folds and shadows of the same fabric stay selected.
    public static let lightnessWeight: Float = 0.35

    /// Soft color match: 1 inside 75% of the threshold, 0 beyond 125%. Tolerance 0...1 maps to a Lab distance of 6...40.
    @inline(__always)
    public static func similarity(_ lab: (Float, Float, Float), seed: (Float, Float, Float), tolerance: Float) -> Float {
        let dl = (lab.0 - seed.0) * lightnessWeight
        let da = lab.1 - seed.1
        let db = lab.2 - seed.2
        let d = (dl * dl + da * da + db * db).squareRoot()
        let t = 6 + max(0, min(1, tolerance)) * 34
        let v = (1.25 * t - d) / (0.5 * t)
        return max(0, min(1, v))
    }

    /// Skin likelihood from a YCbCr ellipse (0...1).
    @inline(__always)
    public static func skin(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Float {
        let rf = Float(r)
        let gf = Float(g)
        let bf = Float(b)
        let cb: Float = 128 - 0.168736 * rf - 0.331264 * gf + 0.5 * bf
        let cr: Float = 128 + 0.5 * rf - 0.418688 * gf - 0.081312 * bf
        let u = (cb - 102) / 22
        let v = (cr - 152) / 20
        let d = u * u + v * v
        let luma: Float = 0.299 * rf + 0.587 * gf + 0.114 * bf
        if luma < 40 { return 0 }   // very dark pixels are never treated as skin
        return max(0, min(1, (1.2 - d) / 0.4))
    }

    /// 1 = keep, 0 = face or hair area. Boxes are top-left normalized; they are grown up (hair), sideways and a little down (chin).
    public static func faceExclusion(_ faces: [CGRect], width: Int, height: Int) -> [Float] {
        var keep = [Float](repeating: 1, count: width * height)
        for f in faces {
            let x0 = Int(((f.minX - f.width * 0.30) * CGFloat(width)).rounded(.down))
            let x1 = Int(((f.maxX + f.width * 0.30) * CGFloat(width)).rounded(.up))
            let y0 = Int(((f.minY - f.height * 0.70) * CGFloat(height)).rounded(.down))
            let y1 = Int(((f.maxY + f.height * 0.12) * CGFloat(height)).rounded(.up))
            let xa = max(0, x0), xb = min(width, x1), ya = max(0, y0), yb = min(height, y1)
            if xa >= xb || ya >= yb { continue }
            for y in ya..<yb {
                for x in xa..<xb { keep[y * width + x] = 0 }
            }
        }
        return keep
    }
}

// MARK: - Recolor plan (one affine color matrix in gamma space)

/// out = M * in + bias, in gamma-encoded sRGB. Luma is remapped affinely (monotonic: folds, highlights and grain keep
/// their relative strength) and the color is taken from the target, with a little of the original color variation kept.
public struct RecolorPlan: Equatable, Sendable {
    /// Row-major 3x3.
    public var m: [Double]
    public var bias: [Double]
    public var scale: Double
    public var offset: Double
    public var targetLow: Double
    public var targetHigh: Double

    static let w = [0.2126, 0.7152, 0.0722]

    public func apply(_ c: RGBColor) -> RGBColor {
        let i = [c.r, c.g, c.b]
        var o = [0.0, 0.0, 0.0]
        for k in 0..<3 {
            var s = bias[k]
            for j in 0..<3 { s += m[k * 3 + j] * i[j] }
            o[k] = min(1, max(0, s))
        }
        return RGBColor(o[0], o[1], o[2])
    }

    /// Neutral targets (white, gray, black) are tinted toward the scene's average color so they sit in the same light.
    public static func tinted(_ target: RGBColor, scene: RGBColor, amount: Double = 0.35) -> RGBColor {
        guard target.saturation < 0.12 else { return target }
        let l = max(0.02, scene.luma)
        func ch(_ t: Double, _ s: Double) -> Double {
            let n = min(1.25, max(0.8, s / l))
            return min(1, max(0, t * (1 + amount * (n - 1))))
        }
        return RGBColor(ch(target.r, scene.r), ch(target.g, scene.g), ch(target.b, scene.b))
    }

    public static func make(stats: GarmentStats, target rawTarget: RGBColor, scene: RGBColor) -> RecolorPlan {
        let target = tinted(rawTarget, scene: scene)
        let lt = max(0.02, target.luma)
        var lo = stats.low
        var hi = stats.high
        if hi - lo < 0.04 {
            lo = stats.mean - 0.02
            hi = stats.mean + 0.02
        }
        let srcSpan = hi - lo
        let mean = min(hi, max(lo, stats.mean))
        let meanPos = (mean - lo) / srcSpan
        var span: Double
        let alpha: Double
        if lt > mean + 0.15 {
            // Dark to light: widen the range so a white shirt gets real shading, capped below blown-out white.
            span = min(0.40, max(0.18, srcSpan * 1.6))
            alpha = 0.06
        } else if lt < mean - 0.15 {
            // Light to dark: compress the range, keep the folds readable.
            span = min(0.18, max(0.06, srcSpan * 0.6))
            alpha = 0.06
        } else {
            // Similar lightness (hue change): keep the original shading as it is.
            span = srcSpan
            alpha = 0.15
        }
        var low = lt - meanPos * span
        var high = low + span
        if high > 0.97 {
            low -= high - 0.97
            high = 0.97
        }
        if low < 0.015 {
            high += 0.015 - low
            low = 0.015
        }
        span = high - low
        let s = span / srcSpan
        let off = low - s * lo
        let c = [target.r / lt, target.g / lt, target.b / lt]
        var m = [Double](repeating: 0, count: 9)
        var bias = [0.0, 0.0, 0.0]
        for k in 0..<3 {
            for j in 0..<3 {
                let identity = k == j ? 1.0 : 0.0
                m[k * 3 + j] = c[k] * s * w[j] + alpha * (identity - w[j])
            }
            bias[k] = c[k] * off
        }
        return RecolorPlan(m: m, bias: bias, scale: s, offset: off, targetLow: low, targetHigh: high)
    }
}

public enum OutfitGeometry {
    /// A tap on the preview (normalized to the output frame) -> normalized point in the upright source frame.
    public static func sourcePoint(renderNormalized p: CGPoint, oriented: CGSize, render: CGSize, reframe: Reframe) -> CGPoint {
        let t = ReframeMath.transform(natural: oriented, preferred: .identity, render: render, reframe: reframe)
        let px = CGPoint(x: p.x * render.width, y: p.y * render.height).applying(t.inverted())
        return CGPoint(x: min(1, max(0, px.x / oriented.width)), y: min(1, max(0, px.y / oriented.height)))
    }

    /// Upright transform (raw buffer -> upright frame) for Core Image.
    public static func orientCI(natural: CGSize, preferred: CGAffineTransform) -> CGAffineTransform {
        let rotated = CGRect(origin: .zero, size: natural).applying(preferred)
        let tl = preferred.concatenating(CGAffineTransform(translationX: -rotated.minX, y: -rotated.minY))
        return ReframeMath.coreImageTransform(tl, sourceHeight: natural.height, renderHeight: abs(rotated.height))
    }

    /// Upright frame -> output frame (fill, zoom, pan, mirror) for Core Image.
    public static func reframeCI(oriented: CGSize, render: CGSize, reframe: Reframe) -> CGAffineTransform {
        let tl = ReframeMath.transform(natural: oriented, preferred: .identity, render: render, reframe: reframe)
        return ReframeMath.coreImageTransform(tl, sourceHeight: oriented.height, renderHeight: render.height)
    }
}
