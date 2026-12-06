import Foundation
import AVFoundation

public struct DeadAirSettings: Codable, Equatable, Sendable {
    /// Anything quieter than this (dBFS) counts as silence.
    public var thresholdDB: Double = -38
    /// Only pauses at least this long are cut.
    public var minPause: Double = 0.7
    /// A short natural gap left in place of every cut pause.
    public var keepGap: Double = 0.25

    public init() {}
    public init(thresholdDB: Double, minPause: Double, keepGap: Double = 0.25) {
        self.thresholdDB = thresholdDB
        self.minPause = minPause
        self.keepGap = keepGap
    }
}

/// Finds silent stretches and long pauses from audio levels.
public enum DeadAirDetector {
    /// `levels` are dBFS values, one per `window` seconds of source audio.
    /// Returns source ranges to cut. Returns nothing when almost all of the audio is quiet
    /// (a silent or very quiet video), so the picture is never cut away by mistake.
    public static func cutRanges(levels: [Double], window: Double, settings: DeadAirSettings = DeadAirSettings()) -> [(Double, Double)] {
        guard !levels.isEmpty, window > 0 else { return [] }
        let total = Double(levels.count) * window
        let half = max(0, settings.keepGap) / 2
        var cuts: [(Double, Double)] = []
        var runStart: Int? = nil

        func close(_ endIndex: Int) {
            guard let s = runStart else { return }
            let start = Double(s) * window
            let end = Double(endIndex) * window
            runStart = nil
            if end - start < settings.minPause { return }
            let a = s == 0 ? 0 : start + half
            let b = endIndex >= levels.count ? total : end - half
            if b - a > 0.05 { cuts.append((a, b)) }
        }

        for (i, level) in levels.enumerated() {
            if level < settings.thresholdDB {
                if runStart == nil { runStart = i }
            } else {
                close(i)
            }
        }
        close(levels.count)

        let cutTotal = cuts.reduce(0.0) { $0 + ($1.1 - $1.0) }
        if cutTotal > total * 0.7 { return [] }
        return cuts
    }
}

/// Reads a file's sound as loudness values (dBFS) per short window.
public enum AudioAnalyzer {
    public static let sampleRate: Double = 16_000

    public static func levels(url: URL, window: Double = 0.05) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

        let perWindow = max(1, Int(sampleRate * window))
        var levels: [Double] = []
        var sum: Double = 0
        var count = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let n = length / MemoryLayout<Float>.size
            if n == 0 { continue }
            var samples = [Float](repeating: 0, count: n)
            let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * MemoryLayout<Float>.size, destination: raw.baseAddress!)
            }
            if status != kCMBlockBufferNoErr { continue }
            for v in samples {
                let d = Double(v)
                sum += d * d
                count += 1
                if count == perWindow {
                    levels.append(decibels(sum / Double(count)))
                    sum = 0
                    count = 0
                }
            }
        }
        if count > perWindow / 2 { levels.append(decibels(sum / Double(count))) }
        return levels
    }

    public static func decibels(_ meanSquare: Double) -> Double {
        10 * log10(max(meanSquare, 1e-12))
    }
}

extension EditProject {
    /// Cuts the given source ranges out of every segment. Pieces shorter than 0.15 s are dropped.
    /// Returns the seconds of source removed. Leaves the edit unchanged if nothing would remain.
    @discardableResult
    public mutating func removeSourceRanges(_ ranges: [(Double, Double)]) -> Double {
        let cuts = ranges.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
        if cuts.isEmpty { return 0 }
        var result: [Segment] = []
        for seg in segments {
            var pieces: [(Double, Double)] = [(seg.start, seg.end)]
            for (a, b) in cuts {
                var next: [(Double, Double)] = []
                for (s, e) in pieces {
                    if b <= s || a >= e {
                        next.append((s, e))
                        continue
                    }
                    if a > s { next.append((s, a)) }
                    if b < e { next.append((b, e)) }
                }
                pieces = next
            }
            for (s, e) in pieces where e - s >= 0.15 {
                if s == seg.start && e == seg.end {
                    result.append(seg)
                } else {
                    result.append(Segment(start: s, end: e))
                }
            }
        }
        if result.isEmpty { return 0 }
        let before = timelineDuration
        segments = result
        return before - timelineDuration
    }
}
