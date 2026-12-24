import AVFoundation
import MediaToolbox

/// Live settings shared with the audio thread.
final class StripBox {
    private let lock = NSLock()
    private var value = Strip()
    var strip: Strip {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

/// Runs the channel strip on a track inside the player and the exporter.
enum StripTap {
    /// Mixer volumes are halved and doubled back here, which is what allows gains up to 200%.
    static let gain: Float = 2

    final class State {
        let box: StripBox
        var dsp = StripDSP()
        var rate = 44100.0
        var isFloat = true, interleaved = false
        init(_ b: StripBox) { box = b }
    }

    static func make(_ box: StripBox) -> MTAudioProcessingTap? {
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(State(box)).toOpaque()),
            init: { _, info, out in out.pointee = info },
            finalize: { tap in Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, fmt in
                let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                s.rate = fmt.pointee.mSampleRate
                s.isFloat = fmt.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0
                s.interleaved = fmt.pointee.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
                s.dsp = StripDSP()
            },
            unprepare: { _ in },
            process: { tap, frames, _, list, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, nil, framesOut) == noErr else { return }
                let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard s.isFloat else { return }
                let bufs = UnsafeMutableAudioBufferListPointer(list)
                let n = Int(framesOut.pointee)
                if s.interleaved, bufs.count == 1, bufs[0].mNumberChannels > 1 {
                    guard let d = bufs[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                    for i in 0..<(n * Int(bufs[0].mNumberChannels)) { d[i] *= StripTap.gain }
                    return
                }
                let ch = bufs.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
                s.dsp.configure(s.box.strip, rate: s.rate, channels: ch.count)
                s.dsp.process(ch, frames: n, gain: StripTap.gain)
            })
        #if compiler(>=6.2)
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        return err == noErr ? tap : nil
        #else
        var tap: Unmanaged<MTAudioProcessingTap>?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard err == noErr else { return nil }
        return tap?.takeRetainedValue()
        #endif
    }
}
