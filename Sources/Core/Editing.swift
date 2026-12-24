import Foundation

struct ClipRef: Hashable { var track: Int; var index: Int }

enum TrimEdge { case start, end }

/// Every timeline edit. Plain value changes, so undo is just keeping old copies.
extension Project {
    // MARK: Finding

    func find(_ id: UUID?) -> ClipRef? {
        guard let id else { return nil }
        for (t, track) in tracks.enumerated() {
            if let i = track.clips.firstIndex(where: { $0.id == id }) { return ClipRef(track: t, index: i) }
        }
        return nil
    }
    func clip(_ id: UUID?) -> Clip? { find(id).map { tracks[$0.track].clips[$0.index] } }
    func track(of id: UUID?) -> Track? { find(id).map { tracks[$0.track] } }

    mutating func update(_ id: UUID?, _ change: (inout Clip) -> Void) {
        guard let r = find(id) else { return }
        let before = tracks[r.track].clips[r.index]
        change(&tracks[r.track].clips[r.index])
        let after = tracks[r.track].clips[r.index]
        if before.duration != after.duration || before.transition != after.transition { settle(r.track) }
    }

    // MARK: Main track layout

    /// The transition length that fits between main clips i-1 and i.
    func transitionLength(_ i: Int) -> Double {
        let c = tracks[0].clips
        guard i > 0, i < c.count, c[i].transition.kind != .none else { return 0 }
        return q(min(c[i].transition.duration, c[i - 1].duration / 2, c[i].duration / 2))
    }

    /// Packs the main track end to end. Layers keep their place over the clip they started on.
    mutating func layoutMain(anchors old: [Clip]? = nil) {
        let before = old ?? tracks[0].clips
        var t = 0.0
        for i in tracks[0].clips.indices {
            t -= transitionLength(i)
            tracks[0].clips[i].start = q(max(0, t))
            t = q(tracks[0].clips[i].end)
        }
        guard linkLayers else { return }
        var shift: [UUID: Double] = [:]
        for c in before {
            if let now = tracks[0].clips.first(where: { $0.id == c.id }) { shift[c.id] = now.start - c.start }
        }
        for ti in tracks.indices.dropFirst() {
            for ci in tracks[ti].clips.indices {
                let s = tracks[ti].clips[ci].start
                guard let host = before.last(where: { s >= $0.start - 1e-6 && s < $0.end - 1e-6 }), let d = shift[host.id], d != 0 else { continue }
                tracks[ti].clips[ci].start = max(0, q(s + d))
            }
            resolveOverlaps(ti)
        }
    }

    /// Pushes later clips along so nothing on a layer overlaps.
    mutating func resolveOverlaps(_ ti: Int) {
        guard ti > 0, tracks.indices.contains(ti) else { return }
        tracks[ti].clips.sort { $0.start < $1.start }
        var end = 0.0
        for i in tracks[ti].clips.indices {
            if tracks[ti].clips[i].start < end - 1e-6 { tracks[ti].clips[i].start = q(end) }
            end = tracks[ti].clips[i].end
        }
    }

    mutating func settle(_ ti: Int, anchors: [Clip]? = nil) {
        if ti == 0 { layoutMain(anchors: anchors) } else { resolveOverlaps(ti) }
    }

    // MARK: Adding

    /// Adds clips to the main track at the cut nearest to `t`.
    mutating func insertMain(_ clips: [Clip], at t: Double) {
        let old = tracks[0].clips
        let i = old.firstIndex { t < $0.start + $0.duration / 2 } ?? old.count
        tracks[0].clips.insert(contentsOf: clips, at: i)
        layoutMain(anchors: old)
    }

