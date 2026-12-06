import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject var model: EditorModel
    @Environment(\.dismiss) var dismiss
    @State private var share: ShareItem?

    var body: some View {
        NavigationStack {
            content
                .padding()
                .navigationTitle("Export")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if case .exporting = model.exportState {
                            EmptyView()
                        } else {
                            Button("Done") {
                                model.exportState = .idle
                                dismiss()
                            }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(isExporting)
        .sheet(item: $share) { item in ShareSheet(items: [item.url]) }
    }

    var isExporting: Bool {
        if case .exporting = model.exportState { return true }
        return false
    }

    @ViewBuilder var content: some View {
        switch model.exportState {
        case .idle:
            Text("Ready.")
        case .exporting(let p):
            VStack(spacing: 16) {
                Spacer()
                ProgressView(value: p)
                Text("Exporting \(Int((p * 100).rounded()))%")
                    .font(.headline.monospacedDigit())
                Text("Keep ReCut open until it finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                Text(message).multilineTextAlignment(.center)
                Button("Try Again") { model.export() }.buttonStyle(.borderedProminent)
            }
        case .done(let report):
            SavedReport(report: report, share: $share)
        }
    }
}

struct SavedReport: View {
    let report: ExportReport
    @Binding var share: ShareItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("Saved", systemImage: "checkmark.circle.fill")
                    .font(.title2.bold())
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 6) {
                    row("Photos", report.savedToPhotos ? "Saved to your library" : (report.photosNote ?? "Not saved"))
                    row("Files", "On My iPhone > ReCut > \(report.fileURL.lastPathComponent)")
                    row("Length", TimeFormat.short(report.duration))
                    row("Size", "\(Int(report.size.width)) x \(Int(report.size.height)), \(ByteCountFormatter.string(fromByteCount: Int64(report.bytes), countStyle: .file))")
                    row("Metadata", "None copied from the original")
                }
                Divider()
                Text("What changed").font(.headline)
                ForEach(report.changes, id: \.self) { c in
                    Label(c, systemImage: "sparkles").font(.subheadline)
                }
                Button { share = ShareItem(url: report.fileURL) } label: {
                    Label("Share Video", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 8)
            }
        }
    }

    func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).font(.subheadline.bold()).frame(width: 80, alignment: .leading)
            Text(value).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}
