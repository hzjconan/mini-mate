import CryptoKit
import Foundation
import MMAudio

public enum SongRenderError: Error, Sendable, Equatable {
    case unavailable
    case timedOut
    case emptyAudio
    case durationOutOfRange(TimeInterval)
    case cancelled
    case transport(String)
}

public protocol SongRenderer: Sendable {
    var routeID: String { get }
    func render(_ draft: SongDraft, voiceID: String, timeout: Duration) async throws -> SongAudio
    func cancelAll() async
}

/// Deterministic in-memory `SongRenderer` for unit tests and previews.
public actor FakeSongRenderer: SongRenderer {
    public enum Behavior: Sendable, Equatable {
        case tone(durationSeconds: TimeInterval)
        case emptyAudio
        case fail(SongRenderError)
    }

    public static let defaultRouteID = "fake-song-renderer"
    public static let sampleRate = 24_000
    public static let minDuration: TimeInterval = 5.0
    public static let maxDuration: TimeInterval = 60.0

    public nonisolated let routeID: String
    private let behavior: Behavior
    private let delay: Duration
    private var activeTasks: [UUID: Task<SongAudio, Error>] = [:]

    public init(
        routeID: String = FakeSongRenderer.defaultRouteID,
        durationSeconds: TimeInterval = 12.0,
        delay: Duration = .zero
    ) {
        self.routeID = routeID
        self.behavior = .tone(durationSeconds: durationSeconds)
        self.delay = delay
    }

    public init(
        routeID: String = FakeSongRenderer.defaultRouteID,
        behavior: Behavior,
        delay: Duration = .zero
    ) {
        self.routeID = routeID
        self.behavior = behavior
        self.delay = delay
    }

    public func render(_ draft: SongDraft, voiceID: String, timeout: Duration) async throws -> SongAudio {
        let taskID = UUID()
        let routeID = self.routeID
        let behavior = self.behavior
        let delay = self.delay

        let worker = Task.detached(priority: nil) { () async throws -> SongAudio in
            try await withThrowingTaskGroup(of: SongAudio.self) { group in
                group.addTask {
                    if delay > .zero {
                        try await Task.sleep(for: delay)
                    }
                    try Task.checkCancellation()
                    return try Self.produceAudio(
                        behavior: behavior,
                        routeID: routeID,
                        voiceID: voiceID
                    )
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw SongRenderError.timedOut
                }

                do {
                    guard let result = try await group.next() else {
                        throw SongRenderError.cancelled
                    }
                    group.cancelAll()
                    return result
                } catch is CancellationError {
                    group.cancelAll()
                    throw SongRenderError.cancelled
                } catch {
                    group.cancelAll()
                    throw error
                }
            }
        }

        activeTasks[taskID] = worker
        defer { activeTasks.removeValue(forKey: taskID) }

        return try await withTaskCancellationHandler {
            do {
                return try await worker.value
            } catch is CancellationError {
                throw SongRenderError.cancelled
            }
        } onCancel: {
            worker.cancel()
        }
    }

    public func cancelAll() async {
        let tasks = activeTasks.values
        activeTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    private static func produceAudio(
        behavior: Behavior,
        routeID: String,
        voiceID: String
    ) throws -> SongAudio {
        switch behavior {
        case .emptyAudio:
            throw SongRenderError.emptyAudio
        case .fail(let error):
            throw error
        case .tone(let durationSeconds):
            guard durationSeconds > 0 else {
                throw SongRenderError.emptyAudio
            }
            guard durationSeconds >= minDuration && durationSeconds <= maxDuration else {
                throw SongRenderError.durationOutOfRange(durationSeconds)
            }
            let frameCount = Int((durationSeconds * Double(sampleRate)).rounded())
            var samples = [Int16]()
            samples.reserveCapacity(frameCount)
            for i in 0..<frameCount {
                let phase = 2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)
                samples.append(Int16((sin(phase) * 6000.0).rounded()))
            }
            let chunk = AudioChunk(samples: samples, sampleRate: sampleRate)
            let wavData: Data
            do {
                wavData = try WAVCodec.encodeWAV(chunk)
            } catch {
                throw SongRenderError.transport("WAV encoding failed")
            }
            let sha256 = SHA256.hash(data: wavData).map { String(format: "%02x", $0) }.joined()
            return SongAudio(
                chunk: chunk,
                duration: Double(samples.count) / Double(sampleRate),
                routeID: routeID,
                voiceID: voiceID,
                sha256: sha256
            )
        }
    }
}
