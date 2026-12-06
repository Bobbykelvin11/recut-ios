import Foundation
import CoreGraphics

/// One piece of the source video, in source seconds. The edit is the list of segments in play order.
public struct Segment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double

    public init(id: UUID = UUID(), start: Double, end: Double) {
        self.id = id
        self.start = start
        self.end = end
    }

    public var duration: Double { max(0, end - start) }
}

public enum OutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case vertical, portrait, square, original

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .vertical: return "9:16"
        case .portrait: return "4:5"
        case .square: return "1:1"
        case .original: return "Original"
        }
    }

    /// Output pixel size. Always even numbers (video encoders need that).
    public func renderSize(source: CGSize) -> CGSize {
        switch self {
        case .vertical: return CGSize(width: 1080, height: 1920)
        case .portrait: return CGSize(width: 1080, height: 1350)
        case .square: return CGSize(width: 1080, height: 1080)
        case .original:
            let w = max(2.0, Double(abs(source.width)))
            let h = max(2.0, Double(abs(source.height)))
            let longSide = max(w, h)
            let scale = longSide > 1920 ? 1920.0 / longSide : 1.0
            let ew = Self.even(w * scale)
            let eh = Self.even(h * scale)
            return CGSize(width: ew, height: eh)
        }
    }

    static func even(_ v: Double) -> Double {
        let r = Int(v.rounded())
        return Double(max(2, r - r % 2))
    }
}

public enum TextStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case bold, box, pill, neon, classic

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .bold: return "Bold"
        case .box: return "Box"
        case .pill: return "Pill"
        case .neon: return "Neon"
        case .classic: return "Classic"
        }
    }
}

public struct HookSettings: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var text: String = "Wait for it..."
    public var style: TextStyle = .bold
    public var duration: Double = 2.5
    public var positionY: Double = 0.25
    public init() {}
}

/// One caption line, timed in source seconds (so it follows the words when the cut changes).
public struct CaptionLine: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var start: Double
    public var end: Double

    public init(id: UUID = UUID(), text: String, start: Double, end: Double) {
        self.id = id
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct CaptionSettings: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var style: TextStyle = .pill
    public var positionY: Double = 0.70
    public var lines: [CaptionLine] = []
    public init() {}
}

/// Free text placed on the video, timed in output seconds.
public struct TextOverlay: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var style: TextStyle
    public var x: Double
    public var y: Double
    public var start: Double
    public var end: Double
    public var size: Double

    public init(id: UUID = UUID(), text: String, style: TextStyle = .classic, x: Double = 0.5, y: Double = 0.5,
                start: Double = 0, end: Double = 3, size: Double = 1.0) {
        self.id = id
        self.text = text
        self.style = style
        self.x = x
        self.y = y
        self.start = start
        self.end = end
        self.size = size
    }
}

public struct AudioSettings: Codable, Equatable, Sendable {
    public var keepOriginal: Bool = true
    public var originalVolume: Float = 1.0
    public var musicURL: URL? = nil
    public var musicName: String? = nil
    public var musicVolume: Float = 0.8
    public var musicStart: Double = 0
    public var voiceoverURL: URL? = nil
    public var voiceoverVolume: Float = 1.0
    public init() {}
}

public struct Reframe: Codable, Equatable, Sendable {
    public var zoom: Double = 1.0
    public var panX: Double = 0
    public var panY: Double = 0
    public var mirror: Bool = false
    public init() {}

    public static let zoomRange: ClosedRange<Double> = 1.0...2.5
}

public struct Look: Codable, Equatable, Sendable {
    public var filter: LookFilter = .none
    public var intensity: Double = 0.8
    public init() {}
}

/// The whole re-edit. Pure value type: every edit is a function on it, so it is easy to test and undo.
public struct EditProject: Codable, Equatable, Sendable {
    public var sourceURL: URL
    public var sourceName: String
    public var sourceDuration: Double
    public var segments: [Segment]
    public var speed: Double = 1.0
    public var hook = HookSettings()
    public var captions = CaptionSettings()
    public var overlays: [TextOverlay] = []
    public var audio = AudioSettings()
    public var reframe = Reframe()
    public var look = Look()
    public var format: OutputFormat = .vertical
    /// Set by AI Re-edit: hook ideas, voiceover script and the summary of what changed.
    public var ai: AIResult? = nil
    /// Outfit Color (optional in the saved file so projects from older versions still open).
    public var outfitData: OutfitSettings? = nil

