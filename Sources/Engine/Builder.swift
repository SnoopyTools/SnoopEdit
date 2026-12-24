import AVFoundation

/// A project turned into something AVFoundation can play or export.
struct Built {
    let composition: AVMutableComposition
    let duration: CMTime
    let trackIDs: [UUID: CMPersistentTrackID]
    let baseID: CMPersistentTrackID
    /// Audio lanes: composition track, editor track, clips on it, pitch setting.
    let audio: [(track: AVMutableCompositionTrack, editorTrack: UUID, clips: [UUID], keepPitch: Bool)]
}

enum Builder {
    static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60000) }

    /// Changes here mean the composition has to be rebuilt; anything else only needs a new plan.
    static func signature(_ p: Project) -> Int {
        var h = Hasher()
        h.combine(p.fps)
        for t in p.tracks {
            h.combine(t.id)
            for c in t.clips {
                h.combine(c.id); h.combine(c.media); h.combine(c.start); h.combine(c.sourceIn); h.combine(c.sourceDuration)
                h.combine(c.speed); h.combine(c.ramp); h.combine(c.keepPitch)
            }
        }
        return h.finalize()
    }

    static func build(_ p: Project, media: MediaStore) async throws -> Built {
        let comp = AVMutableComposition()
        let total = time(max(p.frame, p.duration))
        // Base track
        let black = AVURLAsset(url: try await MediaStore.blackVideo())
        guard let base = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let src = try await black.loadTracks(withMediaType: .video).first else { throw EditError("Couldn't start the renderer.") }
        let one = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
        try base.insertTimeRange(one, of: src, at: .zero)
        base.scaleTimeRange(one, toDuration: total)

        var ids: [UUID: CMPersistentTrackID] = [:]
        var audio: [(AVMutableCompositionTrack, UUID, [UUID], Bool)] = []
        for track in p.tracks {
            var vLanes: [(AVMutableCompositionTrack, Double)] = []
            var aLanes: [(Int, Double)] = []        // index into `audio`, end time
            for c in track.clips.sorted(by: { $0.start < $1.start }) where c.isTimed {
                let info = await media.info(c.media)
                let asset = media.asset(c.media)
                if c.kind == .video, info.hasVideo, let vt = try await asset.loadTracks(withMediaType: .video).first {
                    let i: Int
                    if let free = vLanes.firstIndex(where: { $0.1 <= c.start + 1e-6 }) { i = free } else {
                        guard let t = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                        vLanes.append((t, 0)); i = vLanes.count - 1
                    }
                    let r = try await vt.load(.timeRange)
                    try insert(c, from: vt, range: r, into: vLanes[i].0)
                    vLanes[i].1 = c.end
                    ids[c.id] = vLanes[i].0.trackID
                }
                if info.hasAudio, c.kind == .audio || c.hasAudio, let at = try await asset.loadTracks(withMediaType: .audio).first {
                    let i: Int
                    if let free = aLanes.firstIndex(where: { audio[$0.0].3 == c.keepPitch && $0.1 <= c.start + 1e-6 }) { i = free } else {
                        guard let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                        audio.append((t, track.id, [], c.keepPitch))
                        aLanes.append((audio.count - 1, 0)); i = aLanes.count - 1
                    }
                    let a = aLanes[i].0
                    let r = try await at.load(.timeRange)
                    try insert(c, from: at, range: r, into: audio[a].0)
                    audio[a].2.append(c.id)
                    aLanes[i].1 = c.end
                }
            }
        }
        return Built(composition: comp, duration: total, trackIDs: ids, baseID: base.trackID,
                     audio: audio.map { (track: $0.0, editorTrack: $0.1, clips: $0.2, keepPitch: $0.3) })
    }

    private static func insert(_ c: Clip, from src: AVAssetTrack, range: CMTimeRange, into dst: AVMutableCompositionTrack) throws {
        for (s, sl, t, d) in TimeMap.pieces(c.sourceDuration, speed: c.speed, ramp: c.ramp) {
            let wanted = CMTimeRange(start: time(c.sourceIn + s), end: time(c.sourceIn + s + sl))
            let got = wanted.intersection(range)
            guard got.duration > .zero else { continue }
            let k = d / sl
            // Keeps sync when a track starts late or ends early.
            let at = time(c.start + t + (got.start - wanted.start).seconds * k)
            let to = got == wanted ? time(c.start + t + d) - at : time(got.duration.seconds * k)
            try dst.insertTimeRange(got, of: src, at: at)
            if to != got.duration { dst.scaleTimeRange(CMTimeRange(start: at, duration: got.duration), toDuration: to) }
        }
    }

    static func video(_ b: Built, _ p: Project, media: MediaStore, size: CGSize, fps: Int? = nil) -> AVMutableVideoComposition {
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = Compositor.self
        vc.renderSize = size
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps ?? p.fps))
        vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let plan = RenderPlan(project: p, media: media, trackIDs: b.trackIDs)
        let vids = p.tracks.filter { !$0.hidden && $0.kind != .audio }.flatMap(\.clips).filter { b.trackIDs[$0.id] != nil }
        let cuts = Set(vids.flatMap { [$0.start, $0.end] }.map(time)).filter { $0 > .zero && $0 < b.duration }.sorted()
        let edges = [CMTime.zero] + cuts + [b.duration]
        vc.instructions = zip(edges, edges.dropFirst()).map { a, z in
            let mid = (a.seconds + z.seconds) / 2
            let on = Array(Set(vids.filter { $0.contains(mid) }.compactMap { b.trackIDs[$0.id] })).sorted()
            return PlanInstruction(range: CMTimeRange(start: a, end: z), ids: on.isEmpty ? [b.baseID] : on, plan: plan)
        }
        return vc
    }

    static func sound(_ b: Built, _ p: Project, boxes: (UUID) -> StripBox) -> AVMutableAudioMix {
        let voice = Envelope.merged(p.tracks.filter { $0.isVoice && !$0.muted }.flatMap(\.clips).filter { !$0.muted }.map { ($0.start, $0.end) })
        let mix = AVMutableAudioMix()
        mix.inputParameters = b.audio.compactMap { lane in
            guard let tr = p.tracks.first(where: { $0.id == lane.editorTrack }) else { return nil }
            let ip = AVMutableAudioMixInputParameters(track: lane.track)
            ip.audioTimePitchAlgorithm = lane.keepPitch ? .spectral : .varispeed
            let box = boxes(tr.id)
            box.strip = tr.strip
            var k = 1.0
            if let tap = StripTap.make(box) { ip.audioTapProcessor = tap; k = 1 / Double(StripTap.gain) }
            ip.setVolume(0, at: .zero)
            for c in tr.clips where lane.clips.contains(c.id) && !c.muted && !tr.muted {
                var cin = 0.0, cout = 0.0
                if tr.kind == .main, let i = tr.clips.firstIndex(where: { $0.id == c.id }) {
                    cin = p.transitionLength(i); cout = i + 1 < tr.clips.count ? p.transitionLength(i + 1) : 0
                }
                let ramps = Envelope.ramps(clip: c, trackVolume: tr.strip.volume * p.masterVolume, crossIn: cin, crossOut: cout,
                                           duck: tr.duckUnder ? voice : [], duckAmount: p.duckAmount)
                for r in ramps {
                    ip.setVolumeRamp(fromStartVolume: Float(min(1, r.v0 * k)), toEndVolume: Float(min(1, r.v1 * k)),
                                     timeRange: CMTimeRange(start: time(r.t0), end: time(r.t1)))
                }
                ip.setVolume(0, at: time(c.end))
            }
            return ip
        }
        return mix
    }
}
