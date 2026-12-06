import Foundation
import CoreGraphics

public struct SamplePoint: Equatable, Sendable {
    public var output: Double
    public var source: Double
    public init(output: Double, source: Double) {
        self.output = output
        self.source = source
    }
}

/// What the AI knows about one moment of the finished video. All values 0...1.
public struct MomentSample: Equatable, Sendable {
    public var time: Double
    public var energy: Double
    public var speech: Double
    public var motion: Double
    public var face: Double

    public init(time: Double, energy: Double, speech: Double, motion: Double, face: Double) {
        self.time = time
        self.energy = energy
        self.speech = speech
        self.motion = motion
        self.face = face
    }
}

public struct MomentWeights: Equatable, Sendable {
    public var energy: Double = 0.30
    public var speech: Double = 0.25
    public var motion: Double = 0.25
    public var face: Double = 0.20
    public init() {}
}

public struct MomentWindow: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var score: Double
}

public enum MomentScorer {
    public static func score(_ s: MomentSample, weights w: MomentWeights = MomentWeights()) -> Double {
        let e = w.energy * clamp(s.energy)
        let sp = w.speech * clamp(s.speech)
        let m = w.motion * clamp(s.motion)
        let f = w.face * clamp(s.face)
        return e + sp + m + f
    }

    static func clamp(_ v: Double) -> Double { min(1, max(0, v)) }

    /// dBFS -> 0...1 (-55 dB is silent, -15 dB is loud).
    public static func energy(fromDB db: Double) -> Double {
        clamp((db + 55) / 40)
    }

    /// The strongest 2-4 s stretch. Samples must be evenly spaced by `step` seconds.
    /// Longer windows get a tiny bonus so a strong 3-4 s moment beats a single spike.
    public static func bestWindow(_ samples: [MomentSample], step: Double, minLength: Double = 2, maxLength: Double = 4,
                                  weights: MomentWeights = MomentWeights()) -> MomentWindow? {
        guard step > 0, !samples.isEmpty else { return nil }
        let scores = samples.map { score($0, weights: weights) }
        let minCount = max(1, Int((minLength / step).rounded()))
        let maxCount = max(minCount, Int((maxLength / step).rounded()))
        if scores.count < minCount { return nil }
        var best: MomentWindow? = nil
        var bestValue = -Double.infinity
        for i in 0..<scores.count {
            var sum = 0.0
            for n in 1...maxCount {
                let j = i + n - 1
                if j >= scores.count { break }
                sum += scores[j]
                if n < minCount { continue }
                let mean = sum / Double(n)
                let value = mean + 0.01 * Double(n) * step
                if value > bestValue + 1e-9 {
                    bestValue = value
                    let start = max(0, samples[i].time - step / 2)
                    let end = samples[j].time + step / 2
                    best = MomentWindow(start: start, end: end, score: mean)
                }
            }
        }
        return best
    }
}

extension EditProject {
    /// Evenly spaced points on the finished video (at most `maxCount`), with their source times.
    public func samplePoints(step: Double, maxCount: Int) -> [SamplePoint] {
        let total = outputDuration
        guard total > 0, maxCount > 0 else { return [] }
        let s = max(step, total / Double(maxCount))
        var points: [SamplePoint] = []
        var t = s / 2
        while t < total && points.count < maxCount {
            if let src = sourceTime(outputTime: t) { points.append(SamplePoint(output: t, source: src)) }
            t += s
        }
        return points
    }

    /// Moves everything between `start` and `end` (finished-video seconds) to the front, keeping its order.
    @discardableResult
    public mutating func moveOutputRangeToFront(start: Double, end: Double) -> Bool {
        let a = max(0, start)
        let b = min(outputDuration, end)
        guard b - a >= 0.5 else { return false }
        split(atOutputTime: a)
        split(atOutputTime: b)
        let placed = placedSegments
        let inside = placed.filter { $0.outputStart >= a - 0.25 && $0.outputEnd <= b + 0.25 }.map { $0.segment }
        guard let firstInside = inside.first else { return false }
        if placed.first?.segment.id == firstInside.id { return false }
        let ids = Set(inside.map { $0.id })
        segments = inside + segments.filter { !ids.contains($0.id) }
        return true
    }
}

/// Per-frame picture facts used by the AI (times in finished-video seconds).
public struct FrameStats: Equatable, Sendable {
    public var time: Double
    public var source: Double
    public var brightness: Double
    public var saturation: Double
    public var motion: Double
    /// Largest face, normalized, top-left origin, upright picture.
    public var face: CGRect?
    /// Most eye-catching area, same coordinates.
    public var salient: CGRect?

    public init(time: Double, source: Double, brightness: Double, saturation: Double, motion: Double, face: CGRect? = nil, salient: CGRect? = nil) {
        self.time = time
        self.source = source
        self.brightness = brightness
        self.saturation = saturation
        self.motion = motion
        self.face = face
        self.salient = salient
    }

    public var faceScore: Double {
        if let f = face {
            let area = Double(f.width * f.height)
            return 0.6 + 0.4 * min(1, area * 8)
        }
        return salient != nil ? 0.3 : 0
    }
}

