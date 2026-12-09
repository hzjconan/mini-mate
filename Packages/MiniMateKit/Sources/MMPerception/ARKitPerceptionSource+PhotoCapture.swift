#if os(iOS)
import ARKit
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

public struct PhotoPreviewPipelineDiagnostics: Sendable, Equatable {
    public let inputFrameCount: Int
    public let outputFrameCount: Int
    public let droppedConversionCount: Int

    public init(inputFrameCount: Int, outputFrameCount: Int, droppedConversionCount: Int) {
        self.inputFrameCount = inputFrameCount
        self.outputFrameCount = outputFrameCount
        self.droppedConversionCount = droppedConversionCount
    }
}

/// 取帧运行态只由串行 captureQueue 与内部锁协调；像素数据先深拷贝，转换与人脸检测离开 sessionQueue。
final class PhotoCaptureRuntime: @unchecked Sendable {
    struct ActiveCapture {
        let id: UUID
        let semaphore: DispatchSemaphore
        var result: Result<CapturedPhoto, Error>?
        var waitingForNormalFrame: Bool
        var isProcessingImage: Bool
    }

    struct PreviewSubscriber {
        let continuation: AsyncStream<PreviewFrame>.Continuation
        let maxFPS: Double
        var lastYieldTimestamp: TimeInterval?
    }

    let captureQueue = DispatchQueue(label: "ai.minimate.perception.photo.capture", qos: .userInitiated)
    let processingQueue = DispatchQueue(label: "ai.minimate.perception.photo.processing", qos: .userInitiated)
    let previewQueue = DispatchQueue(label: "ai.minimate.perception.photo.preview", qos: .userInitiated)
    let captureContext = CIContext()
    let previewContext = CIContext()

    private let lock = NSLock()
    private var activeCapture: ActiveCapture?
    private var preCancelledCaptureIDs = Set<UUID>()
    private var previewSubscribers: [UUID: PreviewSubscriber] = [:]
    private var isPreviewConversionInFlight = false
    private var inputFrameCount = 0
    private var outputFrameCount = 0
    private var droppedConversionCount = 0

    func consumePreCancellation(id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return preCancelledCaptureIDs.remove(id) != nil
    }

    func beginCapture(id: UUID, semaphore: DispatchSemaphore, waitsForNormalFrame: Bool) {
        lock.lock()
        activeCapture = ActiveCapture(
            id: id,
            semaphore: semaphore,
            result: nil,
            waitingForNormalFrame: waitsForNormalFrame,
            isProcessingImage: false
        )
        lock.unlock()
    }

    func completeCapture(id: UUID, result: Result<CapturedPhoto, Error>) {
        lock.lock()
        guard var active = activeCapture,
              active.id == id,
              active.result == nil
        else {
            lock.unlock()
            return
        }
        active.result = result
        active.waitingForNormalFrame = false
        active.isProcessingImage = false
        activeCapture = active
        active.semaphore.signal()
        lock.unlock()
    }

    func finishCapture(id: UUID) -> Result<CapturedPhoto, Error>? {
        lock.lock()
        defer { lock.unlock() }
        guard activeCapture?.id == id else { return nil }
        let result = activeCapture?.result
        activeCapture = nil
        preCancelledCaptureIDs.remove(id)
        return result
    }

    func cancelCapture(id: UUID) {
        lock.lock()
        if var active = activeCapture, active.id == id, active.result == nil {
            active.result = .failure(CancellationError())
            active.waitingForNormalFrame = false
            active.isProcessingImage = false
            activeCapture = active
            active.semaphore.signal()
            lock.unlock()
        } else {
            preCancelledCaptureIDs.insert(id)
            lock.unlock()
        }
    }

    func failActiveCapture(error: PhotoCaptureError) {
        lock.lock()
        guard var active = activeCapture, active.result == nil else {
            lock.unlock()
            return
        }
        active.result = .failure(error)
        active.waitingForNormalFrame = false
        active.isProcessingImage = false
        activeCapture = active
        active.semaphore.signal()
        lock.unlock()
    }

    func requestNormalFrameFallback(id: UUID) {
        lock.lock()
        guard var active = activeCapture,
              active.id == id,
              active.result == nil,
              !active.isProcessingImage
        else {
            lock.unlock()
            return
        }
        active.waitingForNormalFrame = true
        activeCapture = active
        lock.unlock()
    }

