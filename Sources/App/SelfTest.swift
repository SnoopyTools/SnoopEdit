import AVFoundation
import SwiftUI

/// Runs in the build server's simulator (`--selftest`). Makes test footage, renders every feature,
/// exports real files, checks them, then opens the editor for screenshots.
struct SelfTestView: View {
    @State private var model: EditorModel?
    @StateObject private var stage = Stage()
    var body: some View {
        Group {
            if let model {
                switch stage.page {
                case "create": CreateSheet(model: model)
                case "export": ExportSheet(model: model)
                case "captions": CaptionSheet(model: model)
                case "home": HomeView()
                default: EditorScreen(model: model)
                }
            } else { ProgressView("Self-test") }
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("--uitest") { model = await SelfTest.quick(); return }
            model = await SelfTest.run()
            if let model { SelfTest.script(model, stage) }
        }
    }
    @MainActor final class Stage: ObservableObject { @Published var page = "" }
}

enum SelfTest {
    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static var lines: [String] = []
    static func log(_ s: String) { lines.append(s); try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8) }
    static func check(_ ok: Bool, _ s: String) { log((ok ? "PASS " : "FAIL ") + s) }

    static func footage(_ url: URL, hue: Double, w: Int, h: Int, seconds: Double, freq: Double, green: Bool = false) async throws {
        let wr = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vi, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000])
        wr.add(vi); wr.add(ai); wr.startWriting(); wr.startSession(atSourceTime: .zero)
        var fmt: CMAudioFormatDescription?
        var asbd = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
        let n = Int(seconds * 30)
        let format = fmt!
        // Each stream waits only for itself, so neither can hold the other up.
        async let picture: Void = {
        for i in 0..<n {
            while !vi.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let W = CGFloat(w), H = CGFloat(h), f = CGFloat(i) / CGFloat(n)
            if green { c.setFillColor(red: 0.1, green: 0.8, blue: 0.2, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: W, height: H)) }
            else {
                let g = CGGradient(colorsSpace: nil, colors: [UIColor(hue: hue, saturation: 0.7, brightness: 0.9, alpha: 1).cgColor, UIColor(hue: hue + 0.12, saturation: 0.8, brightness: 0.25, alpha: 1).cgColor] as CFArray, locations: nil)!
                c.drawLinearGradient(g, start: CGPoint(x: 0, y: H), end: CGPoint(x: W * 0.3, y: 0), options: [])
                for k in 0..<3 {
                    let q = CGFloat(k)
                    c.setFillColor(red: 0.05, green: 0.05, blue: 0.12, alpha: 0.35 + 0.2 * q)
                    c.move(to: .zero)
                    for step in 0...12 {
                        let x: CGFloat = CGFloat(step) / 12
                        let phase: CGFloat = x * (7 + q * 3) + q * 2
                        let level: CGFloat = 0.42 - 0.12 * q + 0.09 * CGFloat(sin(Double(phase)))
                        c.addLine(to: CGPoint(x: x * W, y: H * level))
                    }
                    c.addLine(to: CGPoint(x: W, y: 0)); c.closePath(); c.fillPath()
                }
            }
            c.setFillColor(UIColor(red: 1, green: 0.85, blue: 0.7, alpha: 1).cgColor)
            c.fillEllipse(in: CGRect(x: W * (0.1 + 0.6 * f), y: H * 0.55, width: min(W, H) * 0.2, height: min(W, H) * 0.2))
            CVPixelBufferUnlockBaseAddress(pb!, [])
            ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
            vi.markAsFinished()
        }()
        async let sound: Void = {
        for i in 0..<n {
            while !ai.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pcm: [Int16] = (0..<1470).map { n -> Int16 in
                let t: Double = Double(i * 1470 + n) / 44100
                return Int16(9000 * sin(2 * Double.pi * freq * t))
            }
            var bb: CMBlockBuffer?, sb: CMSampleBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: 2940, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: 2940, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &bb)
            CMBlockBufferReplaceDataBytes(with: &pcm, blockBuffer: bb!, offsetIntoDestination: 0, dataLength: 2940)
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: bb!, formatDescription: format, sampleCount: 1470, presentationTimeStamp: CMTime(value: CMTimeValue(i * 1470), timescale: 44100), packetDescriptions: nil, sampleBufferOut: &sb)
            ai.append(sb!)
        }
            ai.markAsFinished()
        }()
        _ = try await (picture, sound)
        await wr.finishWriting()
    }

    /// Average colour and spread of a picture.
    static func stats(_ cg: CGImage) -> (r: Double, g: Double, b: Double, dev: Double) {
        var px = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let c = CGContext(data: &px, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        var s = [0.0, 0.0, 0.0], l = [Double]()
        for i in 0..<4096 { for k in 0..<3 { s[k] += Double(px[i * 4 + k]) / 4096 }; l.append(Double(px[i * 4 + 1])) }
        let m = l.reduce(0, +) / 4096
        var v = 0.0
        for x in l { v += (x - m) * (x - m) }
        return (s[0], s[1], s[2], (v / 4096).squareRoot())
    }
    static func diff(_ a: CGImage, _ b: CGImage) -> Double {
        func px(_ i: CGImage) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: 64 * 64 * 4)
            let c = CGContext(data: &p, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(i, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            return p
        }
        let x = px(a), y = px(b)
        var total = 0
        for i in x.indices { total += abs(Int(x[i]) - Int(y[i])) }
        return Double(total) / 16384
    }

    /// A small project for the touch tests.
    @MainActor static func quick() async -> EditorModel? {
        var p = Project(); p.name = "Touch"
        let store = MediaStore(folder: ProjectLibrary.mediaFolder(p.id))
        do {
            var clips: [Clip] = []
            for (n, h) in [("one", 0.55), ("two", 0.03)] {
                try await footage(store.url(n + ".mp4"), hue: h, w: 360, h: 640, seconds: 3, freq: 440)
                let i = await store.info(n + ".mp4")
                var c = Clip(); c.name = n; c.media = n + ".mp4"; c.sourceDuration = i.duration; c.mediaLength = i.duration; c.hasAudio = true
                clips.append(c)
            }
            p.insertMain(clips, at: 0)
            return EditorModel(project: p)
        } catch { return nil }
    }

    @MainActor static func run() async -> EditorModel? {
        do {
            var p = Project(); p.name = "Mountain trip"; p.width = 1080; p.height = 1920
            let store = MediaStore(folder: ProjectLibrary.mediaFolder(p.id))
            try await footage(store.url("a.mp4"), hue: 0.55, w: 1280, h: 720, seconds: 4, freq: 440)
            try await footage(store.url("b.mp4"), hue: 0.03, w: 720, h: 1280, seconds: 4, freq: 880)
            try await footage(store.url("g.mp4"), hue: 0, w: 720, h: 720, seconds: 3, freq: 220, green: true)
            log("footage made")
            func clip(_ n: String, _ name: String) async -> Clip { let i = await store.info(n); var c = Clip(); c.media = n; c.name = name; c.sourceDuration = i.duration; c.mediaLength = i.duration; c.hasAudio = i.hasAudio; return c }
            let a = await clip("a.mp4", "Lake"), b = await clip("b.mp4", "Sunset"), g = await clip("g.mp4", "Green")
            check(abs(a.duration - 4) < 0.05 && a.hasAudio, "media read, \(a.duration)s")
            let size = CGSize(width: 540, height: 960)
            var sheet: [(String, CGImage)] = []
            func shot(_ q: Project, _ t: Double, _ label: String) async throws -> CGImage {
                let f = try await Exporter.frame(q, media: store, built: Builder.build(q, media: store), at: t, size: size)
                sheet.append((label, f)); return f
            }
            // Endurance: a long session of edits and frame grabs must not run out of graphics resources
            var soak = Project(); soak.width = 1080; soak.height = 1920; soak.insertMain([a, b], at: 0)
            let sm = EditorModel(project: soak)
            for i in 0..<90 {
                let c = sm.project.tracks[0].clips[0].id
                sm.edit { $0.trim(c, .end, by: i % 2 == 0 ? -0.5 : 0.5) }
                try await Task.sleep(nanoseconds: 220_000_000)
                if i % 15 == 14 { log("endurance: \(i + 1) edits, player \(sm.player.currentItem?.status == .readyToPlay ? "ready" : "not ready")") }
            }
            check(sm.player.currentItem?.status == .readyToPlay, "90 edits in one session")
            let sb = try await Builder.build(soak, media: store)
            for i in 0..<90 {
                _ = try await Exporter.frame(soak, media: store, built: sb, at: Double(i % 30) / 10, size: size)
                if i % 15 == 14 { log("endurance: \(i + 1) frames") }
            }
            check(true, "90 frame grabs in one session")
            sm.player.replaceCurrentItem(with: nil)
            // Plain, then each feature must visibly change the picture
            var one = Project(); one.width = 1080; one.height = 1920; one.insertMain([b], at: 0)
            let id = b.id
            let plain = try await shot(one, 1, "plain")
            check(stats(plain).dev > 15, "plain frame has a picture")
            var src = Project(); src.insertMain([b], at: 0)
            let orig = try await Exporter.original(b, media: store, at: 1)
            check(diff(plain, orig) < 6, "neutral render matches the original (diff \(String(format: "%.2f", diff(plain, orig))))")
            func variant(_ label: String, min lo: Double = 1.0, at t: Double = 1, _ f: (inout Clip) -> Void) async throws {
                var q = one; q.update(id, f)
                let base = t == 1 ? plain : try await Exporter.frame(one, media: store, built: Builder.build(one, media: store), at: t, size: size)
                let d = diff(try await shot(q, t, label), base)
                check(d > lo, "\(label) changes the picture (\(String(format: "%.1f", d)))")
            }
            for k in EffectKind.allCases { try await variant(k.rawValue, min: k == .sharpen ? 0.04 : 0.25, at: k == .strobe || k == .glitch ? 1.17 : 1.02) { $0.effects = [Effect(kind: k, amount: 0.9)] } }
            for (n, _) in ColorMath.looks { try await variant(n) { $0.grade.look = n } }
            for m in MaskShape.allCases where m != .none { try await variant("Mask " + m.rawValue) { $0.mask.shape = m } }
            try await variant("Crop") { $0.crop = Crop(left: 0.2, top: 0.3, right: 0.1, bottom: 0) }
            try await variant("Rotate") { $0.rotation = Anim(30); $0.scale = Anim(0.6) }
            try await variant("Reverse look") { $0.flipH = true }
            // Layers, blend modes, key
            for m in BlendMode.allCases { var q = one; var o = a; o.id = UUID(); o.blend = m; o.fill = true; q.addLayer(o, kind: .overlay, at: 0); let f = try await shot(q, 1, m.rawValue); check(diff(f, plain) > 1, "blend \(m.rawValue)") }
            var k = one; var go = g; go.key.on = true; k.addLayer(go, kind: .overlay, at: 0)
            let keyed = try await shot(k, 1, "Green screen"), dk = diff(keyed, plain)
            check(dk > 0.5 && dk < 12, "green screen removes only the green (\(String(format: "%.1f", dk)))")
            // Transitions
            for t in TransitionKind.allCases where t != .none {
                var q = Project(); q.width = 1080; q.height = 1920; var b2 = b; b2.id = UUID(); b2.transition = Transition(kind: t, duration: 1); var a2 = a; a2.fill = true
                q.insertMain([a2, b2], at: 0)
                let f = try await shot(q, 3.4, t.rawValue)
                check(stats(f).dev > 3 || t == .fadeBlack || t == .fadeWhite, "transition \(t.rawValue)")
            }
            for w in WordMode.allCases { var q = one; var c = Clip(); c.kind = .text; c.text.text = "Every single word lands"; c.text.wordMode = w; c.text.stroke = 0.08; c.text.size = 0.07; q.addLayer(c, kind: .text, at: 0); check(diff(try await shot(q, 1.4, "Text " + w.rawValue), plain) > 0.5, "text \(w.rawValue)") }
            contact(sheet)

            // The demo project, exported for real
            var a1 = a; a1.sourceDuration = 3; a1.scale.putKey(1, at: 0); a1.scale.putKey(1.3, at: 3); a1.fill = true; a1.grade.look = "Teal & Orange"
            var b1 = b; b1.ramp = [2.5, 2, 0.5, 2, 2.5]; b1.transition = Transition(kind: .dissolve, duration: 0.6)
            var a3 = a; a3.id = UUID(); a3.sourceIn = 1; a3.sourceDuration = 2.5; a3.transition = Transition(kind: .pushLeft, duration: 0.5); a3.name = "Lake 2"
            p.blurBackground = true
            p.insertMain([a1, b1, a3], at: 0)
            var pip = g; pip.key.on = true; pip.scale = Anim(0.45); pip.x = Anim(0.22); pip.y = Anim(-0.22); pip.muted = true
            p.addLayer(pip, kind: .overlay, at: 1)
            var title = Clip(); title.kind = .text; title.text.text = "MOUNTAIN TRIP"; title.text.size = 0.055; title.text.font = "AvenirNext-Heavy"; title.y = Anim(-0.33); title.motionIn = Motion(kind: .pop, duration: 0.4); title.sourceDuration = 2.5
            p.addLayer(title, kind: .text, at: 0)
            for (i, s) in ["We set off before sunrise", "and had the lake to ourselves"].enumerated() { var c = Clip(); c.kind = .text; c.text.text = s; c.text.wordMode = .highlight; c.text.stroke = 0.08; c.text.size = 0.042; c.text.font = "AvenirNext-Heavy"; c.y = Anim(0.3); c.sourceDuration = 2; p.addLayer(c, kind: .text, at: 0.4 + Double(i) * 2.1) }
            var mus = g; mus.id = UUID(); mus.kind = .audio; mus.name = "Music"; mus.fadeIn = 1; mus.fadeOut = 1; mus.key = ChromaKey(); p.addLayer(mus, kind: .audio, at: 0)
            p.toggleMarker(at: 2)
            for (codec, short) in [(VideoCodec.h264, 720), (.hevc, 1080)] {
                let out = docs.appendingPathComponent("export-\(codec == .h264 ? "h264" : "hevc").mp4"), t0 = Date()
                try await Exporter().export(p, media: store, settings: ExportSettings(shortSide: short, fps: 30, codec: codec), to: out) { _ in }
                let i = await MediaStore(folder: docs).info(out.lastPathComponent)
                check(abs(i.duration - p.duration) < 0.1 && i.width == short && i.hasAudio, "\(codec.rawValue) export \(i.width)×\(i.height) \(String(format: "%.2f", i.duration))s of \(String(format: "%.2f", p.duration))s, took \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
            }
            // Sound: gain above 100% and fades survive the mixer
            func loud(_ q: Project, _ n: String) async throws -> [Float] {
                let u = docs.appendingPathComponent(n); try await Exporter().export(q, media: store, settings: ExportSettings(shortSide: 240, fps: 30), to: u) { _ in }
                return await Thumbs.peaks(u)
            }
            let base = try await loud(one, "s1.mp4")
            var up = one; up.update(id) { $0.volume = Anim(2) }
            let l2 = try await loud(up, "s2.mp4")
            var fade = one; fade.update(id) { $0.fadeIn = 2 }
            let l3 = try await loud(fade, "s3.mp4")
            var eq = one; eq.tracks[0].strip.lowCut = 300; eq.tracks[0].strip.high = -15; eq.tracks[0].strip.mid = -15
            let l4 = try await loud(eq, "s4.mp4")
            let mid = 100       // 0.275 on each side adds up to about 0.39 when folded to mono
            check(base.count > 150 && base[mid] > 0.34 && base[mid] < 0.43, "sound level kept (\(base.count > mid ? base[mid] : -1))")
            check(l2.count > 150 && l2[mid] / max(0.01, base[mid]) > 1.8, "200% volume (\(l2.count > mid ? l2[mid] : -1))")
            check(l3.count > 150 && l3[10] < base[10] * 0.35 && l3[150] > base[150] * 0.8, "fade in")
            check(l4.count > 150 && l4[mid] < base[mid] * 0.5, "track EQ (\(l4.count > mid ? l4[mid] : -1))")
            let rev = store.newName("mov")
            try await Reverser.reverse(store.url("b.mp4"), from: 0, length: 4, to: store.url(rev)) { _ in }
            let ri = await store.info(rev); var rc = b; rc.media = rev; rc.mediaLength = ri.duration
            let r1 = try await Exporter.original(rc, media: store, at: 0.5), r2 = try await Exporter.original(b, media: store, at: 3.5), r3 = try await Exporter.original(b, media: store, at: 0.5)
            check(abs(ri.duration - 4) < 0.1 && diff(r1, r2) < diff(r1, r3), "reverse \(ri.duration)s")
            try ProjectLibrary.save(p)
            ProjectLibrary.shared.reload()
            check(ProjectLibrary.shared.projects.contains { $0.id == p.id }, "project saved and reopened")

            // Live editor
            let m = EditorModel(project: p)
            try await Task.sleep(nanoseconds: 2_500_000_000)
            m.seek(1.6); try await Task.sleep(nanoseconds: 800_000_000)
            check(m.player.currentItem?.status == .readyToPlay && abs((m.player.currentTime().seconds) - 1.6) < 0.05, "preview seeks (\(m.player.currentTime().seconds)) \(m.player.currentItem?.error?.localizedDescription ?? "")")
            m.play(); try await Task.sleep(nanoseconds: 1_500_000_000); m.pause()
            check(m.time > 2.2, "preview plays (reached \(m.time))")
            m.seek(2.2); m.selection = p.tracks[0].clips[0].id; m.split()
            check(m.project.tracks[0].clips.count == 4, "split"); m.undo()
            check(m.project.tracks[0].clips.count == 3, "undo")
            m.seek(1.6)
            m.selection = nil; m.panel = nil
            log("DONE \(lines.filter { $0.hasPrefix("FAIL") }.count) failures")
            return m
        } catch { log("FAIL stopped: \(error)"); log("DONE with error"); return nil }
    }

    /// Steps the editor through its screens, one every few seconds, for the screenshots.
    @MainActor static func script(_ m: EditorModel, _ stage: SelfTestView.Stage) {
        Task {
            let main = m.project.tracks[0].clips[0].id, cap = m.project.tracks.first { $0.kind == .text }!.clips.last!.id, pip = m.project.tracks.first { $0.kind == .overlay }!.clips[0].id
            let steps: [(String, UUID?, Panel?)] = [("timeline", nil, nil), ("clip", main, nil), ("color", main, .color), ("effects", main, .effects), ("speed", m.project.tracks[0].clips[1].id, .speed), ("text", cap, .text), ("transform", pip, .transform), ("transition", m.project.tracks[0].clips[1].id, .transition), ("mixer", nil, .mixer), ("jog", nil, .jog)]
            let pages = ["create", "export", "captions", "home"]
            for (n, s, p) in steps + pages.map({ ($0, UUID?.none, Panel?.none) }) {
                m.selection = s; m.panel = p
                stage.page = pages.contains(n) ? n : ""
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                try? n.write(to: docs.appendingPathComponent("shot.txt"), atomically: true, encoding: .utf8)
                for _ in 0..<100 { try? await Task.sleep(nanoseconds: 200_000_000); if !FileManager.default.fileExists(atPath: docs.appendingPathComponent("shot.txt").path) { break } }
            }
            try? "end".write(to: docs.appendingPathComponent("shot.txt"), atomically: true, encoding: .utf8)
        }
    }

    static func contact(_ shots: [(String, CGImage)]) {
        let w = 135, h = 256, cols = 14, rows = (shots.count + cols - 1) / cols
        let img = UIGraphicsImageRenderer(size: CGSize(width: w * cols, height: h * rows), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { c in
            UIColor.black.setFill(); c.fill(CGRect(x: 0, y: 0, width: w * cols, height: h * rows))
            for (i, s) in shots.enumerated() {
                let x = i % cols * w, y = i / cols * h
                UIImage(cgImage: s.1).draw(in: CGRect(x: x + 1, y: y, width: w - 2, height: 240))
                (s.0 as NSString).draw(at: CGPoint(x: x + 3, y: y + 241), withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.white])
            }
        }
        try? img.jpegData(compressionQuality: 0.85)?.write(to: docs.appendingPathComponent("contact.jpg"))
    }
}
