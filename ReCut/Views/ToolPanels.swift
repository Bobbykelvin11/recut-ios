import SwiftUI
import UniformTypeIdentifiers

struct PanelTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LabeledSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0.01

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(valueText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}

struct StylePicker: View {
    @Binding var style: TextStyle

    var body: some View {
        Picker("Style", selection: $style) {
            ForEach(TextStyle.allCases) { s in Text(s.label).tag(s) }
        }
        .pickerStyle(.segmented)
    }
}

func volumeBinding(_ b: Binding<Float>) -> Binding<Double> {
    Binding(get: { Double(b.wrappedValue) }, set: { b.wrappedValue = Float($0) })
}

// MARK: - Cut

struct CutPanel: View {
    @EnvironmentObject var model: EditorModel
    @State private var trimStart = 0.0
    @State private var trimEnd = 0.0

    var body: some View {
        let duration = model.project?.outputDuration ?? 0
        VStack(alignment: .leading, spacing: 16) {
            PanelTitle(title: "Speed", detail: "Slow down or speed up the whole video.")
            LabeledSlider(title: "Speed", valueText: "\(ExportPlan.num(model.project?.speed ?? 1))x",
                          value: model.bind(\.speed, 1.0), range: EditProject.speedRange, step: 0.05)
            HStack {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { s in
                    Button("\(ExportPlan.num(s))x") { model.project?.setSpeed(s) }
                        .buttonStyle(.bordered)
                        .font(.caption)
                }
            }

            Divider()
            PanelTitle(title: "Trim", detail: "Keep only the part between Start and End.")
            LabeledSlider(title: "Start", valueText: TimeFormat.short(trimStart), value: $trimStart, range: 0...max(0.1, duration))
            LabeledSlider(title: "End", valueText: TimeFormat.short(trimEnd), value: $trimEnd, range: 0...max(0.1, duration))
            Button("Apply Trim") {
                let a = min(trimStart, trimEnd)
                let b = max(trimStart, trimEnd)
                guard let p = model.project else { return }
                var copy = p
                if copy.trim(outputStart: a, outputEnd: b) {
                    model.edit { $0 = copy }
                    model.seek(0)
                } else {
                    model.alert = "Keep at least 0.2 seconds."
                }
            }
            .buttonStyle(.bordered)

            Divider()
            PanelTitle(title: "Clips", detail: "Split at the playhead, then reorder or delete clips.")
            Button { model.splitAtPlayhead() } label: {
                Label("Split at Playhead", systemImage: "scissors")
            }
            .buttonStyle(.borderedProminent)
            ClipList(showOpeningButton: false)
            Button("Reset All Edits", role: .destructive) { model.resetEdit() }
                .font(.footnote)
        }
        .onAppear { resetTrim(duration) }
        .onChange(of: duration) { resetTrim($0) }
    }

    func resetTrim(_ d: Double) {
        trimStart = 0
        trimEnd = d
    }
}

struct ClipList: View {
    @EnvironmentObject var model: EditorModel
    let showOpeningButton: Bool

    var body: some View {
        let placed = model.project?.placedSegments ?? []
        VStack(spacing: 8) {
            ForEach(Array(placed.enumerated()), id: \.element.segment.id) { index, item in
                ClipRow(index: index, count: placed.count, item: item, showOpeningButton: showOpeningButton)
            }
        }
    }
}

struct ClipRow: View {
    @EnvironmentObject var model: EditorModel
    let index: Int
    let count: Int
    let item: PlacedSegment
    let showOpeningButton: Bool

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let img = model.thumbnails[item.segment.id] {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Color.gray.opacity(0.3)
                }
            }
            .frame(width: 44, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(index == 0 ? "Clip \(index + 1) (opens the video)" : "Clip \(index + 1)")
                    .font(.subheadline.bold())
                Text("Original \(TimeFormat.short(item.segment.start)) - \(TimeFormat.short(item.segment.end))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if showOpeningButton {
                if index > 0 {
                    Button("Open with This") {
                        model.edit { $0.makeOpening(id: item.segment.id) }
                        model.seek(0)
                    }
                    .buttonStyle(.borderedProminent)
                    .font(.caption)
                }
            } else {
                Button { model.edit { $0.moveSegment(from: index, to: index - 1) } } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0)
                Button { model.edit { $0.moveSegment(from: index, to: index + 1) } } label: { Image(systemName: "arrow.down") }
                    .disabled(index == count - 1)
                Button(role: .destructive) { model.edit { $0.deleteSegment(id: item.segment.id) } } label: { Image(systemName: "trash") }
                    .disabled(count == 1)
            }
        }
        .buttonStyle(.borderless)
        .contentShape(Rectangle())
        .onTapGesture { model.seek(item.outputStart) }
        .padding(8)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Opening

