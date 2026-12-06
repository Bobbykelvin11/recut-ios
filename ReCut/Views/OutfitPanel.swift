import SwiftUI
import UIKit

extension RGBColor {
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }

    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(min(1, max(0, Double(r))), min(1, max(0, Double(g))), min(1, max(0, Double(b))))
    }
}

/// Outfit Color: tap a piece of clothing in the paused preview and give it a new color.
struct OutfitPanel: View {
    @EnvironmentObject var model: EditorModel

    var body: some View {
        let outfit = model.project?.outfit ?? OutfitSettings()
        VStack(alignment: .leading, spacing: 14) {
            PanelTitle(title: "Outfit Color",
                       detail: "Change the color of your clothes, for example a black shirt to white. Shading and folds are kept.")

            if outfit.items.count < OutfitSettings.maxItems {
                Button {
                    if model.outfitPicking { model.outfitPicking = false } else { model.startOutfitPick() }
                } label: {
                    Label(model.outfitPicking ? "Cancel" : (outfit.items.isEmpty ? "Tap Your Clothing" : "Add Another Item"),
                          systemImage: model.outfitPicking ? "xmark" : "hand.tap")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.outfitBusy)
                Text("Pause on a frame where the clothes are clearly visible, tap the button, then tap the clothes in the preview.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let status = model.outfitStatus {
                Text(status).font(.footnote)
            }

            ForEach(outfit.items) { item in
                OutfitItemCard(item: item)
            }

            if !outfit.items.isEmpty {
                Toggle("Show Selection", isOn: $model.outfitShowMask)
                Toggle("Before / After Split", isOn: $model.outfitCompare)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Export Quality").font(.subheadline)
                    Picker("Export Quality", selection: model.bind(\.outfit.exportQuality, .best)) {
                        ForEach(Array(OutfitQuality.allCases.reversed())) { q in Text(q.label).tag(q) }
                    }
                    .pickerStyle(.segmented)
                    Text("The preview uses a fast version while you edit. Best (slower) gives smoother edges and steadier color in the saved video, but exporting takes longer.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Label {
                Text("Works best with solid-colored clothes and good, even lighting. Patterns, logos, and clothes close in color to the background, skin, or hair may not separate cleanly. Fast movement can make edges less exact.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
        }
    }
}

struct OutfitItemCard: View {
    @EnvironmentObject var model: EditorModel
    let item: OutfitItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.name).font(.subheadline.bold())
                Image(systemName: "arrow.right").font(.caption)
                Circle().fill(item.target.swiftUI).frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                Text(item.targetName).font(.subheadline)
                Spacer()
                Button(role: .destructive) { model.removeOutfitItem(item.id) } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Remove")
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                ForEach(OutfitSwatch.all) { s in
                    Button { model.setOutfitColor(item.id, color: s.color, name: s.name) } label: {
                        VStack(spacing: 4) {
                            Circle().fill(s.color.swiftUI).frame(width: 30, height: 30)
                                .overlay(Circle().stroke(item.targetName == s.name ? Color.accentColor : Color.secondary.opacity(0.4),
                                                         lineWidth: item.targetName == s.name ? 3 : 1))
                            Text(s.name).font(.caption2)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }

            ColorPicker("Custom Color", selection: Binding(
                get: { item.target.swiftUI },
                set: { model.setOutfitColor(item.id, color: RGBColor($0), name: "Custom") }
            ), supportsOpacity: false)

            LabeledSlider(title: "Strength", valueText: "\(Int((item.strength * 100).rounded()))%",
                          value: model.outfitItem(item.id, \.strength, 1.0), range: 0...1)
            LabeledSlider(title: "Color Range", valueText: "\(Int((item.tolerance * 100).rounded()))%",
                          value: model.outfitItem(item.id, \.tolerance, 0.45), range: 0.05...1)
            Text("Raise Color Range if parts of the clothes are missed (shadows, folds). Lower it if the color spills onto other things.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }
}
