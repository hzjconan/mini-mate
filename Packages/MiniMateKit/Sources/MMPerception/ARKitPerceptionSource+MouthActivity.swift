#if os(iOS)
import ARKit
import CoreGraphics
import CoreVideo
import Foundation
import Vision
import simd

/// 口型双通道运行态。ARKit 通道逐帧输出；Vision 通道在 gestureQueue 上独立限频、单飞行。
final class MouthActivityRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<MouthActivityFrame>.Continuation] = [:]
    private var associator = FaceTrackAssociator()
    private var isVisionInFlight = false
    private var lastVisionDispatchedAt: TimeInterval?
    var reusableLandmarksRequest: VNDetectFaceLandmarksRequest?

    func addSubscriber(
        id: UUID,
        continuation: AsyncStream<MouthActivityFrame>.Continuation
    ) -> Bool {
        lock.lock()
        let wasEmpty = continuations.isEmpty
        continuations[id] = continuation
        if wasEmpty {
            associator = FaceTrackAssociator()
            lastVisionDispatchedAt = nil
            isVisionInFlight = false
        }
        lock.unlock()
        return wasEmpty
    }

    func removeSubscriber(id: UUID) {
        lock.lock()
        continuations.removeValue(forKey: id)
        lock.unlock()
    }

    var hasSubscribers: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !continuations.isEmpty
    }

    func subscriberContinuations() -> [AsyncStream<MouthActivityFrame>.Continuation] {
        lock.lock()
        defer { lock.unlock() }
        return continuations.values.map { $0 }
    }

    func finishSubscribers() {
        lock.lock()
        let active = continuations.values.map { $0 }
        continuations.removeAll()
        associator = FaceTrackAssociator()
        lastVisionDispatchedAt = nil
        lock.unlock()
        for continuation in active {
            continuation.finish()
        }
    }

    func claimVisionDispatch(timestamp: TimeInterval, thermalState: ProcessInfo.ThermalState) -> Bool {
        let rate = MouthVisionRatePolicy.rate(for: thermalState)
        guard rate > 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard !continuations.isEmpty, !isVisionInFlight else { return false }
        let interval = 1.0 / rate
        if let last = lastVisionDispatchedAt,
           timestamp - last + 1e-9 < interval {
            return false
        }
        isVisionInFlight = true
        lastVisionDispatchedAt = timestamp
        return true
    }

    func visionCopyFailed() {
        lock.lock()
        isVisionInFlight = false
        lock.unlock()
    }

    func finishVisionInFlight() {
        lock.lock()
        isVisionInFlight = false
        lock.unlock()
    }

    func assignTrackIDs(rects: [CGRect]) -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        return associator.assign(rects)
    }
}

