import Foundation
import CoreGraphics

/// Geometry for fitting the source into the output frame, with zoom, pan and mirror.
/// All transforms here use top-left pixel coordinates, like AVFoundation's preferredTransform.
public enum ReframeMath {
    public static func orientedSize(natural: CGSize, preferred: CGAffineTransform) -> CGSize {
        let r = CGRect(origin: .zero, size: natural).applying(preferred)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }

    /// Maps raw source pixels to output pixels: rotate upright, fill the frame, zoom, pan, then mirror.
    public static func transform(natural: CGSize, preferred: CGAffineTransform, render: CGSize, reframe: Reframe) -> CGAffineTransform {
        let rotated = CGRect(origin: .zero, size: natural).applying(preferred)
        var t = preferred.concatenating(CGAffineTransform(translationX: -rotated.minX, y: -rotated.minY))
        let ow = max(1.0, Double(abs(rotated.width)))
        let oh = max(1.0, Double(abs(rotated.height)))
        let rw = Double(render.width)
        let rh = Double(render.height)
        let zoom = min(Reframe.zoomRange.upperBound, max(Reframe.zoomRange.lowerBound, reframe.zoom))
        let fill = max(rw / ow, rh / oh)
        let s = fill * zoom
        let sw = ow * s
        let sh = oh * s
        let overflowX = max(0, (sw - rw) / 2)
        let overflowY = max(0, (sh - rh) / 2)
        let panX = min(1, max(-1, reframe.panX))
        let panY = min(1, max(-1, reframe.panY))
        let tx = (rw - sw) / 2 - panX * overflowX
        let ty = (rh - sh) / 2 - panY * overflowY
        t = t.concatenating(CGAffineTransform(scaleX: CGFloat(s), y: CGFloat(s)))
        t = t.concatenating(CGAffineTransform(translationX: CGFloat(tx), y: CGFloat(ty)))
        if reframe.mirror {
            t = t.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: CGFloat(rw), ty: 0))
        }
        return t
    }

    /// The same transform for Core Image, whose origin is bottom-left.
    public static func coreImageTransform(_ t: CGAffineTransform, sourceHeight: CGFloat, renderHeight: CGFloat) -> CGAffineTransform {
        let flipIn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: sourceHeight)
        let flipOut = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: renderHeight)
        return flipIn.concatenating(t).concatenating(flipOut)
    }
}