public enum ImageStats {
    /// Mean brightness and saturation (0...1) of RGBA pixels, plus a gray copy for motion checks.
    public static func analyze(rgba: [UInt8], width: Int, height: Int) -> (brightness: Double, saturation: Double, gray: [UInt8]) {
        let n = width * height
        guard n > 0, rgba.count >= n * 4 else { return (0, 0, []) }
        var gray = [UInt8](repeating: 0, count: n)
        var lumaSum = 0.0
        var satSum = 0.0
        for i in 0..<n {
            let r = Double(rgba[i * 4])
            let g = Double(rgba[i * 4 + 1])
            let b = Double(rgba[i * 4 + 2])
            let y = 0.299 * r + 0.587 * g + 0.114 * b
            let mx = max(r, g, b)
            let mn = min(r, g, b)
            lumaSum += y
            satSum += mx > 0 ? (mx - mn) / mx : 0
            gray[i] = UInt8(min(255, max(0, y.rounded())))
        }
        return (lumaSum / Double(n) / 255, satSum / Double(n), gray)
    }

    /// Frame differencing: mean absolute gray change, scaled so lively footage reaches ~1.
    public static func motion(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var total = 0
        for i in 0..<a.count { total += abs(Int(a[i]) - Int(b[i])) }
        let mean = Double(total) / Double(a.count) / 255
        return min(1, mean * 6)
    }
}

/// Picks a color look and a gentle reframe from simple picture analysis.
public enum LookAdvisor {
    public static func look(brightness: Double, saturation: Double) -> (look: Look, reason: String) {
        var look = Look()
        let reason: String
        if saturation < 0.18 {
            look.filter = .vivid
            look.intensity = 0.75
            reason = "colors looked flat"
        } else if brightness < 0.35 {
            look.filter = .punch
            look.intensity = 0.55
            reason = "the picture looked dark"
        } else if brightness > 0.68 {
            look.filter = .cool
            look.intensity = 0.5
            reason = "the picture looked bright"
        } else {
            look.filter = .warm
            look.intensity = 0.6
            reason = "balanced picture, warmed up"
        }
        return (look, reason)
    }

    /// Gentle zoom with the face centered (40% from the top for 9:16), never cutting the face off.
    public static func reframe(face: CGRect?, oriented: CGSize, render: CGSize, zoom: Double = 1.12) -> (reframe: Reframe, reason: String) {
        var r = Reframe()
        guard let face else {
            r.zoom = 1.06
            return (r, "gentle 1.06x zoom")
        }
        let ow = max(1.0, Double(oriented.width))
        let oh = max(1.0, Double(oriented.height))
        let rw = Double(render.width)
        let rh = Double(render.height)
        let fill = max(rw / ow, rh / oh)
        var z = zoom
        // Back off the zoom when the face is already big.
        if Double(face.width) * ow * fill * z > rw * 0.8 || Double(face.height) * oh * fill * z > rh * 0.7 { z = 1.0 }
        let s = fill * z
        let sw = ow * s
        let sh = oh * s
        let overflowX = (sw - rw) / 2
        let overflowY = (sh - rh) / 2
        let targetY = rh > rw ? 0.4 : 0.45
        let fx = Double(face.midX)
        let fy = Double(face.midY)
        let panX = overflowX > 0.5 ? sw * (fx - 0.5) / overflowX : 0
        let panY = overflowY > 0.5 ? ((rh - sh) / 2 + fy * sh - targetY * rh) / overflowY : 0
        r.zoom = z
        r.panX = min(1, max(-1, panX))
        r.panY = min(1, max(-1, panY))
        return (r, z > 1.0 ? "\(ExportPlan.num(z))x zoom, face kept in frame" : "face kept in frame")
    }

    /// Median face center across frames (robust to a few wrong detections). Uses the median size too.
    public static func typicalFace(_ frames: [FrameStats]) -> CGRect? {
        let faces = frames.compactMap { $0.face }
        guard !faces.isEmpty else { return nil }
        func median(_ v: [CGFloat]) -> CGFloat {
            let s = v.sorted()
            return s[s.count / 2]
        }
        let cx = median(faces.map { $0.midX })
        let cy = median(faces.map { $0.midY })
        let w = median(faces.map { $0.width })
        let h = median(faces.map { $0.height })
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }
}

public enum AIPlanner {
    /// Combines frame facts, loudness and speech into moment samples on the finished video's clock.
    public static func moments(frames: [FrameStats], levelsDB: [Double], levelWindow: Double, words: [CaptionBuilder.Word]) -> [MomentSample] {
        frames.map { f -> MomentSample in
            var energy = 0.0
            if levelWindow > 0, !levelsDB.isEmpty {
                let i = min(levelsDB.count - 1, max(0, Int(f.source / levelWindow)))
                energy = MomentScorer.energy(fromDB: levelsDB[i])
            }
            let speaking = words.contains { f.source >= $0.start - 0.15 && f.source <= $0.end + 0.15 }
            return MomentSample(time: f.time, energy: energy, speech: speaking ? 1 : 0, motion: f.motion, face: f.faceScore)
        }
    }
}
