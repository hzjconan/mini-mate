import CoreGraphics
import Foundation
import os

public actor FakeAvatarSnapshotter: AvatarSnapshotter {
    public enum SnapshotError: Error, Sendable, Equatable {
        case fixtureCreationFailed
    }

    public private(set) var requestedPixelHeights: [Int] = []
    private let result: Result<AvatarSnapshot, any Error>?

    public init(result: Result<AvatarSnapshot, any Error>? = nil) {
        self.result = result
    }

    public func snapshot(pixelHeight: Int) async throws -> AvatarSnapshot {
        requestedPixelHeights.append(pixelHeight)
        if let result { return try result.get() }

        guard let context = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SnapshotError.fixtureCreationFailed
        }
        context.clear(CGRect(x: 0, y: 0, width: 4, height: 4))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 1, y: 1, width: 2, height: 2))
        guard let image = context.makeImage() else {
            throw SnapshotError.fixtureCreationFailed
        }
        return AvatarSnapshot(image: image, isLivePose: true)
    }
}

public final class InMemoryLibraryWriter: PhotoLibraryWriter {
    public enum WriteError: Error, Sendable, Equatable {
        case unauthorized
    }

    public struct Write: Sendable, Equatable {
        public let original: EncodedImage
        public let composite: EncodedImage?
        public let creationDate: Date
    }

    private struct State: Sendable {
        var authorization: PhotoPermission
        var writes: [Write] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    private let requestedAuthorization: PhotoPermission
    private let saveError: (any Error)?

    public init(
        authorization: PhotoPermission = .authorized,
        requestedAuthorization: PhotoPermission = .authorized,
        saveError: (any Error)? = nil
    ) {
        state = OSAllocatedUnfairLock(initialState: State(authorization: authorization))
        self.requestedAuthorization = requestedAuthorization
        self.saveError = saveError
    }

    public var writes: [Write] {
        state.withLock { $0.writes }
    }

    public func authorizationStatus() -> PhotoPermission {
        state.withLock { $0.authorization }
    }

    public func requestAuthorization() async -> PhotoPermission {
        state.withLock {
            if $0.authorization == .notDetermined {
                $0.authorization = requestedAuthorization
            }
            return $0.authorization
        }
    }

    public func save(original: EncodedImage, composite: EncodedImage?, creationDate: Date) async throws {
        try Task.checkCancellation()
        try state.withLock {
            guard $0.authorization == .authorized else { throw WriteError.unauthorized }
            if let saveError { throw saveError }
            $0.writes.append(Write(original: original, composite: composite, creationDate: creationDate))
        }
    }
}

public actor FakeAudioFeedback: PhotoAudioFeedback {
    public private(set) var playCount = 0

    public init() {}

    public func playShutter() async {
        playCount += 1
    }
}

public final class FakeGestureSuspending: GestureSuspending {
    public enum Event: Sendable, Equatable {
        case suspend
        case resume
    }

    private let recordedEvents = OSAllocatedUnfairLock(initialState: [Event]())

    public init() {}

    public var events: [Event] {
        recordedEvents.withLock { $0 }
    }

    public func suspend() {
        recordedEvents.withLock { $0.append(.suspend) }
    }

    public func resume() {
        recordedEvents.withLock { $0.append(.resume) }
    }
}

public final class FakeReplyHolding: ReplyHolding {
    public enum Event: Sendable, Equatable {
        case hold
        case release(TimeInterval)
    }

    private let recordedEvents = OSAllocatedUnfairLock(initialState: [Event]())

    public init() {}

    public var events: [Event] {
        recordedEvents.withLock { $0 }
    }

    public func hold() {
        recordedEvents.withLock { $0.append(.hold) }
    }

    public func release(discardingTurnsStartedBefore: TimeInterval) {
        recordedEvents.withLock { $0.append(.release(discardingTurnsStartedBefore)) }
    }
}
