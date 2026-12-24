import AVFoundation
import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// What we know about a media file.
struct MediaInfo {
    var duration = 0.0
    var width = 0, height = 0               // as displayed
    var fps = 0.0
    var hasVideo = false, hasAudio = false
    var orientation: CGImagePropertyOrientation = .up
}

/// Files, assets and cached stills for one project.
final class MediaStore {
    let folder: URL
    private let lock = NSLock()
    private var infos: [String: MediaInfo] = [:]
    private var assets: [String: AVURLAsset] = [:]
    private let images = NSCache<NSString, CIImage>()

    init(folder: URL) {
        self.folder = folder
        images.totalCostLimit = 400_000_000
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func asset(_ name: String) -> AVURLAsset {
        lock.lock(); defer { lock.unlock() }
        if let a = assets[name] { return a }
        let a = AVURLAsset(url: url(name), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        assets[name] = a
        return a
    }

    func cachedInfo(_ name: String) -> MediaInfo? {
        lock.lock(); defer { lock.unlock() }
        return infos[name]
    }

    func info(_ name: String) async -> MediaInfo {
        if let i = cachedInfo(name) { return i }
        var i = MediaInfo()
        if Self.isImage(url(name)) {
            if let src = CGImageSourceCreateWithURL(url(name) as CFURL, nil),
               let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                i.width = p[kCGImagePropertyPixelWidth] as? Int ?? 0
                i.height = p[kCGImagePropertyPixelHeight] as? Int ?? 0
                if let o = p[kCGImagePropertyOrientation] as? UInt32, o >= 5 { swap(&i.width, &i.height) }
            }
        } else {
            let a = asset(name)
            i.duration = (try? await a.load(.duration))?.seconds ?? 0
            if let v = try? await a.loadTracks(withMediaType: .video).first,
               let (size, t, f) = try? await v.load(.naturalSize, .preferredTransform, .nominalFrameRate) {
                i.hasVideo = true
                let r = CGRect(origin: .zero, size: size).applying(t)
                i.width = Int(abs(r.width).rounded()); i.height = Int(abs(r.height).rounded())
                i.fps = Double(f)
                switch (t.a, t.b) {
                case let (a, b) where abs(b) > abs(a): i.orientation = b > 0 ? .right : .left
                case let (a, _) where a < 0: i.orientation = .down
                default: i.orientation = .up
                }
            }
            i.hasAudio = ((try? await a.loadTracks(withMediaType: .audio))?.isEmpty == false)
        }
        if !i.duration.isFinite { i.duration = 0 }
        store(i, name)
        return i
    }

    private func store(_ i: MediaInfo, _ name: String) {
        lock.lock(); infos[name] = i; lock.unlock()
    }

    /// A still, upright and in the working colour space.
    func image(_ name: String) -> CIImage? {
        if let c = images.object(forKey: name as NSString) { return c }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 4096]
        guard let src = CGImageSourceCreateWithURL(url(name) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let flat = ctx.makeImage() else { return nil }
        let ci = CIImage(cgImage: flat, options: [.colorSpace: NSNull()])
        images.setObject(ci, forKey: name as NSString, cost: cg.width * cg.height * 4)
        return ci
    }

    /// Copies a file into the project and returns its new name.
    func add(_ source: URL, move: Bool = false) throws -> String {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension.lowercased()
        let name = newName(ext)
        if move { try FileManager.default.moveItem(at: source, to: url(name)) }
        else { try FileManager.default.copyItem(at: source, to: url(name)) }
        return name
    }

    func newName(_ ext: String) -> String { "\(UUID().uuidString.prefix(8)).\(ext)" }

    func addImage(_ cg: CGImage) throws -> String {
        let name = newName("png")
        guard let d = CGImageDestinationCreateWithURL(url(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(d, cg, nil)
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
        return name
    }

    static func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false }
    static func isAudio(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) ?? false }

    /// A one-second black video. Gives projects made only of stills and titles something to play.
    static func blackVideo() async throws -> URL {
        let out = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("black-v1.mp4")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        let tmp = out.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).mp4")
        let w = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 128])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 128, kCVPixelBufferHeightKey as String: 128])
        w.add(input)
        guard w.startWriting() else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        w.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var pb: CVPixelBuffer?
            guard let pool = ad.pixelBufferPool else { break }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { break }
            CVPixelBufferLockBaseAddress(pb, [])
            memset(CVPixelBufferGetBaseAddress(pb), 0, CVPixelBufferGetDataSize(pb))
            CVPixelBufferUnlockBaseAddress(pb, [])
            ad.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        w.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await w.finishWriting()
        guard w.status == .completed else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        try? FileManager.default.moveItem(at: tmp, to: out)
        return out
    }
}
