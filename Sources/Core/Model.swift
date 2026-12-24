import Foundation

// MARK: Basic values

struct RGBA: Codable, Hashable {
    var r: Double, g: Double, b: Double, a: Double
    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    static let white = RGBA(1, 1, 1), black = RGBA(0, 0, 0), clear = RGBA(0, 0, 0, 0)
    static let amber = RGBA(1, 0.69, 0), cyan = RGBA(0.18, 0.77, 1)
}

enum Ease: String, Codable, CaseIterable, Identifiable {
    case linear = "Linear", easeInOut = "Smooth", easeIn = "Ease in", easeOut = "Ease out", hold = "Hold"
    var id: String { rawValue }
    func apply(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        switch self {
        case .linear: return t
        case .easeInOut: return t * t * (3 - 2 * t)
        case .easeIn: return t * t
        case .easeOut: return 1 - (1 - t) * (1 - t)
        case .hold: return 0
        }
    }
}

/// A keyframe: `t` is seconds from the start of the clip on the timeline.
struct Key: Codable, Hashable {
    var t: Double
    var v: Double
    var ease: Ease = .easeInOut
}

/// A number that can be fixed or keyframed.
struct Anim: Codable, Hashable {
    var base: Double
    var keys: [Key] = []
    init(_ v: Double) { base = v }

    var isAnimated: Bool { !keys.isEmpty }

    func at(_ t: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return base }
        if t <= first.t { return first.v }
        if t >= last.t { return last.v }
        for i in 1..<keys.count where t < keys[i].t {
            let a = keys[i - 1], b = keys[i]
            return a.v + (b.v - a.v) * a.ease.apply((t - a.t) / max(1e-9, b.t - a.t))
        }
        return last.v
    }

    /// Changes the value: edits/adds a key when animated, otherwise the fixed value.
    mutating func set(_ v: Double, at t: Double) {
        if keys.isEmpty { base = v } else { putKey(v, at: t) }
    }

    mutating func putKey(_ v: Double, at t: Double, tolerance: Double = 0.02) {
        if let i = keys.firstIndex(where: { abs($0.t - t) <= tolerance }) {
            keys[i].v = v
        } else {
            keys.append(Key(t: t, v: v))
            keys.sort { $0.t < $1.t }
        }
    }

    mutating func removeKey(at t: Double, tolerance: Double = 0.02) {
        guard let i = keys.firstIndex(where: { abs($0.t - t) <= tolerance }) else { return }
        let v = keys[i].v
        keys.remove(at: i)
        if keys.isEmpty { base = v }
    }

    func hasKey(at t: Double, tolerance: Double = 0.02) -> Bool { keys.contains { abs($0.t - t) <= tolerance } }

    /// The part from `a` to `b`, with times measured from `a`.
    func slice(_ a: Double, _ b: Double) -> Anim {
        guard isAnimated else { return self }
        var out = Anim(at(a))
        out.keys = keys.filter { $0.t > a + 1e-6 && $0.t < b - 1e-6 }.map { Key(t: $0.t - a, v: $0.v, ease: $0.ease) }
        let easeAt = keys.last { $0.t <= a + 1e-6 }?.ease ?? .easeInOut
        out.keys.insert(Key(t: 0, v: at(a), ease: easeAt), at: 0)
        out.keys.append(Key(t: b - a, v: at(b)))
        return out
    }

    func scaledTime(_ k: Double) -> Anim {
        var out = self
        out.keys = keys.map { Key(t: $0.t * k, v: $0.v, ease: $0.ease) }
        return out
    }
}

// MARK: Looks

enum BlendMode: String, Codable, CaseIterable, Identifiable {
    case normal = "Normal", multiply = "Multiply", screen = "Screen", overlay = "Overlay", softLight = "Soft light"
    case hardLight = "Hard light", add = "Add", lighten = "Lighten", darken = "Darken", difference = "Difference"
    case exclusion = "Exclusion", colorDodge = "Dodge", colorBurn = "Burn", luminosity = "Luminosity", color = "Colour"
    var id: String { rawValue }
}

enum EffectKind: String, Codable, CaseIterable, Identifiable {
    case blur = "Blur", sharpen = "Sharpen", vignette = "Vignette", grain = "Film grain", glow = "Glow"
    case rgbSplit = "RGB split", glitch = "Glitch", vhs = "VHS", shake = "Shake", zoomBlur = "Zoom blur"
    case motionBlur = "Motion blur", pixelate = "Pixelate", mirror = "Mirror", kaleidoscope = "Kaleidoscope"
    case halftone = "Halftone", comic = "Comic", edges = "Neon edges", posterize = "Posterise", invert = "Invert"
    case strobe = "Strobe", pulse = "Pulse zoom"
    var id: String { rawValue }
}

