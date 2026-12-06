import Foundation
import CoreGraphics

/// Plain-array image helpers for the clothing mask (row-major, top row first, values 0...1).
public enum MaskOps {
    // MARK: Morphology

    static func pass(_ src: [Float], _ w: Int, _ h: Int, radius r: Int, horizontal: Bool, useMax: Bool) -> [Float] {
        if r <= 0 { return src }
        var out = [Float](repeating: 0, count: src.count)
        for y in 0..<h {
            for x in 0..<w {
                var v: Float = useMax ? 0 : 1
                for k in -r...r {
                    let xx = horizontal ? min(w - 1, max(0, x + k)) : x
                    let yy = horizontal ? y : min(h - 1, max(0, y + k))
                    let s = src[yy * w + xx]
                    v = useMax ? max(v, s) : min(v, s)
                }
                out[y * w + x] = v
            }
        }
        return out
    }

    public static func erode(_ m: [Float], _ w: Int, _ h: Int, radius: Int) -> [Float] {
        pass(pass(m, w, h, radius: radius, horizontal: true, useMax: false), w, h, radius: radius, horizontal: false, useMax: false)
    }

    public static func dilate(_ m: [Float], _ w: Int, _ h: Int, radius: Int) -> [Float] {
        pass(pass(m, w, h, radius: radius, horizontal: true, useMax: true), w, h, radius: radius, horizontal: false, useMax: true)
    }

    /// Opening removes specks, closing fills small holes.
    public static func cleanup(_ m: [Float], _ w: Int, _ h: Int, radius: Int) -> [Float] {
        let opened = dilate(erode(m, w, h, radius: radius), w, h, radius: radius)
        return erode(dilate(opened, w, h, radius: radius), w, h, radius: radius)
    }

    // MARK: Box filter and guided filter

    /// Mean over a (2r+1)^2 window using an integral image (edges use the part of the window inside the image).
    public static func boxMean(_ src: [Float], _ w: Int, _ h: Int, radius r: Int) -> [Float] {
        let iw = w + 1
        var integral = [Double](repeating: 0, count: iw * (h + 1))
        for y in 0..<h {
            var row = 0.0
            for x in 0..<w {
                row += Double(src[y * w + x])
                integral[(y + 1) * iw + x + 1] = integral[y * iw + x + 1] + row
            }
        }
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = max(0, y - r)
            let y1 = min(h, y + r + 1)
            for x in 0..<w {
                let x0 = max(0, x - r)
                let x1 = min(w, x + r + 1)
                let a = integral[y1 * iw + x1]
                let b = integral[y0 * iw + x1]
                let c = integral[y1 * iw + x0]
                let d = integral[y0 * iw + x0]
                let n = Double((y1 - y0) * (x1 - x0))
                out[y * w + x] = Float((a - b - c + d) / n)
            }
        }
        return out
    }

    /// Edge-aware guided filter (He et al.): the mask follows edges in the guide (frame luminance) and stays soft.
    public static func guidedFilter(guide I: [Float], input p: [Float], _ w: Int, _ h: Int, radius: Int, eps: Float) -> [Float] {
        let n = w * h
        var ii = [Float](repeating: 0, count: n)
        var ip = [Float](repeating: 0, count: n)
        for k in 0..<n {
            ii[k] = I[k] * I[k]
            ip[k] = I[k] * p[k]
        }
        let meanI = boxMean(I, w, h, radius: radius)
        let meanP = boxMean(p, w, h, radius: radius)
        let corrI = boxMean(ii, w, h, radius: radius)
        let corrIP = boxMean(ip, w, h, radius: radius)
        var a = [Float](repeating: 0, count: n)
        var b = [Float](repeating: 0, count: n)
        for k in 0..<n {
            let varI = corrI[k] - meanI[k] * meanI[k]
            let cov = corrIP[k] - meanI[k] * meanP[k]
            let ak = cov / (varI + eps)
            a[k] = ak
            b[k] = meanP[k] - ak * meanI[k]
        }
        let meanA = boxMean(a, w, h, radius: radius)
        let meanB = boxMean(b, w, h, radius: radius)
        var q = [Float](repeating: 0, count: n)
        for k in 0..<n {
            q[k] = max(0, min(1, meanA[k] * I[k] + meanB[k]))
        }
        return q
    }

    // MARK: Temporal

    @inline(__always)
    static func sample(_ src: [Float], _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> Float {
        let cx = min(Float(w - 1), max(0, x))
        let cy = min(Float(h - 1), max(0, y))
        let x0 = Int(cx)
        let y0 = Int(cy)
        let x1 = min(w - 1, x0 + 1)
        let y1 = min(h - 1, y0 + 1)
        let fx = cx - Float(x0)
        let fy = cy - Float(y0)
        let top = src[y0 * w + x0] * (1 - fx) + src[y0 * w + x1] * fx
        let bottom = src[y1 * w + x0] * (1 - fx) + src[y1 * w + x1] * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Moves the previous mask along the optical flow: out(p) = prev(p + sign * flow(p)).
    public static func warp(_ prev: [Float], _ w: Int, _ h: Int, flowX: [Float], flowY: [Float], sign: Float) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let k = y * w + x
                out[k] = sample(prev, w, h, Float(x) + sign * flowX[k], Float(y) + sign * flowY[k])
            }
        }
        return out
    }

    /// Which flow direction lines the previous frame up with the current one (lower difference wins).
    public static func flowSign(previousLuma: [Float], currentLuma: [Float], _ w: Int, _ h: Int, flowX: [Float], flowY: [Float]) -> Float {
        func error(_ s: Float) -> Float {
            let warped = warp(previousLuma, w, h, flowX: flowX, flowY: flowY, sign: s)
            var e: Float = 0
            for k in 0..<warped.count { e += abs(warped[k] - currentLuma[k]) }
            return e
        }
        return error(1) <= error(-1) ? 1 : -1
    }

    /// Blend of this frame's mask with the flow-warped previous mask (removes flicker and edge crawl).
    public static func blend(_ current: [Float], _ propagated: [Float], weight: Float) -> [Float] {
        let w = max(0, min(1, weight))
        var out = current
        for k in 0..<min(current.count, propagated.count) {
            out[k] = current[k] * (1 - w) + propagated[k] * w
        }
        return out
    }

    /// Bilinear resize.
    public static func resize(_ src: [Float], _ sw: Int, _ sh: Int, to dw: Int, _ dh: Int) -> [Float] {
        if sw == dw && sh == dh { return src }
        var out = [Float](repeating: 0, count: dw * dh)
        let sx = Float(sw) / Float(dw)
        let sy = Float(sh) / Float(dh)
        for y in 0..<dh {
            for x in 0..<dw {
                out[y * dw + x] = sample(src, sw, sh, (Float(x) + 0.5) * sx - 0.5, (Float(y) + 0.5) * sy - 0.5)
            }
        }
        return out
    }

    public static func luma(rgba: [UInt8], _ w: Int, _ h: Int) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        for k in 0..<(w * h) {
            let r = Float(rgba[k * 4])
            let g = Float(rgba[k * 4 + 1])
            let b = Float(rgba[k * 4 + 2])
            out[k] = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
        }
        return out
    }
}

