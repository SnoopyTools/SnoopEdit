import Foundation
var fails = 0, n = 0
func ok(_ c: Bool, _ m: String, line: Int = #line) { n += 1; if !c { fails += 1; print("FAIL \(line): \(m)") } }
func near(_ a: Double, _ b: Double, _ e: Double = 1e-3) -> Bool { abs(a - b) < e }
func vid(_ d: Double, len: Double = 10, from: Double = 0) -> Clip { var c = Clip(); c.media = "a.mov"; c.sourceDuration = d; c.mediaLength = len; c.sourceIn = from; c.hasAudio = true; return c }

// layout, split, trim
var p = Project()
p.insertMain([vid(4), vid(6)], at: 0)
ok(near(p.duration, 10), "duration")
var title = Clip(); title.kind = .text; title.sourceDuration = 2; title.text.text = "one two three four"
let tid = p.addLayer(title, kind: .text, at: 5)
ok(p.tracks.count == 2 && p.tracks[1].kind == .text, "text track")
let first = p.tracks[0].clips[0].id
let b = p.split(first, at: 1.5)
ok(b != nil && p.tracks[0].clips.count == 3 && near(p.duration, 10), "split keeps length")
ok(near(p.clip(b)!.sourceIn, 1.5) && near(p.clip(b)!.sourceDuration, 2.5), "split source")
p.remove(first)
ok(near(p.duration, 8.5) && near(p.clip(tid)!.start, 3.5), "ripple moves linked title: \(p.clip(tid)!.start)")
p.trim(b!, .start, by: 1)
ok(near(p.clip(b)!.sourceIn, 2.5) && near(p.clip(b)!.start, 0) && near(p.duration, 7.5), "main start trim")
p.trim(b!, .end, by: 100)
ok(near(p.clip(b)!.sourceDuration, 7.5), "end trim stops at media end")
p.trim(b!, .start, by: -100)
ok(near(p.clip(b)!.sourceIn, 0), "start trim stops at media start")
p.trim(b!, .end, by: -100)
ok(p.clip(b)!.duration >= p.frame - 1e-6, "min one frame")
// transition overlap
var q = Project(); q.insertMain([vid(4), vid(4)], at: 0)
let second = q.tracks[0].clips[1].id
q.update(second) { $0.transition = Transition(kind: .dissolve, duration: 1) }
ok(near(q.duration, 7) && near(q.clip(second)!.start, 3), "transition overlap")
q.update(second) { $0.transition.duration = 9 }
ok(near(q.clip(second)!.start, 2), "transition limited to half")
// speed
q = Project(); q.insertMain([vid(4)], at: 0)
let c0 = q.tracks[0].clips[0].id
q.update(c0) { $0.scale.putKey(1, at: 0); $0.scale.putKey(2, at: 4) }
q.setSpeed(c0, speed: 2, ramp: [])
ok(near(q.duration, 2) && near(q.clip(c0)!.scale.at(2), 2) && near(q.clip(c0)!.mediaTime(1), 2), "speed 2x")
q.setSpeed(c0, speed: 1, ramp: [1, 4, 4, 0.5, 1])
let cr = q.clip(c0)!
ok(near(cr.mediaTime(cr.duration), 4) && cr.mediaTime(0.5) > 0.4, "ramp ends at media end")
let rd = cr.duration
q.split(c0, at: 1)
ok(abs(q.duration - rd) < 0.06, "ramp split length \(q.duration) vs \(rd)")
ok(near(q.tracks[0].clips.map(\.sourceDuration).reduce(0, +), 4), "ramp split media kept")
// keyframes
var a = Anim(0); a.putKey(0, at: 0); a.putKey(10, at: 2); a.keys[0].ease = .linear
ok(near(a.at(1), 5), "key lerp"); ok(near(a.slice(1, 2).at(0), 5) && near(a.slice(1, 2).at(1), 10), "slice")
// overlays
q = Project(); var o = Clip(); o.kind = .image; o.sourceDuration = 3
let o1 = q.addLayer(o, kind: .overlay, at: 0); o.id = UUID(); let o2 = q.addLayer(o, kind: .overlay, at: 1); o.id = UUID(); q.addLayer(o, kind: .overlay, at: 5)
ok(q.tracks.count == 3 && q.tracks[1].clips.count == 2, "layers fill free space")
q.trim(o1, .end, by: 10); ok(near(q.clip(o1)!.end, 5), "layer trim stops at neighbour")
q.move(o2, to: 4, track: 1); ok(q.tracks.count == 2 && q.tracks[1].clips.count == 3, "move + drop empty track")
ok(zip(q.tracks[1].clips, q.tracks[1].clips.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-6 }, "no overlaps")
var tx = Clip(); tx.kind = .text; q.addLayer(tx, kind: .text, at: 0); var au = Clip(); au.kind = .audio; q.addLayer(au, kind: .audio, at: 0); o.id = UUID(); q.addLayer(o, kind: .overlay, at: 0)
ok(q.tracks.map(\.kind) == [.main, .overlay, .overlay, .text, .audio], "track order")
// still
q = Project(); q.insertMain([vid(4)], at: 0); var st = Clip(); st.kind = .image; st.sourceDuration = 2
q.insertStill(st, splitting: q.tracks[0].clips[0].id, at: 2)
ok(q.tracks[0].clips.map(\.kind) == [.video, .image, .video] && near(q.duration, 6), "freeze")
// random edits never break the rules
struct Seeded: RandomNumberGenerator { mutating func next() -> UInt64 { UInt64(drand48() * 4294967296) << 32 | UInt64(drand48() * 4294967296) } }
var rng = Seeded()
for seed in 0..<(CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1])! : 6) {
srand48(seed)
q = Project(); q.insertMain([vid(5), vid(3), vid(7)], at: 0)
for i in 0..<4000 {
    let all = q.tracks.flatMap(\.clips)
    guard let c = all.randomElement(using: &rng) else { q.insertMain([vid(3)], at: 0); continue }
    let t = drand48() * q.duration
    switch i % 11 {
    case 0: q.split(c.id, at: t)
    case 1: q.trim(c.id, .start, by: drand48() * 4 - 2)
    case 2: q.trim(c.id, .end, by: drand48() * 4 - 2)
    case 3: if all.count > 6 { q.remove(c.id) }
    case 4: q.move(c.id, to: t, track: Int(drand48() * Double(q.tracks.count)))
    case 5: q.duplicate(c.id)
    case 6: q.switchLayer(c.id)
    case 7: q.setSpeed(c.id, speed: drand48() * 3 + 0.3, ramp: i % 2 == 0 ? [] : [1, 3, 0.5, 2, 1])
    case 8: q.update(c.id) { $0.transition = Transition(kind: .dissolve, duration: 0.5) }
    case 9: q.addLayer(vid(2), kind: .overlay, at: t)
    default: if all.count > 30 { for x in all.prefix(20) { q.remove(x.id) } }
    }
    for (ti, tr) in q.tracks.enumerated() {
        for (x, y) in zip(tr.clips, tr.clips.dropFirst()) {
            if ti > 0, y.start < x.end - 0.02 { ok(false, "overlap after op \(i % 11) \(x.end) \(y.start)") }
            if ti == 0, abs(y.start - x.end + q.transitionLength(tr.clips.firstIndex { $0.id == y.id }!)) > 0.05 { ok(false, "gap after op \(i % 11)") }
        }
        for c in tr.clips where c.start < 0 || c.duration <= 0 || c.sourceIn < -1e-6 || c.sourceIn + c.sourceDuration > c.mediaLength + 1e-3 { ok(false, "bad clip after op \(i % 11): \(c.start) \(c.duration) \(c.sourceIn) \(c.sourceDuration)") }
    }
    if fails > 12 { break }
}
}
// captions
let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Hello</i> there\r\nyou\r\n\r\n2\r\n00:01:03.250 --> 00:01:04,000 align:start\r\nBye\r\n"
let cues = CaptionTools.parse(srt)
ok(cues.count == 2 && cues[0].text == "Hello there\nyou" && near(cues[1].start, 63.25), "srt parse \(cues)")
ok(CaptionTools.parse(CaptionTools.srt(cues)) == cues, "srt round trip")
ok(CaptionTools.lines("Hi there. This is a long line of words\nNew", limit: 4) == ["Hi there.", "This is a long", "line of words", "New"], "lines")
ok(CaptionTools.activeWord(["a", "b"], at: 0) == 0 && CaptionTools.activeWord(["a", "b"], at: 0.99) == 1, "words")
// colour
let id = ColorMath.apply(Grade(), 0.2, 0.5, 0.8); ok(near(id.0, 0.2, 0.002) && near(id.1, 0.5, 0.002) && near(id.2, 0.8, 0.002), "neutral grade \(id)")
var mono = Grade(); mono.saturation = -1; let m = ColorMath.apply(mono, 0.9, 0.1, 0.3); ok(near(m.0, m.1) && near(m.1, m.2), "mono")
for (name, g) in ColorMath.looks { var prev = -1.0; for i in 0...20 { let c = ColorMath.apply(g, Double(i) / 20, Double(i) / 20, Double(i) / 20); let y = ColorMath.luma(c.0, c.1, c.2); ok(y >= prev - 0.004, "\(name) tone reversal at \(i)"); prev = y } }
let ck = ChromaKey(on: true, color: RGBA(0, 1, 0)); ok(ColorMath.keyed(ck, 0, 1, 0).3 < 0.01 && ColorMath.keyed(ck, 0.1, 0.75, 0.15).3 < 0.35 && ColorMath.keyed(ck, 0.85, 0.65, 0.55).3 > 0.99 && ColorMath.keyed(ck, 1, 1, 1).3 > 0.99, "green key \(ColorMath.keyed(ck, 0.1, 0.75, 0.15).3)")
var cube = "LUT_3D_SIZE 2\n"; for b in 0...1 { for g in 0...1 { for r in 0...1 { cube += "\(r) \(g) \(b)\n" } } }
let lut = CubeLUT(cube)!.sample(0.3, 0.6, 0.9); ok(near(lut.0, 0.3) && near(lut.1, 0.6) && near(lut.2, 0.9), "cube file")
// audio
var ac = vid(4); ac.fadeIn = 1; ac.start = 2
let r = Envelope.ramps(clip: ac, trackVolume: 0.5, duck: [(4, 5)], duckAmount: 0.5)
ok(near(r[0].v0, 0) && near(r[0].v1, 0.5) && r.contains { near($0.t0, 4) && near($0.v0, 0.25) } && near(r.last!.t1, 6), "envelope")
func rms(_ f: Double, _ s: Strip, _ amp: Float = 0.3) -> Double {
    var d = StripDSP(); d.configure(s, rate: 48000, channels: 1)
    var x = (0..<48000).map { amp * Float(sin(2 * .pi * f * Double($0) / 48000)) }
    x.withUnsafeMutableBufferPointer { d.process([$0.baseAddress!], frames: 48000, gain: 1) }
    return (x[24000...].reduce(0.0) { $0 + Double($1 * $1) } / 24000).squareRoot() / (Double(amp) * 0.7071)
}
var s = Strip(); s.high = 12; ok(near(rms(15000, s), 4, 0.4) && near(rms(100, s), 1, 0.05), "high shelf \(rms(15000, s)) \(rms(100, s))")
s = Strip(); s.low = 12; ok(near(rms(30, s), 4, 0.4) && near(rms(8000, s), 1, 0.05), "low shelf \(rms(30, s))")
s = Strip(); s.lowCut = 200; ok(rms(40, s) < 0.1 && near(rms(4000, s), 1, 0.05), "low cut")
s = Strip(); s.gate = 0.6; ok(rms(500, s, 0.002) < 0.3 && rms(500, s, 0.3) > 0.95, "gate \(rms(500, s, 0.002))")
s = Strip(); s.compress = 0.7; ok(rms(500, s, 0.02) / rms(500, s, 0.8) > 2, "compressor")
// saving
let data = try ProjectFile.encode(q); ok(try ProjectFile.decode(data) == q, "save round trip")
var js = try JSONSerialization.jsonObject(with: data) as! [String: Any]; js["duckAmount"] = nil
var ts = js["tracks"] as! [[String: Any]]; ts[0]["strip"] = nil; var cs = ts[0]["clips"] as! [[String: Any]]; for i in cs.indices { cs[i]["mask"] = nil }; ts[0]["clips"] = cs; js["tracks"] = ts
ok(try ProjectFile.decode(JSONSerialization.data(withJSONObject: js)).tracks[0].clips.count == q.tracks[0].clips.count, "old file opens")
let t0 = Date(); _ = ColorMath.cube(ColorMath.looks[0].1); print("cube ms", Date().timeIntervalSince(t0) * 1000)
print(fails == 0 ? "ALL \(n) CHECKS PASSED" : "\(fails) FAILED of \(n)"); exit(fails == 0 ? 0 : 1)