    /// Adds a clip to the first layer of the right kind with room, or a new layer.
    @discardableResult
    mutating func addLayer(_ clip: Clip, kind: TrackKind, at t: Double, name: String? = nil, voice: Bool = false) -> UUID {
        var c = clip
        c.start = max(0, q(t))
        let end = c.end
        if let ti = tracks.indices.first(where: { i in
            i > 0 && tracks[i].kind == kind && !tracks[i].locked && tracks[i].isVoice == voice
                && !tracks[i].clips.contains { $0.start < end - 1e-6 && $0.end > c.start + 1e-6 }
        }) {
            tracks[ti].clips.append(c)
            tracks[ti].clips.sort { $0.start < $1.start }
        } else {
            let n = tracks.filter { $0.kind == kind && $0.isVoice == voice }.count + 1
            let label = name ?? (voice ? "Voice" : kind == .text ? "Text" : kind == .audio ? "Audio" : "Layer")
            var track = Track(kind: kind, name: n == 1 ? label : "\(label) \(n)")
            track.isVoice = voice
            track.clips = [c]
            // Keep order: main, overlays, text, audio.
            let rank: [TrackKind: Int] = [.main: 0, .overlay: 1, .text: 2, .audio: 3]
            let at = tracks.lastIndex { rank[$0.kind]! <= rank[kind]! }.map { $0 + 1 } ?? tracks.count
            tracks.insert(track, at: at)
        }
        return c.id
    }

    // MARK: Cutting

    @discardableResult
    mutating func split(_ id: UUID, at t: Double) -> UUID? {
        guard let r = find(id), !tracks[r.track].locked else { return nil }
        let c = tracks[r.track].clips[r.index]
        let cut = q(t)
        let local = cut - c.start
        guard local > frame * 0.5, local < c.duration - frame * 0.5 else { return nil }
        var a = c, b = c
        b.id = UUID()
        let src = c.isTimed ? TimeMap.source(local, src: c.sourceDuration, speed: c.speed, ramp: c.ramp) : local
        a.sourceDuration = src
        b.sourceDuration = c.sourceDuration - src
        if c.isTimed { b.sourceIn = c.sourceIn + src }
        let f = src / c.sourceDuration
        a.ramp = TimeMap.subRamp(c.ramp, 0, f)
        b.ramp = TimeMap.subRamp(c.ramp, f, 1)
        if !c.ramp.isEmpty {
            // Re-sampled ramps drift slightly; scale them so both halves last exactly as long as before.
            for _ in 0..<3 {
                let ka = a.duration / local, kb = b.duration / (c.duration - local)
                a.ramp = a.ramp.map { TimeMap.clampSpeed($0 * ka) }
                b.ramp = b.ramp.map { TimeMap.clampSpeed($0 * kb) }
            }
        }
        b.start = cut
        a.sliceAnims(from: c, 0, local)
        b.sliceAnims(from: c, local, c.duration)
        a.motionOut = Motion(); a.fadeOut = 0
        b.motionIn = Motion(); b.fadeIn = 0
        b.transition = Transition()
        if c.kind == .text, c.text.wordMode != .none || c.text.text.split(separator: " ").count > 1, tracks[r.track].kind == .text {
            let words = CaptionTools.words(c.text.text)
            if words.count > 1 {
                let k = min(max(1, CaptionTools.activeWord(words, at: local / c.duration) ), words.count - 1)
                a.text.text = words[..<k].joined(separator: " ")
                b.text.text = words[k...].joined(separator: " ")
            }
        }
        tracks[r.track].clips.replaceSubrange(r.index...r.index, with: [a, b])
        settle(r.track, anchors: r.track == 0 ? tracks[0].clips : nil)
        return b.id
    }

    /// Splits every unlocked clip under the playhead.
    mutating func splitAll(at t: Double) {
        for id in tracks.flatMap(\.clips).filter({ t > $0.start && t < $0.end }).map(\.id) { split(id, at: t) }
    }