struct Effect: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: EffectKind
    var amount: Double = 0.5
    var on: Bool = true
}

struct Wheel: Codable, Hashable {
    var x: Double = 0, y: Double = 0, level: Double = 0     // x/y: colour direction, level: brightness, each -1...1
    var isNeutral: Bool { x == 0 && y == 0 && level == 0 }
}

struct Grade: Codable, Hashable {
    var exposure = 0.0, contrast = 0.0, saturation = 0.0, vibrance = 0.0
    var temperature = 0.0, tint = 0.0, hue = 0.0
    var highlights = 0.0, shadows = 0.0, whites = 0.0, blacks = 0.0, fade = 0.0
    var lift = Wheel(), gamma = Wheel(), gain = Wheel()
    var curve: [Double] = [0, 0.25, 0.5, 0.75, 1]
    var look: String = ""            // built-in look, or "file:<name>" for an imported LUT
    var lookAmount: Double = 1
    static let neutral = Grade()
    var isNeutral: Bool { self == Grade.neutral }
}

struct ChromaKey: Codable, Hashable {
    var on = false
    var color = RGBA(0.1, 0.8, 0.2)
    var tolerance = 0.35, softness = 0.15, spill = 0.6
}

enum MaskShape: String, Codable, CaseIterable, Identifiable {
    case none = "None", rect = "Box", ellipse = "Circle", linear = "Line", band = "Band"
    var id: String { rawValue }
}

struct Mask: Codable, Hashable {
    var shape: MaskShape = .none
    var x = 0.5, y = 0.5, w = 0.6, h = 0.6, rotation = 0.0, feather = 0.05, corner = 0.0
    var invert = false
}

struct Crop: Codable, Hashable {
    var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0
    var isNone: Bool { left == 0 && top == 0 && right == 0 && bottom == 0 }
}

enum TransitionKind: String, Codable, CaseIterable, Identifiable {
    case none = "Cut", dissolve = "Dissolve", fadeBlack = "Dip to black", fadeWhite = "Dip to white"
    case wipeLeft = "Wipe left", wipeRight = "Wipe right", wipeUp = "Wipe up", wipeDown = "Wipe down"
    case slideLeft = "Slide left", slideRight = "Slide right", pushLeft = "Push left", pushUp = "Push up"
    case zoomIn = "Zoom through", spin = "Spin", blur = "Blur", iris = "Iris", pixelate = "Pixelate", glitch = "Glitch"
    case lightLeak = "Flash"
    var id: String { rawValue }
}

struct Transition: Codable, Hashable {
    var kind: TransitionKind = .none
    var duration = 0.5
}

enum MotionKind: String, Codable, CaseIterable, Identifiable {
    case none = "None", fade = "Fade", pop = "Pop", bounce = "Bounce", zoom = "Zoom", spin = "Spin", blur = "Blur"
    case slideLeft = "From left", slideRight = "From right", slideUp = "From bottom", slideDown = "From top"
    var id: String { rawValue }
}

struct Motion: Codable, Hashable {
    var kind: MotionKind = .none
    var duration = 0.3
}

// MARK: Text

enum WordMode: String, Codable, CaseIterable, Identifiable {
    case none = "Static", highlight = "Highlight", box = "Box", reveal = "Build up", oneWord = "One word", typewriter = "Typewriter"
    var id: String { rawValue }
}

enum TextAlign: String, Codable, CaseIterable { case left, center, right }

struct TextStyle: Codable, Hashable {
    var text = "Your text"
    var font = "HelveticaNeue-Bold"
    var size = 0.06                     // of canvas height
    var color = RGBA.white
    var strokeColor = RGBA.black
    var stroke = 0.0                    // of font size
    var shadow = 0.4
    var glow = 0.0
    var background = RGBA(0, 0, 0, 0)
    var corner = 0.25
    var align: TextAlign = .center
    var letterSpacing = 0.0             // of font size
    var lineSpacing = 0.0               // of font size
    var uppercase = false
    var width = 0.86                    // of canvas width
    var wordMode: WordMode = .none
    var accent = RGBA.amber
}

// MARK: Clips, tracks, project

enum ClipKind: String, Codable { case video, image, text, audio, adjustment, solid }

