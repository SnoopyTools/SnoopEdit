import SwiftUI
import UniformTypeIdentifiers

struct PanelView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var clock: PlayClock
    let panel: Panel

    var title: String {
        switch panel {
        case .color: return "Colour"
        case .key: return "Green screen"
        case .jog: return "Jog & frames"
        case .tap: return "Tap-along captions"
        case .voice: return "Voiceover"
        case .solid: return "Colour clip"
        default: return panel.rawValue.capitalized
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                SuiteLabel(title)
                Spacer()
                if [.transform, .volume, .blend].contains(panel), let c = model.clip, !c.keyTimes.isEmpty {
                    Button { model.jumpKey(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(SuiteKeyStyle(width: 34, height: 26)).accessibilityLabel("Previous keyframe")
                    Image(systemName: "diamond.fill").font(.system(size: 9)).foregroundStyle(Suite.amber)
                    Button { model.jumpKey(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(SuiteKeyStyle(width: 34, height: 26)).accessibilityLabel("Next keyframe")
                }
                if panel != .tap {
                    Button { model.panel = nil } label: { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }
                        .buttonStyle(SuiteKeyStyle(lit: Suite.cyan, width: 46, height: 28)).accessibilityLabel("Done")
                }
            }
            .padding(.horizontal, 12).padding(.top, 8)
            if panel == .jog { JogPanel(model: model) }
            else if panel == .tap { TapPanel(model: model) }
            else { ScrollView { content.padding(.horizontal, 12).padding(.bottom, 14) } }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Suite.panel)
        .overlay(alignment: .top) { Rectangle().fill(Suite.hairline).frame(height: 1) }
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .transform: transform
        case .crop: crop
        case .color: ColorPanel(model: model)
        case .effects: EffectsPanel(model: model)
        case .mask: mask
        case .key: key
        case .blend: blend
        case .animate: animate
        case .transition: transition
        case .speed: SpeedPanel(model: model)
        case .volume: volume
        case .text: TextPanel(model: model)
        case .length, .solid: length
        case .canvas: CanvasPanel(model: model)
        case .mixer: MixerPanel(model: model)
        case .voice: VoicePanel(model: model)
        case .jog, .tap: EmptyView()
        }
    }

    private func pct(_ v: Double) -> String { String(format: "%.0f%%", v * 100) }

    private var transform: some View {
        VStack(spacing: 2) {
            SuiteSlider(label: "Size", value: model.bindAnim(\.scale, 1), range: 0.05...4, reset: 1, text: pct, key: model.keyInfo([\.scale]))
            SuiteSlider(label: "Left / right", value: model.bindAnim(\.x, 0), range: -1...1, key: model.keyInfo([\.x]))
            SuiteSlider(label: "Up / down", value: model.bindAnim(\.y, 0), range: -1...1, key: model.keyInfo([\.y]))
            SuiteSlider(label: "Rotation", value: model.bindAnim(\.rotation, 0), range: -180...180, text: { String(format: "%.0f°", $0) }, key: model.keyInfo([\.rotation]))
            HStack(spacing: 6) {
                Button("Fit") { model.updateClip { $0.fill = false; $0.scale = Anim(1); $0.x = Anim(0); $0.y = Anim(0); $0.rotation = Anim(0) } }.buttonStyle(SuiteKeyStyle(height: 34))
                Button("Fill") { model.updateClip { $0.fill = true; $0.scale = Anim(1); $0.x = Anim(0); $0.y = Anim(0); $0.rotation = Anim(0) } }.buttonStyle(SuiteKeyStyle(height: 34))
                Button { model.updateClip { $0.flipH.toggle() } } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }.buttonStyle(SuiteKeyStyle(lit: model.clip?.flipH == true ? Suite.cyan : nil, height: 34)).accessibilityLabel("Flip sideways")
                Button { model.updateClip { $0.flipV.toggle() } } label: { Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down") }.buttonStyle(SuiteKeyStyle(lit: model.clip?.flipV == true ? Suite.cyan : nil, height: 34)).accessibilityLabel("Flip upside down")
            }.padding(.top, 6)
            easeRow
        }
    }

    /// How the picture moves from the last keyframe to the next.
    @ViewBuilder private var easeRow: some View {
        if let c = model.clip, let t = c.keyTimes.last(where: { $0 <= clock.time - c.start + 0.02 }) {
            let e = Clip.animPaths.lazy.flatMap { c[keyPath: $0].keys }.first { abs($0.t - t) < 0.02 }?.ease ?? .easeInOut
            VStack(alignment: .leading, spacing: 3) {
                SuiteLabel("Move to next keyframe")
                KeyRow(items: Ease.allCases.map { ($0, $0.rawValue) }, selection: Binding(get: { e }, set: { n in
                    model.updateClip { cl in for p in Clip.animPaths { for i in cl[keyPath: p].keys.indices where abs(cl[keyPath: p].keys[i].t - t) < 0.02 { cl[keyPath: p].keys[i].ease = n } } }
                }))
            }.padding(.top, 6)
        }
    }

    private var crop: some View {
        VStack(spacing: 2) {
            SuiteSlider(label: "Left", value: model.bind(\.crop.left, 0), range: 0...0.9, text: pct)
            SuiteSlider(label: "Right", value: model.bind(\.crop.right, 0), range: 0...0.9, text: pct)
            SuiteSlider(label: "Top", value: model.bind(\.crop.top, 0), range: 0...0.9, text: pct)
            SuiteSlider(label: "Bottom", value: model.bind(\.crop.bottom, 0), range: 0...0.9, text: pct)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([("Reset", 0.0), ("1:1", 1.0), ("9:16", 9.0 / 16), ("16:9", 16.0 / 9), ("4:5", 0.8), ("2.39", 2.39)], id: \.0) { n, r in
                        Button(n) { model.cropTo(r) }.buttonStyle(ChipStyle(on: false))
                    }
                }.font(Suite.mono(11))
            }.padding(.top, 6)
        }
    }

    private var mask: some View {
        VStack(spacing: 2) {
            KeyRow(items: MaskShape.allCases.map { ($0, $0.rawValue) }, selection: model.bind(\.mask.shape, .none))
            if let m = model.clip?.mask, m.shape != .none {
                SuiteSlider(label: "Left / right", value: model.bind(\.mask.x, 0.5), range: 0...1, reset: 0.5, text: pct)
                SuiteSlider(label: "Up / down", value: model.bind(\.mask.y, 0.5), range: 0...1, reset: 0.5, text: pct)
                if m.shape == .rect || m.shape == .ellipse { SuiteSlider(label: "Width", value: model.bind(\.mask.w, 0.6), range: 0.02...1.5, reset: 0.6, text: pct) }
                if m.shape != .linear { SuiteSlider(label: "Height", value: model.bind(\.mask.h, 0.6), range: 0.02...1.5, reset: 0.6, text: pct) }
                if m.shape == .rect { SuiteSlider(label: "Corners", value: model.bind(\.mask.corner, 0), range: 0...1, text: pct) }
                SuiteSlider(label: "Rotation", value: model.bind(\.mask.rotation, 0), range: -180...180, text: { String(format: "%.0f°", $0) })
                SuiteSlider(label: "Soft edge", value: model.bind(\.mask.feather, 0.05), range: 0...1, reset: 0.05, text: pct)
                SuiteToggle("Invert", model.bind(\.mask.invert, false)).padding(.top, 4)
            }
        }
    }

    private var key: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                SuiteToggle("Remove colour", model.bind(\.key.on, false))
                SuiteColor(label: "Pick", color: model.bind(\.key.color, .black)).frame(width: 90)
            }
            Text("Tap Pick, then use the dropper on the background in the preview.").font(.caption2).foregroundStyle(Suite.label)
            SuiteSlider(label: "Strength", value: model.bind(\.key.tolerance, 0.35), range: 0...1, reset: 0.35, text: pct)
            SuiteSlider(label: "Soft edge", value: model.bind(\.key.softness, 0.15), range: 0...1, reset: 0.15, text: pct)
            SuiteSlider(label: "Spill fix", value: model.bind(\.key.spill, 0.6), range: 0...1, reset: 0.6, text: pct)
        }
    }

    private var blend: some View {
        VStack(spacing: 4) {
            SuiteSlider(label: "Opacity", value: model.bindAnim(\.opacity, 1), range: 0...1, reset: 1, text: pct, key: model.keyInfo([\.opacity]))
            if model.clip?.kind != .adjustment {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
                    ForEach(BlendMode.allCases) { b in
                        Button { model.updateClip { $0.blend = b } } label: { Text(b.rawValue).font(Suite.mono(11)).frame(maxWidth: .infinity) }.buttonStyle(ChipStyle(on: model.clip?.blend == b))
                    }
                }
            }
        }
    }

    private var animate: some View {
        VStack(alignment: .leading, spacing: 4) {
            SuiteLabel("Start")
            KeyRow(items: MotionKind.allCases.map { ($0, $0.rawValue) }, selection: model.bind(\.motionIn.kind, .none))
            SuiteSlider(label: "Length", value: model.bind(\.motionIn.duration, 0.3), range: 0.05...3, reset: 0.3, text: { String(format: "%.2fs", $0) })
            SuiteLabel("End")
            KeyRow(items: MotionKind.allCases.map { ($0, $0.rawValue) }, selection: model.bind(\.motionOut.kind, .none))
            SuiteSlider(label: "Length", value: model.bind(\.motionOut.duration, 0.3), range: 0.05...3, reset: 0.3, text: { String(format: "%.2fs", $0) })
        }
    }

    @ViewBuilder private var transition: some View {
        if let id = model.selection, let r = model.project.find(id), r.track == 0, r.index > 0 {
            VStack(spacing: 6) {
                SuiteSlider(label: "Length", value: model.bind(\.transition.duration, 0.5), range: 0.1...3, reset: 0.5, text: { String(format: "%.2fs", $0) })
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                    ForEach(TransitionKind.allCases) { k in
                        Button { model.updateClip { $0.transition.kind = k }; model.playTransition() } label: { Text(k.rawValue).font(Suite.mono(11)).frame(maxWidth: .infinity) }
                            .buttonStyle(ChipStyle(on: model.clip?.transition.kind == k))
                    }
                }
                Button("Use on every cut") {
                    guard let t = model.clip?.transition else { return }
                    model.edit { p in for i in p.tracks[0].clips.indices.dropFirst() { p.tracks[0].clips[i].transition = t }; p.layoutMain() }
                }.buttonStyle(SuiteKeyStyle(height: 34))
            }
        } else {
            Text("Transitions go between two clips on the main track. Select the second clip, or tap the + on the cut.").font(.footnote).foregroundStyle(Suite.label).padding(.top, 10)
        }
    }

    private var volume: some View {
        VStack(spacing: 2) {
            SuiteSlider(label: "Volume", value: model.bindAnim(\.volume, 1), range: 0...2, reset: 1, text: pct, key: model.keyInfo([\.volume]))
            SuiteSlider(label: "Fade in", value: model.bind(\.fadeIn, 0), range: 0...5, text: { String(format: "%.1fs", $0) })
            SuiteSlider(label: "Fade out", value: model.bind(\.fadeOut, 0), range: 0...5, text: { String(format: "%.1fs", $0) })
            HStack(spacing: 6) {
                SuiteToggle("Mute", model.bind(\.muted, false))
                if model.clip?.kind == .video { Button("Detach audio") { model.extractAudio() }.buttonStyle(SuiteKeyStyle(height: 32)).disabled(model.clip?.hasAudio != true) }
                Button("Track mixer") { model.panel = .mixer }.buttonStyle(SuiteKeyStyle(height: 32))
            }.padding(.top, 6)
        }
    }

    private var length: some View {
        VStack(spacing: 6) {
            if panel == .solid { SuiteColor(label: "Colour", color: model.bind(\.solid, .black), alpha: false) }
            SuiteSlider(label: "Length", value: Binding(get: { model.clip?.sourceDuration ?? 1 }, set: { v in
                model.edit("length") { p in
                    let d = max(p.frame, p.q(v))
                    if let id = model.selection { p.update(id) { $0.sourceDuration = d } }
                }
            }), range: 0.1...20, reset: 3, text: { String(format: "%.1fs", $0) })
        }
    }
}

