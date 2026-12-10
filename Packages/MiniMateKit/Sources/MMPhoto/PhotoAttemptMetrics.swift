import CoreGraphics
import Foundation
import MMPerception

/// 纯逻辑单次拍照指标累积器（仅记录时间戳、计数与分辨率，不含任何图像像素数据，RN-7）。
struct PhotoAttemptTracker: Sendable, Equatable {
    let id: UUID
    let startedAt: TimeInterval

    private var permissionRequestedAt: TimeInterval?
    private var permissionWait: Duration?

    private var faceWaitStartedAt: TimeInterval?
    private var faceWaitTotal: TimeInterval = 0

    private var confirmEnteredAt: TimeInterval?
    private var confirmDuration: Duration?

    private var photoStartOrigin: TimeInterval?
    private var photoStart: Duration?

    private var cheeseFinishedAt: TimeInterval?
    private var shutterSigned: Duration?
    private var shutterAbs: Duration?

    var asks: Int = 0
    var countdownStops: Int = 0
    var ambientVoiceIgnored: Int = 0
    var stopLatency: [Duration] = []
    var maxFaceCount: Int = 0
    var method: CaptureMethod?
    var resolution: CGSize?
    var compositeOK: Bool?
    var livePose: Bool?

    init(id: UUID = UUID(), startedAt: TimeInterval) {
        self.id = id
        self.startedAt = startedAt
    }

    mutating func markPermissionRequested(at now: TimeInterval) {
        permissionRequestedAt = now
    }

    mutating func markPermissionResolved(at now: TimeInterval) {
        if let start = permissionRequestedAt {
            permissionWait = .seconds(max(0, now - start))
            permissionRequestedAt = nil
        }
    }

    mutating func markFaceWaitStarted(at now: TimeInterval) {
        faceWaitStartedAt = now
    }

    mutating func markFaceFound(at now: TimeInterval) {
        if let start = faceWaitStartedAt {
            faceWaitTotal += max(0, now - start)
            faceWaitStartedAt = nil
        }
    }

    mutating func markConfirmEntered(at now: TimeInterval) {
        if confirmEnteredAt == nil {
            confirmEnteredAt = now
        }
    }

    mutating func markReadyConfirmed(at now: TimeInterval) {
        photoStartOrigin = now
        if let start = confirmEnteredAt, confirmDuration == nil {
            confirmDuration = .seconds(max(0, now - start))
        }
    }

    mutating func markCheeseFinished(at now: TimeInterval) {
        cheeseFinishedAt = now
    }

    mutating func recordStop(triggerAt: TimeInterval, now: TimeInterval) {
        countdownStops += 1
        stopLatency.append(.seconds(max(0, now - triggerAt)))
    }

    mutating func recordCaptured(_ photo: CapturedPhoto, at now: TimeInterval) {
        method = photo.method
        resolution = CGSize(width: photo.image.width, height: photo.image.height)
        maxFaceCount = max(maxFaceCount, photo.faceRects.count)

        let captureTime = photo.timestamp > 0 ? photo.timestamp : now
        if let origin = photoStartOrigin {
            photoStart = .seconds(max(0, captureTime - origin))
        }
        if let cheeseAt = cheeseFinishedAt {
            let signed = captureTime - cheeseAt
            shutterSigned = .seconds(signed)
            shutterAbs = .seconds(abs(signed))
        }
    }

    mutating func recordSaved(_ result: PhotoSaveResult) {
        compositeOK = result.composite != nil
    }

    func finalize(outcome: PhotoAttemptOutcome) -> PhotoAttempt {
        var attempt = PhotoAttempt(id: id, startedAt: startedAt, outcome: outcome)
        attempt.photoStart = photoStart
        attempt.permissionWait = permissionWait
        attempt.faceWait = faceWaitTotal > 0 ? .seconds(faceWaitTotal) : nil
        attempt.confirmDuration = confirmDuration
        attempt.asks = asks
        attempt.shutterSigned = shutterSigned
        attempt.shutterAbs = shutterAbs
        attempt.method = method
        attempt.resolution = resolution
        attempt.compositeOK = compositeOK
        attempt.livePose = livePose
        attempt.countdownStops = countdownStops
        attempt.ambientVoiceIgnored = ambientVoiceIgnored
        attempt.stopLatency = stopLatency
        attempt.maxFaceCount = maxFaceCount
        return attempt
    }
}

/// 面向调试面板与日志的无图指标摘要格式化器（RN-7）。
public enum PhotoAttemptMetricsFormatter {
    public static func outcomeLabel(_ outcome: PhotoAttemptOutcome) -> String {
        switch outcome {
        case .saved:
            return "saved"
        case .cancelled(let reason):
            return "cancelled(\(reason))"
        case .failed(let reason):
            return "failed(\(reason))"
        }
    }

    public static func formatMilliseconds(_ duration: Duration?) -> String {
        guard let duration else { return "—" }
        let ms = durationMilliseconds(duration)
        return String(format: "%.0f ms", ms)
    }

    public static func formatStopLatencies(_ latencies: [Duration]) -> String {
        guard !latencies.isEmpty else { return "—" }
        return latencies.map { formatMilliseconds($0) }.joined(separator: ", ")
    }

    public static func durationMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1e15
    }
}
