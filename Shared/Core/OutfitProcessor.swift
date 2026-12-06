import Foundation
import AVFoundation
import CoreImage
import CoreGraphics
import Vision

/// What the compositor needs to recolor clothing in each frame.
public final class OutfitRecipe: @unchecked Sendable {
    public let items: [OutfitItem]
    public let plans: [RecolorPlan]
    public let quality: OutfitQuality
    public let showMask: Bool

    public init(items: [OutfitItem], quality: OutfitQuality, showMask: Bool) {
        self.items = items
        self.plans = items.map { RecolorPlan.make(stats: $0.stats, target: $0.target, scene: $0.sceneAverage) }
        self.quality = quality
        self.showMask = showMask
    }
}

public enum OutfitError: LocalizedError {
    case noFrame
    case notFound

    public var errorDescription: String? {
        switch self {
        case .noFrame: return "Couldn't read this frame. Move the playhead a little and try again."
        case .notFound: return "Couldn't find clothing there. Tap right on a solid-colored part of the clothes, with the person in view."
        }
    }
}

/// An RGBA8 frame in plain memory (top row first, sRGB).
public struct FrameBytes {
    public let width: Int
    public let height: Int
    public var rgba: [UInt8]
    public let cgImage: CGImage

    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Draws `image` scaled to fit `longSide` (never upscaled past its own size).
    public static func make(_ image: CGImage, longSide: Int) -> FrameBytes? {
        let iw = Double(image.width)
        let ih = Double(image.height)
        let scale = min(1.0, Double(longSide) / max(iw, ih))
        let w = max(8, Int((iw * scale).rounded()))
        let h = max(8, Int((ih * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let made: CGImage? = bytes.withUnsafeMutableBytes { buf -> CGImage? in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: info) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()
        }
        guard let cg = made else { return nil }
        return FrameBytes(width: w, height: h, rgba: bytes, cgImage: cg)
    }
}

/// Vision helpers: person segmentation, face boxes and optical flow.
public final class OutfitVision {
    let segmentation = VNGeneratePersonSegmentationRequest()
    let faces = VNDetectFaceRectanglesRequest()

    public init(quality: OutfitQuality) {
        segmentation.qualityLevel = quality == .best ? .accurate : .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    /// Person mask resized to the frame (nil when Vision finds nobody or fails) and face boxes (top-left, normalized).
    public func analyze(_ frame: FrameBytes) -> (person: [Float]?, faces: [CGRect]) {
        let handler = VNImageRequestHandler(cgImage: frame.cgImage, orientation: .up, options: [:])
        try? handler.perform([segmentation, faces])
        var person: [Float]? = nil
        if let obs = segmentation.results?.first {
            person = Self.read8(obs.pixelBuffer, toWidth: frame.width, height: frame.height)
        }
        let boxes: [CGRect] = (faces.results ?? []).map { f in
            let b = f.boundingBox
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        if let p = person {
            var total: Float = 0
            for v in p { total += v }
            if total < Float(p.count) * 0.002 { person = nil }   // nobody found: fall back to color only
        }
        return (person, boxes)
    }

    static func read8(_ pb: CVPixelBuffer, toWidth w: Int, height h: Int) -> [Float]? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let pw = CVPixelBufferGetWidth(pb)
        let ph = CVPixelBufferGetHeight(pb)
        let rb = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var src = [Float](repeating: 0, count: pw * ph)
        for y in 0..<ph {
            for x in 0..<pw { src[y * pw + x] = Float(p[y * rb + x]) / 255 }
        }
        return MaskOps.resize(src, pw, ph, to: w, h)
    }

    /// Dense optical flow between two frames, in pixels of a `w` x `h` grid.
    public static func flow(from previous: CGImage, to current: CGImage, width w: Int, height h: Int) -> (x: [Float], y: [Float])? {
        let request = VNGenerateOpticalFlowRequest(targetedCGImage: previous, options: [:])
        request.computationAccuracy = .high
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        let handler = VNImageRequestHandler(cgImage: current, orientation: .up, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let pb = request.results?.first?.pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let fw = CVPixelBufferGetWidth(pb)
        let fh = CVPixelBufferGetHeight(pb)
        let rb = CVPixelBufferGetBytesPerRow(pb)
        var fx = [Float](repeating: 0, count: fw * fh)
        var fy = [Float](repeating: 0, count: fw * fh)
        for y in 0..<fh {
            let row = (base + y * rb).assumingMemoryBound(to: Float.self)
            for x in 0..<fw {
                fx[y * fw + x] = row[x * 2]
                fy[y * fw + x] = row[x * 2 + 1]
            }
        }
        // Vectors are in the flow grid's pixels (the grid matches the smaller image): rescale to the mask grid.
        let sx = Float(w) / Float(fw)
        let sy = Float(h) / Float(fh)
        var rx = MaskOps.resize(fx, fw, fh, to: w, h)
        var ry = MaskOps.resize(fy, fw, fh, to: w, h)
        for k in 0..<rx.count {
            rx[k] *= sx
            ry[k] *= sy
        }
        return (rx, ry)
    }
}

/// Builds a clean, soft, steady clothing mask for each frame. Not thread-safe: use from one queue.
public final class OutfitProcessor {
    public let recipe: OutfitRecipe
    let vision: OutfitVision
    var previousMasks: [[Float]] = []
    var previousLuma: [Float] = []
    var previousFlowImage: CGImage?
    var previousTime: Double = -1
    var previousSize = (0, 0)

    public init(recipe: OutfitRecipe) {
        self.recipe = recipe
        self.vision = OutfitVision(quality: recipe.quality)
    }

    struct Settings {
        let morphRadius: Int
        let guideDivisor: Int
        let flowWeight: Float
        let emaWeight: Float
        let useFlow: Bool
    }

    var settings: Settings {
        recipe.quality == .best
            ? Settings(morphRadius: 2, guideDivisor: 90, flowWeight: 0.35, emaWeight: 0, useFlow: true)
            : Settings(morphRadius: 1, guideDivisor: 60, flowWeight: 0, emaWeight: 0.3, useFlow: false)
    }

    /// Masks (0...1, top row first) for each item, at the frame's size.
    public func masks(for frame: FrameBytes, time: Double) -> [[Float]] {
        let w = frame.width
        let h = frame.height
        let st = settings
        let analysis = vision.analyze(frame)
        let keep = ColorMask.faceExclusion(analysis.faces, width: w, height: h)
        let luma = MaskOps.luma(rgba: frame.rgba, w, h)

        let continuous = previousTime >= 0 && time > previousTime && time - previousTime <= 0.25
            && previousSize == (w, h) && previousMasks.count == recipe.items.count
        var flow: (x: [Float], y: [Float], sign: Float)? = nil
        var flowSmall: CGImage? = nil
        if st.useFlow {
            flowSmall = FrameBytes.make(frame.cgImage, longSide: 480)?.cgImage
            if continuous, let prev = previousFlowImage, let cur = flowSmall,
               let f = OutfitVision.flow(from: prev, to: cur, width: w, height: h) {
                let sign = MaskOps.flowSign(previousLuma: previousLuma, currentLuma: luma, w, h, flowX: f.x, flowY: f.y)
                let warpedLuma = MaskOps.warp(previousLuma, w, h, flowX: f.x, flowY: f.y, sign: sign)
                var err: Float = 0
                for k in 0..<luma.count { err += abs(warpedLuma[k] - luma[k]) }
                // A big mismatch means a cut to a different shot: start fresh.
                if err / Float(max(1, luma.count)) < 0.08 { flow = (f.x, f.y, sign) }
            }
        }

        var out: [[Float]] = []
        let radius = max(2, w / st.guideDivisor)
        for (i, item) in recipe.items.enumerated() {
            var m = OutfitMaskBuilder.raw(rgba: frame.rgba, w, h, person: analysis.person, keep: keep, seedLab: item.seedLab,
                                          tolerance: item.tolerance, excludeSkin: item.excludeSkin)
            m = MaskOps.cleanup(m, w, h, radius: st.morphRadius)
            m = MaskOps.guidedFilter(guide: luma, input: m, w, h, radius: radius, eps: 0.0008)
            if continuous {
                if let flow {
                    let warped = MaskOps.warp(previousMasks[i], w, h, flowX: flow.x, flowY: flow.y, sign: flow.sign)
                    m = MaskOps.blend(m, warped, weight: st.flowWeight)
                } else if st.emaWeight > 0 {
                    m = MaskOps.blend(m, previousMasks[i], weight: st.emaWeight)
                }
            }
            out.append(m)
        }
        previousMasks = out
        previousLuma = luma
        previousFlowImage = flowSmall
        previousTime = time
        previousSize = (w, h)
        return out
    }

    /// Recolors the upright frame. `context` renders the small working copy for analysis.
    public func process(_ oriented: CIImage, time: Double, context: CIContext) -> CIImage {
        let extent = oriented.extent
        guard extent.width >= 8, extent.height >= 8, !recipe.items.isEmpty,
              let cg = context.createCGImage(oriented, from: extent),
              let frame = FrameBytes.make(cg, longSide: recipe.quality.workingSide) else { return oriented }
        let itemMasks = self.masks(for: frame, time: time)
        var image = oriented
        for (i, m) in itemMasks.enumerated() {
            guard let maskImage = OutfitRenderer.maskImage(m, frame.width, frame.height, fitting: extent) else { continue }
            image = OutfitRenderer.recolor(image, mask: maskImage, plan: recipe.plans[i], strength: recipe.items[i].strength)
            if recipe.showMask { image = OutfitRenderer.highlight(image, mask: maskImage) }
        }
        return image.cropped(to: extent)
    }
}

/// Core Image side of the recolor (same math as `RecolorPlan.apply`, on the GPU).
public enum OutfitRenderer {
    /// A mask array as a grayscale image stretched over `extent` (smooth bilinear upscale, no color management).
    public static func maskImage(_ m: [Float], _ w: Int, _ h: Int, fitting extent: CGRect) -> CIImage? {
        var bytes = [UInt8](repeating: 0, count: w * h)
        for k in 0..<(w * h) { bytes[k] = UInt8(max(0, min(255, (m[k] * 255).rounded()))) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let img = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        let sx = extent.width / CGFloat(w)
        let sy = extent.height / CGFloat(h)
        let t = CGAffineTransform(scaleX: sx, y: sy).concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return img.clampedToExtent().transformed(by: t).cropped(to: extent)
    }

    public static func colorMatrix(_ image: CIImage, plan: RecolorPlan) -> CIImage {
        let m = plan.m.map { CGFloat($0) }
        let b = plan.bias.map { CGFloat($0) }
        var img = image.applyingFilter("CILinearToSRGBToneCurve")
        img = img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: m[0], y: m[1], z: m[2], w: 0),
            "inputGVector": CIVector(x: m[3], y: m[4], z: m[5], w: 0),
            "inputBVector": CIVector(x: m[6], y: m[7], z: m[8], w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: b[0], y: b[1], z: b[2], w: 0),
        ])
        img = img.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
        return img.applyingFilter("CISRGBToneCurveToLinear")
    }

    public static func recolor(_ image: CIImage, mask: CIImage, plan: RecolorPlan, strength: Double) -> CIImage {
        let s = CGFloat(max(0, min(1, strength)))
        let scaledMask = mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: s, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let recolored = colorMatrix(image, plan: plan).cropped(to: image.extent)
        return recolored.applyingFilter("CIBlendWithRedMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: scaledMask,
        ])
    }

    /// Preview only: tints the selected area so you can check what will change.
    public static func highlight(_ image: CIImage, mask: CIImage) -> CIImage {
        let tint = CIImage(color: CIColor(red: 1, green: 0.1, blue: 0.3)).cropped(to: image.extent)
        let half = mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.55, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        return tint.applyingFilter("CIBlendWithRedMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: half,
        ])
    }
}