extension EditorModel {
    func cropTo(_ ratio: Double) {
        guard let c = clip, let i = media.cachedInfo(c.media), i.width > 0 else { return }
        updateClip { x in
            x.crop = Crop()
            guard ratio > 0 else { return }
            let have = Double(i.width) / Double(i.height)
            if have > ratio { let cut = (1 - ratio / have) / 2; x.crop.left = cut; x.crop.right = cut }
            else { let cut = (1 - have / ratio) / 2; x.crop.top = cut; x.crop.bottom = cut }
        }
    }
    func playTransition() {
        guard let c = clip, c.transition.kind != .none else { return }
        pause()
        seek(max(0, c.start - 0.4))
        Task { try? await Task.sleep(nanoseconds: 350_000_000); play() }
    }
}

// MARK: Colour

struct ColorPanel: View {
    @ObservedObject var model: EditorModel
    @State private var tab = 0
    @State private var importLUT = false
    @AppStorage("scopes") private var scopes = true

    var body: some View {
        VStack(spacing: 6) {
            if scopes { ScopesView(model: model) }
            HStack(spacing: 6) {
                ForEach(Array(["Looks", "Basic", "Wheels", "Curve"].enumerated()), id: \.offset) { i, n in
                    Button { tab = i } label: { Text(n).font(Suite.mono(11, .semibold)).frame(maxWidth: .infinity) }.buttonStyle(ChipStyle(on: tab == i, height: 30))
                }
                Button { scopes.toggle() } label: { Image(systemName: "waveform.path.ecg.rectangle") }.buttonStyle(SuiteKeyStyle(lit: scopes ? Suite.cyan : nil, width: 38, height: 30)).accessibilityLabel("Scopes")
                Button { model.updateClip { $0.grade = Grade() } } label: { Image(systemName: "arrow.counterclockwise") }.buttonStyle(SuiteKeyStyle(width: 38, height: 30)).accessibilityLabel("Reset colour")
            }
            switch tab {
            case 0: looks
            case 1: basic
            case 2: wheels
            default: CurveEditor(points: model.bind(\.grade.curve, [0, 0.25, 0.5, 0.75, 1])).frame(height: 190)
            }
        }
        .fileImporter(isPresented: $importLUT, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data]) { r in
            do { let n = try LUTLibrary.add(try r.get()); model.updateClip { $0.grade.look = n } } catch { model.say(error.localizedDescription) }
        }
    }

    private var looks: some View {
        VStack(spacing: 6) {
            SuiteSlider(label: "Strength", value: model.bind(\.grade.lookAmount, 1), range: 0...1, reset: 1, text: { String(format: "%.0f%%", $0 * 100) })
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                look("None", "")
                ForEach(ColorMath.looks, id: \.0) { look($0.0, $0.0) }
                ForEach(LUTLibrary.names, id: \.self) { n in look(String(n.dropLast(5)), "file:" + n) }
                Button { importLUT = true } label: { Label("Import LUT", systemImage: "square.and.arrow.down").font(Suite.mono(11)).frame(maxWidth: .infinity) }.buttonStyle(ChipStyle(on: false))
            }
        }
    }
    private func look(_ n: String, _ v: String) -> some View {
        Button { model.updateClip { $0.grade.look = v } } label: { Text(n).font(Suite.mono(11)).lineLimit(1).frame(maxWidth: .infinity).padding(.horizontal, 4) }.buttonStyle(ChipStyle(on: model.clip?.grade.look == v))
    }

    private var basic: some View {
        VStack(spacing: 0) {
            Group {
                row("Exposure", \.exposure); row("Contrast", \.contrast); row("Highlights", \.highlights); row("Shadows", \.shadows)
                row("Whites", \.whites); row("Blacks", \.blacks); row("Fade", \.fade, 0...1)
            }
            Group {
                row("Warmth", \.temperature); row("Tint", \.tint); row("Saturation", \.saturation); row("Vibrance", \.vibrance); row("Hue", \.hue)
            }
        }
    }
    private func row(_ n: String, _ p: WritableKeyPath<Grade, Double>, _ r: ClosedRange<Double> = -1...1) -> some View {
        SuiteSlider(label: n, value: model.bind((\Clip.grade).appending(path: p), 0), range: r)
    }

    private var wheels: some View {
        HStack(alignment: .top, spacing: 10) {
            WheelView(name: "Shadows", wheel: model.bind(\.grade.lift, Wheel()))
            WheelView(name: "Mids", wheel: model.bind(\.grade.gamma, Wheel()))
            WheelView(name: "Highlights", wheel: model.bind(\.grade.gain, Wheel()))
        }
    }
}