struct OpeningPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "New opening", detail: "Choose the moment your video starts with. Play to the moment, then tap the button.")
            Button { model.openFromPlayhead() } label: {
                Label("Open from Playhead", systemImage: "arrow.up.to.line")
            }
            .buttonStyle(.borderedProminent)
            Text("Or pick a clip to move to the start:")
                .font(.caption)
                .foregroundStyle(.secondary)
            ClipList(showOpeningButton: true)
        }
    }
}

// MARK: - Hook

struct HookPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Hook text", detail: "Big animated text over the first seconds.")
            Toggle("Show hook", isOn: model.bind(\.hook.enabled, false))
            TextField("Hook text", text: model.bind(\.hook.text, ""))
                .textFieldStyle(.roundedBorder)
            HookSuggestions(text: model.bind(\.hook.text, ""))
            HookIdeas()
            StylePicker(style: model.bind(\.hook.style, .bold))
            LabeledSlider(title: "Length", valueText: String(format: "%.1f s", model.project?.hook.duration ?? 2.5),
                          value: model.bind(\.hook.duration, 2.5), range: 1.0...4.0, step: 0.1)
            LabeledSlider(title: "Position", valueText: "\(Int(((model.project?.hook.positionY ?? 0.25) * 100).rounded()))% from top",
                          value: model.bind(\.hook.positionY, 0.25), range: 0.1...0.6)
        }
    }
}

// MARK: - Sound

struct SoundPanel: View {
    @EnvironmentObject var model: EditorModel
    @State private var showMusic = false

