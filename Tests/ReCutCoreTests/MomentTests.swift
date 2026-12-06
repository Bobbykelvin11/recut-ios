import XCTest
import CoreGraphics
@testable import ReCutCore

final class MomentTests: XCTestCase {
    func sample(_ t: Double, _ v: Double) -> MomentSample {
        MomentSample(time: t, energy: v, speech: v, motion: v, face: v)
    }

    func testScoreWeightsAndClamping() {
        XCTAssertEqual(MomentScorer.score(sample(0, 1)), 1.0, accuracy: 1e-9)
        XCTAssertEqual(MomentScorer.score(sample(0, 0)), 0, accuracy: 1e-9)
        XCTAssertEqual(MomentScorer.score(MomentSample(time: 0, energy: 2, speech: -1, motion: 0, face: 0)), 0.30, accuracy: 1e-9)
        XCTAssertEqual(MomentScorer.energy(fromDB: -55), 0)
        XCTAssertEqual(MomentScorer.energy(fromDB: -15), 1)
        XCTAssertEqual(MomentScorer.energy(fromDB: -35), 0.5, accuracy: 1e-9)
    }

    func testBestWindowFindsTheStrongStretch() {
        // 0.5 s samples over 12 s; a strong stretch from 6 to 9 s.
        let samples = (0..<24).map { i -> MomentSample in
            let t = 0.25 + Double(i) * 0.5
            return sample(t, (t > 6 && t < 9) ? 0.9 : 0.2)
        }
        let best = MomentScorer.bestWindow(samples, step: 0.5)
        XCTAssertNotNil(best)
        XCTAssertEqual(best?.start ?? -1, 6, accuracy: 1e-9)
        XCTAssertEqual(best?.end ?? -1, 9, accuracy: 1e-9)
        XCTAssertEqual(best?.score ?? 0, 0.9, accuracy: 1e-9)
        let len = (best?.end ?? 0) - (best?.start ?? 0)
        XCTAssertTrue(len >= 2 && len <= 4)
        XCTAssertNil(MomentScorer.bestWindow([sample(0.25, 1)], step: 0.5))
    }

    func testMoveOutputRangeToFront() {
        var p = Fixtures.project(duration: 12)
        XCTAssertTrue(p.moveOutputRangeToFront(start: 6, end: 9))
        XCTAssertEqual(p.segments.map { $0.start }, [6, 0, 9])
        XCTAssertEqual(p.segments.map { $0.end }, [9, 6, 12])
        XCTAssertEqual(p.outputDuration, 12, accuracy: 1e-9)
        XCTAssertFalse(p.moveOutputRangeToFront(start: 0, end: 3))   // already first
        XCTAssertFalse(p.moveOutputRangeToFront(start: 5, end: 5.2)) // too short
    }

    func testMoveRangeSpanningSeveralSegments() {
        var p = Fixtures.project(duration: 12)
        p.removeSourceRanges([(7, 7.5)])            // a dead-air cut inside the chosen moment
        XCTAssertTrue(p.moveOutputRangeToFront(start: 6, end: 9))
        // output 6-9 = source 6-7 and 7.5-9.5, both moved together, order kept
        XCTAssertEqual(p.segments.map { $0.start }, [6, 7.5, 0, 9.5])
        XCTAssertEqual(p.segments.first?.start ?? -1, 6, accuracy: 1e-9)
        XCTAssertEqual(p.timelineDuration, 11.5, accuracy: 1e-9)
    }

    func testSamplePointsCapAndMapping() {
        var p = Fixtures.project(duration: 100)
        let pts = p.samplePoints(step: 0.5, maxCount: 120)
        XCTAssertLessThanOrEqual(pts.count, 120)
        XCTAssertGreaterThan(pts.count, 100)
        p = Fixtures.project(duration: 10)
        p.setSpeed(2)
        let q = p.samplePoints(step: 0.5, maxCount: 120)
        XCTAssertEqual(q.count, 10)
        XCTAssertEqual(q[0].output, 0.25, accuracy: 1e-9)
        XCTAssertEqual(q[0].source, 0.5, accuracy: 1e-9)
    }

