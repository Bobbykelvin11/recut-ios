import SwiftUI
import UIKit
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
    case cut, opening, hook, sound, captions, text, reframe, look, outfit

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cut: return "Cut"
        case .opening: return "Opening"
        case .hook: return "Hook"
        case .sound: return "Sound"
        case .captions: return "Captions"
        case .text: return "Text"
        case .reframe: return "Reframe"
        case .look: return "Look"
        case .outfit: return "Outfit"
        }
    }

    var symbol: String {
        switch self {
        case .cut: return "scissors"
        case .opening: return "arrow.up.to.line"
        case .hook: return "textformat.size"
        case .sound: return "music.note"
        case .captions: return "captions.bubble"
        case .text: return "character.textbox"
        case .reframe: return "crop"
        case .look: return "camera.filters"
        case .outfit: return "tshirt"
        }
    }
}

struct ExportReport {
    var fileURL: URL
    var bytes: Int
    var duration: Double
    var size: CGSize
    var savedToPhotos: Bool
    var photosNote: String?
    var changes: [String]
}

enum ExportState {
    case idle
    case exporting(Double)
    case done(ExportReport)
    case failed(String)
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var project: EditProject? {
        didSet {
            if project != oldValue { scheduleRebuild() }
        }
    }
    @Published var tool: Tool = .cut {
        didSet { if tool != .outfit { outfitPicking = false } }
    }
    @Published var importing = false
    @Published var alert: String?
    @Published var currentTime: Double = 0
    @Published var thumbnails: [UUID: UIImage] = [:]
    @Published var transcribing = false
    @Published var captionStatus: String?
    @Published var recording = false
    @Published var musicDuration: Double = 0
    @Published var exportState: ExportState = .idle
    @Published var showExport = false
    @Published private(set) var undoCount = 0

    // AI Re-edit
    @Published var aiSteps: [AIStepState] = []
    @Published var aiRunning = false
    @Published var showAI = false
    @Published var aiSummary: [String] = []
    @Published var aiNotes: [String] = []
    @Published var aiEngineUsed: String?
    @Published var showSettings = false
    @Published var aiSettings = AISettings.load() {
        didSet { aiSettings.save() }
    }

    // Outfit Color
    @Published var outfitPicking = false
    /// Output frame size of the current preview (used to shape the preview and map taps).
    @Published var renderSize: CGSize?
    @Published var outfitBusy = false
    @Published var outfitStatus: String?
    @Published var outfitShowMask = false {
        didSet { if outfitShowMask != oldValue { scheduleRebuild() } }
    }
    @Published var outfitCompare = false {
        didSet { if outfitCompare != oldValue { scheduleRebuild() } }
    }

    let player = AVPlayer()
    private var undoStack: [EditProject] = []
    private var rebuildTask: Task<Void, Never>?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private let recorder = VoiceRecorder()

