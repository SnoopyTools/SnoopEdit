import AVFoundation
import CoreImage
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

enum VideoCodec: String, CaseIterable, Identifiable {
    case h264 = "H.264", hevc = "HEVC", prores = "ProRes 422"
    var id: String { rawValue }
    var note: String {
        switch self {
        case .h264: return "Plays on everything, PS5 and TVs included"
        case .hevc: return "Same quality, about 40% smaller"
        case .prores: return "Huge master file for more editing"
        }
    }
    var type: AVVideoCodecType { self == .h264 ? .h264 : self == .hevc ? .hevc : .proRes422 }
    var ext: String { self == .prores ? "mov" : "mp4" }
}

struct ExportSettings {
    var shortSide = 1080
    var fps = 30
    var codec = VideoCodec.h264
    var quality = 0.6           // 0...1

    func size(_ p: Project) -> CGSize {
        let k = Double(shortSide) / Double(min(p.width, p.height))
        func even(_ x: Double) -> Double { max(2, (x / 2).rounded() * 2) }
        return CGSize(width: even(Double(p.width) * k), height: even(Double(p.height) * k))
    }
    func bitrate(_ p: Project) -> Int {
        let s = size(p)
        let bpp = (0.05 + quality * 0.2) * (codec == .hevc ? 0.6 : 1)
        return Int(Double(s.width * s.height) * Double(fps) * bpp)
    }
    func megabytes(_ p: Project) -> Double {
        let b = codec == .prores ? Double(size(p).width * size(p).height) * Double(fps) * 2.4 : Double(bitrate(p))
        return (b + 256_000) * p.duration / 8_000_000
    }
}

final class Exporter {
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private let lock = NSLock()
    private var stopped = false

