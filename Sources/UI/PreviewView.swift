import AVFoundation
import SwiftUI

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    final class V: UIView { override class var layerClass: AnyClass { AVPlayerLayer.self } }
    func makeUIView(context: Context) -> V {
        let v = V()
        (v.layer as? AVPlayerLayer)?.player = player
        (v.layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ v: V, context: Context) {}
}

/// The picture, with drag / pinch / twist on the selected clip.
struct PreviewView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var clock: PlayClock
    var onAdd: () -> Void = {}
    @State private var start: (x: Double, y: Double, s: Double, r: Double)?
    @State private var guideX = false
    @State private var guideY = false

    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width / CGFloat(model.project.width), g.size.height / CGFloat(model.project.height))
            let size = CGSize(width: CGFloat(model.project.width) * k, height: CGFloat(model.project.height) * k)
            ZStack {
                PlayerLayerView(player: model.player).frame(width: size.width, height: size.height)
                ZStack {
                    if guideX { Rectangle().fill(Suite.cyan).frame(width: 1) }
                    if guideY { Rectangle().fill(Suite.cyan).frame(height: 1) }
                    if !model.isPlaying, let c = model.clip, c.isVisual, c.kind != .adjustment, c.contains(min(clock.time, c.end - 0.001)), clock.time >= c.start, let b = model.box(c, canvas: size) {
                        ZStack {
                            Rectangle().stroke(Suite.amber, lineWidth: 1.5)
                            ForEach(0..<4, id: \.self) { i in
                                Circle().fill(Suite.amber).frame(width: 9, height: 9)
                                    .offset(x: (i % 2 == 0 ? -1 : 1) * b.size.width / 2, y: (i < 2 ? -1 : 1) * b.size.height / 2)
                            }
                        }
                        .frame(width: max(4, b.size.width), height: max(4, b.size.height))
                        .rotationEffect(.degrees(b.angle)).position(b.centre)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .onTapGesture { pt in model.selection = model.hit(pt, canvas: size) }
                .gesture(move(size).simultaneously(with: pinch).simultaneously(with: twist))
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .background(Color.black)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview")
        .overlay {
            if model.project.isEmpty {
                Button(action: onAdd) {
                    VStack(spacing: 8) {
                        Image(systemName: "plus.rectangle.on.rectangle").font(.system(size: 34))
                        Text("Tap here to add videos,\nphotos or music").font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                    }
                    .foregroundStyle(Suite.cyan)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func begin() -> Bool {
        guard let c = model.clip, c.isVisual, c.kind != .adjustment else { return false }
        if start == nil {
            if model.isPlaying { model.pause() }
            let t = clock.time - c.start
            start = (c.x.at(t), c.y.at(t), c.scale.at(t), c.rotation.at(t))
        }
        return true
    }

    private func set(_ path: WritableKeyPath<Clip, Anim>, _ v: Double) {
        let t = clock.time
        model.updateClip("gesture") { $0[keyPath: path].set(v, at: t - $0.start) }
    }

    private func move(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                guard begin(), let s = start else { return }
                var x = s.x + v.translation.width / size.width, y = s.y + v.translation.height / size.height
                let gx = abs(x) < 0.015, gy = abs(y) < 0.012
                if gx { x = 0 }; if gy { y = 0 }
                if (gx && !guideX) || (gy && !guideY) { UISelectionFeedbackGenerator().selectionChanged() }
                guideX = gx; guideY = gy
                set(\.x, x); set(\.y, y)
            }
            .onEnded { _ in start = nil; guideX = false; guideY = false }
    }
    private var pinch: some Gesture {
        MagnificationGesture().onChanged { m in guard begin(), let s = start else { return }; set(\.scale, min(max(s.s * m, 0.02), 12)) }.onEnded { _ in start = nil }
    }
    private var twist: some Gesture {
        RotationGesture(minimumAngleDelta: .degrees(6)).onChanged { a in
            guard begin(), let s = start else { return }
            var r = s.r + a.degrees
            let near = (r / 90).rounded() * 90
            if abs(r - near) < 3 { r = near }
            set(\.rotation, r)
        }.onEnded { _ in start = nil }
    }
}

/// Live luma waveform and RGB histogram of the finished picture.
struct ScopesView: View {
    let model: EditorModel
    @State private var wave: [Float] = []
    @State private var hist: [[Float]] = []
    static let cols = 96, rows = 48

    var body: some View {
        HStack(spacing: 8) {
            Canvas { c, s in
                for v in [0.0, 0.25, 0.5, 0.75, 1] { c.fill(Path(CGRect(x: 0, y: (1 - v) * (s.height - 1), width: s.width, height: 0.5)), with: .color(Suite.amber.opacity(0.25))) }
                guard wave.count == Self.cols * Self.rows else { return }
                let w = s.width / CGFloat(Self.cols), h = s.height / CGFloat(Self.rows)
                for x in 0..<Self.cols { for y in 0..<Self.rows {
                    let v = wave[y * Self.cols + x]
                    if v > 0 { c.fill(Path(CGRect(x: CGFloat(x) * w, y: s.height - CGFloat(y + 1) * h, width: w, height: h)), with: .color(Color(red: 0.5, green: 1, blue: 0.6).opacity(Double(min(1, v * 0.07))))) }
                } }
            }.background(Suite.lcd)
            Canvas { c, s in
                for (i, col) in [Color.red, .green, .blue].enumerated() where i < hist.count {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: s.height))
                    for (k, v) in hist[i].enumerated() { p.addLine(to: CGPoint(x: CGFloat(k) / 63 * s.width, y: s.height * (1 - CGFloat(v)))) }
                    p.addLine(to: CGPoint(x: s.width, y: s.height))
                    c.blendMode = .screen
                    c.fill(p, with: .color(col.opacity(0.6)))
                }
            }.background(Suite.lcd)
        }
        .frame(height: 70)
        .accessibilityLabel("Brightness waveform and colour histogram")
        .task { while !Task.isCancelled { sample(); try? await Task.sleep(nanoseconds: 200_000_000) } }
    }

    private func sample() {
        guard let item = model.player.currentItem, let pb = model.output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return }
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        var w = [Float](repeating: 0, count: Self.cols * Self.rows), h = [[Float]](repeating: [Float](repeating: 0, count: 64), count: 3)
        for x in stride(from: 0, to: W, by: max(1, W / 288)) { for y in stride(from: 0, to: H, by: max(1, H / 120)) {
            let q = base + y * bpr + x * 4
            let b = Float(q[0]), g = Float(q[1]), r = Float(q[2])
            let l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255
            w[min(Self.rows - 1, Int(l * Float(Self.rows))) * Self.cols + min(Self.cols - 1, x * Self.cols / W)] += 1
            h[0][Int(r) / 4] += 1; h[1][Int(g) / 4] += 1; h[2][Int(b) / 4] += 1
        } }
        let m = max(1, h.flatMap { $0.dropFirst().dropLast() }.max() ?? 1)
        wave = w; hist = h.map { $0.map { min(1, $0 / m) } }
    }
}