    init() {
        player.actionAtItemEnd = .none
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            let s = CMTimeGetSeconds(t)
            Task { @MainActor in self?.currentTime = s.isFinite ? s : 0 }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
                if self.recording { self.stopVoiceover() }
                self.player.seek(to: .zero)
                self.player.play()
            }
        }
    }

    // MARK: Editing

    var canUndo: Bool { undoCount > 0 }

    /// A structural edit (split, delete, move, trim, presets) that can be undone.
    func edit(_ change: (inout EditProject) -> Void) {
        guard var p = project else { return }
        undoStack.append(p)
        if undoStack.count > 60 { undoStack.removeFirst() }
        undoCount = undoStack.count
        change(&p)
        project = p
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        undoCount = undoStack.count
        project = last
    }

    func bind<T>(_ kp: WritableKeyPath<EditProject, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { self.project?[keyPath: kp] ?? fallback },
                set: { self.project?[keyPath: kp] = $0 })
    }

    func captionText(_ id: UUID) -> Binding<String> {
        Binding(get: { self.project?.captions.lines.first(where: { $0.id == id })?.text ?? "" },
                set: { v in
                    guard let i = self.project?.captions.lines.firstIndex(where: { $0.id == id }) else { return }
                    self.project?.captions.lines[i].text = v
                })
    }

    func overlay<T>(_ id: UUID, _ kp: WritableKeyPath<TextOverlay, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { self.project?.overlays.first(where: { $0.id == id })?[keyPath: kp] ?? fallback },
                set: { v in
                    guard let i = self.project?.overlays.firstIndex(where: { $0.id == id }) else { return }
                    self.project?.overlays[i][keyPath: kp] = v
                })
    }

    func splitAtPlayhead() {
        guard let p = project else { return }
        var copy = p
        if copy.split(atOutputTime: currentTime) {
            edit { $0 = copy }
        } else {
            alert = "Move the playhead inside a clip, at least 0.2 seconds from its edges, then split."
        }
    }

    /// Splits at the playhead and makes the part from the playhead on the opening of the video.
    func openFromPlayhead() {
        guard let p = project else { return }
        var copy = p
        let t = currentTime
        _ = copy.split(atOutputTime: t)
        let target = copy.placedSegments.first(where: { t + 0.01 >= $0.outputStart && t + 0.01 < $0.outputEnd })
        guard let target else { return }
        if copy.placedSegments.first?.segment.id == target.segment.id && abs(target.outputStart) < 0.01 {
            alert = "That moment already opens the video. Move the playhead to the moment you want first."
            return
        }
        copy.makeOpening(id: target.segment.id)
        edit { $0 = copy }
        seek(0)
    }

    func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds
    }

    func resetEdit() {
        guard let p = project else { return }
        edit { $0 = EditProject(sourceURL: p.sourceURL, sourceName: p.sourceName, duration: p.sourceDuration) }
    }

    func quickReEdit(hookText: String, autoCaptions: Bool) {
        edit { $0.applyQuickReEdit(hookText: hookText) }
        seek(0)
        if autoCaptions, project?.captions.lines.isEmpty == true {
            generateCaptions()
        }
    }

    // MARK: Import

    func importPicked(_ results: [PHPickerResult]) {
        guard let provider = results.first?.itemProvider else { return }
        importing = true
        let name = provider.suggestedName ?? "Video"
        _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, error in
            var copied: URL? = nil
            if let url { copied = try? Storage.importCopy(of: url) }
            Task { @MainActor in
                if let copied {
                    await self.load(copied, name: name)
                } else {
                    self.importing = false
                    self.alert = "This video could not be loaded. If it is in iCloud, open it in Photos first so it downloads."
                }
            }
        }
    }

    func importFile(_ url: URL) async {
        importing = true
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let copy = try Storage.importCopy(of: url)
            await load(copy, name: url.deletingPathExtension().lastPathComponent)
        } catch {
            importing = false
            alert = "This file could not be opened."
        }
    }

    func load(_ url: URL, name: String) async {
        defer { importing = false }
        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let duration = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(duration)
            guard !tracks.isEmpty, seconds.isFinite, seconds > 0.5 else {
                alert = "This video is too short or has no picture."
                return
            }
            undoStack = []
            undoCount = 0
            thumbnails = [:]
            musicDuration = 0
            tool = .cut
            currentTime = 0
            project = EditProject(sourceURL: url, sourceName: name, duration: seconds)
        } catch {
            alert = "This video could not be read."
        }
    }

    func closeProject() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        project = nil
        undoStack = []
        undoCount = 0
    }

    // MARK: Preview

    func scheduleRebuild() {
        rebuildTask?.cancel()
        guard let p = project else { return }
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            await self?.rebuild(p)
        }
    }

    private func rebuild(_ p: EditProject) async {
        do {
            let options = CompositionBuilder.PreviewOptions(outfitQuality: .fast, showMask: outfitShowMask, compare: outfitCompare)
            let built = try await CompositionBuilder.build(p, preview: options)
            if Task.isCancelled { return }
            renderSize = built.renderSize
            let item = AVPlayerItem(asset: built.composition)
            item.videoComposition = built.videoComposition
            item.audioMix = built.audioMix
            item.audioTimePitchAlgorithm = ExportPlan.pitchAlgorithm
            let wasPlaying = player.rate > 0
            let resume = min(currentTime, max(0, built.duration - 0.05))
            player.replaceCurrentItem(with: item)
            await player.seek(to: CMTime(seconds: resume, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if wasPlaying { player.play() }
            await loadThumbnails(p)
        } catch {
            alert = error.localizedDescription
        }
    }

    private func loadThumbnails(_ p: EditProject) async {
        for seg in p.segments where thumbnails[seg.id] == nil {
            if let img = await Thumbnails.image(p.sourceURL, at: seg.start + min(0.3, seg.duration / 2)) {
                thumbnails[seg.id] = img
            }
        }
    }

    // MARK: Outfit Color

    func startOutfitPick() {
        guard (project?.outfit.items.count ?? 0) < OutfitSettings.maxItems else {
            outfitStatus = "You can change up to \(OutfitSettings.maxItems) items. Remove one to pick another."
            return
        }
        player.pause()
        outfitPicking = true
        outfitStatus = "Tap the clothing in the preview."
    }

    /// `point` is normalized in the preview frame (0...1, top-left origin).
    func pickOutfit(at point: CGPoint) {
        guard let p = project, outfitPicking, !outfitBusy else { return }
        outfitPicking = false
        outfitBusy = true
        outfitStatus = "Finding the clothing..."
        let time = currentTime
        Task {
            defer { outfitBusy = false }
            do {
                let item = try await OutfitSeeder.seed(project: p, outputTime: time, renderPoint: point)
                edit { $0.outfit.items.append(item) }
                outfitStatus = "Found it. Pick a new color below. Turn on Show Selection to check what will change."
            } catch {
                outfitStatus = error.localizedDescription
            }
        }
    }

    func outfitItem<T>(_ id: UUID, _ kp: WritableKeyPath<OutfitItem, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { self.project?.outfit.items.first(where: { $0.id == id })?[keyPath: kp] ?? fallback },
                set: { v in
                    guard let i = self.project?.outfit.items.firstIndex(where: { $0.id == id }) else { return }
                    self.project?.outfit.items[i][keyPath: kp] = v
                })
    }

    func setOutfitColor(_ id: UUID, color: RGBColor, name: String) {
        guard let i = project?.outfit.items.firstIndex(where: { $0.id == id }) else { return }
        project?.outfit.items[i].target = color
        project?.outfit.items[i].targetName = name
    }

    func removeOutfitItem(_ id: UUID) {
        edit { $0.outfit.items.removeAll { $0.id == id } }
        if project?.outfit.items.isEmpty == true {
            outfitShowMask = false
            outfitCompare = false
        }
    }

    // MARK: Captions

    func generateCaptions() {
        guard let p = project, !transcribing else { return }
        transcribing = true
        captionStatus = "Listening on device..."
        Task {
            defer { transcribing = false }
            do {
                let words = try await SpeechCaptioner.transcribe(p.sourceURL)
                let lines = CaptionBuilder.lines(from: words)
                if lines.isEmpty {
                    captionStatus = "No speech was found in this video."
                    return
                }
                edit {
                    $0.captions.lines = lines
                    $0.captions.enabled = true
                }
                captionStatus = "\(lines.count) caption lines added. Tap a line to fix any word."
            } catch {
                captionStatus = error.localizedDescription
            }
        }
    }

    func addCaptionAtPlayhead() {
        guard let p = project else { return }
        let src = p.sourceTime(outputTime: currentTime) ?? 0
        let line = CaptionLine(text: "New caption", start: src, end: min(p.sourceDuration, src + 2))
        edit {
            $0.captions.lines.append(line)
            $0.captions.lines.sort { $0.start < $1.start }
            $0.captions.enabled = true
        }
    }

    // MARK: Text overlays

    func addOverlay() {
        guard let p = project else { return }
        let start = min(currentTime, max(0, p.outputDuration - 0.5))
        let o = TextOverlay(text: "Your text", style: .classic, x: 0.5, y: 0.45, start: start, end: min(p.outputDuration, start + 3))
        edit { $0.overlays.append(o) }
    }

    // MARK: Sound

    func importMusic(_ url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let copy = try Storage.importCopy(of: url)
            let asset = AVURLAsset(url: copy)
            let isProtected = try await asset.load(.hasProtectedContent)
            if isProtected {
                alert = "This track is copy-protected (for example from Apple Music) and cannot be used. Pick a sound file you own or that is free to use."
                return
            }
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                alert = "That file has no sound."
                return
            }
            let range = try await track.load(.timeRange)
            musicDuration = CMTimeGetSeconds(range.duration)
            edit {
                $0.audio.musicURL = copy
                $0.audio.musicName = url.deletingPathExtension().lastPathComponent
                $0.audio.musicStart = 0
            }
        } catch {
            alert = "That sound file could not be opened."
        }
    }

    func removeMusic() {
        edit {
            $0.audio.musicURL = nil
            $0.audio.musicName = nil
        }
        musicDuration = 0
    }

    func startVoiceover() {
        Task {
            guard await VoiceRecorder.requestAccess() else {
                alert = "Microphone access is off for ReCut. Turn it on in Settings > ReCut."
                return
            }
            do {
                player.pause()
                player.isMuted = true
                await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                try recorder.start()
                recording = true
                player.play()
            } catch {
                player.isMuted = false
                alert = error.localizedDescription
            }
        }
    }

    func stopVoiceover() {
        guard recording else { return }
        recording = false
        player.pause()
        player.isMuted = false
        if let url = recorder.stop() {
            edit { $0.audio.voiceoverURL = url }
        }
    }

    func removeVoiceover() {
        edit { $0.audio.voiceoverURL = nil }
    }

    // MARK: Export

    func export() {
        guard let p = project else { return }
        if case .exporting = exportState { return }
        player.pause()
        exportState = .exporting(0)
        showExport = true
        UIApplication.shared.isIdleTimerDisabled = true
        let bg = UIApplication.shared.beginBackgroundTask(withName: "ReCut export", expirationHandler: nil)
        Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
            }
            do {
                let built = try await CompositionBuilder.build(p)
                let url = Storage.exportsDir.appendingPathComponent(ExportPlan.fileName(sourceName: p.sourceName, date: Date()))
                try? FileManager.default.removeItem(at: url)
                guard let session = ExportPlan.makeSession(for: built, to: url) else { throw ExportError.cannotCreateSession }
                try await ExportPlan.run(session) { [weak self] value in
                    Task { @MainActor in
                        guard let self, case .exporting = self.exportState else { return }
                        self.exportState = .exporting(value)
                    }
                }
                var saved = true
                var note: String? = nil
                do {
                    try await PhotosSaver.saveVideo(url)
                } catch {
                    saved = false
                    note = error.localizedDescription
                }
                exportState = .done(ExportReport(fileURL: url, bytes: Storage.fileSize(url), duration: built.duration,
                                                 size: built.renderSize, savedToPhotos: saved, photosNote: note,
                                                 changes: ExportPlan.changeSummary(p)))
            } catch {
                exportState = .failed(error.localizedDescription)
            }
        }
    }
}