    func claimNormalFrameForCapture() -> UUID? {
        lock.lock()
        guard var active = activeCapture,
              active.result == nil,
              active.waitingForNormalFrame,
              !active.isProcessingImage
        else {
            lock.unlock()
            return nil
        }
        active.waitingForNormalFrame = false
        active.isProcessingImage = true
        activeCapture = active
        lock.unlock()
        return active.id
    }

    func normalFrameCopyFailed(id: UUID) {
        // 方式 B 只有注册后的第一个普通帧有效；拷贝失败不能改等后续帧。
        completeCapture(id: id, result: .failure(PhotoCaptureError.captureFailed))
    }

    func imageProcessingFinished(id: UUID, result: Result<CapturedPhoto, Error>) {
        completeCapture(id: id, result: result)
    }

    func addPreviewSubscriber(
        id: UUID,
        continuation: AsyncStream<PreviewFrame>.Continuation,
        maxFPS: Double
    ) {
        lock.lock()
        previewSubscribers[id] = PreviewSubscriber(continuation: continuation, maxFPS: maxFPS, lastYieldTimestamp: nil)
        lock.unlock()
    }

    func removePreviewSubscriber(id: UUID) {
        lock.lock()
        previewSubscribers.removeValue(forKey: id)
        lock.unlock()
    }

    var hasPreviewSubscribers: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !previewSubscribers.isEmpty
    }

    func finishPreviewSubscribers() {
        lock.lock()
        let continuations = previewSubscribers.values.map(\.continuation)
        previewSubscribers.removeAll()
        lock.unlock()
        for continuation in continuations {
            continuation.finish()
        }
    }

    func previewDiagnostics() -> PhotoPreviewPipelineDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return PhotoPreviewPipelineDiagnostics(
            inputFrameCount: inputFrameCount,
            outputFrameCount: outputFrameCount,
            droppedConversionCount: droppedConversionCount
        )
    }

    /// 记录一路输入帧；只有任一订阅到期才尝试占用单飞行转换槽。
    func preparePreviewConversion(timestamp: TimeInterval, thermalState: ProcessInfo.ThermalState) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !previewSubscribers.isEmpty else { return false }
        inputFrameCount += 1
        let hasDueSubscriber = previewSubscribers.values.contains { subscriber in
            isSubscriberDue(subscriber, at: timestamp, thermalState: thermalState)
        }
        guard hasDueSubscriber else { return false }
        guard !isPreviewConversionInFlight else {
            droppedConversionCount += 1
            return false
        }
        isPreviewConversionInFlight = true
        return true
    }

    func previewConversionCopyFailed() {
        lock.lock()
        if isPreviewConversionInFlight {
            droppedConversionCount += 1
        }
        isPreviewConversionInFlight = false
        lock.unlock()
    }

    func completePreviewConversion(
        timestamp: TimeInterval,
        thermalState: ProcessInfo.ThermalState,
        image: CGImage?
    ) -> [(continuation: AsyncStream<PreviewFrame>.Continuation, frame: PreviewFrame)] {
        lock.lock()
        isPreviewConversionInFlight = false
        var deliveries: [(AsyncStream<PreviewFrame>.Continuation, PreviewFrame)] = []
        if let image {
            outputFrameCount += 1
            let frame = PreviewFrame(image: image, timestamp: timestamp)
            for (id, subscriber) in previewSubscribers
            where isSubscriberDue(subscriber, at: timestamp, thermalState: thermalState) {
                previewSubscribers[id]?.lastYieldTimestamp = timestamp
                deliveries.append((subscriber.continuation, frame))
            }
        }
        lock.unlock()
        return deliveries
    }

    private func isSubscriberDue(
        _ subscriber: PreviewSubscriber,
        at timestamp: TimeInterval,
        thermalState: ProcessInfo.ThermalState
    ) -> Bool {
        var effectiveMaxFPS = subscriber.maxFPS
        switch thermalState {
        case .serious, .critical:
            effectiveMaxFPS = min(effectiveMaxFPS, 10)
        case .nominal, .fair:
            break
        @unknown default:
            effectiveMaxFPS = min(effectiveMaxFPS, 10)
        }
        guard effectiveMaxFPS.isFinite, effectiveMaxFPS > 0 else { return false }
        guard let last = subscriber.lastYieldTimestamp else { return true }
        return timestamp - last + 1e-9 >= 1.0 / effectiveMaxFPS
    }
}

extension ARKitPerceptionSource: PhotoCaptureSource {
    public var captureMethod: CaptureMethod {
        ARFaceTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing != nil
            ? .highResolution
            : .currentFrame
    }

