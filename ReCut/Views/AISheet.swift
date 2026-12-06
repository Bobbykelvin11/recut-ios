import SwiftUI

struct AISheet: View {
    @EnvironmentObject var model: EditorModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.aiSteps) { s in
                            StepRow(state: s)
                        }
                    }
                    if let engine = model.aiEngineUsed {
                        Label("Writing engine: \(engine)", systemImage: "cpu")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if !model.aiRunning && !model.aiSummary.isEmpty {
                        SummaryCard()
                        HookIdeas()
                        if !model.aiNotes.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(model.aiNotes, id: \.self) { n in
                                    Text(n).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button {
                            dismiss()
                        } label: {
                            Text("Open in Editor")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.borderedProminent)
                        Button(role: .destructive) {
                            model.undo()
                            dismiss()
                        } label: {
                            Text("Undo AI Re-edit").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .navigationTitle("AI Re-edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if !model.aiRunning { Button("Done") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(model.aiRunning)
    }
}

struct StepRow: View {
    let state: AIStepState

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch state.status {
                case .pending: Image(systemName: "circle").foregroundStyle(.secondary)
                case .running: ProgressView()
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.orange)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.step.label).font(.subheadline.bold())
                if !state.detail.isEmpty {
                    Text(state.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct SummaryCard: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("What the AI changed", systemImage: "sparkles")
                .font(.headline)
            ForEach(model.aiSummary, id: \.self) { line in
                HStack(alignment: .top, spacing: 6) {
                    Text("•")
                    Text(line).font(.subheadline)
                }
            }
            Text("Everything is a normal edit: tweak any tool or tap Undo.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Tap an AI alternative to swap it in as the hook.
struct HookIdeas: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        let ideas = model.project?.ai?.hookAlternatives ?? []
        if !ideas.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Other hook ideas (tap to use)").font(.subheadline.bold())
                ForEach(ideas, id: \.self) { idea in
                    Button { model.useHook(idea) } label: {
                        HStack {
                            Text(idea).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.left.arrow.right")
                        }
                        .padding(10)
                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
