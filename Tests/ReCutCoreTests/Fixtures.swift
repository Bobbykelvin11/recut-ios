import Foundation
import AVFoundation
import CoreImage
@testable import ReCutCore

enum Fixtures {
    static var tempDir: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("ReCutTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func project(duration: Double = 10) -> EditProject {
        EditProject(sourceURL: URL(fileURLWithPath: "/tmp/source.mov"), sourceName: "My Clip", duration: duration)
    }

    /// A short silent H.264 video whose brightness changes every frame.
    static func makeVideo(width: Int = 640, height: Int = 360, seconds: Double = 2, fps: Int32 = 30) async throws -> URL {
        let url = tempDir.appendingPathComponent("fixture-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "fixture", code: 1) }
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
            guard let buffer = pb else { throw NSError(domain: "fixture", code: 2) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(60 + i * 2), CVPixelBufferGetBytesPerRow(buffer) * height)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? NSError(domain: "fixture", code: 3) }
        return url
    }

    /// Renders one pixel of a Core Image image as RGBA bytes.
    static func pixel(_ image: CIImage, x: CGFloat, y: CGFloat) -> [UInt8] {
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        var bytes = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return bytes
    }
}