    /// Moves one end of a clip by `delta` timeline seconds.
    mutating func trim(_ id: UUID, _ edge: TrimEdge, by delta: Double) {
        guard let r = find(id), !tracks[r.track].locked else { return }
        let old = tracks[0].clips
        let c = tracks[r.track].clips[r.index]
        var n = c
        let k = c.averageSpeed
        let minSrc = min(frame * k, c.sourceDuration)
        switch edge {
        case .end:
            var src = c.sourceDuration + delta * k
            if c.isTimed, c.mediaLength > 0 { src = min(src, c.mediaLength - c.sourceIn) }
            n.sourceDuration = max(minSrc, src)
        case .start:
            var d = delta * k
            if c.isTimed { d = max(d, -c.sourceIn) }
            if r.track > 0 { d = max(d, -(c.start - (r.index > 0 ? tracks[r.track].clips[r.index - 1].end : 0)) * k) }
            d = min(d, c.sourceDuration - minSrc)
            if c.isTimed { d = max(d, -c.sourceIn) }
            if c.isTimed { n.sourceIn = c.sourceIn + d }
            n.sourceDuration = c.sourceDuration - d
            let shift = c.duration - n.duration
            for p in Clip.animPaths where n[keyPath: p].isAnimated {
                n[keyPath: p].keys = n[keyPath: p].keys.map { Key(t: $0.t - shift, v: $0.v, ease: $0.ease) }
            }
            if r.track > 0 { n.start = q(c.end - n.duration) }
        }
        // Layers can't be stretched over their neighbours.
        if r.track > 0 {
            let clips = tracks[r.track].clips
            if edge == .end, r.index + 1 < clips.count, n.end > clips[r.index + 1].start {
                n.sourceDuration = max(minSrc, c.sourceDuration + (clips[r.index + 1].start - c.end) * k)
            }
        }
        // Starting on a whole frame can push the end a hair into the next clip; shave it off.
        if r.track > 0, r.index + 1 < tracks[r.track].clips.count {
            let over = n.end - tracks[r.track].clips[r.index + 1].start
            if over > 0, n.sourceDuration > over * n.averageSpeed * 2 { n.sourceDuration -= over * n.averageSpeed }
        }
        tracks[r.track].clips[r.index] = n
        settle(r.track, anchors: r.track == 0 ? old : nil)
    }

    /// Removes a clip. The main track closes the gap; layers over a removed main clip stay.
    mutating func remove(_ id: UUID, ripple: Bool = false) {
        guard let r = find(id), !tracks[r.track].locked else { return }
        let old = tracks[0].clips
        let c = tracks[r.track].clips.remove(at: r.index)
        if r.track == 0 {
            layoutMain(anchors: old)
        } else if ripple {
            for i in tracks[r.track].clips.indices where tracks[r.track].clips[i].start >= c.end - 1e-6 {
                tracks[r.track].clips[i].start = q(tracks[r.track].clips[i].start - c.duration)
            }
        }
        dropEmptyTracks()
    }

    mutating func dropEmptyTracks() {
        tracks = tracks.enumerated().filter { $0.offset == 0 || !$0.element.clips.isEmpty }.map(\.element)
    }

    /// Moves a clip to `start` on the track at `ti`. On the main track it reorders.
    mutating func move(_ id: UUID, to start: Double, track ti: Int) {
        guard let r = find(id), tracks.indices.contains(ti), !tracks[r.track].locked, !tracks[ti].locked else { return }
        let c = tracks[r.track].clips[r.index]
        guard canPlace(c, on: tracks[ti].kind) else { return }
        let old = tracks[0].clips
        tracks[r.track].clips.remove(at: r.index)
        var n = c
        n.start = max(0, q(start))
        if ti == 0 {
            let mid = n.start + n.duration / 2
            let i = tracks[0].clips.firstIndex { mid < $0.start + $0.duration / 2 } ?? tracks[0].clips.count
            tracks[0].clips.insert(n, at: i)
        } else {
            n.transition = Transition()
            tracks[ti].clips.append(n)
            resolveOverlaps(ti)
        }
        if ti == 0 || r.track == 0 { layoutMain(anchors: old) }
        dropEmptyTracks()
    }

    func canPlace(_ c: Clip, on kind: TrackKind) -> Bool {
        switch kind {
        case .main: return c.kind == .video || c.kind == .image || c.kind == .solid
        case .overlay: return c.isVisual
        case .text: return c.kind == .text
        case .audio: return c.kind == .audio
        }
    }

