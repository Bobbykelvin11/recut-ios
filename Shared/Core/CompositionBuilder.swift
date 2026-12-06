import Foundation
import AVFoundation
import CoreImage
import CoreGraphics

public enum BuildError: LocalizedError {
    case noVideoTrack
    case emptyEdit

    public var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "This file has no video track."
        case .emptyEdit: return "The edit is empty. Undo the last cut or reset the edit."
        }
    }
}

/// The finished edit, ready for AVPlayer (preview) or AVAssetExportSession (export).
public struct BuiltComposition: @unchecked Sendable {
    public let composition: AVMutableComposition
    public let videoComposition: AVMutableVideoComposition
    public let audioMix: AVMutableAudioMix?
    public let renderSize: CGSize
    public let duration: Double
}

public enum CompositionBuilder {
    static let timescale: CMTimeScale = 600
    public static let frameRate: Int32 = 30

    static func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: timescale) }

    /// Preview-only Outfit Color options (the export always uses the project's export quality and no overlays).
    public struct PreviewOptions: Sendable, Equatable {
        public var outfitQuality: OutfitQuality = .fast
        public var showMask = false
        public var compare = false
        public init(outfitQuality: OutfitQuality = .fast, showMask: Bool = false, compare: Bool = false) {
            self.outfitQuality = outfitQuality
            self.showMask = showMask
            self.compare = compare
        }
    }

    public static func build(_ project: EditProject, preview: PreviewOptions? = nil) async throws -> BuiltComposition {
        let asset = AVURLAsset(url: project.sourceURL)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw BuildError.noVideoTrack }
        let (natural, preferred, trackRange) = try await videoTrack.load(.naturalSize, .preferredTransform, .timeRange)
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first
        let sourceEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(trackRange))

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw BuildError.noVideoTrack
        }
        var compAudio: AVMutableCompositionTrack? = nil
        if project.audio.keepOriginal, sourceAudio != nil {
            compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }

        var cursor = CMTime.zero
        var audioInserted = false
        for seg in project.segments {
            let start = max(0, seg.start)
            let end = min(seg.end, sourceEnd)
            if end - start < 0.05 { continue }
            let range = CMTimeRange(start: cm(start), end: cm(end))
            try compVideo.insertTimeRange(range, of: videoTrack, at: cursor)
            if let compAudio, let sourceAudio {
                do {
                    try compAudio.insertTimeRange(range, of: sourceAudio, at: cursor)
                    audioInserted = true
                } catch {
                    // Audio shorter than the video at this spot: leave silence.
                }
            }
            cursor = CMTimeAdd(cursor, range.duration)
        }
        if cursor.seconds < 0.05 { throw BuildError.emptyEdit }
        if let unused = compAudio, !audioInserted {
            composition.removeTrack(unused)
            compAudio = nil
        }

        if abs(project.speed - 1) > 0.001 {
            let scaled = CMTimeMultiplyByFloat64(cursor, multiplier: 1.0 / project.speed)
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: cursor), toDuration: scaled)
        }
        let outDuration = compVideo.timeRange.duration
        let outSeconds = CMTimeGetSeconds(outDuration)

        var params: [AVMutableAudioMixInputParameters] = []
        if let compAudio {
            let p = AVMutableAudioMixInputParameters(track: compAudio)
            p.setVolume(project.audio.originalVolume, at: .zero)
            params.append(p)
        }

        if let musicURL = project.audio.musicURL,
           let musicTrack = try? await AVURLAsset(url: musicURL).loadTracks(withMediaType: .audio).first,
           let musicRange = try? await musicTrack.load(.timeRange),
           let compMusic = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let musicLen = CMTimeGetSeconds(musicRange.duration)
            var from = project.audio.musicStart < musicLen - 0.5 ? max(0, project.audio.musicStart) : 0
            var at = 0.0
            var guardCount = 0
            while at < outSeconds - 0.01 && guardCount < 200 {
                guardCount += 1
                let len = min(musicLen - from, outSeconds - at)
                if len < 0.01 { break }
                let src = CMTimeRange(start: CMTimeAdd(musicRange.start, cm(from)), duration: cm(len))
                try? compMusic.insertTimeRange(src, of: musicTrack, at: cm(at))
                at += len
                from = 0
            }
            let p = AVMutableAudioMixInputParameters(track: compMusic)
            let v = project.audio.musicVolume
            p.setVolume(v, at: .zero)
            if outSeconds > 3 {
                p.setVolumeRamp(fromStartVolume: v, toEndVolume: 0, timeRange: CMTimeRange(start: cm(outSeconds - 1.0), duration: cm(1.0)))
            }
            params.append(p)
        }

        if let voURL = project.audio.voiceoverURL,
           let voTrack = try? await AVURLAsset(url: voURL).loadTracks(withMediaType: .audio).first,
           let voRange = try? await voTrack.load(.timeRange),
           let compVO = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let len = min(CMTimeGetSeconds(voRange.duration), outSeconds)
            if len > 0.05 {
                try? compVO.insertTimeRange(CMTimeRange(start: voRange.start, duration: cm(len)), of: voTrack, at: .zero)
            }
            let p = AVMutableAudioMixInputParameters(track: compVO)
            p.setVolume(project.audio.voiceoverVolume, at: .zero)
            params.append(p)
        }

        let audioMix: AVMutableAudioMix?
        if params.isEmpty {
            audioMix = nil
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = params
            audioMix = mix
        }

        let oriented = ReframeMath.orientedSize(natural: natural, preferred: preferred)
        let renderSize = project.format.renderSize(source: oriented)
        let topLeft = ReframeMath.transform(natural: natural, preferred: preferred, render: renderSize, reframe: project.reframe)
        let ciTransform = ReframeMath.coreImageTransform(topLeft, sourceHeight: natural.height, renderHeight: renderSize.height)
        let recipe = RenderRecipe(renderSize: renderSize, ciTransform: ciTransform, look: project.look,
                                  overlays: overlayImages(project, renderSize: renderSize),
                                  outfit: outfitStage(project, natural: natural, preferred: preferred, render: renderSize, preview: preview))

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = ReCutCompositor.self
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate)
        videoComposition.instructions = [
            ReCutInstruction(timeRange: CMTimeRange(start: .zero, duration: CMTimeMaximum(outDuration, composition.duration)),
                             trackID: compVideo.trackID, recipe: recipe),
        ]

        return BuiltComposition(composition: composition, videoComposition: videoComposition, audioMix: audioMix,
                                renderSize: renderSize, duration: outSeconds)
    }

    static func outfitStage(_ project: EditProject, natural: CGSize, preferred: CGAffineTransform, render: CGSize,
                            preview: PreviewOptions?) -> OutfitStage? {
        let items = project.outfit.items.filter { $0.strength > 0.01 }
        if items.isEmpty { return nil }
        let quality = preview?.outfitQuality ?? project.outfit.exportQuality
        let recipe = OutfitRecipe(items: items, quality: quality, showMask: preview?.showMask ?? false)
        let oriented = ReframeMath.orientedSize(natural: natural, preferred: preferred)
        return OutfitStage(recipe: recipe,
                           orientCI: OutfitGeometry.orientCI(natural: natural, preferred: preferred),
                           reframeCI: OutfitGeometry.reframeCI(oriented: oriented, render: render, reframe: project.reframe),
                           orientedSize: oriented, compare: preview?.compare ?? false)
    }

    /// Draws the hook, captions and text overlays once, sized for the output frame.
    public static func overlayImages(_ project: EditProject, renderSize: CGSize) -> [OverlayImage] {
        let w = renderSize.width
        var items: [OverlayImage] = []
        for o in project.outputOverlays {
            let size = w * 0.06 * CGFloat(min(2.0, max(0.5, o.size)))
            if let img = TextRenderer.render(text: o.text, style: o.style, fontSize: size, maxWidth: w * 0.9) {
                items.append(OverlayImage(image: CIImage(cgImage: img), centerX: o.x, centerY: o.y, start: o.start, end: o.end, motion: .fade))
            }
        }
        for c in project.outputCaptions {
            if let img = TextRenderer.render(text: c.text, style: project.captions.style, fontSize: w * 0.056, maxWidth: w * 0.86) {
                items.append(OverlayImage(image: CIImage(cgImage: img), centerX: 0.5, centerY: project.captions.positionY,
                                          start: c.start, end: c.end, motion: .fade))
            }
        }
        if let hook = project.outputHook,
           let img = TextRenderer.render(text: hook.text, style: project.hook.style, fontSize: w * 0.085, maxWidth: w * 0.88) {
            items.append(OverlayImage(image: CIImage(cgImage: img), centerX: 0.5, centerY: project.hook.positionY,
                                      start: hook.start, end: hook.end, motion: .hook))
        }
        return items
    }
}
