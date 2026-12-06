import Foundation
import AVFoundation
import CoreGraphics
import Vision

/// Looks at sampled frames: brightness, saturation, motion (frame differencing), faces and saliency (Vision).
public enum FrameAnalyzer {
    public static func analyze(url: URL, points: [SamplePoint], maxSide: CGFloat = 320) async -> [FrameStats] {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance
        var out: [FrameStats] = []
        var previousGray: [UInt8] = []
        for p in points {
            guard let cg = try? await gen.image(at: CMTime(seconds: p.source, preferredTimescale: 600)).image else { continue }
            let stats = measure(cg)
            let motion = ImageStats.motion(previousGray, stats.gray)
            previousGray = stats.gray
            let (face, salient) = vision(cg)
            out.append(FrameStats(time: p.output, source: p.source, brightness: stats.brightness, saturation: stats.saturation,
                                  motion: motion, face: face, salient: salient))
        }
        return out
    }

    static func measure(_ image: CGImage) -> (brightness: Double, saturation: Double, gray: [UInt8]) {
        let w = 64
        let h = max(1, Int((Double(image.height) / Double(max(1, image.width)) * 64).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (0, 0, []) }
        let ok: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        if !ok { return (0, 0, []) }
        return ImageStats.analyze(rgba: bytes, width: w, height: h)
    }

    /// Largest face and most salient area, converted to top-left normalized coordinates.
    static func vision(_ image: CGImage) -> (CGRect?, CGRect?) {
        let faces = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([faces, saliency])
        } catch {
            return (nil, nil)
        }
        var face: CGRect? = nil
        if let results = faces.results, let biggest = results.max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
            face = flip(biggest.boundingBox)
        }
        var salient: CGRect? = nil
        if let obs = saliency.results?.first, let box = obs.salientObjects?.first?.boundingBox {
            salient = flip(box)
        }
        return (face, salient)
    }

    static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }
}
