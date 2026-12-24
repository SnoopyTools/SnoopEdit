import Foundation

/// All colour grading is baked into one 3D lookup table, so preview and export match exactly.
enum ColorMath {
    static let size = 32

    static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    static func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }

    /// RGB push for a colour wheel position.
    static func wheelRGB(_ w: Wheel) -> (Double, Double, Double) {
        let r = w.x, g = -0.5 * w.x + 0.866 * w.y, b = -0.5 * w.x - 0.866 * w.y
        return (r, g, b)
    }

    static func curve(_ x: Double, _ p: [Double]) -> Double {
        guard p.count > 1 else { return x }
        let n = p.count - 1
        let f = clamp(x) * Double(n)
        let i = min(Int(f), n - 1), t = f - Double(i)
        let p1 = p[i], p2 = p[i + 1]
        let p0 = i > 0 ? p[i - 1] : 2 * p1 - p2, p3 = i + 2 <= n ? p[i + 2] : 2 * p2 - p1
        let m1 = (p2 - p0) / 2, m2 = (p3 - p1) / 2
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * p1 + (t3 - 2 * t2 + t) * m1 + (-2 * t3 + 3 * t2) * p2 + (t3 - t2) * m2
    }

    static func apply(_ g: Grade, _ r0: Double, _ g0: Double, _ b0: Double) -> (Double, Double, Double) {
        var c = [r0, g0, b0]
        let ex = pow(2, g.exposure * 2 / 2.2)
        c = c.map { $0 * ex }
        // White balance
        c[0] *= 1 + g.temperature * 0.25 + g.tint * 0.08
        c[1] *= 1 - g.tint * 0.18
        c[2] *= 1 - g.temperature * 0.25 + g.tint * 0.08
        // Tonal ranges
        let y = clamp(luma(c[0], c[1], c[2]))
        let sh = pow(1 - y, 3) * y * 4, hi = pow(y, 3) * (1 - y) * 4
        let add = g.shadows * sh * 0.5 + g.highlights * hi * 0.5 + g.blacks * pow(1 - y, 6) * 0.2 + g.whites * pow(y, 4) * 0.2
        c = c.map { $0 + add }
        // Contrast around middle grey
        if g.contrast != 0 {
            let k = g.contrast >= 0 ? 1 + g.contrast * 1.2 : 1 + g.contrast * 0.8
            c = c.map { ($0 - 0.45) * k + 0.45 }
        }
        // Hue, saturation, vibrance
        if g.hue != 0 {
            let a = g.hue * .pi, cs = cos(a), sn = sin(a), r = c[0], gg = c[1], b = c[2]
            c = [r * (0.213 + cs * 0.787 - sn * 0.213) + gg * (0.715 - cs * 0.715 - sn * 0.715) + b * (0.072 - cs * 0.072 + sn * 0.928),
                 r * (0.213 - cs * 0.213 + sn * 0.143) + gg * (0.715 + cs * 0.285 + sn * 0.140) + b * (0.072 - cs * 0.072 - sn * 0.283),
                 r * (0.213 - cs * 0.213 - sn * 0.787) + gg * (0.715 - cs * 0.715 + sn * 0.715) + b * (0.072 + cs * 0.928 + sn * 0.072)]
        }
        let y2 = luma(c[0], c[1], c[2])
        let sat = (c.max() ?? 0) - (c.min() ?? 0)
        let s = (1 + g.saturation) * (1 + g.vibrance * (1 - clamp(sat)) * 0.8)
        c = c.map { y2 + ($0 - y2) * s }
        // Lift / gamma / gain
        let l = wheelRGB(g.lift), m = wheelRGB(g.gamma), n = wheelRGB(g.gain)
        let lv = [l.0, l.1, l.2], mv = [m.0, m.1, m.2], nv = [n.0, n.1, n.2]
        for i in 0..<3 {
            var x = c[i] * (1 + nv[i] * 0.4 + g.gain.level * 0.5)
            x += (lv[i] * 0.2 + g.lift.level * 0.25) * (1 - clamp(x))
            let e = pow(2, -(mv[i] * 0.6 + g.gamma.level))
            c[i] = x > 0 ? pow(x, e) : x
        }
        if g.fade > 0 { c = c.map { $0 * (1 - g.fade * 0.2) + g.fade * 0.14 } }
        c = c.map { curve(clamp($0), g.curve) }
        c = c.map(clamp)
        return (c[0], c[1], c[2])
    }

    static let looks: [(String, Grade)] = {
        func make(_ f: (inout Grade) -> Void) -> Grade { var g = Grade(); f(&g); return g }
        return [
            ("Teal & Orange", make { $0.contrast = 0.15; $0.saturation = 0.1; $0.lift = Wheel(x: -0.35, y: -0.12); $0.gain = Wheel(x: 0.28, y: 0.02) }),
            ("Blockbuster", make { $0.contrast = 0.3; $0.saturation = -0.15; $0.lift = Wheel(x: -0.2, y: -0.2, level: -0.06); $0.gain = Wheel(x: 0.15, y: 0.03) }),
            ("Golden hour", make { $0.temperature = 0.45; $0.exposure = 0.08; $0.highlights = 0.2; $0.saturation = 0.12 }),
            ("Moonlight", make { $0.temperature = -0.5; $0.exposure = -0.25; $0.contrast = 0.15; $0.saturation = -0.25 }),
            ("Faded film", make { $0.fade = 0.7; $0.contrast = 0.05; $0.saturation = -0.18; $0.temperature = 0.1 }),
            ("Retro print", make { $0.fade = 0.35; $0.tint = -0.15; $0.temperature = 0.3; $0.saturation = -0.1; $0.curve = [0.03, 0.22, 0.52, 0.79, 0.96] }),
            ("Bleach", make { $0.contrast = 0.45; $0.saturation = -0.55 }),
            ("Vivid", make { $0.saturation = 0.3; $0.vibrance = 0.4; $0.contrast = 0.12 }),
            ("Mono", make { $0.saturation = -1; $0.contrast = 0.15 }),
            ("Noir", make { $0.saturation = -1; $0.contrast = 0.6; $0.blacks = -0.5 }),
            ("Sepia", make { $0.saturation = -1; $0.gain = Wheel(x: 0.35, y: 0.08); $0.gamma = Wheel(x: 0.18, y: 0.05); $0.fade = 0.2 }),
            ("Cyber", make { $0.contrast = 0.25; $0.saturation = 0.25; $0.lift = Wheel(x: 0.1, y: -0.5); $0.gain = Wheel(x: -0.25, y: -0.1) }),
        ]
    }()

    /// Red changes fastest, as Core Image expects.
    static func cube(_ g: Grade, lut: CubeLUT? = nil) -> [Float] {
        let n = size
        var out = [Float](repeating: 1, count: n * n * n * 4)
        let look = lut == nil ? looks.first { $0.0 == g.look }?.1 : nil
        let mix = clamp(g.lookAmount)
        var o = 0
        for b in 0..<n { for gr in 0..<n { for r in 0..<n {
            let d = Double(n - 1)
            var c = apply(g, Double(r) / d, Double(gr) / d, Double(b) / d)
            if mix > 0 {
                var l: (Double, Double, Double)?
                if let lut { l = lut.sample(c.0, c.1, c.2) } else if let look { l = apply(look, c.0, c.1, c.2) }
                if let l { c = (c.0 + (l.0 - c.0) * mix, c.1 + (l.1 - c.1) * mix, c.2 + (l.2 - c.2) * mix) }
            }
            out[o] = Float(c.0); out[o + 1] = Float(c.1); out[o + 2] = Float(c.2)
            o += 4
        } } }
        return out
    }

    // MARK: Green screen

    static func chroma(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double) {
        (-0.1146 * r - 0.3854 * g + 0.5 * b, 0.5 * r - 0.4542 * g - 0.0458 * b)
    }

    /// Alpha and spill-corrected colour for one pixel.
    static func keyed(_ k: ChromaKey, _ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double, Double) {
        let kc = chroma(k.color.r, k.color.g, k.color.b), c = chroma(r, g, b)
        let kl = max(0.05, hypot(kc.0, kc.1))
        let along = (c.0 * kc.0 + c.1 * kc.1) / kl
        // Anything as saturated as the key colour, in the same direction, counts as key.
        let side = abs(c.0 * kc.1 - c.1 * kc.0) / kl
        // Darker or paler shades of the key colour are forgiven along its own direction.
        let d = along > kl ? side : hypot(side, (kl - along) * 0.6)
        let lo = k.tolerance * 0.55, hi = lo + max(0.005, k.softness * 0.5)
        let x = clamp((d - lo) / (hi - lo))
        let a = x * x * (3 - 2 * x)
        var out = (r, g, b)
        if along > 0, k.spill > 0 {
            let cut = along * k.spill, y = luma(r, g, b)
            let cb = c.0 - kc.0 / kl * cut, cr = c.1 - kc.1 / kl * cut
            out = (clamp(y + 1.5748 * cr), clamp(y - 0.1873 * cb - 0.4681 * cr), clamp(y + 1.8556 * cb))
        }
        return (out.0, out.1, out.2, a)
    }

    static func keyCube(_ k: ChromaKey) -> [Float] {
        let n = size, d = Double(n - 1)
        var out = [Float](repeating: 0, count: n * n * n * 4)
        var o = 0
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = keyed(k, Double(r) / d, Double(g) / d, Double(b) / d)
            out[o] = Float(c.0 * c.3); out[o + 1] = Float(c.1 * c.3); out[o + 2] = Float(c.2 * c.3); out[o + 3] = Float(c.3)
            o += 4
        } } }
        return out
    }
}