struct WheelView: View {
    let name: String
    @Binding var wheel: Wheel
    var body: some View {
        VStack(spacing: 8) {
            SuiteLabel(name)
            GeometryReader { g in
                let r = g.size.width / 2
                ZStack {
                    // Colours sit where ColorMath.wheelRGB pushes them: red right, green lower left on screen axes flipped to match.
                    Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center, startAngle: .degrees(0), endAngle: .degrees(-360))).opacity(0.55)
                    Circle().fill(RadialGradient(colors: [Color(white: 0.2), Color(white: 0.2).opacity(0)], center: .center, startRadius: 0, endRadius: r))
                    Circle().stroke(Color.black, lineWidth: 2)
                    Circle().stroke(.white, lineWidth: 2).frame(width: 14, height: 14).offset(x: CGFloat(wheel.x) * r * 0.9, y: CGFloat(-wheel.y) * r * 0.9)
                }
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                    let k = Double(r) * 0.9
                    var x: Double = (Double(v.location.x) - Double(r)) / k
                    var y: Double = (Double(r) - Double(v.location.y)) / k
                    let l: Double = (x * x + y * y).squareRoot()
                    if l > 1 { x /= l; y /= l } else if l < 0.05 { x = 0; y = 0 }
                    wheel.x = x; wheel.y = y
                })
                .onTapGesture(count: 2) { wheel = Wheel() }
            }.aspectRatio(1, contentMode: .fit)
            Slider(value: $wheel.level, in: -1...1).tint(Suite.amber).accessibilityLabel("\(name) brightness")
        }
        .accessibilityHint("Double-tap to reset")
    }
}

