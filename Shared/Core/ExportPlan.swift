import Foundation
import AVFoundation

public enum ExportError: LocalizedError {
    case cannotCreateSession
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cannotCreateSession: return "This edit cannot be exported on this device."
        case .failed(let m): return "Export failed: \(m)"
        }
    }
}

/// Export settings in one place, so tests can check them.
public enum ExportPlan {
    public static let presetName = AVAssetExportPresetHighestQuality
    public static let fileType: AVFileType = .mp4
    public static let pitchAlgorithm: AVAudioTimePitchAlgorithm = .spectral

    /// No metadata is copied from the source and none is added. The file only holds the new edit.
    public static let metadata: [AVMetadataItem] = []

    public static func makeSession(for built: BuiltComposition, to url: URL) -> AVAssetExportSession? {
        guard let session = AVAssetExportSession(asset: built.composition, presetName: presetName) else { return nil }
        configure(session, built: built, to: url)
        return session
    }

    public static func configure(_ session: AVAssetExportSession, built: BuiltComposition, to url: URL) {
        session.outputURL = url
        session.outputFileType = fileType
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.audioTimePitchAlgorithm = pitchAlgorithm
        session.metadata = metadata
        session.metadataItemFilter = AVMetadataItemFilter.forSharing()
        session.shouldOptimizeForNetworkUse = true
    }

    public static func run(_ session: AVAssetExportSession, progress: @escaping @Sendable (Double) -> Void) async throws {
        let box = SessionBox(session)
        let poll = Task {
            while !Task.isCancelled {
                progress(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { poll.cancel() }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            box.session.exportAsynchronously { c.resume() }
        }
        switch box.session.status {
        case .completed:
            progress(1)
        case .cancelled:
            throw CancellationError()
        default:
            throw ExportError.failed(box.session.error?.localizedDescription ?? "unknown error")
        }
    }

    final class SessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ s: AVAssetExportSession) { session = s }
    }

    /// "ReCut_MyClip_20261205-2121.mp4"
    public static func fileName(sourceName: String, date: Date) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let base = sourceName.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
        let trimmed = String(base.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let name = trimmed.isEmpty ? "Video" : trimmed
        return "ReCut_\(name)_\(f.string(from: date)).mp4"
    }

    /// 1.25 -> "1.25", 0.5 -> "0.5", 2 -> "2".
    public static func num(_ v: Double) -> String {
        let r = (v * 100).rounded() / 100
        return String(format: "%g", r)
    }

    /// Plain-English list of the visible and audible changes in this edit, for the "Saved" report.
    public static func changeSummary(_ p: EditProject) -> [String] {
        var out: [String] = []
        if p.hasNewOpening, let first = p.segments.first {
            out.append("New opening: starts at \(TimeFormat.short(first.start)) of the original")
        }
        if p.segments.count > 1 { out.append("Re-cut into \(p.segments.count) clips") }
        let removed = p.sourceDuration - p.timelineDuration
        if removed > 0.1 { out.append("Cut \(String(format: "%.1f", removed)) s of footage") }
        if abs(p.speed - 1) > 0.001 { out.append("Speed \(num(p.speed))x") }
        if let hook = p.outputHook { out.append("Hook text: \"\(hook.text)\"") }
        let captionCount = p.outputCaptions.count
        if captionCount > 0 { out.append("Captions: \(captionCount) lines (\(p.captions.style.label))") }
        let overlays = p.outputOverlays.count
        if overlays > 0 { out.append("Text overlays: \(overlays)") }
        if p.audio.musicURL != nil { out.append("New sound: \(p.audio.musicName ?? "music track")") }
        if !p.audio.keepOriginal {
            out.append("Original sound removed")
        } else if p.audio.originalVolume < 0.99 {
            out.append("Original sound at \(Int((p.audio.originalVolume * 100).rounded()))%")
        }
        if p.audio.voiceoverURL != nil { out.append("Voiceover added") }
        if p.reframe.zoom > 1.01 { out.append("Reframed: \(num(p.reframe.zoom))x zoom") }
        if p.reframe.mirror { out.append("Mirrored") }
        if p.look.filter != .none { out.append("Look: \(p.look.filter.label) \(Int((p.look.intensity * 100).rounded()))%") }
        for item in p.outfit.items where item.strength > 0.01 {
            let pct = item.strength < 0.995 ? " \(Int((item.strength * 100).rounded()))%" : ""
            out.append("Outfit color: \(item.name) → \(item.targetName)\(pct)")
        }
        out.append("Format: \(p.format.label)")
        return out
    }
}
