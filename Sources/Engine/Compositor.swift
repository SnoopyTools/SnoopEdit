import AVFoundation
import CoreImage
import Metal

final class PlanInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let plan: RenderPlan

    init(range: CMTimeRange, ids: [CMPersistentTrackID], plan: RenderPlan) {
        timeRange = range
        requiredSourceTrackIDs = ids.map { NSNumber(value: $0) }
        self.plan = plan
    }
}

final class Compositor: NSObject, AVVideoCompositing {
    static let context: CIContext = {
        let opts: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false]
        if let d = MTLCreateSystemDefaultDevice() { return CIContext(mtlDevice: d, options: opts) }
        return CIContext(options: opts)
    }()

    private let queue = DispatchQueue(label: "snoopedit.render", qos: .userInteractive)
    private let lock = NSLock()
    private var cancelled = 0

    var sourcePixelBufferAttributes: [String: Any]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ req: AVAsynchronousVideoCompositionRequest) {
        lock.lock(); let stamp = cancelled; lock.unlock()
        queue.async { [self] in
            lock.lock(); let now = cancelled; lock.unlock()
            if now != stamp { req.finishCancelledRequest(); return }
            autoreleasepool {
                guard let ins = req.videoCompositionInstruction as? PlanInstruction, let out = req.renderContext.newPixelBuffer() else {
                    req.finish(with: EditError("Couldn't make a frame.")); return
                }
                let size = req.renderContext.size
                let img = FrameRenderer.render(ins.plan, at: req.compositionTime.seconds, size: size) { req.sourceFrame(byTrackID: $0) }
                Self.context.render(img, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
                req.finish(withComposedVideoFrame: out)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        lock.lock(); cancelled += 1; lock.unlock()
    }
}
