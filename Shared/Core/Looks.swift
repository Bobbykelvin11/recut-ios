import Foundation
import CoreImage

public enum LookFilter: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, vivid, warm, cool, punch, fade, mono, noir, dream

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return "Original"
        case .vivid: return "Vivid"
        case .warm: return "Warm"
        case .cool: return "Cool"
        case .punch: return "Punch"
        case .fade: return "Faded"
        case .mono: return "Mono"
        case .noir: return "Noir"
        case .dream: return "Dream"
        }
    }
}

/// Visible color grades built from standard Core Image filters.
public enum LookRenderer {
    public static func apply(_ look: Look, to image: CIImage) -> CIImage {
        let amount = min(1, max(0, look.intensity))
        if look.filter == .none || amount <= 0.001 { return image }
        let extent = image.extent
        let graded = full(look.filter, image).cropped(to: extent)
        if amount >= 0.999 { return graded }
        guard let mix = CIFilter(name: "CIDissolveTransition") else { return graded }
        mix.setValue(image, forKey: kCIInputImageKey)
        mix.setValue(graded, forKey: kCIInputTargetImageKey)
        mix.setValue(NSNumber(value: amount), forKey: kCIInputTimeKey)
        return (mix.outputImage ?? graded).cropped(to: extent)
    }

    static func full(_ f: LookFilter, _ image: CIImage) -> CIImage {
        switch f {
        case .none:
            return image
        case .vivid:
            let v = filter("CIVibrance", image, ["inputAmount": 0.9])
            return controls(v, saturation: 1.2, brightness: 0.0, contrast: 1.06)
        case .warm:
            return matrix(image, r: 1.10, g: 1.02, b: 0.85, bias: 0.02)
        case .cool:
            return matrix(image, r: 0.88, g: 1.0, b: 1.12, bias: 0.0)
        case .punch:
            return controls(image, saturation: 1.35, brightness: 0.0, contrast: 1.25)
        case .fade:
            return filter("CIPhotoEffectFade", image, [:])
        case .mono:
            return filter("CIPhotoEffectMono", image, [:])
        case .noir:
            return filter("CIPhotoEffectNoir", image, [:])
        case .dream:
            let bloom = filter("CIBloom", image, ["inputRadius": 12.0, "inputIntensity": 0.7]).cropped(to: image.extent)
            return controls(bloom, saturation: 0.9, brightness: 0.03, contrast: 0.95)
        }
    }

    static func filter(_ name: String, _ image: CIImage, _ params: [String: Double]) -> CIImage {
        guard let f = CIFilter(name: name) else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        for (k, v) in params { f.setValue(NSNumber(value: v), forKey: k) }
        return f.outputImage ?? image
    }

    static func controls(_ image: CIImage, saturation: Double, brightness: Double, contrast: Double) -> CIImage {
        filter("CIColorControls", image, [
            kCIInputSaturationKey: saturation,
            kCIInputBrightnessKey: brightness,
            kCIInputContrastKey: contrast,
        ])
    }

    static func matrix(_ image: CIImage, r: Double, g: Double, b: Double, bias: Double) -> CIImage {
        guard let f = CIFilter(name: "CIColorMatrix") else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: CGFloat(r), y: 0, z: 0, w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: 0, y: CGFloat(g), z: 0, w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: 0, y: 0, z: CGFloat(b), w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        f.setValue(CIVector(x: CGFloat(bias), y: CGFloat(bias), z: CGFloat(bias), w: 0), forKey: "inputBiasVector")
        return f.outputImage ?? image
    }
}