    func cancel() {
        lock.lock(); stopped = true; lock.unlock()
        reader?.cancelReading()
    }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    func export(_ p: Project, media: MediaStore, settings s: ExportSettings, to url: URL, progress: @escaping (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let built = try await Builder.build(p, media: media)
        let size = s.size(p)
        let reader = try AVAssetReader(asset: built.composition)
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: built.composition.tracks(withMediaType: .video),
                                                       videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        vOut.videoComposition = Builder.video(built, p, media: media, size: size, fps: s.fps)
        vOut.alwaysCopiesSampleData = false
        guard reader.canAdd(vOut) else { throw EditError("This project can't be read for export.") }
        reader.add(vOut)

        let writer = try AVAssetWriter(outputURL: url, fileType: s.codec == .prores ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = true
        var vs: [String: Any] = [AVVideoCodecKey: s.codec.type, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                                 AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                                             AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                                             AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if s.codec != .prores {
            var c: [String: Any] = [AVVideoAverageBitRateKey: s.bitrate(p), AVVideoExpectedSourceFrameRateKey: s.fps, AVVideoMaxKeyFrameIntervalDurationKey: 2]
            if s.codec == .h264 { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            vs[AVVideoCompressionPropertiesKey] = c
        }
        guard writer.canApply(outputSettings: vs, forMediaType: .video) else { throw EditError("\(s.codec.rawValue) isn't available on this device at this size.") }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vs)
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)

        var aOut: AVAssetReaderAudioMixOutput?, aIn: AVAssetWriterInput?
        let boxes = BoxStore()
        if !built.audio.isEmpty {
            let o = AVAssetReaderAudioMixOutput(audioTracks: built.audio.map(\.track), audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            o.audioMix = Builder.sound(built, p, boxes: boxes.box)
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
            i.expectsMediaDataInRealTime = false
            if reader.canAdd(o), writer.canAdd(i) { reader.add(o); writer.add(i); aOut = o; aIn = i }
        }
        self.reader = reader; self.writer = writer
        guard reader.startReading() else { throw reader.error ?? EditError("Couldn't read the project.") }
        guard writer.startWriting() else { throw writer.error ?? EditError("Couldn't start the export.") }
        writer.startSession(atSourceTime: .zero)
        let total = max(0.01, built.duration.seconds)
        await withTaskGroup(of: Void.self) { g in
            g.addTask { await Self.pump(vOut, vIn, "video") { progress(min(0.99, $0 / total)) } }
            if let aOut, let aIn { g.addTask { await Self.pump(aOut, aIn, "audio") { _ in } } }
        }
        if isStopped { writer.cancelWriting(); try? FileManager.default.removeItem(at: url); throw CancellationError() }
        if reader.status == .failed { writer.cancelWriting(); throw reader.error ?? EditError("The export stopped part way.") }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EditError("Couldn't finish the file.") }
        progress(1)
    }

    private static func pump(_ out: AVAssetReaderOutput, _ input: AVAssetWriterInput, _ name: String, _ tick: @escaping (Double) -> Void) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            var done = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "snoopedit.export.\(name)")) {
                while !done, input.isReadyForMoreMediaData {
                    guard let b = out.copyNextSampleBuffer(), input.append(b) else {
                        done = true
                        input.markAsFinished()
                        k.resume()
                        return
                    }
                    tick(CMSampleBufferGetPresentationTimeStamp(b).seconds)
                }
            }
        }
    }

    // MARK: Stills

    /// The profile iOS itself gives Rec.709 video, so stills look the same as the video they came from.
    private static let videoSpace: CGColorSpace = {
        let tags = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                    kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                    kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary
        return CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue() ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }()

    /// A finished frame at any size, exactly as exported.
    static func frame(_ p: Project, media: MediaStore, built: Built, at t: Double, size: CGSize) async throws -> CGImage {
        // Read straight from our own renderer. AVAssetImageGenerator starts a new graphics session every time,
        // and iOS 18 runs out of them after a few dozen.
        let vc = Builder.video(built, p, media: media, size: size)
        let start = Builder.time(max(0, min(p.q(t), p.q(built.duration.seconds) - p.frame)))
        return try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let reader = try AVAssetReader(asset: built.composition)
                let out = AVAssetReaderVideoCompositionOutput(videoTracks: built.composition.tracks(withMediaType: .video),
                                                              videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                out.videoComposition = vc
                out.alwaysCopiesSampleData = false
                reader.timeRange = CMTimeRange(start: start, duration: Builder.time(p.frame))
                reader.add(out)
                guard reader.startReading(), let b = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(b) else { throw reader.error ?? EditError("Couldn't make that frame.") }
                defer { reader.cancelReading() }
                let img = CIImage(cvPixelBuffer: pb, options: [.colorSpace: NSNull()])
                guard let cg = Compositor.context.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: videoSpace) else { throw EditError("Couldn't make that frame.") }
                return cg
            }
        }.value
    }

    /// The untouched original frame at full resolution.
    static func original(_ c: Clip, media: MediaStore, at t: Double) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: media.asset(c.media))
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: Builder.time(max(0, min(c.mediaTime(t), c.mediaLength - 0.01)))).image
    }

    static func write(_ cg: CGImage, type: UTType, name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw EditError("Couldn't create the image.") }
        CGImageDestinationAddImage(d, cg, type == .png ? nil : [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw EditError("Couldn't create the image.") }
        return url
    }

    static func saveToPhotos(_ url: URL, video: Bool) async throws {
        let st = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard st == .authorized || st == .limited else { throw EditError("SnoopEdit isn't allowed to add to Photos. Turn it on in Settings › Privacy & Security › Photos.") }
        try await PHPhotoLibrary.shared().performChanges {
            let o = PHAssetResourceCreationOptions()
            o.originalFilename = url.lastPathComponent
            PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: url, options: o)
        }
    }
}

final class BoxStore {
    private let lock = NSLock()
    private var boxes: [UUID: StripBox] = [:]
    func box(_ id: UUID) -> StripBox {
        lock.lock(); defer { lock.unlock() }
        if let b = boxes[id] { return b }
        let b = StripBox(); boxes[id] = b
        return b
    }
}