    public var captureVideoFormats: [CaptureVideoFormatSummary] {
        let currentFormat = state.withLock { s -> (width: Int, height: Int, framesPerSecond: Int)? in
            guard s.isRunning,
                  let configuration = s.session?.value.configuration as? ARFaceTrackingConfiguration
            else { return nil }
            let videoFormat = configuration.videoFormat
            return (
                width: Int(videoFormat.imageResolution.width),
                height: Int(videoFormat.imageResolution.height),
                framesPerSecond: videoFormat.framesPerSecond
            )
        }
        return ARFaceTrackingConfiguration.supportedVideoFormats.map { format in
            let width = Int(format.imageResolution.width)
            let height = Int(format.imageResolution.height)
            let isCurrent = currentFormat.map {
                $0.width == width
                    && $0.height == height
                    && $0.framesPerSecond == format.framesPerSecond
            } ?? false
            return CaptureVideoFormatSummary(
                width: width,
                height: height,
                framesPerSecond: format.framesPerSecond,
                isRecommendedForHighResolutionFrameCapturing: format.isRecommendedForHighResolutionFrameCapturing,
                isVideoHDRSupported: format.isVideoHDRSupported,
                isCurrent: isCurrent
            )
        }
    }

    public var photoPreviewPipelineDiagnostics: PhotoPreviewPipelineDiagnostics {
        photoCaptureRuntime.previewDiagnostics()
    }

