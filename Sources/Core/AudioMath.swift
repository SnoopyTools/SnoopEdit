import Foundation

/// Volume over time for a clip, as straight-line pieces for the audio mixer.
enum Envelope {
    struct Ramp: Equatable { var t0: Double; var t1: Double; var v0: Double; var v1: Double }

    /// `duck` holds the ranges (timeline seconds) where a voice is playing.
    static func ramps(clip c: Clip, trackVolume: Double, crossIn: Double = 0, crossOut: Double = 0,
                      duck: [(Double, Double)] = [], duckAmount: Double = 0) -> [Ramp] {
        let d = c.duration
        guard d > 0 else { return [] }
        let fi = max(c.fadeIn, crossIn), fo = max(c.fadeOut, crossOut)
        let slope = 0.25
        var pts: Set<Double> = [0, d]
        if fi > 0 { pts.formUnion([min(fi, d)]) }
        if fo > 0 { pts.formUnion([max(0, d - fo)]) }
        let ks = c.volume.keys.map(\.t)
        for (a, b) in zip(ks, ks.dropFirst()) { for i in 0...8 { pts.insert(a + (b - a) * Double(i) / 8) } }
        pts.formUnion(ks)
        for (a, b) in duck { pts.formUnion([a - slope, a, b, b + slope].map { $0 - c.start }) }
        let ts = pts.filter { $0 >= 0 && $0 <= d }.sorted()
        func level(_ t: Double) -> Double {
            var v = c.volume.at(t) * trackVolume
            if fi > 0 { v *= min(1, max(0, t / fi)) }
            if fo > 0 { v *= min(1, max(0, (d - t) / fo)) }
            if duckAmount > 0 {
                var k = 0.0
                for (a, b) in duck {
                    let x = t + c.start
                    if x >= a && x <= b { k = 1 } else if x > a - slope && x < a { k = max(k, (x - a + slope) / slope) }
                    else if x > b && x < b + slope { k = max(k, (b + slope - x) / slope) }
                }
                v *= 1 - k * duckAmount
            }
            return max(0, v)
        }
        return zip(ts, ts.dropFirst()).filter { $1 - $0 > 1e-6 }.map { Ramp(t0: c.start + $0, t1: c.start + $1, v0: level($0), v1: level($1)) }
    }

    static func merged(_ r: [(Double, Double)], gap: Double = 0.6) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for x in r.sorted(by: { $0.0 < $1.0 }) {
            if let l = out.last, x.0 <= l.1 + gap { out[out.count - 1].1 = max(l.1, x.1) } else { out.append(x) }
        }
        return out
    }
}

struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0

    mutating func run(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    private mutating func set(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) {
        self.b0 = Float(b0 / a0); self.b1 = Float(b1 / a0); self.b2 = Float(b2 / a0); self.a1 = Float(a1 / a0); self.a2 = Float(a2 / a0)
    }

    // Standard audio-EQ biquad formulas.
    mutating func highPass(_ f: Double, _ sr: Double) {
        let w = 2 * Double.pi * f / sr, c = cos(w), al = sin(w) / 1.4142
        set((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al)
    }
    mutating func peak(_ f: Double, _ db: Double, _ sr: Double, q: Double = 0.7) {
        let a = pow(10, db / 40), w = 2 * Double.pi * f / sr, c = cos(w), al = sin(w) / (2 * q)
        set(1 + al * a, -2 * c, 1 - al * a, 1 + al / a, -2 * c, 1 - al / a)
    }
    mutating func shelf(_ f: Double, _ db: Double, _ sr: Double, high: Bool) {
        let a = pow(10, db / 40), w = 2 * Double.pi * f / sr, s = sin(w), al = s / 2 * 1.4142, r = 2 * a.squareRoot() * al
        let c = high ? -cos(w) : cos(w), k: Double = high ? -1 : 1
        set(a * ((a + 1) - (a - 1) * c + r), k * 2 * a * ((a - 1) - (a + 1) * c), a * ((a + 1) - (a - 1) * c - r),
            (a + 1) + (a - 1) * c + r, k * -2 * ((a - 1) + (a + 1) * c), (a + 1) + (a - 1) * c - r)
    }
}

/// The channel strip: low cut, 3-band EQ, noise gate, compressor.
struct StripDSP {
    private var filters: [[Biquad]] = []
    private var env: Float = 0, gateGain: Float = 1, compGain: Float = 1
    private var strip = Strip()
    private var rate = 0.0

    mutating func configure(_ s: Strip, rate sr: Double, channels: Int) {
        guard s != strip || sr != rate || filters.count != channels else { return }
        strip = s; rate = sr
        let old = filters
        filters = (0..<channels).map { ch in
            var f = [Biquad](repeating: Biquad(), count: 4)
            if s.lowCut > 0 { f[0].highPass(s.lowCut, sr) }
            if s.low != 0 { f[1].shelf(160, s.low, sr, high: false) }
            if s.mid != 0 { f[2].peak(1200, s.mid, sr) }
            if s.high != 0 { f[3].shelf(6000, s.high, sr, high: true) }
            if ch < old.count { for i in 0..<4 { f[i].z1 = old[ch][i].z1; f[i].z2 = old[ch][i].z2 } }
            return f
        }
    }

    mutating func process(_ ch: [UnsafeMutablePointer<Float>], frames: Int, gain: Float) {
        let n = min(ch.count, filters.count)
        guard n > 0 else { return }
        let sr = Float(max(rate, 8000))
        let att = 1 - exp(-1 / (0.005 * sr)), rel = 1 - exp(-1 / (0.12 * sr))
        let gateOn = strip.gate > 0, compOn = strip.compress > 0
        let threshold = Float(pow(10, (-62 + strip.gate * 34) / 20))
        let compT = Float(pow(10, (-10 - strip.compress * 20) / 20)), ratio = Float(1 + strip.compress * 5)
        let makeup = Float(pow(10, strip.compress * 9 / 20))
        for i in 0..<frames {
            var peak: Float = 0
            for c in 0..<n {
                var x = ch[c][i]
                for f in 0..<4 { x = filters[c][f].run(x) }
                ch[c][i] = x
                peak = max(peak, abs(x))
            }
            env += (peak - env) * (peak > env ? att : rel)
            var g: Float = 1
            if gateOn {
                let want: Float = env > threshold ? 1 : max(0.05, (env / threshold) * (env / threshold))
                gateGain += (want - gateGain) * (want > gateGain ? att : rel)
                g *= gateGain
            }
            if compOn {
                let want: Float = env > compT ? pow(env / compT, 1 / ratio - 1) : 1
                compGain += (want - compGain) * (want < compGain ? att : rel)
                g *= compGain * makeup
            }
            for c in 0..<n { ch[c][i] *= g * gain }
        }
    }
}
