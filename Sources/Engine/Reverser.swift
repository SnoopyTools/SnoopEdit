import AVFoundation

/// Writes a backwards copy of part of a video (picture only).
enum Reverser {
    static func reverse(_ src: URL, from start: Double, length: Double, to dst: URL, progress: @escaping (Double) -> Void) async throws {
        let asset = AVURLAsset(url: src)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditError("There's no picture to reverse.") }
        let (size, tx, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let writer = try AVAssetWriter(outputURL: dst, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width * size.height * CGFloat(max(24, rate)) * 0.15)]])
        input.transform = tx
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditError("Couldn't reverse the clip.") }
        writer.startSession(atSourceTime: .zero)
        // Small chunks from the end keep memory low, even in 4K.
        let chunk = min(0.5, 24 / Double(max(24, rate)) * 0.5)
        var end = start + length
        while end > start + 1e-4 {
            try Task.checkCancellation()
            let a = max(start, end - chunk)
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: Builder.time(a), end: Builder.time(end))
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            reader.add(out)
            reader.startReading()
            var frames: [(CVPixelBuffer, Double)] = []
            while let b = out.copyNextSampleBuffer() {
                let t = CMSampleBufferGetPresentationTimeStamp(b).seconds
                if t >= a - 1e-6, t < end - 1e-6, let pb = CMSampleBufferGetImageBuffer(b) { frames.append((pb, t)) }
            }
            for (pb, t) in frames.reversed() {
                while !input.isReadyForMoreMediaData {
                    if writer.status == .failed { throw writer.error ?? EditError("Couldn't reverse the clip.") }
                    try await Task.sleep(nanoseconds: 3_000_000)
                }
                ad.append(pb, withPresentationTime: Builder.time(max(0, start + length - t - 1 / Double(max(1, rate)))))
            }
            end = a
            progress((start + length - end) / length)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: Builder.time(length))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EditError("Couldn't reverse the clip.") }
    }
}
