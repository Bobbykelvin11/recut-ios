import SwiftUI
import AVKit

struct EditorView: View {
    @EnvironmentObject var model: EditorModel
    @State private var confirmNew = false
    @State private var showQuick = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PreviewArea()
                AIButtonRow()
                ControlBar(showQuick: $showQuick)
                ToolTabs()
                Divider()
                ScrollView {
                    ToolPanel()
                        .padding()
                }
            }
            .navigationTitle("ReCut")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("New") { confirmNew = true }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { model.showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    Button { model.export() } label: {
                        Text("Export").bold()
                    }
                }
            }
            .confirmationDialog("Start over with another video? This edit will be closed.", isPresented: $confirmNew, titleVisibility: .visible) {
                Button("Close This Edit", role: .destructive) { model.closeProject() }
            }
            .sheet(isPresented: $showQuick) { QuickReEditSheet() }
            .sheet(isPresented: $model.showExport) { ExportSheet() }
            .sheet(isPresented: $model.showAI) { AISheet() }
            .sheet(isPresented: $model.showSettings) { SettingsView() }
        }
    }
}

struct PreviewArea: View {
    @EnvironmentObject var model: EditorModel

    var aspect: CGFloat {
        guard let p = model.project else { return 9.0 / 16.0 }
        if let r = model.renderSize, r.height > 0 { return r.width / r.height }
        let s = p.format.renderSize(source: CGSize(width: 1080, height: 1920))
        return s.width / max(1, s.height)
    }

    var body: some View {
        VideoPlayer(player: model.player)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if model.outfitPicking {
                    GeometryReader { geo in
                        Color.black.opacity(0.18)
                            .contentShape(Rectangle())
                            .onTapGesture(coordinateSpace: .local) { loc in
                                let w = max(1, geo.size.width)
                                let h = max(1, geo.size.height)
                                model.pickOutfit(at: CGPoint(x: loc.x / w, y: loc.y / h))
                            }
                            .overlay {
                                Label("Tap your clothing", systemImage: "hand.tap")
                                    .font(.callout.bold())
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .allowsHitTesting(false)
                            }
                    }
                }
                if model.outfitBusy {
                    ProgressView().controlSize(.large).tint(.white)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 330)
            .background(Color.black)
            .overlay(alignment: .topLeading) {
                if model.recording {
                    Label("Recording voiceover", systemImage: "record.circle")
                        .font(.caption.bold())
                        .padding(8)
                        .background(Color.red, in: Capsule())
                        .padding(8)
                }
            }
    }
}

struct ControlBar: View {
    @EnvironmentObject var model: EditorModel
    @Binding var showQuick: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("\(TimeFormat.short(model.currentTime)) / \(TimeFormat.short(model.project?.outputDuration ?? 0))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button { model.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo)
            Spacer()
            Button { showQuick = true } label: {
                Label("Quick Re-edit", systemImage: "wand.and.stars")
                    .font(.subheadline.bold())
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }
}

struct ToolTabs: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Tool.allCases) { t in
                    Button { model.tool = t } label: {
                        VStack(spacing: 4) {
                            Image(systemName: t.symbol).font(.system(size: 18))
                            Text(t.label).font(.caption2)
                        }
                        .frame(width: 64, height: 50)
                        .foregroundStyle(model.tool == t ? Color.accentColor : Color.primary)
                        .background(model.tool == t ? Color.accentColor.opacity(0.15) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
    }
}

struct ToolPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        switch model.tool {
        case .cut: CutPanel()
        case .opening: OpeningPanel()
        case .hook: HookPanel()
        case .sound: SoundPanel()
        case .captions: CaptionsPanel()
        case .text: TextPanel()
        case .reframe: ReframePanel()
        case .look: LookPanel()
        case .outfit: OutfitPanel()
        }
    }
}

struct QuickReEditSheet: View {
    @EnvironmentObject var model: EditorModel
    @Environment(\.dismiss) var dismiss
    @State private var hook = "Wait for it..."
    @State private var autoCaptions = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Hook text", text: $hook)
                    HookSuggestions(text: $hook)
                } header: {
                    Text("Opening hook")
                } footer: {
                    Text("Shown big at the start for about 2.5 seconds. You can change it later.")
                }
                Section {
                    Toggle("Auto captions (on device)", isOn: $autoCaptions)
                } footer: {
                    Text("Quick Re-edit moves a strong middle moment to the start, adds your hook, turns on captions, adds the Vivid look and a slight zoom. Then tweak anything you like.")
                }
            }
            .navigationTitle("Quick Re-edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        model.quickReEdit(hookText: hook, autoCaptions: autoCaptions)
                        dismiss()
                    }
                    .bold()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct HookSuggestions: View {
    @Binding var text: String
    static let ideas = ["Wait for it...", "You need to see this", "Watch till the end", "Nobody expected this", "Here's how it went", "Part 2"]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(Self.ideas, id: \.self) { idea in
                    Button(idea) { text = idea }
                        .buttonStyle(.bordered)
                        .font(.caption)
                }
            }
        }
    }
}

struct AIButtonRow: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        Button { model.runAIReEdit() } label: {
            HStack(spacing: 8) {
                if model.aiRunning {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "sparkles")
                }
                Text(model.aiRunning ? "AI is editing..." : "AI Re-edit")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                LinearGradient(colors: [Color(red: 1, green: 0.32, blue: 0.43), Color(red: 0.47, green: 0.16, blue: 0.86)],
                               startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 14)
            )
        }
        .buttonStyle(.plain)
        .disabled(model.aiRunning || model.recording)
        .padding(.horizontal)
        .padding(.top, 8)
    }
}