struct CurveEditor: View {
    @Binding var points: [Double]
    @State private var held: Int?
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, n = points.count - 1
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Suite.lcd)
                Path { p in for i in 1..<4 { let f = CGFloat(i) / 4; p.move(to: CGPoint(x: f * w, y: 0)); p.addLine(to: CGPoint(x: f * w, y: h)); p.move(to: CGPoint(x: 0, y: f * h)); p.addLine(to: CGPoint(x: w, y: f * h)) } }.stroke(Suite.hairline)
                Path { p in p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0)) }.stroke(Suite.hairline, style: StrokeStyle(dash: [4]))
                Path { p in
                    p.addLines((0...60).map { i -> CGPoint in
                        let x = Double(i) / 60
                        let y = min(max(ColorMath.curve(x, points), 0), 1)
                        return CGPoint(x: CGFloat(x) * w, y: h * CGFloat(1 - y))
                    })
                }.stroke(Suite.amber, lineWidth: 2)
                ForEach(0..<points.count, id: \.self) { i in
                    Circle().fill(held == i ? Suite.cyan : .white).frame(width: 14, height: 14).position(x: CGFloat(i) / CGFloat(n) * w, y: h * (1 - points[i]))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if held == nil { held = min(max(Int((v.startLocation.x / w * CGFloat(n)).rounded()), 0), n) }
                if let i = held { points[i] = min(max(Double(1 - v.location.y / h), 0), 1) }
            }.onEnded { _ in held = nil })
            .onTapGesture(count: 2) { points = [0, 0.25, 0.5, 0.75, 1] }
        }
        .accessibilityLabel("Tone curve")
    }
}

