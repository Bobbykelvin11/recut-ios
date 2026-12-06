import XCTest
import AVFoundation
@testable import ReCutCore

final class DeadAirTests: XCTestCase {
    /// 20 windows per second.
    func levels(_ pattern: [(Double, Double)], window: Double = 0.05) -> [Double] {
        var out: [Double] = []
        for (seconds, db) in pattern {
            out += Array(repeating: db, count: Int((seconds / window).rounded()))
        }
        return out
    }

    func testCutsLongPausesKeepsShortGaps() {
        // talk 2 s, pause 1.0 s, talk 1 s, short breath 0.3 s, talk 1 s
        let l = levels([(2, -20), (1.0, -60), (1, -18), (0.3, -60), (1, -20)])
        let cuts = DeadAirDetector.cutRanges(levels: l, window: 0.05, settings: DeadAirSettings(thresholdDB: -38, minPause: 0.7))
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts[0].0, 2.125, accuracy: 1e-6)   // keeps 0.125 s on each side = 0.25 s natural gap
        XCTAssertEqual(cuts[0].1, 2.875, accuracy: 1e-6)
    }

    func testLeadingAndTrailingSilence() {
        let l = levels([(1.5, -70), (3, -20), (2, -70)])
        let cuts = DeadAirDetector.cutRanges(levels: l, window: 0.05)
        XCTAssertEqual(cuts.count, 2)
        XCTAssertEqual(cuts[0].0, 0, accuracy: 1e-9)
        XCTAssertEqual(cuts[0].1, 1.375, accuracy: 1e-6)
        XCTAssertEqual(cuts[1].0, 4.625, accuracy: 1e-6)
        XCTAssertEqual(cuts[1].1, 6.5, accuracy: 1e-6)
    }

    func testThresholdIsConfigurable() {
        let l = levels([(2, -20), (1, -42), (2, -20)])
        XCTAssertEqual(DeadAirDetector.cutRanges(levels: l, window: 0.05, settings: DeadAirSettings(thresholdDB: -38, minPause: 0.7)).count, 1)
        XCTAssertEqual(DeadAirDetector.cutRanges(levels: l, window: 0.05, settings: DeadAirSettings(thresholdDB: -45, minPause: 0.7)).count, 0)
        XCTAssertEqual(DeadAirDetector.cutRanges(levels: l, window: 0.05, settings: DeadAirSettings(thresholdDB: -38, minPause: 1.5)).count, 0)
    }

    func testQuietVideoIsNotCutAway() {
        let l = levels([(5, -60), (0.5, -20), (5, -60)])
        XCTAssertTrue(DeadAirDetector.cutRanges(levels: l, window: 0.05).isEmpty)
        XCTAssertTrue(DeadAirDetector.cutRanges(levels: [], window: 0.05).isEmpty)
    }

    func testRemoveSourceRangesAcrossSegments() {
        var p = Fixtures.project(duration: 10)
        p.split(atOutputTime: 5)
        p.moveSegment(from: 1, to: 0)   // 5-10, 0-5
        let removed = p.removeSourceRanges([(2, 3), (4.95, 6), (9.9, 10)])
        XCTAssertEqual(removed, 1 + 1.05 + 0.1, accuracy: 1e-9)
        // 5-10 -> 6-9.9 ; 0-5 -> 0-2, 3-4.95 (the 4.95-5 sliver is dropped by the cut itself)
        XCTAssertEqual(p.segments.map { $0.start }, [6, 0, 3])
        XCTAssertEqual(p.segments.map { $0.end }, [9.9, 2, 4.95])
        XCTAssertEqual(p.removeSourceRanges([]), 0)
        var q = Fixtures.project(duration: 2)
        XCTAssertEqual(q.removeSourceRanges([(0, 2)]), 0)   // never removes everything
        XCTAssertEqual(q.segments.count, 1)
    }

    func testAudioAnalyzerOnGeneratedFile() async throws {
        let url = try Self.writeTone(pattern: [(1.0, 0.5), (1.5, 0), (1.0, 0.5)])
        let l = try await AudioAnalyzer.levels(url: url, window: 0.05)
        XCTAssertEqual(Double(l.count) * 0.05, 3.5, accuracy: 0.1)
        XCTAssertGreaterThan(l[10], -15)     // tone
        XCTAssertLessThan(l[30], -80)        // silence
        let cuts = DeadAirDetector.cutRanges(levels: l, window: 0.05)
        XCTAssertEqual(cuts.count, 1)
        XCTAssertEqual(cuts[0].0, 1.125, accuracy: 0.06)
        XCTAssertEqual(cuts[0].1, 2.375, accuracy: 0.06)
    }

    /// Writes a 16 kHz mono file: (seconds, amplitude) parts of a 440 Hz tone or silence.
    static func writeTone(pattern: [(Double, Float)]) throws -> URL {
        let url = Fixtures.tempDir.appendingPathComponent("tone-\(UUID().uuidString).caf")
        let rate = 16_000.0
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        let total = pattern.reduce(0.0) { $0 + $1.0 }
        let frames = AVAudioFrameCount(total * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.floatChannelData![0]
        var i = 0
        for (seconds, amp) in pattern {
            let n = Int(seconds * rate)
            for k in 0..<n {
                let phase = 2.0 * Double.pi * 440.0 * Double(k) / rate
                data[i] = amp * Float(sin(phase))
                i += 1
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        return url
    }
}
