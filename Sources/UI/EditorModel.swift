import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum Panel: String, Identifiable {
    case transform, crop, color, effects, mask, key, blend, animate, transition, speed, volume, text, length, solid
    case canvas, mixer, jog, tap, voice
    var id: String { rawValue }
}

/// Playback position, kept apart so moving the playhead doesn't redraw every control.
@MainActor final class PlayClock: ObservableObject { @Published var time = 0.0 }

@MainActor
final class EditorModel: ObservableObject {
    static var pendingImport: String?

    @Published var project: Project
    @Published var selection: UUID? { didSet { if selection != oldValue { selectionChanged() } } }
    @Published var panel: Panel?
    @Published var isPlaying = false
    @Published var toast: String?
    @Published var busy: String?
    @Published var busyProgress: Double?
    @Published var clipboard: Clip?
    @Published private(set) var undoStack: [Project] = []
    @Published private(set) var redoStack: [Project] = []
    @Published var pps: Double = 60             // timeline points per second
    // Tap-along captions
    @Published var tapLines: [String] = []
    @Published var tapped: [Cue] = []
    @Published var tapOpen = false

    let clock = PlayClock()
    let media: MediaStore
    let thumbs: Thumbs
    let player = AVPlayer()
    let boxes = BoxStore()
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    private(set) var built: Built?
    private var builtSig = 0, audioSig = 0
    private var observer: Any?
    private var refreshing = false, dirty = false
    private var seeking = false, chase: Double?
    private var lastKey = "", lastEdit = Date.distantPast
    private var saver: Task<Void, Never>?
    private var gestureStart: Project?
    var captionStyle: TextStyle = {
        var s = TextStyle(); s.size = 0.042; s.stroke = 0.06; s.shadow = 0.5; s.width = 0.84; return s
    }()

