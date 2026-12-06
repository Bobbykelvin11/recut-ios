import Foundation
import AVFoundation
import CoreImage
import CoreGraphics

/// A pre-drawn text image and when / where it shows on the finished video.
public final class OverlayImage: @unchecked Sendable {
    public enum Motion: Sendable { case hook, fade }

    public let image: CIImage
    public let centerX: Double
    public let centerY: Double
    public let start: Double
    public let end: Double
    public let motion: Motion

    public init(image: CIImage, centerX: Double, centerY: Double, start: Double, end: Double, motion: Motion) {
        self.image = image
        self.centerX = centerX
        self.centerY = centerY
        self.start = start
        self.end = end
        self.motion = motion
    }
}

/// Upright-frame geometry and clothing recolor for one render.
public struct OutfitStage: @unchecked Sendable {
    public let recipe: OutfitRecipe
    /// Raw buffer -> upright frame, and upright frame -> output frame (their product is the plain `ciTransform`).
    public let orientCI: CGAffineTransform
    public let reframeCI: CGAffineTransform
    public let orientedSize: CGSize
    /// Preview only: left half shows the original.
    public let compare: Bool

    public init(recipe: OutfitRecipe, orientCI: CGAffineTransform, reframeCI: CGAffineTransform, orientedSize: CGSize, compare: Bool) {
        self.recipe = recipe
        self.orientCI = orientCI
        self.reframeCI = reframeCI
        self.orientedSize = orientedSize
        self.compare = compare
    }
}

/// Everything the compositor needs to draw one frame.
public final class RenderRecipe: @unchecked Sendable {
    public let renderSize: CGSize
    public let ciTransform: CGAffineTransform
    public let look: Look
    public let overlays: [OverlayImage]
    public let outfit: OutfitStage?

    public init(renderSize: CGSize, ciTransform: CGAffineTransform, look: Look, overlays: [OverlayImage], outfit: OutfitStage? = nil) {
        self.renderSize = renderSize
        self.ciTransform = ciTransform
        self.look = look
        self.overlays = overlays
        self.outfit = outfit
    }

    /// Draws the output frame for `time` (finished-video seconds) from one source frame.
    /// With Outfit Color on, `processor` recolors the clothes in the upright frame before reframing.
    public func compose(source: CIImage, time: Double, processor: OutfitProcessor? = nil, context: CIContext? = nil) -> CIImage {
        let frame = CGRect(origin: .zero, size: renderSize)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: frame)
        var image: CIImage
        if let stage = outfit, let processor, let context, !source.extent.isEmpty, !source.extent.isInfinite {
            let upRect = CGRect(origin: .zero, size: stage.orientedSize)
            let up = source.transformed(by: stage.orientCI).cropped(to: upRect)
            let recolored = processor.process(up, time: time, context: context)
            image = recolored.transformed(by: stage.reframeCI).cropped(to: frame).composited(over: black)
            if stage.compare {
                let half = CGRect(x: 0, y: 0, width: (renderSize.width / 2).rounded(), height: renderSize.height)
                let before = up.transformed(by: stage.reframeCI).cropped(to: half).composited(over: black.cropped(to: half))
                image = before.composited(over: image)
                let line = CGRect(x: half.maxX - 1.5, y: 0, width: 3, height: renderSize.height)
                image = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: line).composited(over: image)
            }
        } else {
            image = source.transformed(by: ciTransform).cropped(to: frame).composited(over: black)
        }
        image = LookRenderer.apply(look, to: image).cropped(to: frame)
        for item in overlays {
            let state: TextAnimation.State
            switch item.motion {
            case .hook: state = TextAnimation.hook(time: time - item.start, duration: item.end - item.start)
            case .fade: state = TextAnimation.fade(time: time, start: item.start, end: item.end)
            }
            if state.alpha <= 0.001 { continue }
            image = place(item, state: state).composited(over: image)
        }
        return image.cropped(to: frame)
    }

    func place(_ item: OverlayImage, state: TextAnimation.State) -> CIImage {
        let w = Double(item.image.extent.width)
        let h = Double(item.image.extent.height)
        let fw = Double(renderSize.width)
        let fh = Double(renderSize.height)
        let halfW = w * state.scale / 2
        let halfH = h * state.scale / 2
        // Keep the text inside the frame.
        let cx = min(max(item.centerX * fw, halfW), max(halfW, fw - halfW))
        let cyTop = min(max(item.centerY * fh, halfH), max(halfH, fh - halfH))
        let cy = fh - cyTop
        var t = CGAffineTransform(translationX: CGFloat(-w / 2), y: CGFloat(-h / 2))
        t = t.concatenating(CGAffineTransform(scaleX: CGFloat(state.scale), y: CGFloat(state.scale)))
        t = t.concatenating(CGAffineTransform(translationX: CGFloat(cx), y: CGFloat(cy)))
        var img = item.image.transformed(by: t)
        if state.alpha < 0.999, let f = CIFilter(name: "CIColorMatrix") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(CIVector(x: 0, y: 0, z: 0, w: CGFloat(state.alpha)), forKey: "inputAVector")
            img = f.outputImage ?? img
        }
        return img
    }
}

public final class ReCutInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public let timeRange: CMTimeRange
    public let enablePostProcessing: Bool = false
    public let containsTweening: Bool = true
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    public let trackID: CMPersistentTrackID
    public let recipe: RenderRecipe

    public init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, recipe: RenderRecipe) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.recipe = recipe
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        super.init()
    }
}

enum CompositorError: Error { case noInstruction, noBuffer }

/// Custom compositor used by both the preview player and the export, so what you see is what you save.
public final class ReCutCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "recut.compositor", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    private var processor: OutfitProcessor?

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? ReCutInstruction else {
                    request.finish(with: CompositorError.noInstruction)
                    return
                }
                guard let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: CompositorError.noBuffer)
                    return
                }
                let time = CMTimeGetSeconds(request.compositionTime)
                let recipe = instruction.recipe
                let source: CIImage
                if let src = request.sourceFrame(byTrackID: instruction.trackID) {
                    source = CIImage(cvPixelBuffer: src)
                } else {
                    source = CIImage.empty()   // a gap in the video: draw black (plus any text)
                }
                var outfitProcessor: OutfitProcessor? = nil
                if let stage = recipe.outfit {
                    if processor == nil || processor?.recipe !== stage.recipe {
                        processor = OutfitProcessor(recipe: stage.recipe)
                    }
                    outfitProcessor = processor
                }
                let image = recipe.compose(source: source, time: time, processor: outfitProcessor, context: context)
                context.render(image, to: out, bounds: CGRect(origin: .zero, size: recipe.renderSize), colorSpace: colorSpace)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    public func cancelAllPendingVideoCompositionRequests() {}
}