    func testPlannerCombinesSignals() {
        let frames = [
            FrameStats(time: 0.25, source: 0.25, brightness: 0.5, saturation: 0.4, motion: 0),
            FrameStats(time: 0.75, source: 0.75, brightness: 0.5, saturation: 0.4, motion: 0.8,
                       face: CGRect(x: 0.4, y: 0.2, width: 0.3, height: 0.3)),
        ]
        let levels = [Double](repeating: -60, count: 10) + [Double](repeating: -15, count: 10)   // loud after 0.5 s
        let words = [CaptionBuilder.Word(text: "hi", start: 0.7, duration: 0.2)]
        let m = AIPlanner.moments(frames: frames, levelsDB: levels, levelWindow: 0.05, words: words)
        XCTAssertEqual(m.count, 2)
        XCTAssertEqual(m[0].energy, 0)
        XCTAssertEqual(m[1].energy, 1)
        XCTAssertEqual(m[0].speech, 0)
        XCTAssertEqual(m[1].speech, 1)
        XCTAssertGreaterThan(m[1].face, 0.6)
        XCTAssertGreaterThan(MomentScorer.score(m[1]), MomentScorer.score(m[0]))
    }

    func testImageStatsAndMotion() {
        let gray: [UInt8] = [128, 128, 128, 255]
        let red: [UInt8] = [255, 0, 0, 255]
        let a = ImageStats.analyze(rgba: gray + gray, width: 2, height: 1)
        XCTAssertEqual(a.brightness, 128.0 / 255, accuracy: 0.01)
        XCTAssertEqual(a.saturation, 0, accuracy: 1e-9)
        let b = ImageStats.analyze(rgba: red + red, width: 2, height: 1)
        XCTAssertEqual(b.saturation, 1, accuracy: 1e-9)
        XCTAssertEqual(ImageStats.motion(a.gray, a.gray), 0)
        XCTAssertGreaterThan(ImageStats.motion(a.gray, b.gray), 0.2)
        XCTAssertEqual(ImageStats.motion([], a.gray), 0)
    }

    func testLookAdvisor() {
        XCTAssertEqual(LookAdvisor.look(brightness: 0.5, saturation: 0.1).look.filter, .vivid)
        XCTAssertEqual(LookAdvisor.look(brightness: 0.2, saturation: 0.4).look.filter, .punch)
        XCTAssertEqual(LookAdvisor.look(brightness: 0.8, saturation: 0.4).look.filter, .cool)
        XCTAssertEqual(LookAdvisor.look(brightness: 0.5, saturation: 0.4).look.filter, .warm)
    }

    func testReframeKeepsFaceCentered() {
        let oriented = CGSize(width: 1920, height: 1080)
        let render = CGSize(width: 1080, height: 1920)
        let face = CGRect(x: 0.7, y: 0.3, width: 0.1, height: 0.18)
        let (rf, _) = LookAdvisor.reframe(face: face, oriented: oriented, render: render)
        XCTAssertEqual(rf.zoom, 1.12, accuracy: 1e-9)
        let t = ReframeMath.transform(natural: oriented, preferred: .identity, render: render, reframe: rf)
        let center = CGPoint(x: face.midX * oriented.width, y: face.midY * oriented.height).applying(t)
        XCTAssertEqual(center.x, 540, accuracy: 1)
        let mapped = CGRect(x: face.minX * oriented.width, y: face.minY * oriented.height,
                            width: face.width * oriented.width, height: face.height * oriented.height).applying(t)
        XCTAssertTrue(CGRect(origin: .zero, size: render).contains(mapped), "face must stay in frame: \(mapped)")

        let none = LookAdvisor.reframe(face: nil, oriented: oriented, render: render).reframe
        XCTAssertEqual(none.zoom, 1.06, accuracy: 1e-9)
        XCTAssertEqual(none.panX, 0)

        let big = LookAdvisor.reframe(face: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), oriented: oriented, render: render).reframe
        XCTAssertEqual(big.zoom, 1.0, accuracy: 1e-9)   // backs off instead of cropping the face
    }

    func testTypicalFaceIsMedian() {
        let frames = [0.2, 0.5, 0.52, 0.55, 0.9].map { x in
            FrameStats(time: 0, source: 0, brightness: 0, saturation: 0, motion: 0, face: CGRect(x: x - 0.05, y: 0.3, width: 0.1, height: 0.1))
        }
        XCTAssertEqual(Double(LookAdvisor.typicalFace(frames)?.midX ?? 0), 0.52, accuracy: 1e-6)
        XCTAssertNil(LookAdvisor.typicalFace([]))
    }
}
