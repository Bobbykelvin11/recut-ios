import SwiftUI
import AVFoundation
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Apple on-device model (iOS 26+)

#if canImport(FoundationModels)
@available(iOS 26.0, *)
struct AppleWriter: WritingEngine {
    let name = "Apple Intelligence (on device)"

    static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    func write(_ input: WritingInput) async throws -> EngineOutput {
        guard Self.isAvailable else {
            throw EngineError.unavailable("Apple Intelligence is not available or not turned on")
        }
        let session = LanguageModelSession()
        let prompt = PromptBuilder.system + "\n\n" + PromptBuilder.user(input)
        let response = try await session.respond(to: prompt)
        guard let writing = AIResponseParser.parse(response.content, input: input) else { throw EngineError.badResponse }
        return EngineOutput(writing: writing, engine: name)
    }
}
#endif

enum AppleAI {
    static var engine: (any WritingEngine)? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) { return AppleWriter() }
        #endif
        return nil
    }

    static var statusText: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return AppleWriter.isAvailable ? "Available on this iPhone" : "Not available (turn on Apple Intelligence on a supported iPhone)"
        }
        #endif
        return "Needs iOS 26 with Apple Intelligence"
    }
}

// MARK: - Keychain (Groq key)

enum KeychainStore {
    static let service = "com.bobbymedia.recut"
    static let account = "groq-api-key"

    static func base() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        delete()
        var q = base()
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> String? {
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete(base() as CFDictionary)
    }
}

// MARK: - Settings

struct AISettings: Codable, Equatable {
    var deadAir = DeadAirSettings()
    var useApple = true
    var useGroq = true

    static let key = "aiSettings.v1"

    static func load() -> AISettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(AISettings.self, from: data) else { return AISettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: - Steps

enum AIStep: Int, CaseIterable, Identifiable {
    case captions, deadAir, opening, hook, look, script

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .captions: return "Transcribe on device"
        case .deadAir: return "Remove dead air"
        case .opening: return "Find the best opening"
        case .hook: return "Write the hook"
        case .look: return "Choose look and reframe"
        case .script: return "Write voiceover script"
        }
    }
}

enum AIStepStatus: Equatable {
    case pending, running, done, skipped
}

struct AIStepState: Identifiable, Equatable {
    var step: AIStep
    var status: AIStepStatus = .pending
    var detail: String = ""
    var id: Int { step.rawValue }
}

// MARK: - The one-tap AI Re-edit

extension EditorModel {
    func setStep(_ step: AIStep, _ status: AIStepStatus, _ detail: String = "") {
        guard let i = aiSteps.firstIndex(where: { $0.step == step }) else { return }
        aiSteps[i].status = status
        if !detail.isEmpty { aiSteps[i].detail = detail }
    }

