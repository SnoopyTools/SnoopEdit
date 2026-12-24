import Combine
import SwiftUI
import UIKit

struct TimelineView_: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    var onAdd: () -> Void
    func makeUIView(context: Context) -> TimelineControl { TimelineControl(model: model, onAdd: onAdd) }
    func updateUIView(_ v: TimelineControl, context: Context) { v.onAdd = onAdd; v.sync() }
}

/// The timeline. A scroll view supplies the physics; one canvas draws only what's on screen.
final class TimelineControl: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let model: EditorModel
    var onAdd: () -> Void
    private let scroll = UIScrollView()
    private let canvas = Canvas_()
    private var clockSub: Any?
    private let handlePan = UIPanGestureRecognizer()
    private let press = UILongPressGestureRecognizer()
    private let ruler: CGFloat = 24, gutter: CGFloat = 30, gap: CGFloat = 4

    // Gesture state
    private var trimEdge: TrimEdge?, trimClip: UUID?, trimBase: Project?, trimOffset: CGFloat = 0
    private var drag: (id: UUID, grab: Double, start: Double, track: Int, newLayer: Bool)?
    private var dragPoint = CGPoint.zero
    private var link: CADisplayLink?
    private var snapped: Double?
    private var pinchPPS = 0.0
    private var ignoreScroll = false

    final class Canvas_: UIView { var paint: ((CGContext) -> Void)?; override func draw(_ r: CGRect) { if let c = UIGraphicsGetCurrentContext() { paint?(c) } } }

    init(model: EditorModel, onAdd: @escaping () -> Void) {
        self.model = model; self.onAdd = onAdd
        super.init(frame: .zero)
        backgroundColor = UIColor(Suite.background)
        clipsToBounds = true
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false; scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true; scroll.isDirectionalLockEnabled = true
        scroll.contentInsetAdjustmentBehavior = .never; scroll.scrollsToTop = false
        addSubview(scroll)
        canvas.isUserInteractionEnabled = false; canvas.isOpaque = false; canvas.backgroundColor = .clear
        canvas.paint = { [weak self] in self?.paint($0) }
        addSubview(canvas)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        scroll.addGestureRecognizer(tap)
        handlePan.addTarget(self, action: #selector(trimming)); handlePan.delegate = self; handlePan.maximumNumberOfTouches = 1
        scroll.addGestureRecognizer(handlePan)
        scroll.panGestureRecognizer.require(toFail: handlePan)
        press.addTarget(self, action: #selector(moving)); press.minimumPressDuration = 0.28
        scroll.addGestureRecognizer(press)
        scroll.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        clockSub = model.clock.$time.sink { [weak self] t in self?.follow(t) }
        model.thumbs.changed = { [weak self] in self?.canvas.setNeedsDisplay() }
        isAccessibilityElement = true
        accessibilityLabel = "Timeline"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds; canvas.frame = bounds
        sync()
    }

    // MARK: Layout maths

    private var pps: CGFloat { CGFloat(model.pps) }
    private var p: Project { model.project }
    private func height(_ k: TrackKind) -> CGFloat { k == .main ? 54 : k == .overlay ? 40 : k == .text ? 28 : 38 }

    /// Track indexes from top to bottom.
    private var rows: [(track: Int, y: CGFloat, h: CGFloat)] {
        let order = p.tracks.indices.filter { p.tracks[$0].kind != .audio }.reversed() + p.tracks.indices.filter { p.tracks[$0].kind == .audio }
        var y = ruler + 8
        return order.map { i in let h = height(p.tracks[i].kind); defer { y += h + gap }; return (i, y, h) }
    }
    private var contentHeight: CGFloat { (rows.last.map { $0.y + $0.h } ?? 0) + 14 }
    private func x(_ t: Double) -> CGFloat { bounds.width / 2 + CGFloat(t) * pps - scroll.contentOffset.x }
    private func t(_ x: CGFloat) -> Double { Double((x - bounds.width / 2 + scroll.contentOffset.x) / pps) }
    private func rect(_ c: Clip, _ r: (track: Int, y: CGFloat, h: CGFloat)) -> CGRect {
        CGRect(x: x(c.start), y: r.y - scroll.contentOffset.y, width: max(3, CGFloat(c.duration) * pps), height: r.h)
    }

    func sync() {
        guard bounds.width > 0 else { return }
        ignoreScroll = true
        scroll.contentSize = CGSize(width: bounds.width + CGFloat(p.duration) * pps, height: max(bounds.height, contentHeight))
        reveal()
        ignoreScroll = false
        follow(model.clock.time)
    }

    private var shown = ""
    /// Keeps the row being worked on in view when the selection or the space changes.
    private func reveal() {
        let key = "\(model.selection?.uuidString ?? "-")|\(Int(bounds.height))|\(p.tracks.count)"
        guard key != shown, trimEdge == nil, drag == nil else { return }
        shown = key
        let track = p.find(model.selection)?.track ?? 0
        guard let r = rows.first(where: { $0.track == track }) else { return }
        var y = scroll.contentOffset.y
        if r.y - y < ruler + 4 { y = r.y - ruler - 6 }
        if r.y + r.h - y > bounds.height - 4 { y = r.y + r.h - bounds.height + 6 }
        scroll.contentOffset.y = min(max(0, y), max(0, scroll.contentSize.height - bounds.height))
    }

    private static let testing = ProcessInfo.processInfo.arguments.contains("--uitest")
    override var accessibilityValue: String? {
        get {
            guard Self.testing else { return "\(clockText(model.time, p.fps)) of \(clockText(p.duration, p.fps))" }
            let r = rows.first { $0.track == 0 }
            let main = p.tracks[0].clips.map { c -> String in let f = r.map { rect(c, $0) } ?? .zero; return "[\(f.minX),\(f.minY),\(f.width),\(f.height)]" }
            return "{\"t\":\(model.time),\"dur\":\(p.duration),\"names\":\"\(p.tracks[0].clips.map(\.name).joined(separator: ","))\",\"tracks\":\(p.tracks.count),\"sel\":\"\(model.clip?.name ?? "")\",\"x\":\(model.clip?.x.base ?? 0),\"scale\":\(model.clip?.scale.base ?? 0),\"exp\":\(model.clip?.grade.exposure ?? 0),\"pps\":\(model.pps),\"main\":[\(main.joined(separator: ","))]}"
        }
        set {}
    }

    private func follow(_ time: Double) {
        guard !scroll.isTracking, !scroll.isDecelerating, !scroll.isDragging, trimEdge == nil, drag == nil else { canvas.setNeedsDisplay(); return }
        ignoreScroll = true
        scroll.contentOffset.x = CGFloat(time) * pps
        ignoreScroll = false
        canvas.setNeedsDisplay()
    }

    func scrollViewDidScroll(_ s: UIScrollView) {
        canvas.setNeedsDisplay()
        guard !ignoreScroll, s.isTracking || s.isDecelerating || s.isDragging, trimEdge == nil, drag == nil else { return }
        let time = Double(s.contentOffset.x / pps)
        if abs(time - model.time) > 1e-4 { if model.isPlaying { model.pause() }; model.seek(time) }
    }

    // MARK: Hit testing

    private func clipAt(_ pt: CGPoint) -> (Clip, Int)? {
        guard pt.x > gutter else { return nil }
        for r in rows where pt.y >= r.y - scroll.contentOffset.y - 2 && pt.y <= r.y + r.h - scroll.contentOffset.y + 2 {
            if let c = p.tracks[r.track].clips.last(where: { rect($0, r).contains(CGPoint(x: pt.x, y: rect($0, r).midY)) }) { return (c, r.track) }
        }
        return nil
    }

    private func handleAt(_ pt: CGPoint) -> (UUID, TrimEdge)? {
        guard let c = model.clip, let ref = p.find(c.id), !p.tracks[ref.track].locked, let r = rows.first(where: { $0.track == ref.track }) else { return nil }
        let f = rect(c, r)
        guard pt.y > f.minY - 8, pt.y < f.maxY + 8 else { return nil }
        let inside: CGFloat = min(12, f.width / 3)
        if pt.x > f.minX - 28, pt.x < f.minX + inside { return (c.id, .start) }
        if pt.x < f.maxX + 28, pt.x > f.maxX - inside { return (c.id, .end) }
        return nil
    }

    private func badge(_ i: Int, _ r: (track: Int, y: CGFloat, h: CGFloat)) -> CGRect {
        let c = p.tracks[0].clips[i]
        let mid = x(c.start + p.transitionLength(i) / 2)
        return CGRect(x: mid - 11, y: r.y - scroll.contentOffset.y + r.h / 2 - 11, width: 22, height: 22)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g === handlePan ? handleAt(start(of: handlePan)) != nil : true
    }
    private func start(of g: UIPanGestureRecognizer) -> CGPoint {
        let l = g.location(in: self), d = g.translation(in: self)
        return CGPoint(x: l.x - d.x, y: l.y - d.y)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let pt = g.location(in: self)
        if pt.x < gutter, let r = rows.first(where: { pt.y >= $0.y - scroll.contentOffset.y && pt.y <= $0.y + $0.h - scroll.contentOffset.y }) {
            let tr = p.tracks[r.track]
            model.edit { q in
                if tr.kind == .audio || tr.kind == .main { q.tracks[r.track].muted.toggle() } else { q.tracks[r.track].hidden.toggle() }
            }
            return
        }
        if pt.y < ruler { model.seek(t(pt.x)); return }
        if let r = rows.first(where: { $0.track == 0 }) {
            for i in p.tracks[0].clips.indices.dropFirst() where badge(i, r).insetBy(dx: -5, dy: -8).contains(pt) {
                model.selection = p.tracks[0].clips[i].id; model.panel = .transition
                UISelectionFeedbackGenerator().selectionChanged(); return
            }
            if addButton(r).insetBy(dx: -4, dy: -4).contains(pt) { onAdd(); return }
        }
        let hit = clipAt(pt)?.0.id
        model.selection = hit == model.selection ? nil : hit
        UISelectionFeedbackGenerator().selectionChanged()
        canvas.setNeedsDisplay()
    }

    private func addButton(_ r: (track: Int, y: CGFloat, h: CGFloat)) -> CGRect {
        CGRect(x: x(p.tracks[0].clips.last?.end ?? 0) + 10, y: r.y - scroll.contentOffset.y, width: 46, height: r.h)
    }

    // MARK: Trimming

    @objc private func trimming(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            guard let (id, e) = handleAt(start(of: g)) else { return }
            trimClip = id; trimEdge = e; trimBase = model.beginGesture(); trimOffset = scroll.contentOffset.x; snapped = nil
        case .changed:
            guard let id = trimClip, let e = trimEdge, let base = trimBase, let c = base.clip(id) else { return }
            var d = Double(g.translation(in: self).x / pps)
            let edge = e == .start ? c.start : c.end
            let hit = Project.snap(edge + d, to: base.snapPoints(excluding: id, playhead: model.time), within: Double(9 / pps))
            if let hit { d = hit - edge }
            if hit != snapped { snapped = hit; if hit != nil { UISelectionFeedbackGenerator().selectionChanged() } }
            var q = base
            q.trim(id, e, by: d)
            model.preview(q)
            // On the main track the clip stays put, so slide the view to keep the handle under the finger.
            if e == .start, base.find(id)?.track == 0, let n = q.clip(id) {
                ignoreScroll = true; scroll.contentOffset.x = trimOffset - CGFloat(c.duration - n.duration) * pps; ignoreScroll = false
            }
            canvas.setNeedsDisplay()
        case .ended, .cancelled, .failed:
            guard trimEdge != nil else { return }
            trimEdge = nil; trimClip = nil; trimBase = nil; snapped = nil
            model.endGesture(); sync()
        default: break
        }
    }

    // MARK: Moving

    @objc private func moving(_ g: UILongPressGestureRecognizer) {
        dragPoint = g.location(in: self)
        switch g.state {
        case .began:
            guard let (c, tr) = clipAt(dragPoint), !p.tracks[tr].locked else { g.isEnabled = false; g.isEnabled = true; return }
            _ = model.beginGesture()
            model.selection = c.id
            drag = (c.id, t(dragPoint.x) - c.start, c.start, tr, false)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            link = CADisplayLink(target: self, selector: #selector(autoScroll)); link?.add(to: .main, forMode: .common)
            updateDrag()
        case .changed: updateDrag()
        case .ended:
            guard let d = drag else { return }
            endDrag()
            model.edit { q in
                if d.newLayer, let r = q.find(d.id) {
                    let old = q.tracks[0].clips
                    var c = q.tracks[r.track].clips.remove(at: r.index)
                    c.transition = Transition()
                    if r.track == 0 { q.layoutMain(anchors: old) }
                    q.addLayer(c, kind: c.kind == .audio ? .audio : c.kind == .text ? .text : .overlay, at: d.start)
                    q.dropEmptyTracks()
                } else { q.move(d.id, to: d.start, track: d.track) }
            }
            model.seek(model.time); sync()
        case .cancelled, .failed: if drag != nil { endDrag(); sync() }
        default: break
        }
    }
    private func endDrag() { drag = nil; snapped = nil; link?.invalidate(); link = nil; canvas.setNeedsDisplay() }

    private func updateDrag() {
        guard var d = drag, let c = p.clip(d.id) else { return }
        var s = max(0, t(dragPoint.x) - d.grab)
        let points = p.snapPoints(excluding: d.id, playhead: model.time), w = Double(9 / pps)
        let a = Project.snap(s, to: points, within: w), b = Project.snap(s + c.duration, to: points, within: w)
        let hit = a ?? b
        if let a { s = a } else if let b { s = b - c.duration }
        if hit != snapped { snapped = hit; if hit != nil { UISelectionFeedbackGenerator().selectionChanged() } }
        d.start = max(0, s)
        let y = dragPoint.y + scroll.contentOffset.y
        d.newLayer = false
        if let r = rows.first(where: { y >= $0.y - 2 && y <= $0.y + $0.h + 2 }), p.canPlace(c, on: p.tracks[r.track].kind), !p.tracks[r.track].locked { d.track = r.track }
        else if let top = rows.first, y < top.y, c.kind != .audio { d.newLayer = true }
        else if let end = rows.last, y > end.y + end.h, c.kind == .audio { d.newLayer = true }
        drag = d
        canvas.setNeedsDisplay()
    }

    @objc private func autoScroll() {
        guard drag != nil else { return }
        let edge: CGFloat = 50
        var v: CGFloat = 0
        if dragPoint.x < edge { v = -(edge - dragPoint.x) / 6 } else if dragPoint.x > bounds.width - edge { v = (dragPoint.x - bounds.width + edge) / 6 }
        guard v != 0 else { return }
        ignoreScroll = true
        scroll.contentOffset.x = min(max(0, scroll.contentOffset.x + v), max(0, scroll.contentSize.width - bounds.width))
        ignoreScroll = false
        updateDrag()
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        if g.state == .began { pinchPPS = model.pps }
        if g.state == .changed { model.pps = min(max(pinchPPS * Double(g.scale), 3), 900); scroll.contentOffset.x = CGFloat(model.time) * pps; sync() }
    }

    // MARK: Drawing

    private func paint(_ g: CGContext) {
        let W = bounds.width, H = bounds.height
        for r in rows {
            let y = r.y - scroll.contentOffset.y
            guard y < H, y + r.h > ruler else { continue }
            UIColor(white: 1, alpha: r.track == 0 ? 0.05 : 0.025).setFill()
            g.fill(CGRect(x: 0, y: y, width: W, height: r.h))
            let tr = p.tracks[r.track]
            for c in tr.clips where c.id != drag?.id {
                let f = rect(c, r)
                if f.maxX > -30, f.minX < W + 30 { draw(c, in: f, track: tr, g) }
            }
            if r.track == 0 {
                for i in tr.clips.indices.dropFirst() where drag == nil {
                    let b = badge(i, r)
                    guard b.maxX > 0, b.minX < W else { continue }
                    let on = tr.clips[i].transition.kind != .none
                    let path = UIBezierPath(roundedRect: b, cornerRadius: 5)
                    (on ? UIColor(Suite.amber) : UIColor(white: 0.16, alpha: 1)).setFill(); path.fill()
                    UIColor.black.setStroke(); path.stroke()
                    symbol(on ? "arrow.left.arrow.right" : "plus", 10, on ? .black : .white, at: CGPoint(x: b.midX, y: b.midY))
                }
                let b = addButton(r)
                if b.minX < W, drag == nil {
                    let path = UIBezierPath(roundedRect: b, cornerRadius: 6)
                    UIColor(white: 0.17, alpha: 1).setFill(); path.fill()
                    symbol("plus", 18, UIColor(Suite.cyan), at: CGPoint(x: b.midX, y: b.midY))
                }
            }
        }
        // Clip being moved
        if let d = drag, let c = p.clip(d.id), let r = rows.first(where: { $0.track == d.track }) {
            var ghost = c; ghost.start = d.start
            var f = rect(ghost, r)
            if d.newLayer { f.origin.y = c.kind == .audio ? (rows.last.map { $0.y + $0.h + 4 } ?? 0) - scroll.contentOffset.y : ruler + 1 }
            if d.track == 0, !d.newLayer {
                let mid = d.start + c.duration / 2
                let others = p.tracks[0].clips.filter { $0.id != d.id }
                let at = others.first { mid < $0.start + $0.duration / 2 }?.start ?? p.tracks[0].clips.last?.end ?? 0
                UIColor(Suite.cyan).setFill(); g.fill(CGRect(x: x(at) - 1.5, y: r.y - scroll.contentOffset.y - 3, width: 3, height: r.h + 6))
            }
            g.setAlpha(0.8); draw(ghost, in: f, track: p.tracks[d.track], g); g.setAlpha(1)
        }
        if let s = snapped { UIColor(Suite.cyan).setFill(); g.fill(CGRect(x: x(s) - 0.5, y: ruler, width: 1, height: H)) }
        drawRuler(g, W)
        drawGutter(g, H)
        // Playhead
        let px = trimEdge != nil || drag != nil ? x(model.time) : W / 2
        UIColor(Suite.red).setFill()
        g.setShadow(offset: .zero, blur: 2, color: UIColor.black.cgColor)
        g.fill(CGRect(x: px - 1, y: 8, width: 2, height: H))
        g.move(to: CGPoint(x: px - 7, y: 4)); g.addLine(to: CGPoint(x: px + 7, y: 4)); g.addLine(to: CGPoint(x: px, y: 14)); g.closePath(); g.fillPath()
        g.setShadow(offset: .zero, blur: 0, color: nil)
    }

    private func drawRuler(_ g: CGContext, _ W: CGFloat) {
        UIColor(Suite.background).setFill(); g.fill(CGRect(x: 0, y: 0, width: W, height: ruler))
        let steps: [Double] = [p.frame, p.frame * 5, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { CGFloat($0) * pps >= 62 } ?? 600
        let a = max(0, floor(t(0) / step)), b = min(ceil(t(W) / step), ceil(p.duration / step) + 1)
        let font = UIFont.monospacedSystemFont(ofSize: 9, weight: .medium)
        if b >= a { for i in Int(a)...Int(b) {
            let time = Double(i) * step, X = x(time)
            UIColor(white: 1, alpha: 0.3).setFill(); g.fill(CGRect(x: X, y: ruler - 8, width: 1, height: 8))
            for k in 1..<5 { g.fill(CGRect(x: X + CGFloat(step * Double(k) / 5) * pps, y: ruler - 4, width: 0.5, height: 4)) }
            let s = step < 0.5 ? "\(Int((time * Double(p.fps)).rounded()))f" : step < 1 ? String(format: "%.1f", time) : String(format: "%d:%02d", Int(time) / 60, Int(time) % 60)
            (s as NSString).draw(at: CGPoint(x: X + 3, y: 3), withAttributes: [.font: font, .foregroundColor: UIColor(Suite.amber).withAlphaComponent(0.7)])
        } }
        for m in p.markers {
            let X = x(m.t)
            UIColor(Suite.cyan).setFill()
            g.move(to: CGPoint(x: X, y: ruler)); g.addLine(to: CGPoint(x: X - 5, y: ruler - 7)); g.addLine(to: CGPoint(x: X + 5, y: ruler - 7)); g.closePath(); g.fillPath()
        }
    }

    private func drawGutter(_ g: CGContext, _ H: CGFloat) {
        for r in rows {
            let y = r.y - scroll.contentOffset.y
            guard y + r.h > ruler, y < H else { continue }
            let tr = p.tracks[r.track]
            UIColor(Suite.panel).withAlphaComponent(0.92).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: y, width: gutter - 3, height: r.h), byRoundingCorners: [.topRight, .bottomRight], cornerRadii: CGSize(width: 5, height: 5)).fill()
            let off = tr.muted || tr.hidden
            let icon = tr.locked ? "lock.fill" : tr.kind == .audio ? (tr.muted ? "speaker.slash.fill" : tr.isVoice ? "mic.fill" : "music.note")
                : tr.kind == .main ? (tr.muted ? "speaker.slash.fill" : "speaker.wave.2.fill") : tr.hidden ? "eye.slash.fill" : tr.kind == .text ? "textformat" : "square.stack.3d.up.fill"
            symbol(icon, 11, off ? UIColor(Suite.red) : UIColor(white: 1, alpha: 0.6), at: CGPoint(x: (gutter - 3) / 2, y: y + r.h / 2))
        }
        UIColor(Suite.background).setFill(); g.fill(CGRect(x: 0, y: 0, width: gutter, height: ruler))
    }

    private static var symbols: [String: UIImage] = [:]
    private func symbol(_ name: String, _ size: CGFloat, _ c: UIColor, at p: CGPoint) {
        let key = "\(name)\(size)\(c.hashValue)"
        let img = Self.symbols[key] ?? UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?.withTintColor(c, renderingMode: .alwaysOriginal)
        Self.symbols[key] = img
        if let img { img.draw(at: CGPoint(x: p.x - img.size.width / 2, y: p.y - img.size.height / 2)) }
    }

    static func tint(_ k: ClipKind) -> UIColor {
        switch k {
        case .video: return UIColor(red: 0.17, green: 0.24, blue: 0.33, alpha: 1)
        case .image: return UIColor(red: 0.20, green: 0.27, blue: 0.24, alpha: 1)
        case .text: return UIColor(red: 0.55, green: 0.38, blue: 0.08, alpha: 1)
        case .audio: return UIColor(red: 0.08, green: 0.34, blue: 0.40, alpha: 1)
        case .adjustment: return UIColor(red: 0.36, green: 0.22, blue: 0.46, alpha: 1)
        case .solid: return UIColor(white: 0.25, alpha: 1)
        }
    }

    private func draw(_ c: Clip, in f: CGRect, track: Track, _ g: CGContext) {
        let body = f.insetBy(dx: 0.5, dy: 0)
        let vis = body.intersection(CGRect(x: -20, y: -100, width: bounds.width + 40, height: bounds.height + 200))
        g.saveGState()
        UIBezierPath(roundedRect: body, cornerRadius: min(5, body.width / 2)).addClip()
        (c.kind == .solid ? UIColor(c.solid.ui) : Self.tint(c.kind)).setFill(); g.fill(vis)
        let wantsWave = c.hasAudio && (c.kind == .audio || c.kind == .video)
        let waveH = c.kind == .audio ? f.height : 14
        if c.kind == .video || c.kind == .image {
            let info = model.media.cachedInfo(c.media)
            let ratio = info.map { $0.height > 0 ? CGFloat($0.width) / CGFloat($0.height) : 1 } ?? 1
            let th = f.height - (wantsWave ? waveH : 0), tw = max(18, min(120, th * ratio))
            // Picture spacing in media time, from a fixed ladder so zooming reuses pictures.
            let need = Double(tw / pps) * c.averageSpeed
            let step = [0.25, 0.5, 1, 2, 5, 10, 30, 60, 120].last { $0 <= max(0.25, need) } ?? 0.25
            var i = floor((vis.minX - f.minX) / tw)
            while f.minX + i * tw < vis.maxX {
                let X = f.minX + i * tw
                let time = c.mediaTime(c.start + Double((i + 0.5) * tw / pps))
                if let img = model.thumbs.image(c.media, at: min(time, max(0, c.mediaLength - 0.05)), step: step, isStill: c.kind == .image), img.size.width > 0 {
                    let k = max(tw / img.size.width, th / img.size.height), s = CGSize(width: img.size.width * k, height: img.size.height * k)
                    g.saveGState(); g.clip(to: CGRect(x: X, y: f.minY, width: tw, height: th))
                    img.draw(in: CGRect(x: X + (tw - s.width) / 2, y: f.minY + (th - s.height) / 2, width: s.width, height: s.height))
                    g.restoreGState()
                }
                i += 1
            }
        }
        if wantsWave, let w = model.thumbs.wave(c.media), !w.isEmpty {
            let base = f.maxY, quiet = c.muted || track.muted
            UIColor(Suite.cyan).withAlphaComponent(quiet ? 0.2 : 0.8).setFill()
            if c.kind == .video { UIColor(white: 0, alpha: 0.5).setFill(); g.fill(CGRect(x: vis.minX, y: base - waveH, width: vis.width, height: waveH)); UIColor(Suite.cyan).withAlphaComponent(quiet ? 0.2 : 0.8).setFill() }
            var X = vis.minX
            while X < vis.maxX {
                let local = Double((X - f.minX) / pps)
                let k = Int(c.mediaTime(c.start + local) * Double(Thumbs.wavesPerSecond))
                let k2 = max(k, Int(c.mediaTime(c.start + local + Double(2 / pps)) * Double(Thumbs.wavesPerSecond)))
                if k >= 0, k < w.count {
                    var v = w[k...min(k2, w.count - 1)].max() ?? 0
                    v *= Float(c.volume.at(local))
                    if c.fadeIn > 0 { v *= Float(min(1, local / c.fadeIn)) }
                    if c.fadeOut > 0 { v *= Float(min(1, max(0, (c.duration - local) / c.fadeOut))) }
                    let h = max(1, min(1, CGFloat(v)) * (waveH - 2))
                    g.fill(CGRect(x: X, y: c.kind == .audio ? base - waveH / 2 - h / 2 : base - h, width: 1.5, height: h))
                }
                X += 2
            }
        }
        // Label
        var label = c.kind == .text ? c.text.text.replacingOccurrences(of: "\n", with: " ") : c.name
        if c.isTimed, abs(c.averageSpeed - 1) > 0.01 { label = String(format: "%.2g× ", c.averageSpeed) + label }
        if !c.effects.isEmpty || !c.grade.isNeutral { label = "✦ " + label }
        if !label.isEmpty, body.width > 24 {
            let at = CGPoint(x: max(f.minX, gutter) + 5, y: c.kind == .text ? f.midY - 7 : f.minY + 2)
            let sh = NSShadow(); sh.shadowBlurRadius = 2; sh.shadowColor = UIColor.black
            (label as NSString).draw(in: CGRect(x: at.x, y: at.y, width: max(0, f.maxX - at.x - 3), height: 14), withAttributes: [
                .font: UIFont.monospacedSystemFont(ofSize: c.kind == .text ? 11 : 9, weight: .semibold), .foregroundColor: UIColor.white, .shadow: sh,
                .paragraphStyle: { let s = NSMutableParagraphStyle(); s.lineBreakMode = .byTruncatingTail; return s }()])
        }
        g.restoreGState()
        guard c.id == model.selection else { return }
        // Selection frame, handles, keyframes
        UIColor(Suite.amber).setStroke()
        let line = UIBezierPath(roundedRect: body, cornerRadius: 5); line.lineWidth = 2; line.stroke()
        UIColor(Suite.amber).setFill()
        for (X, corners) in [(f.minX - 13, UIRectCorner([.topLeft, .bottomLeft])), (f.maxX - 1, UIRectCorner([.topRight, .bottomRight]))] {
            let r = CGRect(x: X, y: f.minY - 1, width: 14, height: f.height + 2)
            UIBezierPath(roundedRect: r, byRoundingCorners: corners, cornerRadii: CGSize(width: 6, height: 6)).fill()
            UIColor(white: 0, alpha: 0.7).setFill(); g.fill(CGRect(x: r.midX - 1, y: r.midY - 7, width: 2, height: 14)); UIColor(Suite.amber).setFill()
        }
        for k in c.keyTimes {
            let X = x(c.start + k), Y = f.maxY - 7
            guard X >= f.minX - 1, X <= f.maxX + 1 else { continue }
            g.move(to: CGPoint(x: X, y: Y - 5)); g.addLine(to: CGPoint(x: X + 5, y: Y)); g.addLine(to: CGPoint(x: X, y: Y + 5)); g.addLine(to: CGPoint(x: X - 5, y: Y)); g.closePath()
            UIColor.white.setFill(); g.fillPath()
        }
    }
}
