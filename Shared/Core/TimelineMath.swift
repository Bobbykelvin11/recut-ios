import Foundation

/// A segment placed on the finished video's clock.
public struct PlacedSegment: Equatable, Sendable {
    public var segment: Segment
    public var outputStart: Double
    public var outputEnd: Double
}

/// A caption or text item on the finished video's clock.
public struct TimedText: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
}

extension EditProject {
    /// Where each segment lands in the finished video (after reordering and speed).
    public var placedSegments: [PlacedSegment] {
        var out: [PlacedSegment] = []
        var cursor = 0.0
        for seg in segments {
            let len = seg.duration / speed
            out.append(PlacedSegment(segment: seg, outputStart: cursor, outputEnd: cursor + len))
            cursor += len
        }
        return out
    }

    /// Source second -> every finished-video interval that shows it (a moment can appear once, or not at all).
    public func outputRanges(sourceStart: Double, sourceEnd: Double) -> [(Double, Double)] {
        var result: [(Double, Double)] = []
        for p in placedSegments {
            let lo = max(sourceStart, p.segment.start)
            let hi = min(sourceEnd, p.segment.end)
            if hi - lo <= 0.0001 { continue }
            let a = p.outputStart + (lo - p.segment.start) / speed
            let b = p.outputStart + (hi - p.segment.start) / speed
            result.append((a, b))
        }
        return result.sorted { $0.0 < $1.0 }
    }

    /// Finished-video second -> source second.
    public func sourceTime(outputTime: Double) -> Double? {
        for p in placedSegments where outputTime >= p.outputStart && outputTime <= p.outputEnd {
            return p.segment.start + (outputTime - p.outputStart) * speed
        }
        return nil
    }

    /// Captions moved onto the finished video's clock. Pieces shorter than 0.15 s are dropped.
    public var outputCaptions: [TimedText] {
        guard captions.enabled else { return [] }
        var out: [TimedText] = []
        for line in captions.lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            for (a, b) in outputRanges(sourceStart: line.start, sourceEnd: line.end) where b - a >= 0.15 {
                out.append(TimedText(text: text, start: a, end: b))
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// The hook on the finished video's clock (never longer than the video).
    public var outputHook: TimedText? {
        let text = hook.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hook.enabled, !text.isEmpty else { return nil }
        let end = min(hook.duration, outputDuration)
        if end <= 0 { return nil }
        return TimedText(text: text, start: 0, end: end)
    }

    /// Text overlays clipped to the finished video.
    public var outputOverlays: [TextOverlay] {
        let total = outputDuration
        return overlays.compactMap { o in
            let text = o.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }
            var c = o
            c.start = max(0, min(o.start, total))
            c.end = max(c.start, min(o.end, total))
            return c.end - c.start >= 0.1 ? c : nil
        }
    }

    /// The "Quick Re-edit" preset: a new opening, a hook, captions on and a color look. The user tweaks the rest.
    public mutating func applyQuickReEdit(hookText: String) {
        if segments.count == 1 && outputDuration >= 6 {
            splitEvenly(parts: 3)
        }
        if segments.count >= 2 {
            // Open with the strongest middle moment instead of the original first shot.
            let pick = segments.count >= 3 ? segments[segments.count / 2] : segments[1]
            makeOpening(id: pick.id)
        }
        let text = hookText.trimmingCharacters(in: .whitespacesAndNewlines)
        hook.enabled = true
        hook.text = text.isEmpty ? "Wait for it..." : text
        hook.style = .bold
        captions.enabled = true
        if look.filter == .none {
            look.filter = .vivid
            look.intensity = 0.7
        }
        if reframe.zoom < 1.1 { reframe.zoom = 1.1 }
    }
}

/// Groups recognized words into short caption lines.
public enum CaptionBuilder {
    public struct Word: Equatable, Sendable {
        public var text: String
        public var start: Double
        public var duration: Double
        public init(text: String, start: Double, duration: Double) {
            self.text = text
            self.start = start
            self.duration = duration
        }
        public var end: Double { start + duration }
    }

    public static func lines(from words: [Word], maxChars: Int = 32, maxDuration: Double = 3.0, maxGap: Double = 0.7) -> [CaptionLine] {
        var lines: [CaptionLine] = []
        var current: [Word] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map { $0.text }.joined(separator: " ")
            lines.append(CaptionLine(text: text, start: first.start, end: max(last.end, first.start + 0.3)))
            current = []
        }

        for w in words {
            let word = w.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if word.isEmpty { continue }
            var clean = w
            clean.text = word
            if let first = current.first, let last = current.last {
                let joinedLength = current.map { $0.text.count }.reduce(0, +) + current.count + word.count
                let gap = clean.start - last.end
                let span = clean.end - first.start
                if joinedLength > maxChars || gap > maxGap || span > maxDuration {
                    flush()
                }
            }
            current.append(clean)
        }
        flush()
        // Never let a line run into the next one.
        if lines.count > 1 {
            for i in 0..<(lines.count - 1) where lines[i].end > lines[i + 1].start {
                lines[i].end = lines[i + 1].start
            }
        }
        return lines
    }
}

/// Pop-in / fade-out animation for the hook and overlays.
public enum TextAnimation {
    public struct State: Equatable, Sendable {
        public var scale: Double
        public var alpha: Double
    }

    static func easeOutBack(_ p: Double) -> Double {
        let c1 = 1.70158
        let c3 = c1 + 1
        let q = p - 1
        return 1 + c3 * q * q * q + c1 * q * q
    }

    /// The hook pops in (scale 0.6 -> 1 with a small overshoot) and fades out at the end.
    public static func hook(time t: Double, duration d: Double) -> State {
        if t < 0 || t > d || d <= 0 { return State(scale: 1, alpha: 0) }
        let inDur = min(0.35, d / 3)
        let outDur = min(0.3, d / 3)
        if t < inDur {
            let p = t / inDur
            return State(scale: 0.6 + 0.4 * easeOutBack(p), alpha: p)
        }
        if t > d - outDur {
            return State(scale: 1, alpha: max(0, (d - t) / outDur))
        }
        return State(scale: 1, alpha: 1)
    }

    /// Captions and overlays fade in and out over 0.15 s.
    public static func fade(time t: Double, start: Double, end: Double) -> State {
        if t < start || t > end { return State(scale: 1, alpha: 0) }
        let f = 0.15
        let a = min(1, (t - start) / f, (end - t) / f)
        return State(scale: 1, alpha: max(0, a))
    }
}

public enum TimeFormat {
    /// 0:05.2 style.
    public static func short(_ s: Double) -> String {
        let v = max(0, s)
        let m = Int(v) / 60
        let rest = v - Double(m * 60)
        return String(format: "%d:%04.1f", m, rest)
    }
}
