import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import CoreVideo

/// Everything a frame needs. Never changes once made; edits make a new one.
final class RenderPlan {
    let project: Project
    let media: MediaStore
    let trackIDs: [UUID: CMPersistentTrackID]
    init(project: Project, media: MediaStore, trackIDs: [UUID: CMPersistentTrackID]) {
        self.project = project; self.media = media; self.trackIDs = trackIDs
    }
}

/// Builds one finished frame. Preview, frame grabs and export all come through here, so they match.
enum FrameRenderer {
    typealias Source = (CMPersistentTrackID) -> CVPixelBuffer?

    static func render(_ plan: RenderPlan, at t: Double, size: CGSize, source: Source) -> CIImage {
        let p = plan.project
        let canvas = CGRect(origin: .zero, size: size)
        var out = CIImage(color: ci(p.background)).cropped(to: canvas)
        let main = p.tracks[0].hidden ? [] : p.tracks[0].clips.filter { $0.contains(t) }
        if main.count >= 2 {
            let a = mainFrame(main[0], plan, t, canvas, out, source), b = mainFrame(main[1], plan, t, canvas, out, source)
            let span = max(1e-3, main[0].end - main[1].start)
            out = transition(main[1].transition.kind, a, b, (t - main[1].start) / span, canvas, t)
        } else if let c = main.first {
            out = mainFrame(c, plan, t, canvas, out, source)
        }
        for track in p.tracks.dropFirst() where track.kind != .audio && !track.hidden {
            for c in track.clips where c.contains(t) {
                if c.kind == .adjustment { out = adjust(out, c, t, canvas) }
                else if let img = layer(c, plan, t, canvas, source) { out = blend(img, over: out, c.blend).cropped(to: canvas) }
            }
        }
        return out.cropped(to: canvas)
    }