struct EffectsPanel: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        VStack(spacing: 6) {
            ForEach(model.clip?.effects ?? []) { fx in
                HStack(spacing: 4) {
                    Button { change(fx.id) { $0.on.toggle() } } label: { Image(systemName: fx.on ? "eye" : "eye.slash").frame(width: 26, height: 30) }.foregroundStyle(fx.on ? Suite.cyan : Suite.label).accessibilityLabel("Show or hide \(fx.kind.rawValue)")
                    SuiteSlider(label: fx.kind.rawValue, value: Binding(get: { fx.amount }, set: { v in change(fx.id, "fx\(fx.id)") { $0.amount = v } }), range: 0...1, reset: 0.5, text: { String(format: "%.0f", $0 * 100) })
                    Button { model.updateClip { $0.effects.removeAll { $0.id == fx.id } } } label: { Image(systemName: "xmark").frame(width: 26, height: 30) }.foregroundStyle(Suite.label).accessibilityLabel("Remove \(fx.kind.rawValue)")
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                ForEach(EffectKind.allCases) { k in
                    Button { model.updateClip { $0.effects.append(Effect(kind: k)) } } label: { Text(k.rawValue).font(Suite.mono(11)).frame(maxWidth: .infinity) }
                        .buttonStyle(ChipStyle(on: model.clip?.effects.contains { $0.kind == k } == true))
                }
            }
        }
    }
    private func change(_ id: UUID, _ key: String = "", _ f: @escaping (inout Effect) -> Void) {
        model.updateClip(key) { c in if let i = c.effects.firstIndex(where: { $0.id == id }) { f(&c.effects[i]) } }
    }
}

struct SpeedPanel: View {
    @ObservedObject var model: EditorModel
    static let ramps: [(String, [Double])] = [("Even", []), ("Hero", [2.5, 2, 0.35, 2, 2.5]), ("Bullet", [4, 0.3, 0.3, 0.3, 4]), ("Speed up", [0.5, 0.8, 1.3, 2.2, 4]), ("Slow down", [4, 2.2, 1.3, 0.8, 0.5]), ("Wave", [1, 3, 0.6, 3, 1])]
    var body: some View {
        if let c = model.clip {
            VStack(spacing: 6) {
                KeyRow(items: Self.ramps.map { ($0.1, $0.0) }, selection: Binding(get: { c.ramp }, set: { r in model.edit { $0.setSpeed(c.id, speed: 1, ramp: r) } }))
                if c.ramp.isEmpty {
                    // Log scale: as much travel for slow motion as for fast.
                    SuiteSlider(label: "Speed", value: Binding(get: { log2(c.speed) }, set: { v in
                        var s = pow(2, v); for n in [0.25, 0.5, 1, 1.5, 2, 4] where abs(s - n) / n < 0.03 { s = n }
                        model.edit("speed\(c.id)") { $0.setSpeed(c.id, speed: s, ramp: []) }
                    }), range: -4...4, reset: 0, text: { String(format: "%.2f×", pow(2, $0)) })
                } else {
                    ramp(c).frame(height: 110)
                    Text("Drag the points. Up is faster.").font(.caption2).foregroundStyle(Suite.label)
                }
                HStack(spacing: 6) {
                    SuiteToggle("Keep pitch", model.bind(\.keepPitch, true))
                    if c.kind == .video { Button("Reverse") { model.reverse() }.buttonStyle(SuiteKeyStyle(height: 32)) }
                }
                Text(String(format: "Clip length %.2fs", c.duration)).font(Suite.mono(10)).foregroundStyle(Suite.amber)
            }
        }
    }
    private func spot(_ c: Clip, _ i: Int, _ size: CGSize) -> CGPoint {
        CGPoint(x: size.width * CGFloat(i) / CGFloat(max(1, c.ramp.count - 1)), y: level(c.ramp[i], size.height))
    }
    private func level(_ s: Double, _ h: CGFloat) -> CGFloat { h * CGFloat(1 - (log2(s) + 3) / 6) }
    private func ramp(_ c: Clip) -> some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Suite.lcd)
                Path { p in p.move(to: CGPoint(x: 0, y: level(1, h))); p.addLine(to: CGPoint(x: w, y: level(1, h))) }.stroke(Suite.hairline, style: StrokeStyle(dash: [4]))
                Path { p in p.addLines(c.ramp.indices.map { spot(c, $0, g.size) }) }.stroke(Suite.amber, lineWidth: 2)
                ForEach(0..<c.ramp.count, id: \.self) { i in Circle().fill(.white).frame(width: 14, height: 14).position(spot(c, i, g.size)) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                let n = c.ramp.count - 1, i = min(max(Int((v.startLocation.x / w * CGFloat(n)).rounded()), 0), n)
                var r = model.clip?.ramp ?? c.ramp
                guard r.indices.contains(i) else { return }
                r[i] = pow(2, min(max(Double(1 - v.location.y / h) * 6 - 3, -3), 3))
                model.edit("ramp\(c.id)") { $0.setSpeed(c.id, speed: 1, ramp: r) }
            })
        }
    }
}

// MARK: Text

