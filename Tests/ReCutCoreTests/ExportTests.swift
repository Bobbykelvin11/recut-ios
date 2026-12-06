import XCTest
import AVFoundation
@testable import ReCutCore

final class ExportTests: XCTestCase {
    func testExportSettingsHaveNoMetadata() {
        XCTAssertTrue(ExportPlan.metadata.isEmpty)
        XCTAssertEqual(ExportPlan.fileType, .mp4)
        XCTAssertEqual(ExportPlan.presetName, AVAssetExportPresetHighestQuality)
        XCTAssertEqual(ExportPlan.pitchAlgorithm, .spectral)
    }

    func testFileName() {
        var c = DateComponents()
        c.year = 2026; c.month = 12; c.day = 5; c.hour = 21; c.minute = 21; c.second = 7
        let date = Calendar.current.date(from: c)!
        XCTAssertEqual(ExportPlan.fileName(sourceName: "My clip / take #2", date: date), "ReCut_My_clip___take__2_20261205-212107.mp4")
        XCTAssertEqual(ExportPlan.fileName(sourceName: "???", date: date), "ReCut_Video_20261205-212107.mp4")
    }

    func testChangeSummary() {
        var p = Fixtures.project(duration: 12)
        XCTAssertEqual(ExportPlan.changeSummary(p), ["Format: 9:16"])
        p.applyQuickReEdit(hookText: "Watch this")
        p.setSpeed(1.25)
        p.reframe.mirror = true
        p.audio.keepOriginal = false
        p.audio.musicURL = URL(fileURLWithPath: "/tmp/song.m4a")
        p.audio.musicName = "song"
        let s = ExportPlan.changeSummary(p)
        XCTAssertTrue(s.contains("New opening: starts at 0:04.0 of the original"), "\(s)")
        XCTAssertTrue(s.contains("Hook text: \"Watch this\""))
        XCTAssertTrue(s.contains("Speed 1.25x"))
        XCTAssertTrue(s.contains("Mirrored"))
        XCTAssertTrue(s.contains("New sound: song"))
        XCTAssertTrue(s.contains("Original sound removed"))
        XCTAssertTrue(s.contains("Look: Vivid 70%"))
        XCTAssertEqual(ExportPlan.num(0.5), "0.5")
        XCTAssertEqual(ExportPlan.num(2), "2")
    }

    func testCompositionTimingAndSession() async throws {
        let url = try await Fixtures.makeVideo(seconds: 2)
        var p = EditProject(sourceURL: url, sourceName: "fixture", duration: 2)
        p.split(atOutputTime: 1)
        p.moveSegment(from: 1, to: 0)
        p.setSpeed(2)
        let built = try await CompositionBuilder.build(p)
        XCTAssertEqual(built.renderSize, CGSize(width: 1080, height: 1920))
        XCTAssertEqual(built.duration, p.outputDuration, accuracy: 0.08)
        XCTAssertEqual(built.videoComposition.renderSize, CGSize(width: 1080, height: 1920))
        let compositor = built.videoComposition.customVideoCompositorClass.map { ObjectIdentifier($0) }
        XCTAssertEqual(compositor, ObjectIdentifier(ReCutCompositor.self))
        XCTAssertNil(built.audioMix)   // silent source, no music

        let out = Fixtures.tempDir.appendingPathComponent("session.mp4")
        let session = try XCTUnwrap(ExportPlan.makeSession(for: built, to: out))
        XCTAssertTrue(session.metadata?.isEmpty ?? true)
        XCTAssertEqual(session.outputFileType, .mp4)
        XCTAssertNotNil(session.videoComposition)
        XCTAssertTrue(session.shouldOptimizeForNetworkUse)
    }

    func testFullExportIsReEditedAndClean() async throws {
        let url = try await Fixtures.makeVideo(seconds: 2)
        var p = EditProject(sourceURL: url, sourceName: "fixture", duration: 2)
        p.split(atOutputTime: 1)
        p.makeOpening(id: p.segments[1].id)
        p.setSpeed(1.5)
        p.hook.enabled = true
        p.hook.text = "Wait for it..."
        p.overlays = [TextOverlay(text: "Hello", start: 0.2, end: 1.0)]
        p.look.filter = .warm
        p.reframe.mirror = true
        let built = try await CompositionBuilder.build(p)
        let out = Fixtures.tempDir.appendingPathComponent("export-\(UUID().uuidString).mp4")
        let session = try XCTUnwrap(ExportPlan.makeSession(for: built, to: out))
        try await ExportPlan.run(session) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))

        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(CMTimeGetSeconds(duration), p.outputDuration, accuracy: 0.12)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 1080, height: 1920))
        let metadata = try await asset.load(.metadata)
        XCTAssertTrue(metadata.isEmpty, "unexpected metadata: \(metadata.map { $0.identifier?.rawValue ?? "?" })")
    }
}