    var body: some View {
        let audio = model.project?.audio ?? AudioSettings()
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Original sound", detail: "Keep it lower under new sound, or turn it off.")
            Toggle("Keep original sound", isOn: model.bind(\.audio.keepOriginal, true))
            if audio.keepOriginal {
                LabeledSlider(title: "Original volume", valueText: "\(Int((audio.originalVolume * 100).rounded()))%",
                              value: volumeBinding(model.bind(\.audio.originalVolume, 1)), range: 0...1)
            }

            Divider()
            PanelTitle(title: "New sound", detail: "Use a sound file from Files, or the sound of another video.")
            if let name = audio.musicName {
                HStack {
                    Label(name, systemImage: "music.note").lineLimit(1)
                    Spacer()
                    Button("Remove", role: .destructive) { model.removeMusic() }
                }
                LabeledSlider(title: "Sound volume", valueText: "\(Int((audio.musicVolume * 100).rounded()))%",
                              value: volumeBinding(model.bind(\.audio.musicVolume, 0.8)), range: 0...1)
                if model.musicDuration > 1 {
                    LabeledSlider(title: "Start sound at", valueText: TimeFormat.short(audio.musicStart),
                                  value: model.bind(\.audio.musicStart, 0), range: 0...max(0.1, model.musicDuration - 0.5), step: 0.5)
                }
            }
            Button { showMusic = true } label: {
                Label(audio.musicName == nil ? "Add Sound from Files" : "Replace Sound", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            Text("Apple Music songs are copy-protected and cannot be used. Use sounds you own or that are free to use.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()
            PanelTitle(title: "Voiceover", detail: "Talk over your video. The preview plays muted from the start while you record.")
            if let ai = model.project?.ai, !ai.script.isEmpty {
                Teleprompter(script: ai.script, big: model.recording)
                if ai.suggestReplaceSound && audio.keepOriginal {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("AI suggestion: replace the original sound with your voiceover or new music.")
                            .font(.caption)
                        Button("Turn Off Original Sound") { model.project?.audio.keepOriginal = false }
                            .buttonStyle(.bordered)
                            .font(.caption)
                    }
                }
            }
            if model.recording {
                Button(role: .destructive) { model.stopVoiceover() } label: {
                    Label("Stop Recording", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            } else {
                Button { model.startVoiceover() } label: {
                    Label(audio.voiceoverURL == nil ? "Record Voiceover" : "Record Again", systemImage: "mic.fill")
                }
                .buttonStyle(.borderedProminent)
            }
            if audio.voiceoverURL != nil {
                LabeledSlider(title: "Voiceover volume", valueText: "\(Int((audio.voiceoverVolume * 100).rounded()))%",
                              value: volumeBinding(model.bind(\.audio.voiceoverVolume, 1)), range: 0...1)
                Button("Delete Voiceover", role: .destructive) { model.removeVoiceover() }
                    .font(.footnote)
            }
        }
        .fileImporter(isPresented: $showMusic, allowedContentTypes: [.audio, .movie]) { result in
            if case .success(let url) = result {
                Task { await model.importMusic(url) }
            }
        }
    }
}

// MARK: - Captions

struct CaptionsPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        let lines = model.project?.captions.lines ?? []
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Captions", detail: "Made on your iPhone with Apple speech recognition. Edit any line.")
            Button { model.generateCaptions() } label: {
                if model.transcribing {
                    HStack { ProgressView(); Text("Making captions...") }
                } else {
                    Label(lines.isEmpty ? "Auto Caption" : "Redo Auto Captions", systemImage: "waveform")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.transcribing)
            if let status = model.captionStatus {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Show captions", isOn: model.bind(\.captions.enabled, false))
            StylePicker(style: model.bind(\.captions.style, .pill))
            LabeledSlider(title: "Position", valueText: "\(Int(((model.project?.captions.positionY ?? 0.7) * 100).rounded()))% from top",
                          value: model.bind(\.captions.positionY, 0.7), range: 0.15...0.85)
            ForEach(lines) { line in
                HStack {
                    Button(TimeFormat.short(line.start)) {
                        if let r = model.project?.outputRanges(sourceStart: line.start, sourceEnd: line.end).first {
                            model.seek(r.0)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .buttonStyle(.borderless)
                    TextField("Caption", text: model.captionText(line.id))
                        .textFieldStyle(.roundedBorder)
                    Button(role: .destructive) {
                        model.edit { $0.captions.lines.removeAll { $0.id == line.id } }
                    } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                }
            }
            Button { model.addCaptionAtPlayhead() } label: {
                Label("Add Line at Playhead", systemImage: "plus")
            }
            .buttonStyle(.bordered)
        }
    }
}

// MARK: - Text

struct TextPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        let overlays = model.project?.overlays ?? []
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Text", detail: "Add text anywhere, for as long as you like.")
            Button { model.addOverlay() } label: {
                Label("Add Text at Playhead", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            ForEach(overlays) { o in
                OverlayEditor(id: o.id)
            }
        }
    }
}

struct OverlayEditor: View {
    @EnvironmentObject var model: EditorModel
    let id: UUID

    var body: some View {
        let total = max(0.2, model.project?.outputDuration ?? 1)
        let o = model.project?.overlays.first(where: { $0.id == id })
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Text", text: model.overlay(id, \.text, ""))
                    .textFieldStyle(.roundedBorder)
                Button(role: .destructive) {
                    model.edit { $0.overlays.removeAll { $0.id == id } }
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
            }
            StylePicker(style: model.overlay(id, \.style, .classic))
            LabeledSlider(title: "Left - Right", valueText: "", value: model.overlay(id, \.x, 0.5), range: 0...1)
            LabeledSlider(title: "Top - Bottom", valueText: "", value: model.overlay(id, \.y, 0.5), range: 0...1)
            LabeledSlider(title: "Size", valueText: "\(Int(((o?.size ?? 1) * 100).rounded()))%", value: model.overlay(id, \.size, 1), range: 0.5...2)
            LabeledSlider(title: "Shows from", valueText: TimeFormat.short(o?.start ?? 0), value: model.overlay(id, \.start, 0), range: 0...total, step: 0.1)
            LabeledSlider(title: "Until", valueText: TimeFormat.short(o?.end ?? 0), value: model.overlay(id, \.end, 1), range: 0...total, step: 0.1)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Reframe

struct ReframePanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        let r = model.project?.reframe ?? Reframe()
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Format", detail: "9:16 (1080 x 1920) fits TikTok full screen.")
            Picker("Format", selection: model.bind(\.format, .vertical)) {
                ForEach(OutputFormat.allCases) { f in Text(f.label).tag(f) }
            }
            .pickerStyle(.segmented)
            Divider()
            PanelTitle(title: "Reframe", detail: "Zoom in and move the frame. Mirror flips left and right.")
            LabeledSlider(title: "Zoom", valueText: "\(ExportPlan.num(r.zoom))x", value: model.bind(\.reframe.zoom, 1), range: Reframe.zoomRange)
            LabeledSlider(title: "Move left / right", valueText: "", value: model.bind(\.reframe.panX, 0), range: -1...1)
            LabeledSlider(title: "Move up / down", valueText: "", value: model.bind(\.reframe.panY, 0), range: -1...1)
            Toggle("Mirror", isOn: model.bind(\.reframe.mirror, false))
            Button("Reset Reframe") { model.project?.reframe = Reframe() }
                .buttonStyle(.bordered)
        }
    }
}

// MARK: - Look

struct LookPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        let look = model.project?.look ?? Look()
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Look", detail: "A color grade for the whole video.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
                ForEach(LookFilter.allCases) { f in
                    Button { model.project?.look.filter = f } label: {
                        Text(f.label)
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(look.filter == f ? Color.accentColor : Color.secondary.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(look.filter == f ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            if look.filter != .none {
                LabeledSlider(title: "Intensity", valueText: "\(Int((look.intensity * 100).rounded()))%",
                              value: model.bind(\.look.intensity, 0.8), range: 0...1)
            }
        }
    }
}

/// The AI voiceover script, shown large while recording.
struct Teleprompter: View {
    let script: String
    let big: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Script (read this while recording)", systemImage: "text.alignleft")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ScrollView {
                Text(script)
                    .font(big ? .title2.weight(.semibold) : .body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: big ? 220 : 120)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}
