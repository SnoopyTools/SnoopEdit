import AVFoundation
import SwiftUI

/// Records a voiceover while the edit plays.
@MainActor
final class VoiceRecorder: ObservableObject {
    @Published var recording = false
    @Published var level: Float = 0
    private var rec: AVAudioRecorder?
    private var startTime = 0.0
    private var file = ""
    private var timer: Timer?

    func start(_ m: EditorModel, playAlong: Bool) {
        AVAudioSession.sharedInstance().requestRecordPermission { ok in Task { @MainActor in
            guard ok else { m.say("Allow the microphone in Settings › Privacy & Security › Microphone."); return }
            do {
                let s = AVAudioSession.sharedInstance()
                try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
                try s.setActive(true)
                self.file = m.media.newName("m4a")
                let r = try AVAudioRecorder(url: m.media.url(self.file), settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 160_000])
                r.isMeteringEnabled = true
                guard r.record() else { throw EditError("Recording couldn't start.") }
                self.rec = r; self.startTime = m.time; self.recording = true
                if playAlong, m.time < m.project.duration - 0.1 { m.play() }
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated {
                    r.updateMeters(); self.level = max(0, (r.averagePower(forChannel: 0) + 50) / 50)
                } }
            } catch { self.reset(); m.say(error.localizedDescription) }
        } }
    }

    func stop(_ m: EditorModel) {
        guard recording else { return }
        rec?.stop(); m.pause(); reset()
        let name = file, t = startTime
        Task {
            do {
                var c = try await m.makeClip(name, title: "Voiceover")
                c.kind = .audio
                m.edit { $0.addLayer(c, kind: .audio, at: t, voice: true) }
                m.selection = c.id
            } catch { m.say(error.localizedDescription) }
        }
    }
    private func reset() {
        timer?.invalidate(); timer = nil; rec = nil; recording = false; level = 0
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }
}

struct VoicePanel: View {
    @ObservedObject var model: EditorModel
    @StateObject private var rec = VoiceRecorder()
    @AppStorage("voicePlayAlong") private var playAlong = true
    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Suite.lcd)
                    Capsule().fill(LinearGradient(colors: [.green, Suite.amber, Suite.red], startPoint: .leading, endPoint: .trailing)).mask(alignment: .leading) { Capsule().frame(width: g.size.width * CGFloat(min(1, rec.level))) }
                }
            }.frame(height: 10)
            Button { rec.recording ? rec.stop(model) : rec.start(model, playAlong: playAlong) } label: {
                Label(rec.recording ? "Stop" : "Record from the playhead", systemImage: rec.recording ? "stop.fill" : "mic.fill")
            }.buttonStyle(SuiteKeyStyle(lit: Suite.red, height: 52))
            SuiteToggle("Play the edit while recording", $playAlong)
            Text("Use headphones so the microphone doesn't pick up the edit.").font(.caption2).foregroundStyle(Suite.label)
        }.onDisappear { rec.stop(model) }
    }
}