    init(project: Project) {
        self.project = project
        media = MediaStore(folder: ProjectLibrary.mediaFolder(project.id))
        thumbs = Thumbs(media: media)
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.clock.time = min(t.seconds, self.project.duration)
                if t.seconds >= self.project.duration - 0.01 { self.pause() }
            }
        }
        if let n = Self.pendingImport {
            Self.pendingImport = nil
            Task { await place(n, title: "Imported", on: .main) }
        }
        Task { for c in project.tracks.flatMap(\.clips) where !c.media.isEmpty { _ = await media.info(c.media) }; refresh() }
    }

    func close() {
        pause()
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        player.replaceCurrentItem(with: nil)
        saver?.cancel()
        saveNow()
    }

    // MARK: Selection

    var clip: Clip? { project.clip(selection) }
    var time: Double { clock.time }

    private func selectionChanged() {
        guard let p = panel else { return }
        if [.canvas, .mixer, .jog, .tap, .voice].contains(p) { return }
        if clip == nil || !panels(for: clip!).contains(p) { panel = nil }
    }

    func panels(for c: Clip) -> [Panel] {
        switch c.kind {
        case .video: return [.speed, .volume, .transform, .crop, .color, .effects, .animate, .mask, .key, .blend, .transition]
        case .image: return [.length, .transform, .crop, .color, .effects, .animate, .mask, .key, .blend, .transition]
        case .solid: return [.solid, .length, .transform, .color, .effects, .animate, .mask, .blend, .transition]
        case .text: return [.text, .length, .transform, .animate, .effects, .mask, .blend]
        case .audio: return [.volume, .speed]
        case .adjustment: return [.color, .effects, .length, .mask, .blend]
        }
    }

    /// The clip to act on: the selected one, or the main clip under the playhead.
    var target: Clip? {
        if let c = clip { return c }
        return project.tracks[0].clips.last { $0.contains(time) } ?? project.tracks[0].clips.last
    }

    // MARK: Editing and undo

    /// Changes sharing a `key` in quick succession (a slider drag) undo as one step.
    func edit(_ key: String = "", _ change: (inout Project) -> Void) {
        var p = project
        change(&p)
        guard p != project else { return }
        if key.isEmpty || key != lastKey || Date().timeIntervalSince(lastEdit) > 1.2 { pushUndo(project) }
        lastKey = key; lastEdit = Date()
        project = p
        changed()
    }

    private func pushUndo(_ p: Project) {
        undoStack.append(p)
        if undoStack.count > 120 { undoStack.removeFirst() }
        redoStack = []
    }

    private func changed() {
        if let s = selection, project.find(s) == nil { selection = nil }
        project.modified = Date()
        refresh()
        saver?.cancel()
        saver = Task { try? await Task.sleep(nanoseconds: 600_000_000); if !Task.isCancelled { saveNow() } }
    }

    func saveNow() {
        do { try ProjectLibrary.save(project) } catch { say("Couldn't save: \(error.localizedDescription)") }
    }

    func undo() { guard let p = undoStack.popLast() else { return }; redoStack.append(project); project = p; lastKey = ""; changed() }
    func redo() { guard let p = redoStack.popLast() else { return }; undoStack.append(project); project = p; lastKey = ""; changed() }

    // Drags on the timeline: show changes straight away, render once at the end.
    func beginGesture() -> Project { pause(); gestureStart = project; return project }
    func preview(_ p: Project) { project = p }
    func endGesture() {
        guard let g = gestureStart else { return }
        gestureStart = nil
        if g != project { pushUndo(g); lastKey = ""; changed() }
        seek(min(time, project.duration))
    }

    func updateClip(_ key: String = "", _ f: (inout Clip) -> Void) {
        guard let id = selection else { return }
        edit(key.isEmpty ? "" : "\(id)\(key)") { $0.update(id, f) }
    }

    func bind<T: Equatable>(_ path: WritableKeyPath<Clip, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { [weak self] in self?.clip?[keyPath: path] ?? fallback },
                set: { [weak self] v in self?.updateClip("\(path.hashValue)") { $0[keyPath: path] = v } })
    }

    /// A keyframeable value at the playhead.
    func bindAnim(_ path: WritableKeyPath<Clip, Anim>, _ fallback: Double) -> Binding<Double> {
        Binding(get: { [weak self] in guard let self, let c = self.clip else { return fallback }; return c[keyPath: path].at(self.time - c.start) },
                set: { [weak self] v in guard let self else { return }; let t = self.time; self.updateClip("\(path.hashValue)") { $0[keyPath: path].set(v, at: t - $0.start) } })
    }

    func keyInfo(_ paths: [WritableKeyPath<Clip, Anim>]) -> (on: Bool, any: Bool, tap: () -> Void)? {
        guard let c = clip, paths.first != nil else { return nil }
        let t = time - c.start, tol = project.frame * 0.6
        let on = paths.contains { c[keyPath: $0].hasKey(at: t, tolerance: tol) }
        return (on, paths.contains { c[keyPath: $0].isAnimated }, { [weak self] in
            guard let self, let c = self.clip else { return }
            let local = min(max(self.time - c.start, 0), c.duration)
            self.updateClip { cl in
                for p in paths {
                    if on { cl[keyPath: p].removeKey(at: local, tolerance: tol) } else { let v = cl[keyPath: p].at(local); cl[keyPath: p].putKey(v, at: local, tolerance: tol) }
                }
            }
        })
    }

    func jumpKey(_ dir: Int) {
        guard let c = clip else { return }
        let t = time - c.start
        let k = dir > 0 ? c.keyTimes.first { $0 > t + 0.01 } : c.keyTimes.last { $0 < t - 0.01 }
        if let k { seek(c.start + k) }
    }

    // MARK: Preview

    var previewSize: CGSize {
        let k = min(1, 1280 / Double(max(project.width, project.height)))
        func even(_ x: Double) -> Double { (x / 2).rounded() * 2 }
        return CGSize(width: even(Double(project.width) * k), height: even(Double(project.height) * k))
    }

    private func audioSignature(_ p: Project) -> Int {
        var h = Hasher()
        h.combine(p.masterVolume); h.combine(p.duckAmount)
        for t in p.tracks {
            h.combine(t.muted); h.combine(t.duckUnder); h.combine(t.isVoice); h.combine(t.strip.volume)
            for c in t.clips { h.combine(c.volume); h.combine(c.fadeIn); h.combine(c.fadeOut); h.combine(c.muted); h.combine(c.transition) }
        }
        return h.finalize()
    }

    func refresh() {
        for t in project.tracks { boxes.box(t.id).strip = t.strip }
        dirty = true
        guard !refreshing else { return }
        refreshing = true
        Task {
            while dirty {
                dirty = false
                let p = project
                let sig = Builder.signature(p), a = audioSignature(p)
                do {
                    if sig != builtSig || built == nil {
                        let b = try await Builder.build(p, media: media)
                        built = b; builtSig = sig; audioSig = a
                        let item = AVPlayerItem(asset: b.composition)
                        item.videoComposition = Builder.video(b, p, media: media, size: previewSize)
                        item.audioMix = Builder.sound(b, p, boxes: boxes.box)
                        item.audioTimePitchAlgorithm = .spectral
                        item.add(output)
                        let t = min(clock.time, p.duration)
                        await item.seek(to: Builder.time(t), toleranceBefore: .zero, toleranceAfter: .zero)
                        player.replaceCurrentItem(with: item)
                        if isPlaying { player.play() }
                    } else if let b = built, let item = player.currentItem {
                        item.videoComposition = Builder.video(b, p, media: media, size: previewSize)
                        if a != audioSig { audioSig = a; item.audioMix = Builder.sound(b, p, boxes: boxes.box) }
                        if !isPlaying { nudge() }
                    }
                } catch { say("Preview problem: \(error.localizedDescription)") }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            refreshing = false
        }
    }

    private func nudge() { chase = clock.time; runSeek() }

    func seek(_ t: Double) {
        let x = min(max(0, project.q(t)), project.duration)
        clock.time = x
        chase = x
        runSeek()
    }

    private func runSeek() {
        guard !seeking, let t = chase else { return }
        seeking = true; chase = nil
        // Aim inside the frame so rounding never shows the one before; stay off the very end, which has no frame.
        let aim = max(0, min(t + project.frame * 0.25, project.duration - project.frame * 0.5))
        player.seek(to: Builder.time(aim), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.seeking = false; self?.runSeek() }
        }
    }

    func step(_ n: Int) { if isPlaying { pause() }; seek(time + Double(n) * project.frame) }

    func togglePlay() { isPlaying ? pause() : play() }
    func play() {
        guard !project.isEmpty else { return }
        if time >= project.duration - 0.05 { seek(0) }
        try? AVAudioSession.sharedInstance().setActive(true)
        isPlaying = true
        player.play()
    }
    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        clock.time = project.q(min(clock.time, project.duration))
    }

    func say(_ s: String) {
        withAnimation { toast = s }
        Task { try? await Task.sleep(nanoseconds: 2_600_000_000); if toast == s { withAnimation { toast = nil } } }
    }

    func run(_ label: String, _ job: @escaping () async throws -> Void) {
        guard busy == nil else { return }
        busy = label; busyProgress = nil
        Task {
            do { try await job() } catch is CancellationError {} catch { say(error.localizedDescription) }
            busy = nil; busyProgress = nil
        }
    }

    // MARK: Adding things

    enum Place { case main, layer }

    /// Makes a clip from a file already in the project's media folder.
    func makeClip(_ name: String, title: String) async throws -> Clip {
        let i = await media.info(name), url = media.url(name)
        var c = Clip()
        c.media = name; c.name = title
        if MediaStore.isImage(url) {
            guard media.image(name) != nil else { throw EditError("That picture can't be opened.") }
            c.kind = .image; c.sourceDuration = 3
        } else if i.hasVideo && i.duration > 0 {
            c.kind = .video; c.sourceDuration = i.duration; c.mediaLength = i.duration; c.hasAudio = i.hasAudio
        } else if i.hasAudio && i.duration > 0 {
            c.kind = .audio; c.sourceDuration = i.duration; c.mediaLength = i.duration; c.hasAudio = true
        } else {
            try? FileManager.default.removeItem(at: url)
            throw EditError("iOS can't play that file. Convert it to MP4, MOV, M4A or MP3 first.")
        }
        return c
    }

    func place(_ name: String, title: String, on where_: Place) async {
        do {
            let c = try await makeClip(name, title: title)
            let first = project.isEmpty
            let t = time
            edit { p in
                if c.kind == .audio { p.addLayer(c, kind: .audio, at: t) }
                else if where_ == .main { p.insertMain([c], at: p.tracks[0].clips.isEmpty ? 0 : t) }
                else { var o = c; o.scale = Anim(0.5); p.addLayer(o, kind: .overlay, at: t) }
            }
            selection = first ? nil : c.id
        } catch { say(error.localizedDescription) }
    }

    func importFiles(_ urls: [URL], on place_: Place) {
        run("Importing…") { [self] in
            for (i, u) in urls.enumerated() {
                busyProgress = Double(i) / Double(urls.count)
                let m = media
                let name = try await Task.detached { try m.add(u) }.value
                await place(name, title: u.deletingPathExtension().lastPathComponent, on: place_)
                if let c = clip, place_ == .main, c.kind != .audio { seek(c.end) }
            }
        }
    }

    func addText(_ s: String = "Your text", length: Double = 3) {
        var c = Clip()
        c.kind = .text; c.text.text = s; c.sourceDuration = length; c.motionIn = Motion(kind: .fade, duration: 0.25)
        let t = time
        edit { $0.addLayer(c, kind: .text, at: t) }
        selection = c.id; panel = .text
    }

    func addAdjustment() {
        var c = Clip(); c.kind = .adjustment; c.name = "Adjustment"
        c.sourceDuration = max(1, project.duration - time)
        let t = time
        edit { $0.addLayer(c, kind: .overlay, at: t) }
        selection = c.id; panel = .color
    }

    func addSolid() {
        var c = Clip(); c.kind = .solid; c.name = "Colour"
        let t = time
        edit { $0.insertMain([c], at: t) }
        selection = c.id; panel = .solid
    }

    // MARK: Clip actions

    func split() {
        if let c = clip {
            var new: UUID?
            let t = time
            edit { new = $0.split(c.id, at: t) }
            if new == nil { say("Move the playhead over the clip to split it.") } else { selection = new }
        } else {
            let t = time
            edit { $0.splitAll(at: t) }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Cuts away everything before or after the playhead.
    func trimToPlayhead(_ e: TrimEdge) {
        guard let c = target, time > c.start, time < c.end else { say("Move the playhead over the clip first."); return }
        let t = time
        edit { $0.trim(c.id, e, by: e == .start ? t - c.start : t - c.end) }
        if e == .start, project.find(c.id)?.track == 0 { seek(project.clip(c.id)?.start ?? t) }
    }

    func delete(ripple: Bool = false) {
        guard let id = selection else { return }
        if project.track(of: id)?.locked == true { say("That track is locked."); return }
        edit { $0.remove(id, ripple: ripple) }
        selection = nil
        if time > project.duration { seek(project.duration) }
    }

    func duplicate() { guard let id = selection else { return }; var n: UUID?; edit { n = $0.duplicate(id) }; selection = n }
    func copyClip() { clipboard = clip; say("Copied. Paste it anywhere, or paste just its look onto another clip.") }

    func paste() {
        guard var c = clipboard else { return }
        c.id = UUID()
        let t = time
        edit { p in
            if c.kind == .audio { p.addLayer(c, kind: .audio, at: t) } else if c.kind == .text { p.addLayer(c, kind: .text, at: t) }
            else if p.canPlace(c, on: .main), p.tracks[0].clips.isEmpty { p.insertMain([c], at: 0) } else { p.addLayer(c, kind: .overlay, at: t) }
        }
        selection = c.id
    }

    func pasteLook() { guard let from = clipboard else { return }; updateClip { $0.pasteLook(from: from) } }

    func extractAudio() {
        guard let c = clip, c.kind == .video, c.hasAudio else { return }
        var a = Clip()
        a.kind = .audio; a.name = c.name.isEmpty ? "Audio" : c.name; a.media = c.media; a.sourceIn = c.sourceIn; a.sourceDuration = c.sourceDuration
        a.mediaLength = c.mediaLength; a.hasAudio = true; a.speed = c.speed; a.ramp = c.ramp; a.volume = c.volume; a.keepPitch = c.keepPitch
        edit { p in p.addLayer(a, kind: .audio, at: c.start); p.update(c.id) { $0.muted = true } }
        selection = a.id
    }

    func reverse() {
        guard let c = clip, c.kind == .video else { return }
        run("Reversing…") { [self] in
            let name = media.newName("mov")
            try await Reverser.reverse(media.url(c.media), from: c.sourceIn, length: c.sourceDuration, to: media.url(name)) { p in Task { @MainActor in self.busyProgress = p } }
            let i = await media.info(name)
            edit { $0.update(c.id) { x in
                x.media = name; x.sourceIn = 0; x.mediaLength = i.duration; x.sourceDuration = min(x.sourceDuration, i.duration); x.hasAudio = false
                x.ramp = x.ramp.reversed()
            } }
            say("Reversed. The sound was left out; use Detach first if you want to keep it.")
        }
    }

    // MARK: Frames

    enum FrameUse { case copy, copyOriginal, png, heif, jpeg, share, layer, freeze }
    @Published var shareURL: URL?

    func frame(_ use: FrameUse) {
        guard !project.isEmpty else { return }
        pause()
        let t = time, p = project
        run("Grabbing frame…") { [self] in
            let c = target
            let cg: CGImage
            if use == .copyOriginal || use == .freeze, let c, c.kind == .video {
                cg = try await Exporter.original(c, media: media, at: min(max(t, c.start), c.end - p.frame))
            } else {
                let b = try await Builder.build(p, media: media)
                cg = try await Exporter.frame(p, media: media, built: b, at: t, size: CGSize(width: p.width, height: p.height))
            }
            let label = "\(cg.width)×\(cg.height)"
            let file = "\(p.name.replacingOccurrences(of: "/", with: "-"))_\(clockText(t, p.fps).replacingOccurrences(of: ":", with: "-"))"
            switch use {
            case .copy, .copyOriginal:
                UIPasteboard.general.image = UIImage(cgImage: cg)
                say("Frame copied, \(label)")
            case .png, .heif, .jpeg:
                let type: UTType = use == .png ? .png : use == .heif ? .heic : .jpeg
                let u = try Exporter.write(cg, type: type, name: "\(file).\(use == .png ? "png" : use == .heif ? "heic" : "jpg")")
                try await Exporter.saveToPhotos(u, video: false)
                say("Saved to Photos, \(label)")
            case .share:
                shareURL = try Exporter.write(cg, type: .png, name: file + ".png")
            case .layer, .freeze:
                let name = try media.addImage(cg)
                _ = await media.info(name)
                var s = Clip()
                s.kind = .image; s.media = name; s.sourceDuration = 2; s.name = "Frame"
                if use == .freeze, let c, c.kind == .video {
                    // The still keeps the clip's framing and look at that moment.
                    let l = t - c.start
                    s.grade = c.grade; s.effects = c.effects; s.crop = c.crop; s.flipH = c.flipH; s.flipV = c.flipV; s.fill = c.fill; s.blend = c.blend; s.key = c.key; s.mask = c.mask
                    s.x = Anim(c.x.at(l)); s.y = Anim(c.y.at(l)); s.scale = Anim(c.scale.at(l)); s.rotation = Anim(c.rotation.at(l)); s.opacity = Anim(c.opacity.at(l))
                    edit { $0.insertStill(s, splitting: c.id, at: t) }
                } else {
                    s.scale = Anim(0.5)
                    edit { $0.addLayer(s, kind: .overlay, at: t) }
                }
                selection = s.id
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    // MARK: Captions

    func addCues(_ cues: [Cue]) {
        guard !cues.isEmpty else { say("No captions found in that file."); return }
        edit { p in
            var track = Track(kind: .text, name: "Captions")
            var end = 0.0
            for q in cues {
                var c = Clip()
                c.kind = .text; c.text = captionStyle; c.text.text = q.text; c.y = Anim(0.3)
                c.start = max(p.q(q.start), end)
                c.sourceDuration = max(p.frame, p.q(q.end) - c.start)
                end = c.end
                track.clips.append(c)
            }
            let at = p.tracks.firstIndex { $0.kind == .audio } ?? p.tracks.count
            p.tracks.insert(track, at: at)
            selection = track.clips.first?.id
        }
        panel = .text
        say("\(cues.count) captions added. Style one, then tap Apply to all.")
    }

    func exportSRT() {
        guard let t = project.track(of: selection).flatMap({ $0.kind == .text ? $0 : nil }) ?? project.tracks.filter({ $0.kind == .text }).max(by: { $0.clips.count < $1.clips.count }) else { say("There are no captions yet."); return }
        let s = CaptionTools.srt(t.clips.map { Cue(start: $0.start, end: $0.end, text: $0.text.text) })
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(project.name.replacingOccurrences(of: "/", with: "-")).srt")
        do { try s.write(to: u, atomically: true, encoding: .utf8); shareURL = u } catch { say(error.localizedDescription) }
    }

    func styleAllCaptions() {
        guard let c = clip, let r = project.find(c.id) else { return }
        captionStyle = c.text
        edit { p in
            for i in p.tracks[r.track].clips.indices {
                let words = p.tracks[r.track].clips[i].text.text
                p.tracks[r.track].clips[i].text = c.text
                p.tracks[r.track].clips[i].text.text = words
                p.tracks[r.track].clips[i].x = Anim(c.x.at(0)); p.tracks[r.track].clips[i].y = Anim(c.y.at(0))
                p.tracks[r.track].clips[i].scale = Anim(c.scale.at(0)); p.tracks[r.track].clips[i].rotation = Anim(c.rotation.at(0))
                p.tracks[r.track].clips[i].motionIn = c.motionIn; p.tracks[r.track].clips[i].motionOut = c.motionOut
            }
        }
        say("Style applied to \(project.tracks[r.track].clips.count) captions.")
    }

    func startTapping(_ lines: [String]) {
        tapLines = lines; tapped = []; tapOpen = false; selection = nil; panel = .tap
    }
    func tapNext() {
        let t = project.q(time)
        if tapOpen { tapped[tapped.count - 1].end = max(t, tapped[tapped.count - 1].start + project.frame) }
        if tapped.count < tapLines.count {
            tapped.append(Cue(start: t, end: t, text: tapLines[tapped.count])); tapOpen = true
            if !isPlaying { play() }
        } else { finishTapping() }
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }
    func tapGap() { if tapOpen { tapped[tapped.count - 1].end = max(project.q(time), tapped[tapped.count - 1].start + project.frame); tapOpen = false } }
    func finishTapping() {
        pause(); tapGap()
        panel = nil
        let done = tapped
        tapLines = []; tapped = []
        if !done.isEmpty { addCues(done) }
    }

    // MARK: Geometry for the preview handles

    /// Centre and size on a canvas of the given size, at the playhead.
    func box(_ c: Clip, canvas: CGSize) -> (centre: CGPoint, size: CGSize, angle: Double)? {
        let l = min(max(0, time - c.start), c.duration)
        var s: CGSize
        switch c.kind {
        case .video, .image:
            guard let i = media.cachedInfo(c.media), i.width > 0 else { return nil }
            let w = Double(i.width) * (1 - c.crop.left - c.crop.right), h = Double(i.height) * (1 - c.crop.top - c.crop.bottom)
            let kx = canvas.width / w, ky = canvas.height / h, k = c.fill ? max(kx, ky) : min(kx, ky)
            s = CGSize(width: w * k, height: h * k)
        case .solid: s = canvas
        case .text:
            guard let e = TextRenderer.image(c.text, canvas: canvas, progress: l / max(0.01, c.duration))?.extent else { return nil }
            s = e.size
        default: return nil
        }
        let k = c.scale.at(l)
        return (CGPoint(x: canvas.width * (0.5 + c.x.at(l)), y: canvas.height * (0.5 + c.y.at(l))), CGSize(width: s.width * k, height: s.height * k), c.rotation.at(l))
    }

    func hit(_ pt: CGPoint, canvas: CGSize) -> UUID? {
        for tr in project.tracks.reversed() where tr.kind != .audio && !tr.hidden && !tr.locked {
            for c in tr.clips.reversed() where c.contains(min(time, project.duration - project.frame)) {
                guard let b = box(c, canvas: canvas) else { continue }
                let a = CGFloat(-b.angle * .pi / 180), dx: CGFloat = pt.x - b.centre.x, dy: CGFloat = pt.y - b.centre.y
                let x: CGFloat = dx * cos(a) - dy * sin(a), y: CGFloat = dx * sin(a) + dy * cos(a)
                if abs(x) < max(22, b.size.width / 2), abs(y) < max(22, b.size.height / 2) { return c.id }
            }
        }
        return nil
    }
}