    /// Moves a main clip up to a layer, or a layer down to the main track.
    mutating func switchLayer(_ id: UUID) {
        guard let r = find(id) else { return }
        let c = tracks[r.track].clips[r.index]
        if r.track == 0 {
            let old = tracks[0].clips
            tracks[0].clips.remove(at: r.index)
            layoutMain(anchors: old)
            var n = c
            n.transition = Transition()
            addLayer(n, kind: .overlay, at: c.start)
        } else if canPlace(c, on: .main) {
            tracks[r.track].clips.remove(at: r.index)
            insertMain([c], at: c.start)
            dropEmptyTracks()
        }
    }

    @discardableResult
    mutating func duplicate(_ id: UUID) -> UUID? {
        guard let r = find(id) else { return nil }
        var c = tracks[r.track].clips[r.index]
        c.id = UUID()
        if r.track == 0 {
            let old = tracks[0].clips
            tracks[0].clips.insert(c, at: r.index + 1)
            layoutMain(anchors: old)
        } else {
            c.start = c.end
            let t = tracks[r.track]
            if t.clips.contains(where: { $0.start < c.end - 1e-6 && $0.end > c.start + 1e-6 }) {
                addLayer(c, kind: t.kind, at: c.start, voice: t.isVoice)
            } else {
                tracks[r.track].clips.append(c)
                resolveOverlaps(r.track)
            }
        }
        return c.id
    }

    /// Splits the clip and puts a still between the halves.
    mutating func insertStill(_ still: Clip, splitting id: UUID, at t: Double) {
        guard let r = find(id) else { return }
        if r.track == 0 {
            split(id, at: t)
            let old = tracks[0].clips
            let i = old.firstIndex { $0.start >= q(t) - 1e-6 } ?? old.count
            tracks[0].clips.insert(still, at: i)
            layoutMain(anchors: old)
        } else {
            addLayer(still, kind: .overlay, at: t)
        }
    }

    // MARK: Snapping

    func snapPoints(excluding id: UUID?, playhead: Double) -> [Double] {
        var out = [0, playhead] + markers.map(\.t)
        for c in tracks.flatMap(\.clips) where c.id != id { out += [c.start, c.end] }
        return out
    }

    static func snap(_ t: Double, to points: [Double], within: Double) -> Double? {
        points.min { abs($0 - t) < abs($1 - t) }.flatMap { abs($0 - t) <= within ? $0 : nil }
    }

    mutating func toggleMarker(at t: Double) {
        if let i = markers.firstIndex(where: { abs($0.t - t) < frame }) { markers.remove(at: i) }
        else { markers.append(Marker(t: q(t))); markers.sort { $0.t < $1.t } }
    }

    /// Changes speed; keyframes stretch with the clip.
    mutating func setSpeed(_ id: UUID, speed: Double, ramp: [Double]) {
        update(id) { c in
            let d = c.duration
            c.speed = TimeMap.clampSpeed(speed)
            c.ramp = ramp
            let k = c.duration / max(1e-9, d)
            for p in Clip.animPaths { c[keyPath: p] = c[keyPath: p].scaledTime(k) }
        }
    }
}

extension Clip {
    static let animPaths: [WritableKeyPath<Clip, Anim>] = [\.x, \.y, \.scale, \.rotation, \.opacity, \.volume]
    var keyTimes: [Double] { Array(Set(Clip.animPaths.flatMap { self[keyPath: $0].keys.map(\.t) })).sorted() }

    mutating func sliceAnims(from c: Clip, _ a: Double, _ b: Double) {
        for p in Clip.animPaths { self[keyPath: p] = c[keyPath: p].slice(a, b) }
    }

    /// Copies the look (not the timing or media) from another clip.
    mutating func pasteLook(from c: Clip) {
        grade = c.grade; effects = c.effects.map { Effect(kind: $0.kind, amount: $0.amount, on: $0.on) }
        blend = c.blend; opacity = Anim(c.opacity.at(0)); mask = c.mask; key = c.key
        motionIn = c.motionIn; motionOut = c.motionOut
        if kind == .text, c.kind == .text {
            let t = text.text
            text = c.text
            text.text = t
            x = Anim(c.x.at(0)); y = Anim(c.y.at(0)); scale = Anim(c.scale.at(0)); rotation = Anim(c.rotation.at(0))
        }
    }
}
