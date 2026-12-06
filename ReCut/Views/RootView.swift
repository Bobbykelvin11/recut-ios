import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        Group {
            if model.project != nil {
                EditorView()
            } else {
                ImportView()
            }
        }
        .alert("ReCut", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }
}

struct ImportView: View {
    @EnvironmentObject var model: EditorModel
    @State private var showPhotos = false
    @State private var showFiles = false

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "film.stack")
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text("ReCut")
                .font(.system(size: 40, weight: .heavy, design: .rounded))
            Text("Turn your own video into a fresh, re-edited version in about a minute: a new opening, a hook, new sound, captions and a new look.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Spacer()
            if model.importing {
                ProgressView("Loading video...")
                    .padding()
            } else {
                VStack(spacing: 12) {
                    Button { showPhotos = true } label: {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { showFiles = true } label: {
                        Label("Choose from Files", systemImage: "folder")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 24)
            }
            Text("Everything happens on your iPhone. Nothing is uploaded.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.bottom, 20)
        }
        .sheet(isPresented: $showPhotos) {
            VideoPicker { model.importPicked($0) }
                .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.movie]) { result in
            if case .success(let url) = result {
                Task { await model.importFile(url) }
            }
        }
    }
}