struct TextPanel: View {
    @ObservedObject var model: EditorModel
    @State private var tab = 0
    @State private var importFont = false
    static let presets: [(String, (inout TextStyle) -> Void)] = [
        ("Clean", { $0.stroke = 0; $0.shadow = 0.5; $0.glow = 0; $0.background = .clear; $0.color = .white; $0.wordMode = .none }),
        ("Creator", { $0.font = "AvenirNext-Heavy"; $0.uppercase = true; $0.stroke = 0.09; $0.strokeColor = .black; $0.color = .white; $0.accent = RGBA(1, 0.9, 0); $0.wordMode = .highlight; $0.background = .clear; $0.shadow = 0.6; $0.glow = 0 }),
        ("Karaoke box", { $0.font = "AvenirNext-Heavy"; $0.stroke = 0; $0.color = .white; $0.accent = RGBA(0.45, 0.2, 1); $0.wordMode = .box; $0.shadow = 0.5; $0.background = .clear; $0.glow = 0 }),
        ("One word", { $0.font = "HelveticaNeue-CondensedBlack"; $0.uppercase = true; $0.wordMode = .oneWord; $0.stroke = 0.07; $0.color = RGBA(1, 0.9, 0); $0.background = .clear; $0.shadow = 0.6; $0.glow = 0 }),
        ("Subtitle", { $0.font = "HelveticaNeue-Bold"; $0.stroke = 0; $0.color = .white; $0.background = RGBA(0, 0, 0, 0.7); $0.corner = 0.25; $0.wordMode = .none; $0.shadow = 0; $0.glow = 0; $0.uppercase = false }),
        ("Neon", { $0.font = "AvenirNext-Heavy"; $0.color = .white; $0.accent = RGBA(1, 0.1, 0.8); $0.glow = 1; $0.stroke = 0; $0.background = .clear; $0.wordMode = .none }),
        ("Typewriter", { $0.font = "AmericanTypewriter-Bold"; $0.wordMode = .typewriter; $0.stroke = 0; $0.color = .white; $0.background = .clear; $0.glow = 0; $0.shadow = 0.4 }),
        ("Build up", { $0.font = "Futura-Bold"; $0.wordMode = .reveal; $0.stroke = 0; $0.color = .white; $0.background = .clear; $0.shadow = 0.5; $0.glow = 0 }),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Your text", text: model.bind(\.text.text, ""), axis: .vertical).lineLimit(1...3)
                .padding(9).background(RoundedRectangle(cornerRadius: 6).fill(Suite.lcd)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Suite.hairline))
            HStack(spacing: 6) {
                ForEach(Array(["Style", "Words", "Font", "Colour", "Layout"].enumerated()), id: \.offset) { i, n in
                    Button { tab = i } label: { Text(n).font(Suite.mono(10, .semibold)).frame(maxWidth: .infinity) }.buttonStyle(ChipStyle(on: tab == i, height: 30))
                }
            }
            switch tab {
            case 0:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                    ForEach(Self.presets, id: \.0) { n, f in Button { model.updateClip { f(&$0.text) } } label: { Text(n).font(Suite.mono(11)).frame(maxWidth: .infinity) }.buttonStyle(ChipStyle(on: false)) }
                }
                SuiteSlider(label: "Size", value: model.bind(\.text.size, 0.06), range: 0.01...0.3, reset: 0.06, text: { String(format: "%.0f", $0 * 1000) })
                Button("Apply to all on this track") { model.styleAllCaptions() }.buttonStyle(SuiteKeyStyle(lit: Suite.amber, height: 34))
            case 1:
                SuiteLabel("Word by word")
                KeyRow(items: WordMode.allCases.map { ($0, $0.rawValue) }, selection: model.bind(\.text.wordMode, .none))
                SuiteColor(label: "Active word", color: model.bind(\.text.accent, .amber))
            case 2:
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: [GridItem(.fixed(38)), GridItem(.fixed(38)), GridItem(.fixed(38))], spacing: 6) {
                        Button { importFont = true } label: { Label("Import", systemImage: "square.and.arrow.down").font(Suite.mono(11)).padding(.horizontal, 10) }.buttonStyle(ChipStyle(on: false, height: 36))
                        ForEach(FontLibrary.imported + FontLibrary.builtIn, id: \.1) { n, f in
                            Button { model.updateClip { $0.text.font = f } } label: { Text(n).font(.custom(f, size: 15)).padding(.horizontal, 10).fixedSize() }.buttonStyle(ChipStyle(on: model.clip?.text.font == f, height: 36))
                        }
                    }
                }.frame(height: 128)
            case 3:
                HStack(spacing: 14) { SuiteColor(label: "Text", color: model.bind(\.text.color, .white)); SuiteColor(label: "Outline", color: model.bind(\.text.strokeColor, .black)); SuiteColor(label: "Box", color: model.bind(\.text.background, .clear), alpha: true) }
                SuiteSlider(label: "Outline", value: model.bind(\.text.stroke, 0), range: 0...0.25, text: { String(format: "%.0f", $0 * 400) })
                SuiteSlider(label: "Shadow", value: model.bind(\.text.shadow, 0.4), range: 0...1, reset: 0.4, text: { String(format: "%.0f", $0 * 100) })
                SuiteSlider(label: "Glow", value: model.bind(\.text.glow, 0), range: 0...1, text: { String(format: "%.0f", $0 * 100) })
                SuiteSlider(label: "Box corners", value: model.bind(\.text.corner, 0.25), range: 0...1, reset: 0.25, text: { String(format: "%.0f", $0 * 100) })
            default:
                HStack(spacing: 6) {
                    ForEach([(TextAlign.left, "text.alignleft"), (.center, "text.aligncenter"), (.right, "text.alignright")], id: \.1) { a, i in
                        Button { model.updateClip { $0.text.align = a } } label: { Image(systemName: i) }.buttonStyle(SuiteKeyStyle(lit: model.clip?.text.align == a ? Suite.cyan : nil, height: 32)).accessibilityLabel("Align \(a.rawValue)")
                    }
                    SuiteToggle("CAPS", model.bind(\.text.uppercase, false))
                }
                SuiteSlider(label: "Line width", value: model.bind(\.text.width, 0.86), range: 0.1...1, reset: 0.86, text: { String(format: "%.0f%%", $0 * 100) })
                SuiteSlider(label: "Letter gap", value: model.bind(\.text.letterSpacing, 0), range: -0.1...0.6, text: { String(format: "%.0f", $0 * 100) })
                SuiteSlider(label: "Line gap", value: model.bind(\.text.lineSpacing, 0), range: 0...1, text: { String(format: "%.0f", $0 * 100) })
            }
        }
        .fileImporter(isPresented: $importFont, allowedContentTypes: [.font]) { r in
            do { if let f = try FontLibrary.add(try r.get()) { model.updateClip { $0.text.font = f } } } catch { model.say(error.localizedDescription) }
        }
    }
}