extension ARKitPerceptionSource: MouthActivitySource {
    public func mouthActivity() -> AsyncStream<MouthActivityFrame> {
        let id = UUID()
        let runtime = mouthActivityRuntime
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            _ = runtime.addSubscriber(id: id, continuation: continuation)
            continuation.onTermination = { _ in
                runtime.removeSubscriber(id: id)
            }
        }
    }

    /// frame 只在调用栈内使用；Vision 异步处理前立即深拷贝像素。
    func mouthActivityHandleNormalFrame(
        _ frame: ARFrame,
        timestamp: TimeInterval,
        arkitBlendShapes: [String: Float]?,
        session: ARSession,
        runGeneration: UInt64
    ) {
        emitARKitMouthFrame(timestamp: timestamp, blendShapes: arkitBlendShapes)

        let thermalState = state.withLock { $0.thermalState }
        guard mouthActivityRuntime.claimVisionDispatch(timestamp: timestamp, thermalState: thermalState) else {
            return
        }
        guard let copied = PhotoImageConversion.copyPixelBuffer(frame.capturedImage) else {
            mouthActivityRuntime.visionCopyFailed()
            return
        }

        let runtime = mouthActivityRuntime
        let boxedPixelBuffer = UncheckedBox(value: copied)
        let sourceWidth = CVPixelBufferGetWidth(copied)
        let sourceHeight = CVPixelBufferGetHeight(copied)
        gestureQueue.async { [weak self, runtime] in
            guard let self else {
                runtime.finishVisionInFlight()
                return
            }
            defer {
                runtime.finishVisionInFlight()
            }

            let observations: [VNFaceObservation]? = autoreleasepool {
                let request: VNDetectFaceLandmarksRequest
                if let cached = runtime.reusableLandmarksRequest {
                    request = cached
                } else {
                    let created = VNDetectFaceLandmarksRequest()
                    runtime.reusableLandmarksRequest = created
                    request = created
                }
                let handler = VNImageRequestHandler(
                    cvPixelBuffer: boxedPixelBuffer.value,
                    orientation: .right,
                    options: [:]
                )
                do {
                    try handler.perform([request])
                    return request.results ?? []
                } catch {
                    return nil
                }
            }

            let faces: [FaceMouthSample]
            if let observations {
                faces = Self.makeVisionMouthSamples(
                    observations: observations,
                    orientedImageWidth: sourceHeight,
                    orientedImageHeight: sourceWidth,
                    associator: runtime
                )
            } else {
                faces = []
            }

            let canEmit = self.state.withLock { s in
                s.isRunning && !s.isInterrupted && s.runGeneration == runGeneration
            }
            guard canEmit, runtime.hasSubscribers else { return }
            let output = MouthActivityFrame(timestamp: timestamp, channel: .vision, faces: faces)
            for continuation in runtime.subscriberContinuations() {
                continuation.yield(output)
            }
        }
    }

    func mouthActivityHandleSessionPaused() {
        // interruption 只暂停输出，不 finish 流；恢复后沿用现有订阅与限频状态。
    }

    func mouthActivityHandleSessionStopped() {
        mouthActivityRuntime.finishSubscribers()
    }

    private func emitARKitMouthFrame(timestamp: TimeInterval, blendShapes: [String: Float]?) {
        let runtime = mouthActivityRuntime
        guard runtime.hasSubscribers else { return }
        let faces: [FaceMouthSample]
        if let blendShapes {
            let jawOpen = blendShapes["jawOpen"] ?? 0
            let mouthClose = blendShapes["mouthClose"] ?? 0
            let openness = min(max(jawOpen - mouthClose, 0), 1)
            faces = [FaceMouthSample(trackID: 0, rect: nil, openness: openness)]
        } else {
            faces = []
        }
        let frame = MouthActivityFrame(timestamp: timestamp, channel: .arkit, faces: faces)
        for continuation in runtime.subscriberContinuations() {
            continuation.yield(frame)
        }
    }

    private static func makeVisionMouthSamples(
        observations: [VNFaceObservation],
        orientedImageWidth: Int,
        orientedImageHeight: Int,
        associator: MouthActivityRuntime
    ) -> [FaceMouthSample] {
        let convertedRects = observations.map {
            PhotoImageConversion.topLeftNormalizedRect(fromVisionNormalizedRect: $0.boundingBox)
        }
        let rectsForAssociation = convertedRects.compactMap { $0 }
        let associatedIDs = associator.assignTrackIDs(rects: rectsForAssociation)
        var idsByObservationIndex: [Int: Int] = [:]
        var associationIndex = 0
        for index in convertedRects.indices where convertedRects[index] != nil {
            if associationIndex < associatedIDs.count {
                idsByObservationIndex[index] = associatedIDs[associationIndex]
            }
            associationIndex += 1
        }

        var samples: [(index: Int, rect: CGRect, openness: Float)] = []
        for (index, observation) in observations.enumerated() {
            guard let rect = convertedRects[index],
                  let innerLips = observation.landmarks?.innerLips
            else { continue }
            let points = innerLips.normalizedPoints.map { point in
                VNImagePointForFaceLandmarkPoint(
                    vector_float2(Float(point.x), Float(point.y)),
                    observation.boundingBox,
                    orientedImageWidth,
                    orientedImageHeight
                )
            }
            guard let openness = InnerLipOpenness.compute(innerLips: points) else { continue }
            samples.append((index, rect, openness))
        }

        return samples.map { sample in
            FaceMouthSample(
                trackID: idsByObservationIndex[sample.index] ?? 0,
                rect: sample.rect,
                openness: sample.openness
            )
        }
    }
}
#endif
