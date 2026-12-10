import Foundation
import MMCore

public protocol AvatarSnapshotter: Sendable {
    func snapshot(pixelHeight: Int) async throws -> AvatarSnapshot
}

public protocol PhotoLibraryWriter: Sendable {
    func authorizationStatus() -> PhotoPermission
    func requestAuthorization() async -> PhotoPermission
    func save(original: EncodedImage, composite: EncodedImage?, creationDate: Date) async throws
}

public protocol CountdownVoice: Sendable {
    func isReady() async -> Bool
    func play(_ phrase: PhotoPhrase, turnID: UUID, interruptible: Bool) async -> PlaybackResult
    func stop(turnID: UUID) async
}

public protocol PhotoAudioFeedback: Sendable {
    func playShutter() async
}

public protocol GestureSuspending: Sendable {
    func suspend()
    func resume()
}

public protocol ReplyHolding: Sendable {
    func hold()
    func release(discardingTurnsStartedBefore: TimeInterval)
}

public protocol CountdownKeywordListening: Sendable {
    func startListening() -> AsyncStream<CountdownVoiceIntent>
    func stopListening()
}

public struct NoopCountdownKeywordListener: CountdownKeywordListening {
    public init() {}

    public func startListening() -> AsyncStream<CountdownVoiceIntent> {
        AsyncStream { $0.finish() }
    }

    public func stopListening() {}
}
