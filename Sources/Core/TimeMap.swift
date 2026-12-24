import Foundation

/// Converts between media time and timeline time, including speed ramps.
enum TimeMap {
    static let slices = 24

    static func speedAt(_ f: Double, speed: Double, ramp: [Double]) -> Double {
        guard ramp.count > 1 else { return clampSpeed(speed) }
        let p = min(max(f, 0), 1) * Double(ramp.count - 1)
        let i = min(Int(p), ramp.count - 2)
        return clampSpeed(ramp[i] + (ramp[i + 1] - ramp[i]) * (p - Double(i)))
    }

    static func clampSpeed(_ s: Double) -> Double { min(max(s, 0.05), 20) }

    static func duration(_ src: Double, speed: Double, ramp: [Double]) -> Double {
        guard ramp.count > 1 else { return src / clampSpeed(speed) }
        let step = src / Double(slices)
        return (0..<slices).reduce(0) { $0 + step / speedAt((Double($1) + 0.5) / Double(slices), speed: speed, ramp: ramp) }
    }

    /// (source offset, source length, timeline offset, timeline length) for each constant-speed piece.
    static func pieces(_ src: Double, speed: Double, ramp: [Double]) -> [(Double, Double, Double, Double)] {
        guard ramp.count > 1 else { return [(0, src, 0, src / clampSpeed(speed))] }
        let step = src / Double(slices)
        var out: [(Double, Double, Double, Double)] = [], t = 0.0
        for i in 0..<slices {
            let d = step / speedAt((Double(i) + 0.5) / Double(slices), speed: speed, ramp: ramp)
            out.append((Double(i) * step, step, t, d))
            t += d
        }
        return out
    }

    /// Seconds into the used media at `t` seconds after the clip starts.
    static func source(_ t: Double, src: Double, speed: Double, ramp: [Double]) -> Double {
        for (s, sl, tl, d) in pieces(src, speed: speed, ramp: ramp) where t < tl + d {
            return s + (t - tl) / d * sl
        }
        return src
    }

    /// Speed points for part of a ramp.
    static func subRamp(_ ramp: [Double], _ a: Double, _ b: Double) -> [Double] {
        guard ramp.count > 1 else { return [] }
        return (0..<ramp.count).map { speedAt(a + (b - a) * Double($0) / Double(ramp.count - 1), speed: 1, ramp: ramp) }
    }
}

extension Clip {
    /// Media time (seconds from the start of the file) at timeline time `t`.
    func mediaTime(_ t: Double) -> Double {
        sourceIn + (isTimed ? TimeMap.source(t - start, src: sourceDuration, speed: speed, ramp: ramp) : t - start)
    }
    var averageSpeed: Double { isTimed ? sourceDuration / max(1e-9, duration) : 1 }
}