/// An imported .cube file.
struct CubeLUT {
    var size: Int
    var data: [Float]       // rgb triples, red fastest

    init?(_ text: String) {
        var n = 0
        var v: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let f = p.first, !f.hasPrefix("#") else { continue }
            if f == "LUT_3D_SIZE", p.count > 1 { n = Int(p[1]) ?? 0; continue }
            if p.count >= 3, let a = Float(p[0]), let b = Float(p[1]), let c = Float(p[2]) { v += [a, b, c] }
        }
        guard (2...128).contains(n), v.count == n * n * n * 3 else { return nil }
        size = n; data = v
    }

    func sample(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let m = Double(size - 1)
        let x = ColorMath.clamp(r) * m, y = ColorMath.clamp(g) * m, z = ColorMath.clamp(b) * m
        let xi = min(Int(x), size - 2), yi = min(Int(y), size - 2), zi = min(Int(z), size - 2)
        let fx = x - Double(xi), fy = y - Double(yi), fz = z - Double(zi)
        var out = [0.0, 0.0, 0.0]
        for c in 0..<8 {
            let dx = c & 1, dy = (c >> 1) & 1, dz = c >> 2
            let w = (dx == 1 ? fx : 1 - fx) * (dy == 1 ? fy : 1 - fy) * (dz == 1 ? fz : 1 - fz)
            let o = ((zi + dz) * size * size + (yi + dy) * size + xi + dx) * 3
            for k in 0..<3 { out[k] += w * Double(data[o + k]) }
        }
        return (out[0], out[1], out[2])
    }
}