// MARK: Project panels

struct CanvasPanel: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SuiteLabel("Shape")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) { ForEach(HomeView.shapes, id: \.0) { s in
                    Button { model.edit { $0.width = s.2; $0.height = s.3 } } label: { Text(s.0).font(Suite.mono(12)).padding(.horizontal, 10) }.buttonStyle(ChipStyle(on: model.project.width == s.2 && model.project.height == s.3))
                } }
            }
            SuiteLabel("Frame rate")
            KeyRow(items: [24, 25, 30, 50, 60].map { ($0, "\($0)") }, selection: Binding(get: { model.project.fps }, set: { f in model.edit { p in p.fps = f; for i in p.tracks.indices.dropFirst() { for k in p.tracks[i].clips.indices { let t = p.q(p.tracks[i].clips[k].start); p.tracks[i].clips[k].start = t }; p.resolveOverlaps(i) }; p.layoutMain() } }))
            HStack(spacing: 12) {
                SuiteToggle("Blurred edges", Binding(get: { model.project.blurBackground }, set: { v in model.edit { $0.blurBackground = v } }))
                SuiteColor(label: "Background", color: Binding(get: { model.project.background }, set: { v in model.edit("bg") { $0.background = RGBA(v.r, v.g, v.b) } }))
            }
            SuiteToggle("Layers follow the main clip under them", Binding(get: { model.project.linkLayers }, set: { v in model.edit { $0.linkLayers = v } }))
        }
    }
}

struct MixerPanel: View {
    @ObservedObject var model: EditorModel
    @State private var open: UUID?
    var body: some View {
        VStack(spacing: 8) {
            SuiteSlider(label: "MASTER", value: Binding(get: { model.project.masterVolume }, set: { v in model.edit("master") { $0.masterVolume = v } }), range: 0...1.5, reset: 1, text: { String(format: "%.0f%%", $0 * 100) })
            ForEach(Array(model.project.tracks.enumerated()).filter { t in t.element.kind != .text && t.element.clips.contains { $0.hasAudio } }, id: \.element.id) { i, t in
                SuitePanel(padding: 8) {
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            Text(t.name).font(Suite.mono(12, .bold)).foregroundStyle(.white).lineLimit(1)
                            Spacer()
                            Button("M") { model.edit { $0.tracks[i].muted.toggle() } }.buttonStyle(SuiteKeyStyle(lit: t.muted ? Suite.red : nil, width: 34, height: 26)).accessibilityLabel("Mute \(t.name)")
                            Button("DUCK") { model.edit { $0.tracks[i].duckUnder.toggle() } }.buttonStyle(SuiteKeyStyle(lit: t.duckUnder ? Suite.amber : nil, width: 52, height: 26)).disabled(t.isVoice)
                            Button("EQ") { open = open == t.id ? nil : t.id }.buttonStyle(SuiteKeyStyle(lit: t.strip.needsProcessing ? Suite.cyan : nil, width: 38, height: 26))
                        }
                        s(i, "Volume", \.volume, 0...2, 1) { String(format: "%.0f%%", $0 * 100) }
                        if open == t.id {
                            s(i, "Bass", \.low, -15...15, 0, db); s(i, "Middle", \.mid, -15...15, 0, db); s(i, "Treble", \.high, -15...15, 0, db)
                            s(i, "Low cut", \.lowCut, 0...300, 0) { $0 < 1 ? "off" : String(format: "%.0fHz", $0) }
                            s(i, "Noise gate", \.gate, 0...1, 0) { String(format: "%.0f", $0 * 100) }
                            s(i, "Compress", \.compress, 0...1, 0) { String(format: "%.0f", $0 * 100) }
                        }
                    }
                }
            }
            SuiteSlider(label: "Duck by", value: Binding(get: { model.project.duckAmount }, set: { v in model.edit("duck") { $0.duckAmount = v } }), range: 0...1, reset: 0.7, text: { String(format: "%.0f%%", $0 * 100) })
            Text("DUCK turns a track down while a voiceover plays. The gate quietens hiss between words.").font(.caption2).foregroundStyle(Suite.label).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func db(_ v: Double) -> String { String(format: "%+.0fdB", v) }
    private func s(_ i: Int, _ n: String, _ k: WritableKeyPath<Strip, Double>, _ r: ClosedRange<Double>, _ z: Double, _ f: @escaping (Double) -> String) -> some View {
        SuiteSlider(label: n, value: Binding(get: { model.project.tracks.indices.contains(i) ? model.project.tracks[i].strip[keyPath: k] : z }, set: { v in model.edit("strip\(i)\(k.hashValue)") { $0.tracks[i].strip[keyPath: k] = v } }), range: r, reset: z, text: f)
    }
}

