import Foundation
import AVFoundation
import Photos
import Speech
import UIKit

enum ServiceError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

// MARK: - Captions (Apple Speech, on device)

enum SpeechCaptioner {
    static func requestAccess() async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { status in c.resume(returning: status == .authorized) }
        }
    }

    /// Pulls the sound out of the video as .m4a (Speech reads audio files).
    static func extractAudio(_ url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        if tracks.isEmpty { throw ServiceError.message("This video has no sound to caption.") }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ServiceError.message("Could not read the sound of this video.")
        }
        let out = Storage.newWorkFile("m4a")
        session.outputURL = out
        session.outputFileType = .m4a
        try await ExportPlan.run(session) { _ in }
        return out
    }

    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    /// Recognizes speech fully on device and returns the words with their times (source seconds).
    static func transcribe(_ videoURL: URL) async throws -> [CaptionBuilder.Word] {
        guard await requestAccess() else {
            throw ServiceError.message("Speech recognition is off for ReCut. Turn it on in Settings > ReCut.")
        }
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            throw ServiceError.message("Speech recognition is not available right now.")
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw ServiceError.message("On-device captions are not available for this language on this iPhone. You can add caption lines by hand.")
        }
        let audio = try await extractAudio(videoURL)
        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let once = Once()
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<[CaptionBuilder.Word], Error>) in
            _ = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    guard once.claim() else { return }
                    let words = result.bestTranscription.segments.map {
                        CaptionBuilder.Word(text: $0.substring, start: $0.timestamp, duration: $0.duration)
                    }
                    c.resume(returning: words)
                } else if let error {
                    guard once.claim() else { return }
                    c.resume(throwing: ServiceError.message("No speech was recognized. (\(error.localizedDescription))"))
                }
            }
        }
    }
}

// MARK: - Voiceover

final class VoiceRecorder: NSObject {
    private var recorder: AVAudioRecorder?
    private(set) var fileURL: URL?

    static func requestAccess() async -> Bool {
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { c.resume(returning: $0) }
        }
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
        let url = Storage.importsDir.appendingPathComponent("voiceover-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let r = try AVAudioRecorder(url: url, settings: settings)
        guard r.record() else { throw ServiceError.message("Recording could not start.") }
        recorder = r
        fileURL = url
    }

    @discardableResult
    func stop() -> URL? {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        return fileURL
    }
}

// MARK: - Photos

enum PhotosSaver {
    static func saveVideo(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ServiceError.message("Photos access is off. The video is still in Files > On My iPhone > ReCut.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = url.lastPathComponent
            request.addResource(with: .video, fileURL: url, options: options)
        }
    }
}

// MARK: - Thumbnails

enum Thumbnails {
    static func image(_ url: URL, at seconds: Double, maxSide: CGFloat = 240) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxSide, height: maxSide)
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        guard let cg = try? await gen.image(at: time).image else { return nil }
        return UIImage(cgImage: cg)
    }
}