/// Builds the raw clothing mask for one item from an RGBA frame.
public enum OutfitMaskBuilder {
    public static func raw(rgba: [UInt8], _ w: Int, _ h: Int, person: [Float]?, keep: [Float], seedLab: [Double],
                           tolerance: Double, excludeSkin: Bool) -> [Float] {
        let lut = LabLUT.shared
        let seed = (Float(seedLab[0]), Float(seedLab[1]), Float(seedLab[2]))
        let tol = Float(tolerance)
        var out = [Float](repeating: 0, count: w * h)
        for k in 0..<(w * h) {
            let r = rgba[k * 4]
            let g = rgba[k * 4 + 1]
            let b = rgba[k * 4 + 2]
            var m = ColorMask.similarity(lut.lab(r, g, b), seed: seed, tolerance: tol)
            if m <= 0 { continue }
            if let person { m *= person[k] }
            m *= keep[k]
            if excludeSkin { m *= 1 - ColorMask.skin(r, g, b) }
            out[k] = m
        }
        return out
    }

    /// Luma range (3rd-97th percentile) and mean of the garment, plus the frame's average color.
    public static func stats(rgba: [UInt8], mask: [Float], _ w: Int, _ h: Int) -> (GarmentStats, RGBColor, Double)? {
        var lumas: [Double] = []
        var sr = 0.0, sg = 0.0, sb = 0.0
        for k in 0..<(w * h) {
            let r = Double(rgba[k * 4]) / 255
            let g = Double(rgba[k * 4 + 1]) / 255
            let b = Double(rgba[k * 4 + 2]) / 255
            sr += r
            sg += g
            sb += b
            if mask[k] > 0.5 { lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b) }
        }
        let n = Double(max(1, w * h))
        let scene = RGBColor(sr / n, sg / n, sb / n)
        let coverage = Double(lumas.count) / n
        guard lumas.count >= 20 else { return nil }
        lumas.sort()
        let low = lumas[Int(Double(lumas.count - 1) * 0.03)]
        let high = lumas[Int(Double(lumas.count - 1) * 0.97)]
        let mean = lumas.reduce(0, +) / Double(lumas.count)
        return (GarmentStats(low: low, high: high, mean: mean), scene, coverage)
    }
}