    private static func mainFrame(_ c: Clip, _ plan: RenderPlan, _ t: Double, _ canvas: CGRect, _ back: CIImage, _ source: Source) -> CIImage {
        var base = back
        guard let img = layer(c, plan, t, canvas, source) else { return base }
        if plan.project.blurBackground, !c.fill, let raw = picture(c, plan, canvas.size, t, source) {
            let k = max(canvas.width / raw.extent.width, canvas.height / raw.extent.height) * 1.15
            // Blurred small, then enlarged: same look, far less work.
            let s: CGFloat = 0.12
            let small = raw.transformed(by: .init(translationX: -raw.extent.midX, y: -raw.extent.midY)).transformed(by: .init(scaleX: k * s, y: k * s))
            base = small.clampedToExtent().applyingGaussianBlur(sigma: Double(canvas.height) * 0.02 * Double(s)).cropped(to: small.extent)
                .transformed(by: .init(scaleX: 1 / s, y: 1 / s)).transformed(by: .init(translationX: canvas.midX, y: canvas.midY))
                .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.12])
                .composited(over: back).cropped(to: canvas)
        }
        return blend(img, over: base, c.blend).cropped(to: canvas)
    }

    /// The clip's untreated picture, upright, origin at zero.
    private static func picture(_ c: Clip, _ plan: RenderPlan, _ canvas: CGSize, _ t: Double, _ source: Source) -> CIImage? {
        switch c.kind {
        case .video:
            guard let id = plan.trackIDs[c.id], let pb = source(id) else { return nil }
            var img = CIImage(cvPixelBuffer: pb, options: [.colorSpace: NSNull()])
            if let o = plan.media.cachedInfo(c.media)?.orientation, o != .up { img = img.oriented(o) }
            return zeroed(img)
        case .image: return plan.media.image(c.media)
        case .solid: return CIImage(color: ci(c.solid)).cropped(to: CGRect(origin: .zero, size: canvas))
        case .text:
            let peak = max(1, min(4, ([c.scale.base] + c.scale.keys.map(\.v)).max() ?? 1))
            return TextRenderer.image(c.text, canvas: canvas, progress: (t - c.start) / max(0.01, c.duration), quality: CGFloat(ceil(peak)))
        case .audio, .adjustment: return nil
        }
    }

    /// The finished clip, placed on the canvas.
    private static func layer(_ c: Clip, _ plan: RenderPlan, _ t: Double, _ canvas: CGRect, _ source: Source) -> CIImage? {
        guard var img = picture(c, plan, canvas.size, t, source), img.extent.width > 0, img.extent.height > 0 else { return nil }
        let local = t - c.start
        if !c.crop.isNone {
            let e = img.extent
            let r = CGRect(x: e.minX + e.width * c.crop.left, y: e.minY + e.height * c.crop.bottom,
                           width: e.width * max(0.02, 1 - c.crop.left - c.crop.right), height: e.height * max(0.02, 1 - c.crop.top - c.crop.bottom))
            img = zeroed(img.cropped(to: r))
        }
        if c.flipH { img = zeroed(img.transformed(by: .init(scaleX: -1, y: 1))) }
        if c.flipV { img = zeroed(img.transformed(by: .init(scaleX: 1, y: -1))) }
        let e = img.extent
        var fit: CGFloat = 1
        if c.kind == .video || c.kind == .image {
            fit = c.fill ? max(canvas.width / e.width, canvas.height / e.height) : min(canvas.width / e.width, canvas.height / e.height)
            if fit < 0.75 {     // shrink big sources first so effects cost less
                img = zeroed(img.transformed(by: .init(scaleX: fit, y: fit), highQualityDownsample: true)); fit = 1
            }
        }
        if c.key.on { img = cube(img, KeyCache.key(c.key)) }
        if !c.grade.isNeutral { img = cube(img, KeyCache.grade(c.grade)) }
        for fx in c.effects where fx.on { img = effect(fx, img, local) }
        if c.mask.shape != .none { img = masked(img, c.mask) }

        // Entrances and exits
        var m = Move()
        if c.motionIn.kind != .none, local < c.motionIn.duration { m.apply(c.motionIn.kind, local / max(0.01, c.motionIn.duration), exit: false) }
        let left = c.end - t
        if c.motionOut.kind != .none, left < c.motionOut.duration { m.apply(c.motionOut.kind, left / max(0.01, c.motionOut.duration), exit: true) }
        if m.blur > 0 { img = img.applyingGaussianBlur(sigma: m.blur * Double(canvas.height) * 0.03) }

        let ex = CGRect(x: 0, y: 0, width: e.width * (fit == 1 ? img.extent.width / e.width : 1), height: e.height * (fit == 1 ? img.extent.height / e.height : 1))
        let centre = m.blur > 0 ? CGPoint(x: img.extent.midX, y: img.extent.midY) : CGPoint(x: ex.midX, y: ex.midY)
        let s = fit * CGFloat(max(0.001, c.scale.at(local) * m.scale))
        let rot = CGFloat(-(c.rotation.at(local) + m.rotation) * .pi / 180)
        let tx = CGAffineTransform(translationX: -centre.x, y: -centre.y)
            .concatenating(.init(scaleX: s, y: s)).concatenating(.init(rotationAngle: rot))
            .concatenating(.init(translationX: canvas.midX + CGFloat(c.x.at(local) + m.x) * canvas.width,
                                 y: canvas.midY - CGFloat(c.y.at(local) + m.y) * canvas.height))
        img = img.transformed(by: tx)
        return faded(img, c.opacity.at(local) * m.opacity)
    }

    struct Move {
        var x = 0.0, y = 0.0, scale = 1.0, rotation = 0.0, opacity = 1.0, blur = 0.0
        /// `f` runs 0 (hidden) to 1 (in place).
        mutating func apply(_ k: MotionKind, _ f: Double, exit: Bool) {
            let u = min(max(f, 0), 1), o = 1 - pow(1 - u, 3)
            switch k {
            case .none: break
            case .fade: opacity *= u
            case .pop: let b = 1 + 2.7 * pow(u - 1, 3) + 1.7 * pow(u - 1, 2); scale *= max(0, b); opacity *= min(1, u * 4)
            case .bounce:
                let v = u < 0.36 ? 7.56 * u * u : u < 0.73 ? 7.56 * pow(u - 0.545, 2) + 0.75 : u < 0.91 ? 7.56 * pow(u - 0.818, 2) + 0.9375 : 7.56 * pow(u - 0.9545, 2) + 0.984
                y -= (1 - v) * 0.35; opacity *= min(1, u * 5)
            case .zoom: scale *= exit ? 1 + (1 - u) * 0.8 : 0.4 + 0.6 * o; opacity *= u
            case .spin: rotation += (1 - o) * (exit ? 180 : -180); scale *= o; opacity *= min(1, u * 3)
            case .blur: blur = 1 - u; opacity *= u
            case .slideLeft: x -= (1 - o) * 1.1
            case .slideRight: x += (1 - o) * 1.1
            case .slideUp: y += (1 - o) * 1.1
            case .slideDown: y -= (1 - o) * 1.1
            }
        }
    }

    // MARK: Helpers

    static func ci(_ c: RGBA) -> CIColor { CIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a) }
    static func zeroed(_ i: CIImage) -> CIImage { i.transformed(by: .init(translationX: -i.extent.minX, y: -i.extent.minY)) }

    static func faded(_ i: CIImage, _ a: Double) -> CIImage {
        a >= 0.999 ? i : i.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, a))])
    }

    static func cube(_ i: CIImage, _ d: Data) -> CIImage {
        i.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": ColorMath.size, "inputCubeData": d])
    }

    static func blend(_ top: CIImage, over base: CIImage, _ m: BlendMode) -> CIImage {
        let name: String
        switch m {
        case .normal: return top.composited(over: base)
        case .multiply: name = "CIMultiplyBlendMode"
        case .screen: name = "CIScreenBlendMode"
        case .overlay: name = "CIOverlayBlendMode"
        case .softLight: name = "CISoftLightBlendMode"
        case .hardLight: name = "CIHardLightBlendMode"
        case .add: name = "CILinearDodgeBlendMode"
        case .lighten: name = "CILightenBlendMode"
        case .darken: name = "CIDarkenBlendMode"
        case .difference: name = "CIDifferenceBlendMode"
        case .exclusion: name = "CIExclusionBlendMode"
        case .colorDodge: name = "CIColorDodgeBlendMode"
        case .colorBurn: name = "CIColorBurnBlendMode"
        case .luminosity: name = "CILuminosityBlendMode"
        case .color: name = "CIColorBlendMode"
        }
        return top.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: base])
    }

    static func adjust(_ base: CIImage, _ c: Clip, _ t: Double, _ canvas: CGRect) -> CIImage {
        var img = base
        let local = t - c.start
        if !c.grade.isNeutral { img = cube(img, KeyCache.grade(c.grade)) }
        for fx in c.effects where fx.on { img = effect(fx, img, local) }
        if c.mask.shape != .none { img = masked(img, c.mask) }
        var m = Move()
        if c.motionIn.kind != .none, local < c.motionIn.duration { m.apply(.fade, local / c.motionIn.duration, exit: false) }
        if c.motionOut.kind != .none, c.end - t < c.motionOut.duration { m.apply(.fade, (c.end - t) / c.motionOut.duration, exit: true) }
        return faded(img, c.opacity.at(local) * m.opacity).composited(over: base).cropped(to: canvas)
    }

    static func masked(_ i: CIImage, _ m: Mask) -> CIImage {
        let e = i.extent
        guard e.width > 1, e.height > 1, !e.isInfinite else { return i }
        let centre = CGPoint(x: e.minX + e.width * m.x, y: e.maxY - e.height * m.y)
        let f = max(0.5, m.feather * Double(min(e.width, e.height)) * 0.5)
        let clear = CIImage(color: .init(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: e)
        var shape: CIImage
        let rot = CGAffineTransform(rotationAngle: -m.rotation * .pi / 180)
        switch m.shape {
        case .none: return i
        case .rect, .ellipse:
            let w = max(2, e.width * m.w), h = max(2, e.height * m.h)
            if m.shape == .rect {
                let g = CIFilter.roundedRectangleGenerator()
                g.extent = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
                g.radius = Float(min(w, h) / 2 * m.corner)
                g.color = .white
                shape = g.outputImage ?? clear
            } else {
                let d: CGFloat = 400
                let g = CIFilter.roundedRectangleGenerator()
                g.extent = CGRect(x: -d / 2, y: -d / 2, width: d, height: d)
                g.radius = Float(d / 2)
                g.color = .white
                shape = (g.outputImage ?? clear).transformed(by: .init(scaleX: w / d, y: h / d))
            }
            shape = shape.transformed(by: rot.concatenating(.init(translationX: centre.x, y: centre.y))).composited(over: clear.clampedToExtent())
            if m.feather > 0.001 { shape = shape.applyingGaussianBlur(sigma: f) }
        case .linear, .band:
            func edge(_ offset: CGFloat, _ flip: Bool) -> CIImage {
                let g = CIFilter.linearGradient()
                g.point0 = CGPoint(x: 0, y: offset - f); g.point1 = CGPoint(x: 0, y: offset + f)
                g.color0 = flip ? .white : .black; g.color1 = flip ? .black : .white
                return (g.outputImage ?? clear).transformed(by: rot.concatenating(.init(translationX: centre.x, y: centre.y)))
            }
            if m.shape == .linear { shape = edge(0, false) } else {
                let half = e.height * m.h / 2
                shape = edge(-half, false).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: edge(half, true)])
            }
        }
        shape = shape.cropped(to: e)
        if m.invert { shape = shape.applyingFilter("CIColorInvert") }
        return i.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: shape]).cropped(to: e)
    }

    static func noise(_ x: Double) -> Double { let v = sin(x * 127.1 + 11.7) * 43758.5453; return (v - floor(v)) * 2 - 1 }

    static func channel(_ i: CIImage, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
        i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: r, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
    }

    static func split(_ i: CIImage, dx: CGFloat, dy: CGFloat = 0) -> CIImage {
        let e = i.extent, c = i.clampedToExtent()
        let r = channel(c.transformed(by: .init(translationX: dx, y: dy)), 1, 0, 0), g = channel(c, 0, 1, 0), b = channel(c.transformed(by: .init(translationX: -dx, y: -dy)), 0, 0, 1)
        let sum = r.applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: g])
            .applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: b]).cropped(to: e)
        return sum.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: i]).cropped(to: e)
    }

    static func effect(_ fx: Effect, _ i: CIImage, _ t: Double) -> CIImage {
        let e = i.extent, a = min(max(fx.amount, 0), 1)
        guard e.width > 1, !e.isInfinite, a > 0 || fx.kind == .invert || fx.kind == .mirror else { return i }
        let u = Double(min(e.width, e.height))
        let mid = CIVector(x: e.midX, y: e.midY)
        let soft = i.clampedToExtent()
        func f(_ name: String, _ p: [String: Any], _ src: CIImage) -> CIImage { src.applyingFilter(name, parameters: p).cropped(to: e) }
        func mixed(_ top: CIImage, _ k: Double) -> CIImage { faded(top, k).composited(over: i).cropped(to: e) }
        switch fx.kind {
        case .blur: return soft.applyingGaussianBlur(sigma: a * u * 0.06).cropped(to: e)
        case .sharpen: return f("CIUnsharpMask", [kCIInputRadiusKey: u * 0.0025, kCIInputIntensityKey: a * 2.2], soft)
        case .vignette: return f("CIVignetteEffect", [kCIInputCenterKey: mid, kCIInputRadiusKey: Double(max(e.width, e.height)) * (0.75 - a * 0.35), kCIInputIntensityKey: a, "inputFalloff": 0.6], i)
        case .grain:
            guard let r = CIFilter.randomGenerator().outputImage else { return i }
            let k = max(1, u / 720), step = floor(t * 24)
            let g = r.transformed(by: .init(scaleX: k, y: k)).transformed(by: .init(translationX: -abs(noise(step)) * 400, y: -abs(noise(step + 9)) * 400))
                .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: a * 0.45, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: a * 0.45, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: a * 0.45, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0.5 - a * 0.225, y: 0.5 - a * 0.225, z: 0.5 - a * 0.225, w: 1)]).cropped(to: e)
            return g.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: i]).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: i]).cropped(to: e)
        case .glow: return f("CIBloom", [kCIInputRadiusKey: u * 0.03, kCIInputIntensityKey: a * 1.3], soft)
        case .rgbSplit: return split(i, dx: a * u * 0.03)
        case .glitch:
            let step = floor(t * 12)
            guard noise(step) > 0.1 - a * 0.7 else { return i }
            var out = split(i, dx: noise(step + 3) * a * u * 0.05)
            for k in 0..<4 {
                let s = step * 7 + Double(k), h = e.height * (0.03 + abs(noise(s)) * 0.09)
                let y = e.minY + (e.height - h) * abs(noise(s + 1))
                let band = out.cropped(to: CGRect(x: e.minX, y: y, width: e.width, height: h)).transformed(by: .init(translationX: noise(s + 2) * a * u * 0.2, y: 0))
                out = band.composited(over: out).cropped(to: e)
            }
            return out
        case .vhs:
            var out = split(soft.applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: a * u * 0.004, kCIInputAngleKey: 0]).cropped(to: e), dx: a * u * 0.008)
            out = f("CIColorControls", [kCIInputSaturationKey: 1 + a * 0.35, kCIInputContrastKey: 1 - a * 0.1, kCIInputBrightnessKey: a * 0.03], out)
            let lines = CIFilter.stripesGenerator()
            lines.width = Float(max(1, u / 360)); lines.sharpness = 0.6; lines.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 0.28 * a); lines.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
            if let l = lines.outputImage { out = l.transformed(by: .init(rotationAngle: .pi / 2)).cropped(to: e).applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: out]) }
            return effect(Effect(kind: .grain, amount: a * 0.5), out, t)
        case .shake:
            let s = t * 14, n0 = floor(s), k = s - n0
            func n(_ o: Double) -> Double { noise(n0 + o) * (1 - k) + noise(n0 + 1 + o) * k }
            let z = 1 + a * 0.1
            return i.transformed(by: CGAffineTransform(translationX: -e.midX, y: -e.midY).concatenating(.init(scaleX: z, y: z)).concatenating(.init(rotationAngle: n(50) * a * 0.03))
                .concatenating(.init(translationX: e.midX + n(0) * a * u * 0.04, y: e.midY + n(20) * a * u * 0.04))).cropped(to: e)
        case .zoomBlur: return f("CIZoomBlur", [kCIInputCenterKey: mid, "inputAmount": a * u * 0.05], soft)
        case .motionBlur: return f("CIMotionBlur", [kCIInputRadiusKey: a * u * 0.06, kCIInputAngleKey: 0], soft)
        case .pixelate: return f("CIPixellate", [kCIInputCenterKey: CIVector(x: e.minX, y: e.minY), kCIInputScaleKey: max(2, a * u * 0.08)], soft)
        case .mirror:
            let half = i.cropped(to: CGRect(x: e.minX, y: e.minY, width: e.width / 2, height: e.height))
            return half.transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(.init(translationX: e.midX * 2, y: 0))).composited(over: half).cropped(to: e)
        case .kaleidoscope: return f("CIKaleidoscope", ["inputCount": 3 + Int(a * 9), kCIInputCenterKey: mid, kCIInputAngleKey: t * 0.3], soft)
        case .halftone: return mixed(f("CICMYKHalftone", [kCIInputCenterKey: mid, kCIInputWidthKey: max(3, u * 0.012), kCIInputSharpnessKey: 0.7], soft), a)
        case .comic: return mixed(f("CIComicEffect", [:], i), a)
        case .edges: return mixed(f("CIEdges", [kCIInputIntensityKey: 2 + a * 8], soft).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: i]), min(1, a * 1.5))
        case .posterize: return f("CIColorPosterize", ["inputLevels": 14 - a * 12], i)
        case .invert: return mixed(f("CIColorInvert", [:], i), max(a, 0.01))
        case .strobe: return Int(t * (4 + a * 12)) % 2 == 0 ? i : f("CIColorControls", [kCIInputBrightnessKey: -a, kCIInputSaturationKey: 1], i)
        case .pulse:
            let z = 1 + a * 0.25 * pow(max(0, cos(t * 2 * .pi * 2)), 6)
            return i.transformed(by: CGAffineTransform(translationX: -e.midX, y: -e.midY).concatenating(.init(scaleX: z, y: z)).concatenating(.init(translationX: e.midX, y: e.midY))).cropped(to: e)
        }
    }

    static func transition(_ k: TransitionKind, _ a: CIImage, _ b: CIImage, _ f: Double, _ r: CGRect, _ t: Double) -> CIImage {
        let p = min(max(f, 0), 1), s = p * p * (3 - 2 * p)
        let w = r.width, h = r.height
        func flat(_ v: Double) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v)).cropped(to: r) }
        func mix(_ x: CIImage, _ y: CIImage, _ m: Double) -> CIImage { faded(y, m).composited(over: x).cropped(to: r) }
        func shift(_ i: CIImage, _ x: CGFloat, _ y: CGFloat) -> CIImage { i.transformed(by: .init(translationX: x, y: y)) }
        func turn(_ i: CIImage, _ z: CGFloat, _ g: CGFloat = 0) -> CIImage {
            i.transformed(by: CGAffineTransform(translationX: -r.midX, y: -r.midY).concatenating(.init(scaleX: z, y: z)).concatenating(.init(rotationAngle: g)).concatenating(.init(translationX: r.midX, y: r.midY))).cropped(to: r)
        }
        switch k {
        case .none, .dissolve: return mix(a, b, p)
        case .fadeBlack: return p < 0.5 ? mix(a, flat(0), p * 2) : mix(flat(0), b, p * 2 - 1)
        case .fadeWhite: return p < 0.5 ? mix(a, flat(1), p * 2) : mix(flat(1), b, p * 2 - 1)
        case .wipeLeft: return b.cropped(to: CGRect(x: w * (1 - s), y: 0, width: w * s, height: h)).composited(over: a)
        case .wipeRight: return b.cropped(to: CGRect(x: 0, y: 0, width: w * s, height: h)).composited(over: a)
        case .wipeUp: return b.cropped(to: CGRect(x: 0, y: 0, width: w, height: h * s)).composited(over: a)
        case .wipeDown: return b.cropped(to: CGRect(x: 0, y: h * (1 - s), width: w, height: h * s)).composited(over: a)
        case .slideLeft: return shift(b, w * (1 - s), 0).composited(over: a).cropped(to: r)
        case .slideRight: return shift(b, -w * (1 - s), 0).composited(over: a).cropped(to: r)
        case .pushLeft: return shift(b, w * (1 - s), 0).composited(over: shift(a, -w * s, 0)).composited(over: flat(0)).cropped(to: r)
        case .pushUp: return shift(b, 0, -h * (1 - s)).composited(over: shift(a, 0, h * s)).composited(over: flat(0)).cropped(to: r)
        case .zoomIn: return mix(turn(a, 1 + 1.6 * s), turn(b, 0.55 + 0.45 * s), min(1, max(0, (p - 0.3) / 0.4)))
        case .spin: return p < 0.5 ? turn(a.clampedToExtent(), 1 + s, s * .pi) : turn(b.clampedToExtent(), 2 - s, (s - 1) * .pi)
        case .blur:
            let g = sin(p * .pi) * Double(h) * 0.03
            return mix(a, b, s).clampedToExtent().applyingGaussianBlur(sigma: g).cropped(to: r)
        case .iris:
            let m = Mask(shape: .ellipse, x: 0.5, y: 0.5, w: s * 1.5 * hypot(w, h) / w, h: s * 1.5 * hypot(w, h) / h, feather: 0.03)
            return masked(b, m).composited(over: a).cropped(to: r)
        case .pixelate: return effect(Effect(kind: .pixelate, amount: max(0.02, sin(p * .pi))), p < 0.5 ? a : b, t)
        case .glitch: return effect(Effect(kind: .glitch, amount: 1), split(noise(floor(p * 9)) + p * 2 - 1 > 0 ? b : a, dx: sin(p * .pi) * w * 0.05), t)
        case .lightLeak:
            let m = mix(a, b, s)
            return m.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: pow(sin(p * .pi), 3) * 0.9]).cropped(to: r)
        }
    }
}

/// Keeps recent colour tables so they're only worked out when a setting changes.
enum KeyCache {
    private static let store: NSCache<NSString, NSData> = { let c = NSCache<NSString, NSData>(); c.countLimit = 48; return c }()
    private static func get(_ key: String, _ make: () -> [Float]) -> Data {
        if let d = store.object(forKey: key as NSString) { return d as Data }
        let d = make().withUnsafeBufferPointer { Data(buffer: $0) }
        store.setObject(d as NSData, forKey: key as NSString)
        return d
    }
    static func grade(_ g: Grade) -> Data { get("g\(g.hashValue)") { ColorMath.cube(g, lut: LUTLibrary.lut(g.look)) } }
    static func key(_ k: ChromaKey) -> Data { get("k\(k.hashValue)") { ColorMath.keyCube(k) } }
}
