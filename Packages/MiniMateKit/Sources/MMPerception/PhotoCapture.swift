import CoreGraphics
import Foundation

public protocol PhotoCaptureSource: Sendable {
    var captureMethod: CaptureMethod { get }
    func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame>
    func capture() async throws -> CapturedPhoto
}

public protocol MouthActivitySource: Sendable {
    func mouthActivity() -> AsyncStream<MouthActivityFrame>
}

public enum CaptureMethod: String, Sendable {
    case highResolution
    case currentFrame
}

public struct CaptureVideoFormatSummary: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let framesPerSecond: Int
    public let isRecommendedForHighResolutionFrameCapturing: Bool
    public let isVideoHDRSupported: Bool
    public let isCurrent: Bool

    public init(
        width: Int,
        height: Int,
        framesPerSecond: Int,
        isRecommendedForHighResolutionFrameCapturing: Bool,
        isVideoHDRSupported: Bool,
        isCurrent: Bool
    ) {
        self.width = width
        self.height = height
        self.framesPerSecond = framesPerSecond
        self.isRecommendedForHighResolutionFrameCapturing = isRecommendedForHighResolutionFrameCapturing
        self.isVideoHDRSupported = isVideoHDRSupported
        self.isCurrent = isCurrent
    }
}

public enum MouthChannel: String, Sendable {
    case arkit
    case vision
}

public enum PhotoCaptureError: Error, Sendable, Equatable {
    case sessionNotRunning
    case captureFailed
    case timeout
}

/// Portrait, unmirrored photo and its face rectangles in normalized top-left coordinates.
public struct CapturedPhoto: Sendable {
    public let image: CGImage
    /// Frame time in the same reference-date timebase as `MMCore.Clock`.
    public let timestamp: TimeInterval
    public let method: CaptureMethod
    public let faceRects: [CGRect]

    public init(image: CGImage, timestamp: TimeInterval, method: CaptureMethod, faceRects: [CGRect]) {
        self.image = image
        self.timestamp = timestamp
        self.method = method
        self.faceRects = faceRects
    }
}

/// A portrait, mirrored preview image with its frame timestamp.
public struct PreviewFrame: Sendable {
    public let image: CGImage
    public let timestamp: TimeInterval

    public init(image: CGImage, timestamp: TimeInterval) {
        self.image = image
        self.timestamp = timestamp
    }
}

public struct MouthActivityFrame: Sendable, Equatable {
    public let timestamp: TimeInterval
    public let channel: MouthChannel
    public let faces: [FaceMouthSample]

    public init(timestamp: TimeInterval, channel: MouthChannel, faces: [FaceMouthSample]) {
        self.timestamp = timestamp
        self.channel = channel
        self.faces = faces
    }
}

public struct FaceMouthSample: Sendable, Equatable {
    /// Track ID local to the producing channel. ARKit uses zero.
    public let trackID: Int
    /// Normalized top-left face bounds. ARKit leaves this nil.
    public let rect: CGRect?
    /// Openness in the range 0...1.
    public let openness: Float

    public init(trackID: Int, rect: CGRect?, openness: Float) {
        self.trackID = trackID
        self.rect = rect
        self.openness = openness
    }
}