    func runAIReEdit() {
        guard let start = project, !aiRunning else { return }
        player.pause()
        aiRunning = true
        aiSummary = []
        aiEngineUsed = nil
        aiSteps = AIStep.allCases.map { AIStepState(step: $0) }
        showAI = true
        let settings = aiSettings
        Task {
            var p = start
            var summary: [String] = []

            // 1. Captions
            setStep(.captions, .running, "Listening on device...")
            var words: [CaptionBuilder.Word] = []
            do {
                words = try await SpeechCaptioner.transcribe(p.sourceURL)
                let lines = CaptionBuilder.lines(from: words)
                if lines.isEmpty {
                    setStep(.captions, .skipped, "No speech found")
                } else {
                    p.captions.lines = lines
                    p.captions.enabled = true
                    setStep(.captions, .done, "\(lines.count) caption lines")
                    summary.append("Captions on: \(lines.count) lines from on-device speech recognition")
                }
            } catch {
                setStep(.captions, .skipped, error.localizedDescription)
            }
            var transcript = words.map { $0.text }.joined(separator: " ")
            if transcript.isEmpty { transcript = p.captions.lines.map { $0.text }.joined(separator: " ") }

            // 2. Dead air
            setStep(.deadAir, .running, "Measuring sound levels...")
            let window = 0.05
            let levels = (try? await AudioAnalyzer.levels(url: p.sourceURL, window: window)) ?? []
            if levels.isEmpty {
                setStep(.deadAir, .skipped, "This video has no sound")
            } else {
                let cuts = DeadAirDetector.cutRanges(levels: levels, window: window, settings: settings.deadAir)
                let removed = p.removeSourceRanges(cuts)
                if removed > 0.05 {
                    let text = "Removed \(cuts.count) pause\(cuts.count == 1 ? "" : "s") (\(String(format: "%.1f", removed)) s)"
                    setStep(.deadAir, .done, text)
                    summary.append("Dead air: " + text.lowercased())
                } else {
                    setStep(.deadAir, .done, "No long pauses found")
                }
            }

            // 3. Best opening
            setStep(.opening, .running, "Scoring sound, speech, motion and faces...")
            let step = 0.5
            let points = p.samplePoints(step: step, maxCount: 120)
            let frames = await FrameAnalyzer.analyze(url: p.sourceURL, points: points)
            let moments = AIPlanner.moments(frames: frames, levelsDB: levels, levelWindow: window, words: words)
            let actualStep = points.count > 1 ? points[1].output - points[0].output : step
            if let best = MomentScorer.bestWindow(moments, step: actualStep), best.start >= 0.5 {
                let range = "\(TimeFormat.short(best.start))-\(TimeFormat.short(best.end))"
                if p.moveOutputRangeToFront(start: best.start, end: best.end) {
                    setStep(.opening, .done, "Opens with \(range)")
                    summary.append("New opening: the strongest moment (\(range)) moved to the start")
                } else {
                    setStep(.opening, .done, "Kept the opening")
                }
            } else {
                setStep(.opening, .done, moments.isEmpty ? "Could not read frames; kept the opening" : "The start is already the strongest moment")
            }

            // 4. Hook (and the script, written in the same request)
            setStep(.hook, .running, "Writing...")
            var engines: [any WritingEngine] = []
            var notes: [String] = []
            if settings.useApple {
                if let apple = AppleAI.engine { engines.append(apple) } else { notes.append("Apple on-device model: \(AppleAI.statusText)") }
            }
            let key = settings.useGroq ? KeychainStore.load() : nil
            engines += EngineChain.standard(apple: nil, groqKey: key)
            let input = WritingInput(transcript: transcript, duration: p.outputDuration, title: p.sourceName)
            let result = await EngineChain.run(engines, input: input)
            notes += result.notes
            aiEngineUsed = result.engine
            p.hook.enabled = true
            p.hook.text = result.writing.hook
            setStep(.hook, .done, "\"\(result.writing.hook)\"")
            summary.append("Hook: \"\(result.writing.hook)\" (3 alternatives ready to swap)")

            // 5. Look and reframe
            setStep(.look, .running, "Checking brightness, color and faces...")
            if frames.isEmpty {
                setStep(.look, .skipped, "Could not read frames")
            } else {
                let brightness = frames.map { $0.brightness }.reduce(0, +) / Double(frames.count)
                let saturation = frames.map { $0.saturation }.reduce(0, +) / Double(frames.count)
                let advice = LookAdvisor.look(brightness: brightness, saturation: saturation)
                p.look = advice.look
                let oriented = await Self.orientedSize(p.sourceURL)
                let render = p.format.renderSize(source: oriented)
                let frame = LookAdvisor.reframe(face: LookAdvisor.typicalFace(frames), oriented: oriented, render: render)
                p.reframe = frame.reframe
                let lookText = "\(advice.look.filter.label) \(Int((advice.look.intensity * 100).rounded()))% (\(advice.reason)); \(frame.reason)"
                setStep(.look, .done, lookText)
                summary.append("Look: " + lookText)
            }

            for item in p.outfit.items {
                summary.append("Outfit color kept: \(item.name) → \(item.targetName)")
            }

            // 6. Voiceover script
            let script = result.writing.script
            let wordCount = script.split(whereSeparator: { $0.isWhitespace }).count
            setStep(.script, .done, "\(wordCount) words for \(Int(p.outputDuration.rounded())) s")
            summary.append("Voiceover script: \(wordCount) words, shown in Sound > Voiceover as a teleprompter")
            if result.writing.replaceOriginalSound {
                summary.append("Suggestion: replace the original sound with your voiceover or new music")
            }
            summary.insert("Engine: \(result.engine)", at: 0)

            p.ai = AIResult(engine: result.engine, hookAlternatives: result.writing.alternatives, script: script,
                            suggestReplaceSound: result.writing.replaceOriginalSound, summary: summary)
            aiNotes = notes
            aiSummary = summary
            edit { $0 = p }          // one step: Undo puts everything back
            aiRunning = false
            seek(0)
        }
    }

    static func orientedSize(_ url: URL) async -> CGSize {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform) else {
            return CGSize(width: 1080, height: 1920)
        }
        return ReframeMath.orientedSize(natural: loaded.0, preferred: loaded.1)
    }

    /// Swaps the hook for one of the AI alternatives (the old hook goes back into the list).
    func useHook(_ text: String) {
        edit { p in
            let old = p.hook.text
            p.hook.text = text
            p.hook.enabled = true
            if var ai = p.ai, let i = ai.hookAlternatives.firstIndex(of: text) {
                ai.hookAlternatives[i] = old
                p.ai = ai
            }
        }
    }
}