    public func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame> {
        guard maxFPS.isFinite, maxFPS > 0 else {
            return AsyncStream { continuation in continuation.finish() }
        }
        let id = UUID()
        let runtime = photoCaptureRuntime
        return AsyncStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            runtime.addPreviewSubscriber(id: id, continuation: continuation, maxFPS: maxFPS)
            continuation.onTermination = { _ in
                runtime.removePreviewSubscriber(id: id)
            }
        }
    }

    public func capture() async throws -> CapturedPhoto {
        if Task.isCancelled {
            throw CancellationError()
        }
        guard runningSessionForCapture() != nil else {
            throw PhotoCaptureError.sessionNotRunning
        }
        let id = UUID()
        let runtime = photoCaptureRuntime
        let method = captureMethod
        let requestedAtUptime = ProcessInfo.processInfo.systemUptime
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                runtime.captureQueue.async { [weak self] in
                    guard let self else {
                        continuation.resume(throwing: PhotoCaptureError.sessionNotRunning)
                        return
                    }
                    let result = self.performCapture(id: id, preferredMethod: method, requestedAtUptime: requestedAtUptime)
                    continuation.resume(with: result)
                }
            }
        }, onCancel: {
            runtime.cancelCapture(id: id)
        })
    }

    /// frame 只在本方法栈内使用；需要异步处理前必须立即深拷贝 pixel buffer。
    func photoCaptureHandleNormalFrame(
        _ frame: ARFrame,
        timestamp: TimeInterval,
        session: ARSession,
        runGeneration: UInt64
    ) {
        if let captureID = photoCaptureRuntime.claimNormalFrameForCapture() {
            if let copied = PhotoImageConversion.copyPixelBuffer(frame.capturedImage) {
                processCapturedPixelBuffer(
                    copied,
                    timestamp: timestamp,
                    method: .currentFrame,
                    captureID: captureID
                )
            } else {
                photoCaptureRuntime.normalFrameCopyFailed(id: captureID)
            }
        }

        handlePreviewFrame(frame, timestamp: timestamp)
    }

    func photoCaptureHandleSessionPaused() {
        photoCaptureRuntime.failActiveCapture(error: .sessionNotRunning)
    }

    func photoCaptureHandleSessionStopped() {
        photoCaptureRuntime.failActiveCapture(error: .sessionNotRunning)
        photoCaptureRuntime.finishPreviewSubscribers()
    }

    private func runningSessionForCapture() -> ARSession? {
        let boxed = state.withLock { s -> UncheckedBox<ARSession>? in
            guard s.isRunning, !s.isInterrupted else { return nil }
            return s.session
        }
        return boxed?.value
    }

    private func performCapture(
        id: UUID,
        preferredMethod: CaptureMethod,
        requestedAtUptime: TimeInterval
    ) -> Result<CapturedPhoto, Error> {
        if photoCaptureRuntime.consumePreCancellation(id: id) {
            return .failure(CancellationError())
        }
        guard let session = runningSessionForCapture() else {
            return .failure(PhotoCaptureError.sessionNotRunning)
        }
        let remainingBudget = 1.0 - (ProcessInfo.processInfo.systemUptime - requestedAtUptime)
        guard remainingBudget > 0 else {
            return .failure(PhotoCaptureError.timeout)
        }

        let semaphore = DispatchSemaphore(value: 0)
        let runtime = photoCaptureRuntime
        runtime.beginCapture(
            id: id,
            semaphore: semaphore,
            waitsForNormalFrame: preferredMethod == .currentFrame
        )
        // cancel 可能恰好发生在首次预取消检查与注册之间；注册后再消费一次，保证传播 CancellationError。
        if runtime.consumePreCancellation(id: id) {
            runtime.completeCapture(id: id, result: .failure(CancellationError()))
        }

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + remainingBudget) { [runtime] in
            runtime.completeCapture(id: id, result: .failure(PhotoCaptureError.timeout))
        }

        if preferredMethod == .highResolution {
            session.captureHighResolutionFrame { [weak self, runtime] frame, error in
                guard let self else { return }
                guard error == nil, let frame else {
                    runtime.requestNormalFrameFallback(id: id)
                    return
                }
                let timestamp = self.referenceTimestamp(forARFrameTimestamp: frame.timestamp)
                if let copied = PhotoImageConversion.copyPixelBuffer(frame.capturedImage) {
                    self.processCapturedPixelBuffer(
                        copied,
                        timestamp: timestamp,
                        method: .highResolution,
                        captureID: id
                    )
                } else {
                    runtime.requestNormalFrameFallback(id: id)
                }
            }
        }

        // 完成信号由 1 s 绝对预算定时器或成功/失败路径触发；短暂余量只覆盖调度抖动。
        _ = semaphore.wait(timeout: .now() + remainingBudget + 0.2)
        if let result = photoCaptureRuntime.finishCapture(id: id) {
            return result
        }
        if ProcessInfo.processInfo.systemUptime - requestedAtUptime >= 1.0 {
            return .failure(PhotoCaptureError.timeout)
        }
        return .failure(PhotoCaptureError.captureFailed)
    }

    private func processCapturedPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        method: CaptureMethod,
        captureID: UUID
    ) {
        let runtime = photoCaptureRuntime
        let boxedPixelBuffer = UncheckedBox(value: pixelBuffer)
        runtime.processingQueue.async { [runtime] in
            autoreleasepool {
                guard let image = PhotoImageConversion.makeCGImage(
                    from: boxedPixelBuffer.value,
                    orientation: .leftMirrored,
                    targetWidth: nil,
                    context: runtime.captureContext
                ) else {
                    runtime.imageProcessingFinished(id: captureID, result: .failure(PhotoCaptureError.captureFailed))
                    return
                }

                var faceRects: [CGRect] = []
                let request = VNDetectFaceRectanglesRequest()
                let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
                if (try? handler.perform([request])) != nil {
                    faceRects = (request.results ?? []).compactMap {
                        PhotoImageConversion.topLeftNormalizedRect(fromVisionNormalizedRect: $0.boundingBox)
                    }
                }

                let photo = CapturedPhoto(
                    image: image,
                    timestamp: timestamp,
                    method: method,
                    faceRects: faceRects
                )
                runtime.imageProcessingFinished(id: captureID, result: .success(photo))
            }
        }
    }

    private func handlePreviewFrame(_ frame: ARFrame, timestamp: TimeInterval) {
        let thermalState = state.withLock { $0.thermalState }
        guard photoCaptureRuntime.preparePreviewConversion(timestamp: timestamp, thermalState: thermalState) else {
            return
        }
        guard let copied = PhotoImageConversion.copyPixelBuffer(frame.capturedImage) else {
            photoCaptureRuntime.previewConversionCopyFailed()
            return
        }

        let runtime = photoCaptureRuntime
        let boxedPixelBuffer = UncheckedBox(value: copied)
        runtime.previewQueue.async { [weak self, runtime] in
            autoreleasepool {
                let image = PhotoImageConversion.makeCGImage(
                    from: boxedPixelBuffer.value,
                    orientation: .right,
                    targetWidth: 360,
                    context: runtime.previewContext
                )
                let canDeliver = self?.state.withLock { s in
                    s.isRunning && !s.isInterrupted
                } ?? false
                let deliveries = runtime.completePreviewConversion(
                    timestamp: timestamp,
                    thermalState: thermalState,
                    image: canDeliver ? image : nil
                )
                for delivery in deliveries {
                    delivery.continuation.yield(delivery.frame)
                }
            }
        }
    }
}
#endif
