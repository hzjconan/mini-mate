import Foundation
import MMCore

public struct ScriptedPhotoCaptureSource: PhotoCaptureSource {
    public let captureMethod: CaptureMethod
    private let result: Result<CapturedPhoto, PhotoCaptureError>
    private let preview: [PreviewFrame]
    private let delay: Duration
    private let clock: any MMCore.Clock

    public init(
        captureMethod: CaptureMethod,
        result: Result<CapturedPhoto, PhotoCaptureError>,
        preview: [PreviewFrame] = [],
        delay: Duration = .zero,
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.captureMethod = captureMethod
        self.result = result
        self.preview = preview
        self.delay = delay
        self.clock = clock
    }

    public func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame> {
        AsyncStream { continuation in
            defer { continuation.finish() }
            guard maxFPS.isFinite, maxFPS > 0 else { return }

            let frameInterval = 1 / maxFPS
            var lastTimestamp: TimeInterval?
            for frame in preview where frame.timestamp.isFinite {
                if let lastTimestamp {
                    guard frame.timestamp > lastTimestamp,
                          frame.timestamp >= lastTimestamp + frameInterval else { continue }
                }
                continuation.yield(frame)
                lastTimestamp = frame.timestamp
            }
        }
    }

    public func capture() async throws -> CapturedPhoto {
        try Task.checkCancellation()
        if delay > .zero {
            try await clock.sleep(for: delay)
            try Task.checkCancellation()
        }
        return try result.get()
    }
}
