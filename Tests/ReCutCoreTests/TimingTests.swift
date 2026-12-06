import XCTest
@testable import ReCutCore

final class TimingTests: XCTestCase {
    func testPlacedSegmentsWithSpeed() {
        var p = Fixtures.project(duration: 10)
        p.split(atOutputTime: 4)
        p.setSpeed(2)
        let placed = p.placedSegments
        XCTAssertEqual(placed.count, 2)
        XCTAssertEqual(placed[0].outputStart, 0, accuracy: 1e-9)
        XCTAssertEqual(placed[0].outputEnd, 2, accuracy: 1e-9)
        XCTAssertEqual(placed[1].outputStart, 2, accuracy: 1e-9)
        XCTAssertEqual(placed[1].outputEnd, 5, accuracy: 1e-9)
    }

    func testOutputRangesFollowReorder() {
        var p = Fixtures.project(duration: 10)
        p.split(atOutputTime: 5)
        p.moveSegment(from: 1, to: 0)   // 5-10 plays first
        let r = p.outputRanges(sourceStart: 4, sourceEnd: 6)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].0, 0, accuracy: 1e-9)   // source 5-6 -> output 0-1
        XCTAssertEqual(r[0].1, 1, accuracy: 1e-9)
        XCTAssertEqual(r[1].0, 9, accuracy: 1e-9)   // source 4-5 -> output 9-10
        XCTAssertEqual(r[1].1, 10, accuracy: 1e-9)
    }

    func testSourceTimeIsInverse() {
        var p = Fixtures.project(duration: 10)
        p.split(atOutputTime: 5)
        p.moveSegment(from: 1, to: 0)
        p.setSpeed(0.5)
        XCTAssertEqual(p.sourceTime(outputTime: 0) ?? -1, 5, accuracy: 1e-9)
        XCTAssertEqual(p.sourceTime(outputTime: 4) ?? -1, 7, accuracy: 1e-9)
        XCTAssertEqual(p.sourceTime(outputTime: 12) ?? -1, 1, accuracy: 1e-9)
        XCTAssertNil(p.sourceTime(outputTime: 25))
        for (a, _) in p.outputRanges(sourceStart: 7, sourceEnd: 7.5) {
            XCTAssertEqual(p.sourceTime(outputTime: a) ?? -1, 7, accuracy: 1e-9)
        }
    }

    func testCaptionsMoveWithTheCut() {
        var p = Fixtures.project(duration: 10)
        p.captions.lines = [
            CaptionLine(text: "hello there", start: 1, end: 2),
            CaptionLine(text: "gone", start: 3, end: 4),
            CaptionLine(text: "  ", start: 6, end: 7),
            CaptionLine(text: "late", start: 8, end: 9),
        ]
        XCTAssertTrue(p.outputCaptions.isEmpty)       // captions off
        p.captions.enabled = true
        p.trim(outputStart: 0, outputEnd: 2.5)       // keep 0-2.5 ...
        XCTAssertEqual(p.outputCaptions.map(\.text), ["hello there"])
        p = Fixtures.project(duration: 10)
        p.captions.enabled = true
        p.captions.lines = [CaptionLine(text: "late", start: 8, end: 9), CaptionLine(text: "early", start: 1, end: 2)]
        p.split(atOutputTime: 5)
        p.moveSegment(from: 1, to: 0)
        p.setSpeed(2)
        let out = p.outputCaptions
        XCTAssertEqual(out.map(\.text), ["late", "early"])
        XCTAssertEqual(out[0].start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(out[0].end, 2.0, accuracy: 1e-9)
        XCTAssertEqual(out[1].start, 3.0, accuracy: 1e-9)
    }

    func testHookAndOverlayClipping() {
        var p = Fixtures.project(duration: 2)
        XCTAssertNil(p.outputHook)
        p.hook.enabled = true
        p.hook.duration = 3
        XCTAssertEqual(p.outputHook?.end ?? 0, 2, accuracy: 1e-9)
        p.hook.text = "   "
        XCTAssertNil(p.outputHook)
        p.overlays = [TextOverlay(text: "A", start: 1, end: 5), TextOverlay(text: "B", start: 3, end: 4), TextOverlay(text: "", start: 0, end: 1)]
        let o = p.outputOverlays
        XCTAssertEqual(o.map(\.text), ["A"])
        XCTAssertEqual(o[0].end, 2, accuracy: 1e-9)
    }

    func testCaptionBuilderGroupsWords() {
        typealias W = CaptionBuilder.Word
        let words = [
            W(text: "This", start: 0.0, duration: 0.2), W(text: "is", start: 0.25, duration: 0.1),
            W(text: "a", start: 0.4, duration: 0.1), W(text: "test", start: 0.55, duration: 0.3),
            // a long pause starts a new line
            W(text: "After", start: 2.0, duration: 0.3), W(text: "the", start: 2.35, duration: 0.1),
            W(text: "pause", start: 2.5, duration: 0.3),
            W(text: "supercalifragilisticexpialidocious", start: 2.85, duration: 0.6),
        ]
        let lines = CaptionBuilder.lines(from: words, maxChars: 20, maxDuration: 3, maxGap: 0.7)
        XCTAssertEqual(lines.map(\.text), ["This is a test", "After the pause", "supercalifragilisticexpialidocious"])
        XCTAssertEqual(lines[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(lines[0].end, 0.85, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(lines[1].end, lines[2].start)
        XCTAssertTrue(CaptionBuilder.lines(from: []).isEmpty)
    }

    func testTextAnimation() {
        let start = TextAnimation.hook(time: 0, duration: 2.5)
        XCTAssertEqual(start.alpha, 0, accuracy: 1e-9)
        XCTAssertEqual(start.scale, 0.6, accuracy: 1e-6)
        let mid = TextAnimation.hook(time: 1.2, duration: 2.5)
        XCTAssertEqual(mid.alpha, 1)
        XCTAssertEqual(mid.scale, 1)
        XCTAssertEqual(TextAnimation.hook(time: 2.5, duration: 2.5).alpha, 0, accuracy: 1e-9)
        XCTAssertEqual(TextAnimation.hook(time: 3, duration: 2.5).alpha, 0)
        XCTAssertGreaterThan(TextAnimation.easeOutBack(0.8), 1.0)   // small overshoot = "pop"
        XCTAssertEqual(TextAnimation.fade(time: 1, start: 0, end: 2).alpha, 1)
        XCTAssertEqual(TextAnimation.fade(time: 0.075, start: 0, end: 2).alpha, 0.5, accuracy: 1e-9)
        XCTAssertEqual(TextAnimation.fade(time: 2.5, start: 0, end: 2).alpha, 0)
    }

    func testTimeFormat() {
        XCTAssertEqual(TimeFormat.short(0), "0:00.0")
        XCTAssertEqual(TimeFormat.short(5.24), "0:05.2")
        XCTAssertEqual(TimeFormat.short(75.5), "1:15.5")
    }
}