/// Reads the tapped clothing from a paused frame.
public enum OutfitSeeder {
    public static let workingSide = 480

    public static func defaultTarget(forSeed rgb: RGBColor) -> OutfitSwatch {
        let swatches = OutfitSwatch.all
        return rgb.luma < 0.4 ? swatches[0] : swatches[1]
    }

    public static func colorName(_ rgb: RGBColor) -> String {
        var best = "Colored"
        var bestD = Double.infinity
        let lab = ColorMath.lab(rgb.r, rgb.g, rgb.b)
        for s in OutfitSwatch.all {
            let o = ColorMath.lab(s.color.r, s.color.g, s.color.b)
            let dl = (lab.0 - o.0) * 0.6
            let d = dl * dl + (lab.1 - o.1) * (lab.1 - o.1) + (lab.2 - o.2) * (lab.2 - o.2)
            if d < bestD {
                bestD = d
                best = s.name
            }
        }
        return best
    }

    /// Median color of a 5x5 patch around a pixel.
    public static func seedColor(_ frame: FrameBytes, x: Int, y: Int) -> RGBColor {
        var rs: [Double] = []
        var gs: [Double] = []
        var bs: [Double] = []
        for dy in -2...2 {
            for dx in -2...2 {
                let xx = min(frame.width - 1, max(0, x + dx))
                let yy = min(frame.height - 1, max(0, y + dy))
                let k = (yy * frame.width + xx) * 4
                rs.append(Double(frame.rgba[k]) / 255)
                gs.append(Double(frame.rgba[k + 1]) / 255)
                bs.append(Double(frame.rgba[k + 2]) / 255)
            }
        }
        rs.sort()
        gs.sort()
        bs.sort()
        return RGBColor(rs[12], gs[12], bs[12])
    }