struct Clip: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: ClipKind = .video
    var name = ""
    var media = ""                      // file name inside the project's media folder
    var start = 0.0                     // seconds on the timeline
    var sourceIn = 0.0                  // seconds into the media
    var sourceDuration = 3.0            // seconds of media used
    var mediaLength = 0.0               // full media length (0 = no limit)
    var hasAudio = false
    var speed = 1.0
    var ramp: [Double] = []             // speed points spread evenly over the clip; empty = constant speed
    var keepPitch = true

    var x = Anim(0), y = Anim(0)        // offset from centre, in canvas widths / heights
    var scale = Anim(1), rotation = Anim(0), opacity = Anim(1), volume = Anim(1)
    var fill = false
    var flipH = false, flipV = false
    var crop = Crop()
    var blend: BlendMode = .normal
    var grade = Grade()
    var effects: [Effect] = []
    var key = ChromaKey()
    var mask = Mask()
    var transition = Transition()       // into this clip, from the previous clip on the main track
    var motionIn = Motion(), motionOut = Motion()
    var fadeIn = 0.0, fadeOut = 0.0
    var muted = false
    var text = TextStyle()
    var solid = RGBA(0.1, 0.1, 0.12)

    var isTimed: Bool { kind == .video || kind == .audio }
    var duration: Double { isTimed ? TimeMap.duration(sourceDuration, speed: speed, ramp: ramp) : sourceDuration }
    var end: Double { start + duration }
    var isVisual: Bool { kind != .audio }
    func contains(_ t: Double) -> Bool { t >= start - 1e-6 && t < end - 1e-6 }
}

enum TrackKind: String, Codable { case main, overlay, text, audio }

/// Channel-strip settings for a track.
struct Strip: Codable, Hashable {
    var volume = 1.0
    var low = 0.0, mid = 0.0, high = 0.0     // dB
    var lowCut = 0.0                          // Hz, 0 = off
    var gate = 0.0                            // 0...1 noise reduction
    var compress = 0.0                        // 0...1
    var needsProcessing: Bool { low != 0 || mid != 0 || high != 0 || lowCut > 0 || gate > 0 || compress > 0 }
}

struct Track: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: TrackKind
    var name: String
    var muted = false, hidden = false, locked = false
    var duckUnder = false               // this track gets quieter while a voice track plays
    var isVoice = false
    var strip = Strip()
    var clips: [Clip] = []
}

struct Marker: Codable, Hashable { var t: Double; var name = "" }

struct Project: Codable, Hashable, Identifiable {
    var id = UUID()
    var name = "New project"
    var created = Date(), modified = Date()
    var width = 1080, height = 1920
    var fps = 30
    var background = RGBA.black
    var blurBackground = false
    var linkLayers = true               // layers follow the main clip they sit over
    var duckAmount = 0.7
    var masterVolume = 1.0
    /// Bottom to top. The first track is always the main track.
    var tracks: [Track] = [Track(kind: .main, name: "Main")]
    var markers: [Marker] = []

    var duration: Double { tracks.flatMap(\.clips).map(\.end).max() ?? 0 }
    var isEmpty: Bool { tracks.allSatisfy { $0.clips.isEmpty } }
    func q(_ t: Double) -> Double { (t * Double(fps)).rounded() / Double(fps) }
    var frame: Double { 1 / Double(fps) }
}

// MARK: Saving

enum ProjectFile {
    static func encode(_ p: Project) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(p)
    }

    /// Fills in anything missing from older files with defaults, so projects survive app updates.
    static func decode(_ data: Data) throws -> Project {
        if let p = try? JSONDecoder().decode(Project.self, from: data) { return p }
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        func template<T: Encodable>(_ v: T) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any] ?? [:]
        }
        func merge(_ saved: [String: Any], _ base: [String: Any]) -> [String: Any] {
            var out = base
            for (k, v) in saved {
                if let v = v as? [String: Any], let b = base[k] as? [String: Any] { out[k] = merge(v, b) } else { out[k] = v }
            }
            return out
        }
        let clipT = try template(Clip()), trackT = try template(Track(kind: .overlay, name: "")), projT = try template(Project())
        let tracks = (root["tracks"] as? [[String: Any]] ?? []).map { t -> [String: Any] in
            var t = merge(t, trackT)
            t["clips"] = (t["clips"] as? [[String: Any]] ?? []).map { merge($0, clipT) }
            return t
        }
        root = merge(root, projT)
        root["tracks"] = tracks
        return try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: root))
    }
}
