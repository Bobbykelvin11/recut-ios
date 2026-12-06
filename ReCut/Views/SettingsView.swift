import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: EditorModel
    @Environment(\.dismiss) var dismiss
    @State private var keyText = ""
    @State private var hasKey = KeychainStore.load() != nil
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use Apple on-device model", isOn: $model.aiSettings.useApple)
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(AppleAI.statusText).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                    Toggle("Use my Groq key when needed", isOn: $model.aiSettings.useGroq)
                } header: {
                    Text("AI writing engine")
                } footer: {
                    Text("Order: Apple on-device model, then your Groq key, then offline templates. AI Re-edit shows which one it used.")
                }

                Section {
                    if hasKey {
                        Label("Groq key saved in Keychain", systemImage: "key.fill")
                        Button("Remove Key", role: .destructive) {
                            KeychainStore.delete()
                            hasKey = false
                            message = "Key removed."
                        }
                    }
                    SecureField("gsk_...", text: $keyText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(hasKey ? "Replace Key" : "Save Key") {
                        let k = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard GroqWriter.isPlausibleKey(k) else {
                            message = "That does not look like a Groq key. It starts with gsk_."
                            return
                        }
                        if KeychainStore.save(k) {
                            hasKey = true
                            keyText = ""
                            message = "Key saved."
                        } else {
                            message = "Could not save the key."
                        }
                    }
                    if let message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Groq API key (free)")
                } footer: {
                    Text("Get a free key at console.groq.com. It stays in this iPhone's Keychain. When Groq is used, only the transcript text is sent to write the hook and script; video and audio never leave your iPhone.")
                }

                Section {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Silence level")
                            Spacer()
                            Text("\(Int(model.aiSettings.deadAir.thresholdDB)) dB").foregroundStyle(.secondary)
                        }
                        Slider(value: $model.aiSettings.deadAir.thresholdDB, in: -55 ... -25, step: 1)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Cut pauses longer than")
                            Spacer()
                            Text(String(format: "%.1f s", model.aiSettings.deadAir.minPause)).foregroundStyle(.secondary)
                        }
                        Slider(value: $model.aiSettings.deadAir.minPause, in: 0.4 ... 1.5, step: 0.1)
                    }
                } header: {
                    Text("Dead air")
                } footer: {
                    Text("Higher silence level cuts more. A short natural gap of 0.25 s is always kept where a pause is cut.")
                }

                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(Self.version).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Every AI change is a normal, visible or audible edit you can tweak or undo.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    static var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