    /// Clothing recolor settings.
    public var outfit: OutfitSettings {
        get { outfitData ?? OutfitSettings() }
        set { outfitData = newValue }
    }

    public static let minSegment: Double = 0.2
    public static let speedRange: ClosedRange<Double> = 0.5...2.0

    public init(sourceURL: URL, sourceName: String = "Video", duration: Double) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.sourceDuration = max(0, duration)
        self.segments = [Segment(start: 0, end: max(0, duration))]
    }

    // MARK: Durations

    /// Length of the cut before the speed change.
    public var timelineDuration: Double { segments.reduce(0) { $0 + $1.duration } }

    /// Length of the finished video.
    public var outputDuration: Double { timelineDuration / speed }

    // MARK: Edits

    public mutating func setSpeed(_ s: Double) {
        speed = min(Self.speedRange.upperBound, max(Self.speedRange.lowerBound, s))
    }

    /// Splits the segment under `outputTime` (seconds in the finished video). Both halves must be at least 0.2 s.
    @discardableResult
    public mutating func split(atOutputTime outputTime: Double) -> Bool {
        let t = outputTime * speed
        var cursor = 0.0
        for (i, seg) in segments.enumerated() {
            let segEnd = cursor + seg.duration
            if t > cursor && t < segEnd {
                let local = t - cursor
                if local < Self.minSegment || seg.duration - local < Self.minSegment { return false }
                let cut = seg.start + local
                let first = Segment(start: seg.start, end: cut)
                let second = Segment(start: cut, end: seg.end)
                segments.replaceSubrange(i...i, with: [first, second])
                return true
            }
            cursor = segEnd
        }
        return false
    }

    /// Deletes a segment. The last remaining segment cannot be deleted.
    @discardableResult
    public mutating func deleteSegment(id: UUID) -> Bool {
        guard segments.count > 1, let i = segments.firstIndex(where: { $0.id == id }) else { return false }
        segments.remove(at: i)
        return true
    }

    @discardableResult
    public mutating func moveSegment(from: Int, to: Int) -> Bool {
        guard segments.indices.contains(from) else { return false }
        let target = min(max(0, to), segments.count - 1)
        if target == from { return false }
        let seg = segments.remove(at: from)
        segments.insert(seg, at: target)
        return true
    }

    /// Moves the chosen segment to the start, so the video opens with it.
    @discardableResult
    public mutating func makeOpening(id: UUID) -> Bool {
        guard let i = segments.firstIndex(where: { $0.id == id }) else { return false }
        return moveSegment(from: i, to: 0)
    }

    /// Keeps only the part of the current cut between `outputStart` and `outputEnd` (finished-video seconds).
    @discardableResult
    public mutating func trim(outputStart: Double, outputEnd: Double) -> Bool {
        let a = max(0, outputStart * speed)
        let b = min(timelineDuration, outputEnd * speed)
        if b - a < Self.minSegment { return false }
        var result: [Segment] = []
        var cursor = 0.0
        for seg in segments {
            let segStart = cursor
            let segEnd = cursor + seg.duration
            cursor = segEnd
            let lo = max(a, segStart)
            let hi = min(b, segEnd)
            if hi - lo < 0.001 { continue }
            var s = seg
            s.start = seg.start + (lo - segStart)
            s.end = seg.start + (hi - segStart)
            result.append(s)
        }
        if result.isEmpty { return false }
        segments = result
        return true
    }

    /// Splits the whole cut into `parts` equal pieces (used by Quick Re-edit to pick a new opening).
    public mutating func splitEvenly(parts: Int) {
        guard parts > 1 else { return }
        let total = outputDuration
        let step = total / Double(parts)
        for k in 1..<parts {
            split(atOutputTime: step * Double(k))
        }
    }

    /// True when the video no longer opens where the original did.
    public var hasNewOpening: Bool {
        guard let first = segments.first else { return false }
        return first.start > 0.05
    }
}
