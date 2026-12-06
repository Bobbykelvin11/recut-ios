import XCTest
@testable import ReCutCore

final class EditModelTests: XCTestCase {
    func testNewProjectIsOneSegment() {
        let p = Fixtures.project(duration: 12)
        XCTAssertEqual(p.segments.count, 1)
        XCTAssertEqual(p.segments[0].start, 0)
        XCTAssertEqual(p.segments[0].end, 12)
        XCTAssertEqual(p.outputDuration, 12, accuracy: 1e-9)
        XCTAssertEqual(p.format, .vertical)
        XCTAssertFalse(p.hasNewOpening)
    }

    func testSplitAtOutputTime() {
        var p = Fixtures.project(duration: 10)
        XCTAssertTrue(p.split(atOutputTime: 4))
        XCTAssertEqual(p.segments.count, 2)
        XCTAssertEqual(p.segments[0].end, 4, accuracy: 1e-9)
        XCTAssertEqual(p.segments[1].start, 4, accuracy: 1e-9)
        XCTAssertEqual(p.timelineDuration, 10, accuracy: 1e-9)
    }

    func testSplitHonorsSpeed() {
        var p = Fixtures.project(duration: 10)
        p.setSpeed(2)
        XCTAssertTrue(p.split(atOutputTime: 2))   // 2 s of output = 4 s of source at 2x
        XCTAssertEqual(p.segments[0].end, 4, accuracy: 1e-9)
    }

    func testSplitRejectsEdges() {
        var p = Fixtures.project(duration: 10)
        XCTAssertFalse(p.split(atOutputTime: 0.1))
        XCTAssertFalse(p.split(atOutputTime: 9.95))
        XCTAssertFalse(p.split(atOutputTime: 20))
        XCTAssertEqual(p.segments.count, 1)
    }

    func testDeleteSegmentKeepsLastOne() {
        var p = Fixtures.project(duration: 10)
        p.split(atOutputTime: 5)
        let first = p.segments[0].id
        XCTAssertTrue(p.deleteSegment(id: first))
        XCTAssertEqual(p.segments.count, 1)
        XCTAssertEqual(p.outputDuration, 5, accuracy: 1e-9)
        XCTAssertFalse(p.deleteSegment(id: p.segments[0].id))
        XCTAssertFalse(p.deleteSegment(id: UUID()))
    }

    func testReorderAndNewOpening() {
        var p = Fixtures.project(duration: 9)
        p.split(atOutputTime: 3)
        p.split(atOutputTime: 6)
        let ids = p.segments.map(\.id)
        XCTAssertTrue(p.makeOpening(id: ids[2]))
        XCTAssertEqual(p.segments.map(\.id), [ids[2], ids[0], ids[1]])
        XCTAssertTrue(p.hasNewOpening)
        XCTAssertEqual(p.segments[0].start, 6, accuracy: 1e-9)
        XCTAssertFalse(p.makeOpening(id: ids[2]))   // already first
        XCTAssertTrue(p.moveSegment(from: 0, to: 2))
        XCTAssertEqual(p.segments.map(\.id), ids)
        XCTAssertFalse(p.hasNewOpening)
        XCTAssertFalse(p.moveSegment(from: 7, to: 0))
        XCTAssertEqual(p.timelineDuration, 9, accuracy: 1e-9)
    }

    func testTrimAcrossSegments() {
        var p = Fixtures.project(duration: 10)
        p.split(atOutputTime: 5)
        p.moveSegment(from: 1, to: 0)          // play 5-10 then 0-5
        XCTAssertTrue(p.trim(outputStart: 2, outputEnd: 8))
        XCTAssertEqual(p.segments.count, 2)
        XCTAssertEqual(p.segments[0].start, 7, accuracy: 1e-9)
        XCTAssertEqual(p.segments[0].end, 10, accuracy: 1e-9)
        XCTAssertEqual(p.segments[1].start, 0, accuracy: 1e-9)
        XCTAssertEqual(p.segments[1].end, 3, accuracy: 1e-9)
        XCTAssertEqual(p.outputDuration, 6, accuracy: 1e-9)
        XCTAssertFalse(p.trim(outputStart: 1, outputEnd: 1.1))
    }

    func testSpeedClampsAndChangesLength() {
        var p = Fixtures.project(duration: 10)
        p.setSpeed(5)
        XCTAssertEqual(p.speed, 2)
        XCTAssertEqual(p.outputDuration, 5, accuracy: 1e-9)
        p.setSpeed(0.1)
        XCTAssertEqual(p.speed, 0.5)
        XCTAssertEqual(p.outputDuration, 20, accuracy: 1e-9)
    }

    func testSplitEvenly() {
        var p = Fixtures.project(duration: 9)
        p.splitEvenly(parts: 3)
        XCTAssertEqual(p.segments.count, 3)
        XCTAssertEqual(p.segments.map(\.duration), [3, 3, 3])
    }

    func testCodableRoundTrip() throws {
        var p = Fixtures.project(duration: 8)
        p.split(atOutputTime: 3)
        p.hook.enabled = true
        p.overlays.append(TextOverlay(text: "Hi"))
        p.look.filter = .noir
        p.reframe.mirror = true
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(EditProject.self, from: data)
        XCTAssertEqual(back, p)
    }

    func testQuickReEditPreset() {
        var p = Fixtures.project(duration: 12)
        p.applyQuickReEdit(hookText: "  You need to see this ")
        XCTAssertEqual(p.segments.count, 3)
        XCTAssertTrue(p.hasNewOpening)
        XCTAssertEqual(p.segments[0].start, 4, accuracy: 1e-9)   // the middle third opens the video
        XCTAssertTrue(p.hook.enabled)
        XCTAssertEqual(p.hook.text, "You need to see this")
        XCTAssertTrue(p.captions.enabled)
        XCTAssertEqual(p.look.filter, .vivid)
        XCTAssertGreaterThanOrEqual(p.reframe.zoom, 1.1)
        XCTAssertEqual(p.outputDuration, 12, accuracy: 1e-9)    // nothing removed, only re-ordered

        var short = Fixtures.project(duration: 4)
        short.applyQuickReEdit(hookText: "")
        XCTAssertEqual(short.segments.count, 1)
        XCTAssertEqual(short.hook.text, "Wait for it...")
    }
}