    /// Builds an item from a frame: `point` is normalized in the upright frame.
    public static func item(from frame: FrameBytes, point: CGPoint, sourceTime: Double, existing: Int) throws -> OutfitItem {
        let px = min(frame.width - 1, max(0, Int(point.x * CGFloat(frame.width))))
        let py = min(frame.height - 1, max(0, Int(point.y * CGFloat(frame.height))))
        let seed = seedColor(frame, x: px, y: py)
        let lab = ColorMath.lab(seed.r, seed.g, seed.b)
        let seedSkin = ColorMask.skin(UInt8(seed.r * 255), UInt8(seed.g * 255), UInt8(seed.b * 255))
        let excludeSkin = seedSkin < 0.5
        let vision = OutfitVision(quality: .best)
        let analysis = vision.analyze(frame)
        let keep = ColorMask.faceExclusion(analysis.faces, width: frame.width, height: frame.height)
        var mask = OutfitMaskBuilder.raw(rgba: frame.rgba, frame.width, frame.height, person: analysis.person, keep: keep,
                                         seedLab: [lab.0, lab.1, lab.2], tolerance: 0.45, excludeSkin: excludeSkin)
        mask = MaskOps.cleanup(mask, frame.width, frame.height, radius: 1)
        guard let measured = OutfitMaskBuilder.stats(rgba: frame.rgba, mask: mask, frame.width, frame.height),
              measured.2 >= 0.002 else { throw OutfitError.notFound }
        let stats = measured.0
        let scene = measured.1
        let target = defaultTarget(forSeed: seed)
        var name = "\(colorName(seed)) clothing"
        if existing > 0 { name += " \(existing + 1)" }
        return OutfitItem(name: name, seedLab: [lab.0, lab.1, lab.2], target: target.color, targetName: target.name, stats: stats,
                          sceneAverage: scene, excludeSkin: excludeSkin, seedPoint: point, seedSourceTime: sourceTime)
    }

    /// Reads the frame at `outputTime` and builds an item from a tap at `renderPoint` (normalized in the preview frame).
    public static func seed(project: EditProject, outputTime: Double, renderPoint: CGPoint) async throws -> OutfitItem {
        let asset = AVURLAsset(url: project.sourceURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw OutfitError.noFrame }
        let (natural, preferred) = try await track.load(.naturalSize, .preferredTransform)
        let oriented = ReframeMath.orientedSize(natural: natural, preferred: preferred)
        let render = project.format.renderSize(source: oriented)
        let point = OutfitGeometry.sourcePoint(renderNormalized: renderPoint, oriented: oriented, render: render, reframe: project.reframe)
        let sourceTime = project.sourceTime(outputTime: outputTime) ?? project.segments.first?.start ?? 0
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let cg = try await generator.image(at: CMTime(seconds: sourceTime, preferredTimescale: 600)).image
        guard let frame = FrameBytes.make(cg, longSide: workingSide) else { throw OutfitError.noFrame }
        return try item(from: frame, point: point, sourceTime: sourceTime, existing: project.outfit.items.count)
    }
}
