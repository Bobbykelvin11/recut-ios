import XCTest
import CoreImage
import CoreGraphics
@testable import ReCutCore

final class OutfitTests: XCTestCase {
    // MARK: Helpers

    func lab(_ r: Double, _ g: Double, _ b: Double) -> (Float, Float, Float) {
        let l = ColorMath.lab(r, g, b)
        return (Float(l.0), Float(l.1), Float(l.2))
    }

    func solidRGBA(_ w: Int, _ h: Int, _ pick: (Int, Int) -> (UInt8, UInt8, UInt8)) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = pick(x, y)
                let k = (y * w + x) * 4
                out[k] = c.0
                out[k + 1] = c.1
                out[k + 2] = c.2
            }
        }
        return out
    }

    func outLuma(_ plan: RecolorPlan, _ y: Double) -> Double {
        plan.apply(RGBColor(y, y, y)).luma
    }

    let neutralScene = RGBColor(0.5, 0.5, 0.5)

    // MARK: Color-range mask

    func testSimilarityMatchesFabricAndRejectsOtherColors() {
        let seed = lab(0.08, 0.08, 0.09)
        XCTAssertEqual(ColorMask.similarity(lab(0.08, 0.08, 0.09), seed: seed, tolerance: 0.45), 1, accuracy: 0.001)
        // A lit fold of the same black fabric still counts (lightness is weighted down).
        XCTAssertGreaterThan(ColorMask.similarity(lab(0.2, 0.2, 0.21), seed: seed, tolerance: 0.45), 0.9)
        XCTAssertEqual(ColorMask.similarity(lab(0.7, 0.1, 0.12), seed: seed, tolerance: 0.45), 0, accuracy: 0.001)
        XCTAssertEqual(ColorMask.similarity(lab(0.15, 0.35, 0.75), seed: seed, tolerance: 1), 0, accuracy: 0.001)
    }

    func testToleranceWidensTheRangeMonotonically() {
        let seed = lab(0.15, 0.35, 0.75)
        let other = lab(0.25, 0.32, 0.55)
        var last: Float = -1
        for t in stride(from: 0.0, through: 1.0, by: 0.1) {
            let v = ColorMask.similarity(other, seed: seed, tolerance: Float(t))
            XCTAssertGreaterThanOrEqual(v, last)
            XCTAssertTrue((0...1).contains(v))
            last = v
        }
        XCTAssertEqual(ColorMask.similarity(other, seed: seed, tolerance: 0), 0, accuracy: 0.001)
        XCTAssertGreaterThan(ColorMask.similarity(other, seed: seed, tolerance: 1), 0.5)
    }

    func testSkinDetection() {
        XCTAssertGreaterThan(ColorMask.skin(224, 172, 140), 0.8)
        XCTAssertGreaterThan(ColorMask.skin(141, 85, 60), 0.3)
        XCTAssertEqual(ColorMask.skin(20, 20, 22), 0)
        XCTAssertEqual(ColorMask.skin(40, 80, 200), 0)
        XCTAssertEqual(ColorMask.skin(240, 240, 240), 0)
    }

    func testFaceExclusionCoversFaceAndHair() {
        let keep = ColorMask.faceExclusion([CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.2)], width: 100, height: 100)
        XCTAssertEqual(keep[40 * 100 + 50], 0)   // face
        XCTAssertEqual(keep[20 * 100 + 50], 0)   // hair above the face
        XCTAssertEqual(keep[80 * 100 + 50], 1)   // shirt below
        XCTAssertEqual(keep[40 * 100 + 5], 1)    // background beside
    }

    func testRawMaskSelectsTheTappedColorInsideThePerson() {
        let w = 20, h = 10
        let rgba = solidRGBA(w, h) { x, _ in x < 10 ? (20, 20, 23) : (180, 25, 30) }
        let seed = ColorMath.lab(20.0 / 255, 20.0 / 255, 23.0 / 255)
        let keep = [Float](repeating: 1, count: w * h)
        let m = OutfitMaskBuilder.raw(rgba: rgba, w, h, person: nil, keep: keep, seedLab: [seed.0, seed.1, seed.2],
                                      tolerance: 0.45, excludeSkin: true)
        XCTAssertEqual(m[5 * w + 3], 1, accuracy: 0.01)
        XCTAssertEqual(m[5 * w + 15], 0, accuracy: 0.01)
        var person = [Float](repeating: 1, count: w * h)
        for y in 0..<h { for x in 0..<5 { person[y * w + x] = 0 } }   // background on the far left
        let m2 = OutfitMaskBuilder.raw(rgba: rgba, w, h, person: person, keep: keep, seedLab: [seed.0, seed.1, seed.2],
                                       tolerance: 0.45, excludeSkin: true)
        XCTAssertEqual(m2[5 * w + 2], 0, accuracy: 0.01)
        XCTAssertEqual(m2[5 * w + 7], 1, accuracy: 0.01)
    }

    func testGarmentStats() throws {
        let w = 10, h = 10
        let rgba = solidRGBA(w, h) { x, _ in let v = UInt8(20 + x * 4); return (v, v, v) }
        let mask = [Float](repeating: 1, count: w * h)
        let s = try XCTUnwrap(OutfitMaskBuilder.stats(rgba: rgba, mask: mask, w, h))
        XCTAssertLessThan(s.0.low, s.0.mean)
        XCTAssertLessThan(s.0.mean, s.0.high)
        XCTAssertEqual(s.2, 1, accuracy: 0.001)
    }

    // MARK: Recolor

    func testBlackToWhiteKeepsRelativeDetailAndOrder() {
        let stats = GarmentStats(low: 0.04, high: 0.20, mean: 0.10)
        let white = OutfitSwatch.all[0].color
        let plan = RecolorPlan.make(stats: stats, target: white, scene: neutralScene)
        let inputs = [0.04, 0.07, 0.10, 0.15, 0.20]
        let outs = inputs.map { outLuma(plan, $0) }
        for i in 1..<outs.count { XCTAssertGreaterThan(outs[i], outs[i - 1], "folds must keep their order") }
        // Natural off-white: bright, but with real shading and no blown-out highlights.
        for o in outs {
            XCTAssertGreaterThanOrEqual(o, 0.5)
            XCTAssertLessThanOrEqual(o, 0.975)
        }
        XCTAssertGreaterThan(outs.last! - outs.first!, 0.17, "shading range must not collapse to a flat patch")
        // Relative detail: affine mapping keeps proportions of differences.
        let inRatio = (inputs[3] - inputs[2]) / (inputs[4] - inputs[2])
        let outRatio = (outs[3] - outs[2]) / (outs[4] - outs[2])
        XCTAssertEqual(inRatio, outRatio, accuracy: 0.01)
        // Neutral fabric becomes neutral white under neutral light.
        let c = plan.apply(RGBColor(0.1, 0.1, 0.1))
        XCTAssertEqual(c.r, c.g, accuracy: 0.03)
        XCTAssertEqual(c.g, c.b, accuracy: 0.05)
        XCTAssertGreaterThan(plan.scale, 1, "dark-to-light widens the shading range")
    }

    func testGrainIsPreserved() {
        let plan = RecolorPlan.make(stats: GarmentStats(low: 0.04, high: 0.2, mean: 0.1), target: OutfitSwatch.all[0].color, scene: neutralScene)
        let a = outLuma(plan, 0.100)
        let b = outLuma(plan, 0.104)
        XCTAssertGreaterThan(b - a, 0.004, "fine noise must survive (scaled up, not flattened)")
    }

    func testWhiteToBlackStaysDarkAndMonotonic() {
        let plan = RecolorPlan.make(stats: GarmentStats(low: 0.70, high: 0.95, mean: 0.85), target: OutfitSwatch.all[1].color, scene: neutralScene)
        let outs = [0.7, 0.8, 0.85, 0.9, 0.95].map { outLuma(plan, $0) }
        for i in 1..<outs.count { XCTAssertGreaterThan(outs[i], outs[i - 1]) }
        XCTAssertLessThan(outs.last!, 0.22)
        XCTAssertGreaterThanOrEqual(outs.first!, 0.01)
        XCTAssertLessThan(plan.scale, 1)
    }

    func testHueReplacementKeepsLuminanceDetail() {
        let stats = GarmentStats(low: 0.15, high: 0.35, mean: 0.25)
        let blue = OutfitSwatch.all[3].color
        let plan = RecolorPlan.make(stats: stats, target: blue, scene: neutralScene)
        let lit = plan.apply(RGBColor(0.70, 0.10, 0.12))
        let shadow = plan.apply(RGBColor(0.40, 0.05, 0.06))
        XCTAssertGreaterThan(lit.b, lit.r)
        XCTAssertGreaterThan(lit.b, lit.g)
        XCTAssertGreaterThan(shadow.b, shadow.r)
        XCTAssertGreaterThan(lit.luma, shadow.luma, "shadows stay darker than lit areas")
        XCTAssertEqual(plan.scale, 1, accuracy: 0.001, "a hue change keeps the original shading range")
    }

    func testNeutralTargetsFollowSceneWhiteBalance() {
        let warm = RGBColor(0.6, 0.5, 0.38)
        let w = RecolorPlan.tinted(OutfitSwatch.all[0].color, scene: warm)
        XCTAssertGreaterThan(w.r, w.b)
        let cool = RecolorPlan.tinted(OutfitSwatch.all[0].color, scene: RGBColor(0.4, 0.5, 0.62))
        XCTAssertGreaterThan(cool.b, cool.r)
        let red = OutfitSwatch.all[2].color
        XCTAssertEqual(RecolorPlan.tinted(red, scene: warm), red, "saturated colors are not tinted")
        let n = RecolorPlan.tinted(OutfitSwatch.all[0].color, scene: neutralScene)
        XCTAssertEqual(n.r, OutfitSwatch.all[0].color.r, accuracy: 0.001)
        XCTAssertEqual(n.b, OutfitSwatch.all[0].color.b, accuracy: 0.001)
    }

    // MARK: Mask refinement

    func testGuidedFilterSnapsJaggedMaskToImageEdge() {
        // A raw low-res mask has a jagged, row-by-row wandering edge; the frame itself has a clean edge at x = 20.
        let w = 40, h = 24
        let offsets = [-2, 1, -1, 2, 0, -2, 2, 1]
        var guide = [Float](repeating: 0, count: w * h)
        var truth = [Float](repeating: 0, count: w * h)
        var jagged = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let e = 20 + offsets[y % offsets.count]
            for x in 0..<w {
                guide[y * w + x] = x < 20 ? 0.2 : 0.8
                truth[y * w + x] = x < 20 ? 0 : 1
                jagged[y * w + x] = x < e ? 0 : 1
            }
        }
        let refined = MaskOps.guidedFilter(guide: guide, input: jagged, w, h, radius: 5, eps: 0.0008)
        func mse(_ m: [Float]) -> Float {
            var e: Float = 0
            for k in 0..<m.count { e += (m[k] - truth[k]) * (m[k] - truth[k]) }
            return e / Float(m.count)
        }
        XCTAssertLessThan(mse(refined), mse(jagged) * 0.3)
        for y in 0..<h {
            // The strongest transition sits on the real edge in every row (no jaggies)...
            var bestX = 0
            var bestStep: Float = -1
            for x in 0..<(w - 1) where refined[y * w + x + 1] - refined[y * w + x] > bestStep {
                bestStep = refined[y * w + x + 1] - refined[y * w + x]
                bestX = x
            }
            XCTAssertEqual(bestX, 19, "row \(y)")
            // ...and nothing bleeds far from it (no halo).
            XCTAssertLessThan(refined[y * w + 8], 0.05)
            XCTAssertGreaterThan(refined[y * w + 32], 0.95)
        }
        for v in refined { XCTAssertTrue((0...1).contains(v)) }
    }

    func testGuidedFilterKeepsFlatMasksFlat() {
        let w = 16, h = 16
        var guide = [Float](repeating: 0, count: w * h)
        for k in 0..<guide.count { guide[k] = Float(k % 7) / 7 }
        let flat = [Float](repeating: 0.6, count: w * h)
        let out = MaskOps.guidedFilter(guide: guide, input: flat, w, h, radius: 3, eps: 0.0008)
        for v in out { XCTAssertEqual(v, 0.6, accuracy: 0.001) }
    }

    func testMorphologyRemovesSpecksAndFillsHoles() {
        let w = 20, h = 20
        var m = [Float](repeating: 0, count: w * h)
        for y in 5..<15 { for x in 5..<15 { m[y * w + x] = 1 } }
        m[10 * w + 10] = 0   // hole
        m[2 * w + 2] = 1     // speck
        let c = MaskOps.cleanup(m, w, h, radius: 1)
        XCTAssertEqual(c[10 * w + 10], 1)
        XCTAssertEqual(c[2 * w + 2], 0)
        XCTAssertEqual(c[7 * w + 7], 1)
    }

    // MARK: Temporal

    func testFlowWarpMovesMask() {
        let w = 30, h = 6
        var prev = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 10..<16 { prev[y * w + x] = 1 } }
        let fx = [Float](repeating: -3, count: w * h)
        let fy = [Float](repeating: 0, count: w * h)
        let out = MaskOps.warp(prev, w, h, flowX: fx, flowY: fy, sign: 1)
        XCTAssertEqual(out[3 * w + 17], 1, accuracy: 0.001)
        XCTAssertEqual(out[3 * w + 11], 0, accuracy: 0.001)
    }

    func testFlowSignIsChosenByAlignment() {
        let w = 30, h = 6
        var prev = [Float](repeating: 0.2, count: w * h)
        var cur = [Float](repeating: 0.2, count: w * h)
        for y in 0..<h {
            for x in 10..<16 { prev[y * w + x] = 0.9 }
            for x in 13..<19 { cur[y * w + x] = 0.9 }
        }
        let fx = [Float](repeating: 3, count: w * h)   // content moved 3 px right
        let fy = [Float](repeating: 0, count: w * h)
        XCTAssertEqual(MaskOps.flowSign(previousLuma: prev, currentLuma: cur, w, h, flowX: fx, flowY: fy), -1)
        let fxNeg = [Float](repeating: -3, count: w * h)
        XCTAssertEqual(MaskOps.flowSign(previousLuma: prev, currentLuma: cur, w, h, flowX: fxNeg, flowY: fy), 1)
    }

    func testFlowPropagationBlendFollowsMotionAndReducesFlicker() {
        let w = 30, h = 4
        // The garment moves 2 px right each frame; the raw per-frame mask flickers on and off at one edge pixel.
        var output: [Float] = []
        var rawEdge: [Float] = []
        var outEdge: [Float] = []
        let fx = [Float](repeating: -2, count: w * h)
        let fy = [Float](repeating: 0, count: w * h)
        for frame in 0..<8 {
            let start = 6 + frame * 2
            var raw = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in start..<(start + 6) { raw[y * w + x] = 1 }
                raw[y * w + start + 6] = frame % 2 == 0 ? 1 : 0   // flickering edge
            }
            if output.isEmpty {
                output = raw
            } else {
                let warped = MaskOps.warp(output, w, h, flowX: fx, flowY: fy, sign: 1)
                output = MaskOps.blend(raw, warped, weight: 0.35)
            }
            if frame >= 2 {
                rawEdge.append(raw[w + start + 6])
                outEdge.append(output[w + start + 6])
                // The core of the garment stays fully selected while moving (no lag trail).
                XCTAssertEqual(output[w + start + 2], 1, accuracy: 0.001)
                XCTAssertLessThan(output[w + start - 2], 0.01)
            }
        }
        func swing(_ v: [Float]) -> Float { (v.max() ?? 0) - (v.min() ?? 0) }
        XCTAssertLessThan(swing(outEdge), swing(rawEdge) * 0.8)
    }

    func testBlendWeights() {
        let b = MaskOps.blend([1, 0, 0.5], [0, 1, 0.5], weight: 0.35)
        XCTAssertEqual(b[0], 0.65, accuracy: 0.0001)
        XCTAssertEqual(b[1], 0.35, accuracy: 0.0001)
        XCTAssertEqual(b[2], 0.5, accuracy: 0.0001)
        XCTAssertEqual(MaskOps.resize([0, 1, 0, 1], 2, 2, to: 2, 2), [0, 1, 0, 1])
        XCTAssertEqual(MaskOps.resize([Float](repeating: 0.3, count: 4), 2, 2, to: 5, 3).count, 15)
    }

    // MARK: Geometry

    func testTapMapping() {
        let r = Reframe()
        let center = OutfitGeometry.sourcePoint(renderNormalized: CGPoint(x: 0.5, y: 0.5), oriented: CGSize(width: 1080, height: 1920),
                                                render: CGSize(width: 1080, height: 1920), reframe: r)
        XCTAssertEqual(center.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(center.y, 0.5, accuracy: 0.001)
        var mirrored = Reframe()
        mirrored.mirror = true
        let m = OutfitGeometry.sourcePoint(renderNormalized: CGPoint(x: 0.25, y: 0.5), oriented: CGSize(width: 1080, height: 1920),
                                           render: CGSize(width: 1080, height: 1920), reframe: mirrored)
        XCTAssertEqual(m.x, 0.75, accuracy: 0.001)
        // Landscape source filled into a vertical frame: the left edge of the frame is ~34% into the source.
        let crop = OutfitGeometry.sourcePoint(renderNormalized: CGPoint(x: 0, y: 0.5), oriented: CGSize(width: 1920, height: 1080),
                                              render: CGSize(width: 1080, height: 1920), reframe: r)
        XCTAssertEqual(crop.x, 0.3417, accuracy: 0.002)
    }

    func testUprightThenReframeEqualsDirectTransform() {
        let natural = CGSize(width: 1920, height: 1080)
        let preferred = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let oriented = ReframeMath.orientedSize(natural: natural, preferred: preferred)
        let render = CGSize(width: 1080, height: 1920)
        var r = Reframe()
        r.zoom = 1.3
        r.panX = 0.4
        r.panY = -0.2
        r.mirror = true
        let direct = ReframeMath.coreImageTransform(ReframeMath.transform(natural: natural, preferred: preferred, render: render, reframe: r),
                                                    sourceHeight: natural.height, renderHeight: render.height)
        let orient = OutfitGeometry.orientCI(natural: natural, preferred: preferred)
        let split = orient.concatenating(OutfitGeometry.reframeCI(oriented: oriented, render: render, reframe: r))
        XCTAssertEqual(split.a, direct.a, accuracy: 1e-6)
        XCTAssertEqual(split.b, direct.b, accuracy: 1e-6)
        XCTAssertEqual(split.c, direct.c, accuracy: 1e-6)
        XCTAssertEqual(split.d, direct.d, accuracy: 1e-6)
        XCTAssertEqual(split.tx, direct.tx, accuracy: 1e-3)
        XCTAssertEqual(split.ty, direct.ty, accuracy: 1e-3)
        let up = CGRect(origin: .zero, size: natural).applying(orient)
        XCTAssertEqual(up.minX, 0, accuracy: 0.01)
        XCTAssertEqual(up.minY, 0, accuracy: 0.01)
        XCTAssertEqual(up.width, oriented.width, accuracy: 0.01)
        XCTAssertEqual(up.height, oriented.height, accuracy: 0.01)
    }

    // MARK: Core Image parity

    func makeImage(_ w: Int, _ h: Int, _ pick: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
        let bytes = solidRGBA(w, h, pick)
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        return try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    func read(_ image: CIImage, _ w: Int, _ h: Int) throws -> FrameBytes {
        let context = CIContext()
        let cg = try XCTUnwrap(context.createCGImage(image, from: CGRect(x: 0, y: 0, width: w, height: h)))
        return try XCTUnwrap(FrameBytes.make(cg, longSide: max(w, h)))
    }

    func testCoreImageRecolorMatchesPlan() throws {
        let w = 16, h = 16
        let cg = try makeImage(w, h) { _, _ in (30, 30, 34) }
        let input = CIImage(cgImage: cg)
        let plan = RecolorPlan.make(stats: GarmentStats(low: 0.05, high: 0.2, mean: 0.12), target: OutfitSwatch.all[0].color, scene: neutralScene)
        let mask = try XCTUnwrap(OutfitRenderer.maskImage([Float](repeating: 1, count: 16), 4, 4, fitting: input.extent))
        let out = try read(OutfitRenderer.recolor(input, mask: mask, plan: plan, strength: 1), w, h)
        let expected = plan.apply(RGBColor(30.0 / 255, 30.0 / 255, 34.0 / 255))
        let k = (8 * w + 8) * 4
        XCTAssertEqual(Double(out.rgba[k]) / 255, expected.r, accuracy: 0.03)
        XCTAssertEqual(Double(out.rgba[k + 1]) / 255, expected.g, accuracy: 0.03)
        XCTAssertEqual(Double(out.rgba[k + 2]) / 255, expected.b, accuracy: 0.03)

        let none = try read(OutfitRenderer.recolor(input, mask: mask, plan: plan, strength: 0), w, h)
        XCTAssertEqual(Double(none.rgba[k]), 30, accuracy: 3)
    }

    func testMaskImageKeepsTopRowOnTop() throws {
        let w = 16, h = 16
        let cg = try makeImage(w, h) { _, _ in (30, 30, 34) }
        let input = CIImage(cgImage: cg)
        var m = [Float](repeating: 0, count: 8 * 8)
        for y in 0..<4 { for x in 0..<8 { m[y * 8 + x] = 1 } }   // top half selected
        let mask = try XCTUnwrap(OutfitRenderer.maskImage(m, 8, 8, fitting: input.extent))
        let plan = RecolorPlan.make(stats: GarmentStats(low: 0.05, high: 0.2, mean: 0.12), target: OutfitSwatch.all[0].color, scene: neutralScene)
        let out = try read(OutfitRenderer.recolor(input, mask: mask, plan: plan, strength: 1), w, h)
        let top = Int(out.rgba[(2 * w + 8) * 4])
        let bottom = Int(out.rgba[(13 * w + 8) * 4])
        XCTAssertGreaterThan(top, 150)
        XCTAssertLessThan(bottom, 40)
    }

    // MARK: Project

    func testOutfitInProjectSummaryAndSaving() throws {
        var p = Fixtures.project(duration: 8)
        let old = try JSONEncoder().encode(p)
        var decodedOld = try JSONDecoder().decode(EditProject.self, from: old)
        XCTAssertTrue(decodedOld.outfit.items.isEmpty)
        XCTAssertEqual(decodedOld.outfit.exportQuality, .best)
        let item = OutfitItem(name: "Black clothing", seedLab: [5, 0, -1], target: OutfitSwatch.all[0].color, targetName: "White",
                              stats: GarmentStats(low: 0.03, high: 0.2, mean: 0.1), sceneAverage: neutralScene, excludeSkin: true,
                              seedPoint: CGPoint(x: 0.5, y: 0.6), seedSourceTime: 1.2)
        p.outfit.items.append(item)
        XCTAssertTrue(ExportPlan.changeSummary(p).contains("Outfit color: Black clothing → White"))
        let data = try JSONEncoder().encode(p)
        decodedOld = try JSONDecoder().decode(EditProject.self, from: data)
        XCTAssertEqual(decodedOld.outfit.items, [item])
        p.outfit.items[0].strength = 0.5
        XCTAssertTrue(ExportPlan.changeSummary(p).contains("Outfit color: Black clothing → White 50%"))
        XCTAssertEqual(OutfitSeeder.colorName(RGBColor(0.05, 0.05, 0.06)), "Black")
        XCTAssertEqual(OutfitSeeder.defaultTarget(forSeed: RGBColor(0.05, 0.05, 0.06)).name, "White")
        XCTAssertEqual(OutfitSeeder.defaultTarget(forSeed: RGBColor(0.9, 0.9, 0.9)).name, "Black")
    }
}