/// SnoopVideo's jog wheel, driving the edit.
struct JogPanel: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SuiteLabel("Step")
                HStack(spacing: 5) { ForEach([-10, -1, 1, 10], id: \.self) { n in Button(n > 0 ? "+\(n)" : "\(n)") { model.step(n) }.buttonStyle(SuiteKeyStyle(height: 38)) } }
                SuiteLabel("This frame")
                HStack(spacing: 5) {
                    Button("Copy") { model.frame(.copy) }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, height: 34))
                    Button("Photos") { model.frame(.png) }.buttonStyle(SuiteKeyStyle(height: 34))
                }
                HStack(spacing: 5) {
                    Button("Freeze") { model.frame(.freeze) }.buttonStyle(SuiteKeyStyle(height: 34))
                    Button("As layer") { model.frame(.layer) }.buttonStyle(SuiteKeyStyle(height: 34))
                }
            }
            JogWheel(size: 150) { model.step($0) }
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

struct JogWheel: View {
    var size: CGFloat
    var step: (Int) -> Void
    @State private var angle = 0.0
    @State private var last: Double?
    @State private var acc = 0.0
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.04)], startPoint: .top, endPoint: .bottom)).overlay(Circle().stroke(Color.black, lineWidth: 1.5))
            Canvas { ctx, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2), r1 = sz.width / 2 - 4, r0 = r1 - 9
                for i in 0..<72 {
                    let a: Double = (Double(i) * 5 + angle) * Double.pi / 180
                    let cx = CGFloat(cos(a)), sy = CGFloat(sin(a))
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + cx * r0, y: c.y + sy * r0))
                    p.addLine(to: CGPoint(x: c.x + cx * r1, y: c.y + sy * r1))
                    let light: Double = 0.18 + 0.22 * max(0, -sin(a))
                    ctx.stroke(p, with: .color(.white.opacity(light)), lineWidth: 1.5)
                }
            }
            Circle().fill(RadialGradient(colors: [Color(white: 0.24), Color(white: 0.11)], center: .init(x: 0.4, y: 0.3), startRadius: 2, endRadius: size * 0.5)).padding(15).shadow(color: .black.opacity(0.7), radius: 3, y: 2)
            Circle().fill(RadialGradient(colors: [Color(white: 0.05), Color(white: 0.17)], center: .center, startRadius: 1, endRadius: 12)).overlay(Circle().stroke(Color.white.opacity(0.08)))
                .frame(width: size * 0.17, height: size * 0.17).offset(y: -size * 0.27).rotationEffect(.degrees(angle))
            VStack(spacing: 1) { Text("JOG").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(Suite.label); Circle().fill(last != nil ? Suite.cyan : Color(white: 0.25)).frame(width: 5, height: 5) }
        }
        .frame(width: size, height: size).contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            let a: Double = atan2(Double(v.location.y - size / 2), Double(v.location.x - size / 2)) * 180 / Double.pi
            if let l = last {
                var d = a - l; if d > 180 { d -= 360 }; if d < -180 { d += 360 }
                angle += d; acc += d
                let n = Int(acc / 15)
                if n != 0 { step(n); acc -= Double(n) * 15; UISelectionFeedbackGenerator().selectionChanged() }
            } else { acc = 0 }
            last = a
        }.onEnded { _ in last = nil })
        .accessibilityLabel("Jog wheel").accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }
}

struct TapPanel: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        let i = model.tapped.count
        VStack(spacing: 8) {
            Text(model.tapOpen ? model.tapped.last?.text ?? "" : "—").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(2).frame(height: 38)
            Button { model.tapNext() } label: {
                VStack(spacing: 4) {
                    Text(i < model.tapLines.count ? "TAP AS THIS LINE STARTS" : "TAP TO FINISH").font(Suite.mono(10, .bold)).foregroundStyle(Suite.label)
                    Text(i < model.tapLines.count ? model.tapLines[i] : "Last line on screen").font(.system(size: 18, weight: .bold)).foregroundStyle(Suite.amber).lineLimit(2).multilineTextAlignment(.center)
                }.padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
            }.buttonStyle(SuiteKeyStyle(lit: Suite.amber, height: 100))
            HStack(spacing: 6) {
                Button("Pause in speech") { model.tapGap() }.buttonStyle(SuiteKeyStyle(height: 34)).disabled(!model.tapOpen)
                Text("\(i)/\(model.tapLines.count)").font(Suite.mono(12)).foregroundStyle(Suite.amber).frame(width: 54)
                Button("Finish") { model.finishTapping() }.buttonStyle(SuiteKeyStyle(lit: Suite.cyan, height: 34))
            }
        }.padding(.horizontal, 12).padding(.bottom, 10)
    }
}
