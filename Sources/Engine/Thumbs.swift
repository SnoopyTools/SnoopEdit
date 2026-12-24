import AVFoundation
import UIKit

/// Filmstrip pictures and waveforms for the timeline, made in the background as they scroll into view.
@MainActor
final class Thumbs {
    private let media: MediaStore
    private let images = NSCache<NSString, UIImage>()
    private var asked: Set<String> = []
    private var waves: [String: [Float]] = [:]
    private var generators: [String: AVAssetImageGenerator] = [:]
    var changed: () -> Void = {}
    static let wavesPerSecond = 50

    init(media: MediaStore) { self.media = media; images.countLimit = 900 }

    /// `step` is how many seconds each picture covers.
    func image(_ name: String, at t: Double, step: Double, isStill: Bool) -> UIImage? {
        let slot = isStill ? 0 : Int(t / step)
        let key = "\(name)|\(step)|\(slot)"
        if let i = images.object(forKey: key as NSString) { return i }
        if asked.insert(key).inserted {
            Task {
                var img: UIImage?
                if isStill {
                    let url = media.url(name)
                    img = await Task.detached { UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 160, height: 160)) }.value
                } else if let cg = try? await generator(name).image(at: Builder.time((Double(slot) + 0.5) * step)).image {
                    img = UIImage(cgImage: cg)
                }
                if let img { images.setObject(img, forKey: key as NSString); changed() }
                asked.remove(key)
                if img == nil { images.setObject(UIImage(), forKey: key as NSString) }
            }
        }
        return nil
    }

    private func generator(_ name: String) -> AVAssetImageGenerator {
        if let g = generators[name] { return g }
        let g = AVAssetImageGenerator(asset: media.asset(name))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 160, height: 160)
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
        generators[name] = g
        return g
    }

    func wave(_ name: String) -> [Float]? {
        if let w = waves[name] { return w }
        if asked.insert("wave|" + name).inserted {
            let url = media.url(name)
            Task {
                waves[name] = await Task.detached(priority: .utility) { await Self.peaks(url) }.value
                changed()
            }
        }
        return nil
    }

    nonisolated static func peaks(_ url: URL) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let t = try? await asset.loadTracks(withMediaType: .audio).first, let r = try? AVAssetReader(asset: asset) else { return [] }
        let out = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
        r.add(out)
        guard r.startReading() else { return [] }
        let per = 8000 / wavesPerSecond
        var result: [Float] = [], peak: Int32 = 0, n = 0
        while let b = out.copyNextSampleBuffer(), let bb = CMSampleBufferGetDataBuffer(b) {
            let len = CMBlockBufferGetDataLength(bb)
            var data = [Int16](repeating: 0, count: len / 2)
            CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: data.count * 2, destination: &data)
            for s in data {
                peak = max(peak, abs(Int32(s))); n += 1
                if n == per { result.append(Float(peak) / 32768); peak = 0; n = 0 }
            }
        }
        return result
    }
}
