import Foundation
import os
import Testing
@testable import MMAudio
@testable import MMCore
@testable import MMConversation
@testable import MMSecurity

// MARK: - Scripted mock WebSocket transport (offline, deterministic)

/// Inbound-message exhaustion behavior for the scripted mock connection.
private enum MockExhaustionBehavior: Sendable {
    /// `receive()` on an empty inbox throws `connectionClosed(1000)`, which both drivers treat as normal closure.
    case closeNormally
    /// `receive()` on an empty inbox suspends until `push`/`close` provide more input.
    case suspend
}

private final class ScriptedWebSocketConnection: WebSocketConnection, Sendable {
    private struct State {
        var inbox: [WebSocketMessage]
        var waiting: CheckedContinuation<WebSocketMessage, any Error>?
        var closed = false
        var sent: [WebSocketMessage] = []
        var closeCount = 0
        var sendAttempts = 0
        var receiveAttempts = 0
        var sendFailures: [Int: WebSocketTransportError] = [:]
        var receiveFailures: [Int: WebSocketTransportError] = [:]
        var closeGateOpen = true
        var waitingCloseContinuations: [CheckedContinuation<Void, Never>] = []
        var sendGateOpen = true
    }

    private let behavior: MockExhaustionBehavior
    private let resumeWaitingOnClose: Bool
    private let state: OSAllocatedUnfairLock<State>

    init(
        inbox: [WebSocketMessage],
        behavior: MockExhaustionBehavior,
        resumeWaitingOnClose: Bool = true,
        sendFailures: [Int: WebSocketTransportError] = [:],
        receiveFailures: [Int: WebSocketTransportError] = [:]
    ) {
        self.behavior = behavior
        self.resumeWaitingOnClose = resumeWaitingOnClose
        var initialState = State(inbox: inbox)
        initialState.sendFailures = sendFailures
        initialState.receiveFailures = receiveFailures
        self.state = OSAllocatedUnfairLock(initialState: initialState)
    }

    var sentMessages: [WebSocketMessage] {
        state.withLock { $0.sent }
    }

    var closeCount: Int {
        state.withLock { $0.closeCount }
    }

    var sendAttempts: Int {
        state.withLock { $0.sendAttempts }
    }

    /// Holds subsequent close() calls before they return. Tests use this to interpose
    /// cancellation deterministically while a retry is still disposing its failed socket.
    func holdCloses() {
        state.withLock { $0.closeGateOpen = false }
    }

    func releaseCloses() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.closeGateOpen = true
            let waiting = s.waitingCloseContinuations
            s.waitingCloseContinuations.removeAll()
            return waiting
        }
        for continuation in waiting {
            continuation.resume()
        }
    }

    func holdSends() { state.withLock { $0.sendGateOpen = false } }
    func releaseSends() { state.withLock { $0.sendGateOpen = true } }

    func push(_ message: WebSocketMessage) {
        let waiting = state.withLock { s -> CheckedContinuation<WebSocketMessage, any Error>? in
            if let pending = s.waiting {
                s.waiting = nil
                return pending
            }
            s.inbox.append(message)
            return nil
        }
        waiting?.resume(returning: message)
    }

    func send(_ message: WebSocketMessage) async throws {
        // `sendAttempts` means “the sender invoked the transport write”, not “the write passed
        // the test gate”. Cancellation-order tests use that distinction to know whether a frame
        // is already in flight while the gate keeps the actual wire append controlled.
        let attempt = state.withLock { s -> Int in
            let attempt = s.sendAttempts
            s.sendAttempts += 1
            return attempt
        }
        while !state.withLock({ $0.sendGateOpen }) {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let failure = state.withLock { s -> WebSocketTransportError? in
            if let failure = s.sendFailures[attempt] {
                return failure
            }
            s.sent.append(message)
            return nil
        }
        if let failure {
            throw failure
        }
    }

    func receive() async throws -> WebSocketMessage {
        enum Action {
            case deliver(WebSocketMessage)
            case throwError(WebSocketTransportError)
            case wait
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WebSocketMessage, any Error>) in
            let action = state.withLock { s -> Action in
                let attempt = s.receiveAttempts
                s.receiveAttempts += 1
                if let failure = s.receiveFailures[attempt] {
                    return .throwError(failure)
                }
                if !s.inbox.isEmpty {
                    return .deliver(s.inbox.removeFirst())
                }
                if s.closed {
                    return .throwError(WebSocketTransportError.connectionClosed(code: 1000, reason: "script exhausted"))
                }
                switch behavior {
                case .closeNormally:
                    return .throwError(WebSocketTransportError.connectionClosed(code: 1000, reason: "script exhausted"))
                case .suspend:
                    s.waiting = continuation
                    return .wait
                }
            }
            switch action {
            case .deliver(let message):
                continuation.resume(returning: message)
            case .throwError(let error):
                continuation.resume(throwing: error)
            case .wait:
                break
            }
        }
    }

    func close(code: Int, reason: String?) async {
        let waiting = state.withLock { s -> CheckedContinuation<WebSocketMessage, any Error>? in
            s.closed = true
            s.closeCount += 1
            guard resumeWaitingOnClose else { return nil }
            let pending = s.waiting
            s.waiting = nil
            return pending
        }
        waiting?.resume(throwing: WebSocketTransportError.connectionClosed(code: code, reason: reason ?? ""))

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeImmediately = state.withLock { s -> Bool in
                if s.closeGateOpen { return true }
                s.waitingCloseContinuations.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    /// Completes a deferred close after `close` has already returned. This models URLSession's
    /// asynchronous delivery of the receive error and makes obsolete-worker cleanup races deterministic.
    func finishClose(code: Int, reason: String?) {
        let waiting = state.withLock { s -> CheckedContinuation<WebSocketMessage, any Error>? in
            let pending = s.waiting
            s.waiting = nil
            return pending
        }
        waiting?.resume(throwing: WebSocketTransportError.connectionClosed(code: code, reason: reason ?? ""))
    }
}

private final class ScriptedWebSocketTransport: WebSocketTransport, Sendable {
    struct ConnectRecord: Sendable {
        let url: URL
        let headers: [String: String]
    }

    private struct State {
        var scripts: [[WebSocketMessage]]
        var connectRecords: [ConnectRecord] = []
        var connections: [ScriptedWebSocketConnection] = []
        var sendFailuresByConnectionIndex: [Int: [Int: WebSocketTransportError]] = [:]
        var receiveFailuresByConnectionIndex: [Int: [Int: WebSocketTransportError]] = [:]
    }

    private let behavior: MockExhaustionBehavior
    private let resumeWaitingOnClose: Bool
    private let state: OSAllocatedUnfairLock<State>

    /// One script is consumed per `connect` call, in order. Optional send/receive failure
    /// plans are keyed by zero-based connection index, then by zero-based send/receive attempt.
    init(
        scripts: [[WebSocketMessage]],
        behavior: MockExhaustionBehavior = .closeNormally,
        resumeWaitingOnClose: Bool = true,
        sendFailuresByConnectionIndex: [Int: [Int: WebSocketTransportError]] = [:],
        receiveFailuresByConnectionIndex: [Int: [Int: WebSocketTransportError]] = [:]
    ) {
        self.behavior = behavior
        self.resumeWaitingOnClose = resumeWaitingOnClose
        var initialState = State(scripts: scripts)
        initialState.sendFailuresByConnectionIndex = sendFailuresByConnectionIndex
        initialState.receiveFailuresByConnectionIndex = receiveFailuresByConnectionIndex
        self.state = OSAllocatedUnfairLock(initialState: initialState)
    }

    var connectCount: Int {
        state.withLock { $0.connectRecords.count }
    }

    var connectRecords: [ConnectRecord] {
        state.withLock { $0.connectRecords }
    }

    func connection(at index: Int) -> ScriptedWebSocketConnection? {
        state.withLock { s in
            guard s.connections.indices.contains(index) else { return nil }
            return s.connections[index]
        }
    }

    func connect(url: URL, headers: [String: String]) async throws -> any WebSocketConnection {
        state.withLock { s -> ScriptedWebSocketConnection in
            s.connectRecords.append(ConnectRecord(url: url, headers: headers))
            let script = s.scripts.isEmpty ? [] : s.scripts.removeFirst()
            let connectionIndex = s.connections.count
            let connection = ScriptedWebSocketConnection(
                inbox: script,
                behavior: behavior,
                resumeWaitingOnClose: resumeWaitingOnClose,
                sendFailures: s.sendFailuresByConnectionIndex[connectionIndex] ?? [:],
                receiveFailures: s.receiveFailuresByConnectionIndex[connectionIndex] ?? [:]
            )
            s.connections.append(connection)
            return connection
        }
    }
}

/// Test transport whose `connect` calls can be held before returning a scripted connection.
/// This makes close-during-connect and concurrent-connect races deterministic.
private final class GatedScriptedWebSocketTransport: WebSocketTransport, Sendable {
    struct ConnectRecord: Sendable {
        let url: URL
        let headers: [String: String]
    }

    private struct State {
        var scripts: [[WebSocketMessage]]
        var connectRecords: [ConnectRecord] = []
        var connections: [ScriptedWebSocketConnection] = []
        var connectAttempts = 0
        var gateOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let behavior: MockExhaustionBehavior
    private let state: OSAllocatedUnfairLock<State>

    init(scripts: [[WebSocketMessage]], behavior: MockExhaustionBehavior = .closeNormally) {
        self.behavior = behavior
        self.state = OSAllocatedUnfairLock(initialState: State(scripts: scripts))
    }

    var connectCount: Int {
        state.withLock { $0.connectRecords.count }
    }

    var connectAttempts: Int {
        state.withLock { $0.connectAttempts }
    }

    var connectRecords: [ConnectRecord] {
        state.withLock { $0.connectRecords }
    }

    func connection(at index: Int) -> ScriptedWebSocketConnection? {
        state.withLock { s in
            guard s.connections.indices.contains(index) else { return nil }
            return s.connections[index]
        }
    }

    func openGate() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.gateOpen = true
            let waiting = s.waiting
            s.waiting.removeAll()
            return waiting
        }
        for continuation in waiting {
            continuation.resume()
        }
    }

    func connect(url: URL, headers: [String: String]) async throws -> any WebSocketConnection {
        await withCheckedContinuation { continuation in
            let shouldResume = state.withLock { s -> Bool in
                s.connectAttempts += 1
                if s.gateOpen {
                    return true
                }
                s.waiting.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
        return state.withLock { s -> ScriptedWebSocketConnection in
            s.connectRecords.append(ConnectRecord(url: url, headers: headers))
            let script = s.scripts.isEmpty ? [] : s.scripts.removeFirst()
            let connection = ScriptedWebSocketConnection(inbox: script, behavior: behavior)
            s.connections.append(connection)
            return connection
        }
    }
}

private final class RejectingWebSocketTransport: WebSocketTransport, Sendable {
    let error: WebSocketTransportError
    private let connectCountBox = OSAllocatedUnfairLock(initialState: 0)

    init(error: WebSocketTransportError) {
        self.error = error
    }

    var connectCount: Int {
        connectCountBox.withLock { $0 }
    }

    func connect(url: URL, headers: [String: String]) async throws -> any WebSocketConnection {
        connectCountBox.withLock { $0 += 1 }
        throw error
    }
}

/// Wrapper that can hold input-audio append sends while allowing control frames to proceed
/// only if the implementation incorrectly bypasses outbound ordering. The test releases the
/// gate explicitly, making append-vs-clear completion order deterministic.
private final class AppendGatedWebSocketConnection: WebSocketConnection, Sendable {
    private struct State {
        var appendGateOpen = false
        var waitingAppends: [CheckedContinuation<Void, Never>] = []
        var appendSendAttempts = 0
    }

    private let base: ScriptedWebSocketConnection
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(inbox: [WebSocketMessage], behavior: MockExhaustionBehavior = .suspend) {
        self.base = ScriptedWebSocketConnection(inbox: inbox, behavior: behavior)
    }

    var sentMessages: [WebSocketMessage] {
        base.sentMessages
    }

    var appendSendAttempts: Int {
        state.withLock { $0.appendSendAttempts }
    }

    func openAppendGate() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.appendGateOpen = true
            let waiting = s.waitingAppends
            s.waitingAppends.removeAll()
            return waiting
        }
        for continuation in waiting {
            continuation.resume()
        }
    }

    func send(_ message: WebSocketMessage) async throws {
        if isInputAudioAppend(message) {
            state.withLock { $0.appendSendAttempts += 1 }
            await withCheckedContinuation { continuation in
                let resumeImmediately = state.withLock { s -> Bool in
                    if s.appendGateOpen { return true }
                    s.waitingAppends.append(continuation)
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        }
        try await base.send(message)
    }

    func receive() async throws -> WebSocketMessage {
        try await base.receive()
    }

    func close(code: Int, reason: String?) async {
        openAppendGate()
        await base.close(code: code, reason: reason)
    }

    private func isInputAudioAppend(_ message: WebSocketMessage) -> Bool {
        guard case .text(let text) = message else { return false }
        return text.contains("\"type\":\"input_audio_buffer.append\"")
    }
}

private final class AppendGatedWebSocketTransport: WebSocketTransport, Sendable {
    let connection: AppendGatedWebSocketConnection

    init(inbox: [WebSocketMessage]) {
        self.connection = AppendGatedWebSocketConnection(inbox: inbox)
    }

    func connect(url: URL, headers: [String: String]) async throws -> any WebSocketConnection {
        connection
    }
}

/// Wrapper that holds `input_audio_buffer.commit` sends until explicitly released so tests
/// can deterministically interleave concurrent `cancelResponse()` calls during `finishUserTurn()`.
private final class CommitGatedWebSocketConnection: WebSocketConnection, Sendable {
    private struct State {
        var commitGateOpen = false
        var waitingCommits: [CheckedContinuation<Void, Never>] = []
        var commitSendAttempts = 0
    }

    private let base: ScriptedWebSocketConnection
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(inbox: [WebSocketMessage], behavior: MockExhaustionBehavior = .suspend) {
        self.base = ScriptedWebSocketConnection(inbox: inbox, behavior: behavior)
    }

    var sentMessages: [WebSocketMessage] {
        base.sentMessages
    }

    var commitSendAttempts: Int {
        state.withLock { $0.commitSendAttempts }
    }

    func push(_ message: WebSocketMessage) {
        base.push(message)
    }

    func openCommitGate() {
        let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.commitGateOpen = true
            let waiting = s.waitingCommits
            s.waitingCommits.removeAll()
            return waiting
        }
        for continuation in waiting {
            continuation.resume()
        }
    }

    func send(_ message: WebSocketMessage) async throws {
        if case .text(let text) = message, text == #"{"type":"input_audio_buffer.commit"}"# {
            state.withLock { $0.commitSendAttempts += 1 }
            await withCheckedContinuation { continuation in
                let resumeImmediately = state.withLock { s -> Bool in
                    if s.commitGateOpen { return true }
                    s.waitingCommits.append(continuation)
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        }
        try await base.send(message)
    }

    func receive() async throws -> WebSocketMessage {
        try await base.receive()
    }

    func close(code: Int, reason: String?) async {
        openCommitGate()
        await base.close(code: code, reason: reason)
    }
}

private final class CommitGatedWebSocketTransport: WebSocketTransport, Sendable {
    let connection: CommitGatedWebSocketConnection

    init(inbox: [WebSocketMessage]) {
        self.connection = CommitGatedWebSocketConnection(inbox: inbox)
    }

    func connect(url: URL, headers: [String: String]) async throws -> any WebSocketConnection {
        connection
    }
}

/// Lock-protected chunk collector box for cross-task observation.
private final class ChunkBox: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [AudioChunk]())

    func append(_ chunk: AudioChunk) {
        state.withLock { $0.append(chunk) }
    }

    var count: Int {
        state.withLock { $0.count }
    }

    var chunks: [AudioChunk] {
        state.withLock { $0 }
    }
}

/// Lock-protected completion flag used to prove that a stream has not finished prematurely.
private final class CompletionBox: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    func markCompleted() {
        state.withLock { $0 = true }
    }

    var isCompleted: Bool {
        state.withLock { $0 }
    }
}


/// Lock-protected error box for cross-task assertions.
private final class ErrorBox: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock<(any Error)?>(initialState: nil)

    func set(_ error: any Error) {
        state.withLock { $0 = error }
    }

    var error: (any Error)? {
        state.withLock { $0 }
    }
}

private func spinUntilDecoding(
    maxIterations: Int = 20_000,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    for _ in 0..<maxIterations {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

/// Bounded waiter for ordering-sensitive transport tests. Unlike a pure yield spin, the short
/// sleep gives independently scheduled sender tasks a chance to reach their transport gate.
private func waitUntilDecoding(
    maxMilliseconds: Int = 1_000,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    for _ in 0..<maxMilliseconds {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

// MARK: - RealtimeDecodingTests

@Suite("Realtime/TTS Vendor Decoding, Endpoint & Offline Pipeline (Step B4)")
struct RealtimeDecodingTests {
    /// Clearly synthetic key material used only inside offline tests; never a real vendor secret.
    private static let realtimeTestSecret = "unit-test-realtime-key-000000"
    private static let ttsTestSecret = "unit-test-tts-key-000000"

    // MARK: - Helpers

    private func loadFixtureRecords(_ resource: String) throws -> [FixtureFrameRecord] {
        let url = try #require(
            Bundle.module.url(forResource: resource, withExtension: "jsonl", subdirectory: "Fixtures")
        )
        return try RecordingWebSocketTransport.decodeJSONLines(Data(contentsOf: url))
    }

    private func makeBailianSession(
        transport: any WebSocketTransport
    ) throws -> BailianRealtimeSession {
        let endpoint = try BailianRealtimeProtocol.makeWebSocketURL(
            serviceBase: "wss://rt-unit-test.example.com",
            modelName: "unit-test-model"
        )
        return try BailianRealtimeSession(
            endpoint: endpoint,
            primarySecret: Self.realtimeTestSecret,
            transport: transport
        )
    }

    private func makeDoubaoProvider(
        transport: any WebSocketTransport,
        endpoint: String? = "wss://tts-unit-test.example.com",
        modelName: String? = "unit-test-model-id",
        voiceID: String? = "unit-voice-01"
    ) throws -> any TTSProvider {
        let profile = ProviderProfile(
            role: .emotionalTTS,
            name: "Unit TTS",
            driverID: DoubaoTTSDriver.driverID,
            customEndpoint: endpoint,
            modelName: modelName,
            voiceID: voiceID
        )
        return try DoubaoTTSDriver().makeProvider(
            profile: profile,
            credentials: ProviderCredentials(primarySecret: Self.ttsTestSecret),
            context: DriverBuildContext(webSocketTransport: transport)
        )
    }

    /// Direct internal construction used only by timeout-sensitive tests. Keeping the grace
    /// as an internal provider-init parameter avoids slowing ordinary offline tests while the
    /// production driver continues to use the conservative default.
    private func makeDoubaoProvider(
        transport: any WebSocketTransport,
        alignmentGrace: Duration,
        responseTimeout: Duration = .seconds(10),
        emotionMapping: TTSEmotionMapping = DoubaoTTSDriver.fallbackEmotionMapping
    ) throws -> any TTSProvider {
        let endpoint = try DoubaoTTSProtocol.makeWebSocketURL(
            serviceBase: "wss://tts-unit-test.example.com",
            voiceID: "unit-voice-01"
        )
        return DoubaoTTSProvider(
            endpoint: endpoint,
            modelID: "unit-test-model-id",
            primarySecret: Self.ttsTestSecret,
            transport: transport,
            emotionMapping: emotionMapping,
            alignmentGrace: alignmentGrace,
            responseTimeout: responseTimeout
        )
    }

    private func parseJSONFrame(_ message: WebSocketMessage) throws -> [String: Any] {
        guard case .text(let text) = message else {
            Issue.record("Expected text frame, got binary")
            return [:]
        }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return try #require(object)
    }

    private func collectChunks(_ stream: AsyncThrowingStream<AudioChunk, Error>) async throws -> [AudioChunk] {
        var result: [AudioChunk] = []
        for try await chunk in stream {
            result.append(chunk)
        }
        return result
    }

    // MARK: - 1. Bailian fixture replay (offline deterministic)

    @Test func bailianFixtureReplayProducesFullTextOnlyLifecycle() throws {
        let records = try loadFixtureRecords("bailian-realtime-sample")
        #expect(records.count == 40)

        let replay = BailianRealtimeProtocol.replayFixture(records)

        #expect(!replay.outputs.isEmpty)
        #expect(replay.outputs.contains(.speechStarted))
        #expect(replay.outputs.contains(.speechEnded))
        #expect(replay.outputs.contains(.responseDone))
        #expect(replay.outputs.contains(.userTranscript("哎，我没事。", isFinal: true)))
        #expect(replay.unexpectedAudioCount == 0)
        #expect(replay.ignoredTypes.isEmpty)

        let deltas = replay.outputs.compactMap { event -> String? in
            if case .textDelta(let text) = event { return text }
            return nil
        }
        #expect(!deltas.isEmpty)

        // Concatenated deltas must reproduce the exact assistant text and parse through TagParser.
        let concatenated = deltas.joined()
        #expect(concatenated == "<user:sad><emo:concerned>你声音听起来有点累，真的没事吗？<act:notice>")

        var parser = TagParser()
        var segments: [TaggedSegment] = []
        for delta in deltas {
            segments.append(contentsOf: parser.feed(delta))
        }
        segments.append(contentsOf: parser.finish())
        #expect(segments.contains(.userEmotion(.sad)))
        #expect(segments.contains(.emotion(.concerned)))
        #expect(segments.contains(.action(.notice)))
        let plainText = segments.compactMap { segment -> String? in
            if case .text(let text) = segment { return text }
            return nil
        }.joined()
        #expect(plainText.contains("你声音听起来有点累"))
    }

    @Test func bailianFixtureReplayOfInjectedAudioAndUnknownEvents() throws {
        var seq = 0
        func inboundText(_ text: String) -> FixtureFrameRecord {
            seq += 1
            return FixtureFrameRecord(seq: seq, direction: .inbound, kind: .text, timestampMs: seq, text: text)
        }

        let records = [
            inboundText(#"{"type":"response.audio.delta","delta":"aGVsbG8="}"#),
            inboundText(#"{"type":"response.output_audio.done"}"#),
            inboundText(#"{"type":"response.audio_transcript.delta","delta":"x"}"#),
            inboundText(#"{"type":"server.heartbeat"}"#),
            inboundText("not json at all"),
            FixtureFrameRecord(seq: 90, direction: .inbound, kind: .binary, timestampMs: 90, base64: "AAAA"),
            inboundText(#"{"type":"response.text.delta","delta":"嗨"}"#),
        ]

        let replay = BailianRealtimeProtocol.replayFixture(records)

        // 3 audio-event types + 1 binary frame are counted as unexpected audio, none produce text.
        #expect(replay.unexpectedAudioCount == 4)
        // Unknown type and malformed frame are ignored without interrupting replay.
        #expect(replay.ignoredTypes.contains("server.heartbeat"))
        #expect(replay.ignoredTypes.contains("malformed"))
        let deltas = replay.outputs.compactMap { event -> String? in
            if case .textDelta(let text) = event { return text }
            return nil
        }
        #expect(deltas == ["嗨"])
    }

    @Test func bundledFixturesContainNoSecretsOrRawOutboundAudio() throws {
        for resource in ["bailian-realtime-sample", "mock-realtime-sample"] {
            let url = try #require(
                Bundle.module.url(forResource: resource, withExtension: "jsonl", subdirectory: "Fixtures")
            )
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            #expect(!text.contains("Bearer"))
            #expect(!text.contains("sk-"))
            #expect(!text.contains("Authorization"))

            let records = try RecordingWebSocketTransport.decodeJSONLines(Data(text.utf8))
            for record in records where record.direction == .outbound {
                // Outbound frames must never carry raw personal audio into a fixture.
                #expect(record.kind != .binary)
                if let frameText = record.text {
                    #expect(!frameText.lowercased().contains("audio_buffer.append"))
                    #expect(!frameText.lowercased().contains("audio.chunk"))
                }
                #expect((record.base64?.count ?? 0) == 0)
            }
        }
    }

    // MARK: - 2. Bailian endpoint composition & pure decoding

    @Test func bailianEndpointCompositionAndRejection() throws {
        let url = try BailianRealtimeProtocol.makeWebSocketURL(
            serviceBase: "wss://workspace.cn-beijing.maas.aliyuncs.com",
            modelName: "qwen3.8-omni-flash-realtime"
        )
        #expect(url.absoluteString == "wss://workspace.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime")

        // Trailing slash on the service base is still a bare base URL.
        let slashURL = try BailianRealtimeProtocol.makeWebSocketURL(
            serviceBase: "wss://workspace.cn-beijing.maas.aliyuncs.com/",
            modelName: "m"
        )
        #expect(slashURL.absoluteString == "wss://workspace.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=m")

        // Model name is exclusively percent-encoded into the query (RFC 3986 unreserved set).
        let encoded = try BailianRealtimeProtocol.makeWebSocketURL(
            serviceBase: "wss://example.com",
            modelName: "model x/y+z"
        )
        #expect(encoded.absoluteString == "wss://example.com/api-ws/v1/realtime?model=model%20x%2Fy%2Bz")
        #expect(BailianRealtimeProtocol.percentEncodeRFC3986("aAzZ09-._~") == "aAzZ09-._~")
        #expect(BailianRealtimeProtocol.percentEncodeRFC3986("/?#%") == "%2F%3F%23%25")

        // Cleartext ws, non-wss schemes, protocol paths, query, fragment, userinfo are rejected up front.
        for bad in [
            "ws://example.com",
            "https://example.com",
            "wss://example.com/api-ws/v1/realtime",
            "wss://example.com/some/path",
            "wss://example.com?x=1",
            "wss://example.com#frag",
            "wss://user@example.com",
            "wss://user:pass@example.com",
            "",
            "   ",
        ] {
            #expect(throws: RealtimeError.self) {
                _ = try BailianRealtimeProtocol.makeWebSocketURL(serviceBase: bad, modelName: "m")
            }
        }
        // Empty model is rejected.
        #expect(throws: RealtimeError.self) {
            _ = try BailianRealtimeProtocol.makeWebSocketURL(serviceBase: "wss://example.com", modelName: "  ")
        }
    }

    @Test func bailianDecodeAudioEventTypesUnknownTypesAndErrorMapping() throws {
        // Output-audio channel events count as unexpected audio and produce no output.
        for type in [
            "response.audio.delta",
            "response.audio.done",
            "response.output_audio.delta",
            "response.output_audio.done",
            "response.audio_transcript.delta",
            "response.output_audio_transcript.done",
        ] {
            let decoded = BailianRealtimeProtocol.decodeInboundFrame("{\"type\":\"\(type)\"}")
            #expect(decoded.isUnexpectedAudio)
            #expect(decoded.output == nil)
        }

        // Input-buffer / transcription events containing "audio" in their names are control events, not audio.
        let speechStarted = BailianRealtimeProtocol.decodeInboundFrame(#"{"type":"input_audio_buffer.speech_started"}"#)
        #expect(!speechStarted.isUnexpectedAudio)
        #expect(speechStarted.output == .speechStarted)
        let speechStopped = BailianRealtimeProtocol.decodeInboundFrame(#"{"type":"input_audio_buffer.speech_stopped"}"#)
        #expect(speechStopped.output == .speechEnded)
        let speechEndedAlias = BailianRealtimeProtocol.decodeInboundFrame(#"{"type":"input_audio_buffer.speech_ended"}"#)
        #expect(speechEndedAlias.output == .speechEnded)

        // Qwen-Omni partial transcription is the cumulative `text + stash` snapshot.
        // Even when a `delta` key coexists, it must not replace or reorder that snapshot.
        let transcriptionDelta = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"conversation.item.input_audio_transcription.delta","text":"你","stash":"好","delta":"好"}"#
        )
        #expect(transcriptionDelta.output == .userTranscript("你好", isFinal: false))
        // Even an empty authoritative `text + stash` snapshot wins over a stale legacy delta.
        let emptySnapshotOverridesDelta = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"conversation.item.input_audio_transcription.delta","text":"","stash":"","delta":"旧增量"}"#
        )
        #expect(emptySnapshotOverridesDelta.output == .userTranscript("", isFinal: false))
        let textOnlyFallback = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"conversation.item.input_audio_transcription.delta","delta":"喂"}"#
        )
        #expect(textOnlyFallback.output == .userTranscript("喂", isFinal: false))
        let transcriptionCompleted = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"哎，我没事。","text":"错误fallback"}"#
        )
        #expect(transcriptionCompleted.output == .userTranscript("哎，我没事。", isFinal: true))
        let transcriptionCompletedTextFallback = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"conversation.item.input_audio_transcription.completed","text":"文本兜底"}"#
        )
        #expect(transcriptionCompletedTextFallback.output == .userTranscript("文本兜底", isFinal: true))

        // Unknown types are ignored by name; malformed frames are reported as "malformed".
        let unknown = BailianRealtimeProtocol.decodeInboundFrame(#"{"type":"server.heartbeat"}"#)
        #expect(unknown.output == nil)
        #expect(unknown.ignoredType == "server.heartbeat")
        #expect(BailianRealtimeProtocol.decodeInboundFrame("not json").ignoredType == "malformed")
        #expect(BailianRealtimeProtocol.decodeInboundFrame(#"{"noType":1}"#).ignoredType == "malformed")

        // Benign lifecycle events produce neither output nor ignored noise.
        for type in ["session.created", "session.updated", "response.created", "response.text.done"] {
            let decoded = BailianRealtimeProtocol.decodeInboundFrame("{\"type\":\"\(type)\"}")
            #expect(decoded.output == nil)
            #expect(decoded.ignoredType == nil)
            #expect(!decoded.isUnexpectedAudio)
        }

        // Error mapping: auth keywords / 401 / 403 -> authFailed; rate / 429 -> rateLimited; else server.
        let authByCode = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"error","error":{"code":"invalid_api_key","message":"bad key"}}"#
        )
        #expect(authByCode.output == .error(.authFailed))
        let authByStatus = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"error","error":{"code":"whatever","status":401,"message":"no"}}"#
        )
        #expect(authByStatus.output == .error(.authFailed))
        let authBy403 = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"error","error":{"status":403,"message":"forbidden"}}"#
        )
        #expect(authBy403.output == .error(.authFailed))
        let rateByStatus = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"error","error":{"status":429,"message":"slow down"}}"#
        )
        #expect(rateByStatus.output == .error(.rateLimited))
        let rateByCode = BailianRealtimeProtocol.decodeInboundFrame(
            #"{"type":"error","error":{"code":"rate_limit_exceeded","message":"slow down"}}"#
        )
        #expect(rateByCode.output == .error(.rateLimited))

        // Generic errors are surfaced as .server with secrets redacted out of code and message.
        let secret = "sk-" + "unitTestRedactionSecret"
        let generic = BailianRealtimeProtocol.decodeInboundFrame(
            "{\"type\":\"error\",\"error\":{\"code\":\"invalid_request_\(secret)\",\"message\":\"key \(secret) malformed\"}}",
            secrets: [secret]
        )
        guard case .error(.server(let code, let message)) = generic.output else {
            Issue.record("Expected .server error output")
            return
        }
        #expect(!code.contains(secret))
        #expect(!message.contains(secret))
        #expect(message.contains("[REDACTED]"))
    }

    // MARK: - 3. Bailian live session over mock transport (offline)

    @Test func bailianSessionSendsExactControlFramesAndCountsUnexpectedAudio() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
            .text(#"{"type":"input_audio_buffer.speech_started"}"#),
            .text(#"{"type":"response.text.delta","delta":"你好"}"#),
            .text(#"{"type":"response.audio.delta","delta":"aGVsbG8="}"#),
            .text(#"{"type":"server.heartbeat"}"#),
            .text(#"{"type":"response.done"}"#),
        ]
        // Keep the scripted connection open after its inbound script is consumed so the
        // control-frame assertions below cannot race the mock's end-of-script closure.
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)

        // RS-4: send before connect throws notConnected.
        await #expect(throws: RealtimeError.notConnected) {
            try await session.send(AudioChunk(samples: [1, 2], sampleRate: 16_000))
        }

        try await session.connect(instructions: "unit instructions")

        // Connect hits the exact composed endpoint with the expected authorization header.
        let connectRecord = try #require(transport.connectRecords.first)
        #expect(connectRecord.url.absoluteString == "wss://rt-unit-test.example.com/api-ws/v1/realtime?model=unit-test-model")
        #expect(connectRecord.headers["Authorization"] == "Bearer \(Self.realtimeTestSecret)")

        let connection = try #require(transport.connection(at: 0))

        // First outbound frame is the session.update configuration frame.
        let sessionUpdate = try parseJSONFrame(try #require(connection.sentMessages.first))
        #expect(sessionUpdate["type"] as? String == "session.update")
        let sessionObject = try #require(sessionUpdate["session"] as? [String: Any])
        #expect(sessionObject["instructions"] as? String == "unit instructions")
        #expect((sessionObject["modalities"] as? [String]) == ["text"])
        #expect(sessionObject.keys.contains("turn_detection"))
        #expect(sessionObject["turn_detection"] is NSNull)
        #expect((sessionObject["input_audio_transcription"] as? [String: Any])?["model"] as? String == "qwen3-asr-flash-realtime")

        // 3300 samples at 16 kHz split into exact 1600/1600/100-sample append frames.
        let samplesBefore = connection.sentMessages.count
        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 3300), sampleRate: 16_000))
        let appendFrames = connection.sentMessages[samplesBefore...].compactMap { message -> [String: Any]? in
            guard case .text(let text) = message,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  object["type"] as? String == "input_audio_buffer.append"
            else { return nil }
            return object
        }
        #expect(appendFrames.count == 3)
        let byteCounts = appendFrames.compactMap { object -> Int? in
            guard let base64 = object["audio"] as? String else { return nil }
            return Data(base64Encoded: base64)?.count
        }
        #expect(byteCounts == [3200, 3200, 200])

        // cancelResponse requires an active server response (response.created); clearInputBuffer always emits.
        connection.push(.text(#"{"type":"response.created"}"#))
        let responseActive = await spinUntilDecoding { session.hasActiveResponse }
        #expect(responseActive)
        await session.cancelResponse()
        await session.clearInputBuffer()
        let sentTexts = connection.sentMessages.compactMap { message -> String? in
            if case .text(let text) = message { return text }
            return nil
        }
        #expect(sentTexts.contains(#"{"type":"response.cancel"}"#))
        #expect(sentTexts.contains(#"{"type":"input_audio_buffer.clear"}"#))

        // Finish the suspended receive loop deterministically before collecting buffered output.
        await connection.close(code: 1000, reason: "test complete")

        // Inbound script replay: audio events counted, never produce text deltas; unknown types are ignored.
        var events: [RealtimeOutput] = []
        for try await event in session.output {
            events.append(event)
        }
        #expect(events.contains(.speechStarted))
        #expect(events.contains(.textDelta("你好")))
        #expect(events.contains(.responseDone))
        #expect(session.unexpectedAudioEventCount == 1)
        let deltas = events.compactMap { event -> String? in
            if case .textDelta(let text) = event { return text }
            return nil
        }
        #expect(deltas == ["你好"])

        await session.close()

        // RS-4: send after close throws notConnected.
        await #expect(throws: RealtimeError.notConnected) {
            try await session.send(AudioChunk(samples: [1, 2], sampleRate: 16_000))
        }
    }

    @Test func bailianCancelResponseIsNoOpWithoutActiveOrPendingResponse() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        await session.cancelResponse()
        let cancelFrames = connection.sentMessages.compactMap { message -> String? in
            if case .text(let text) = message, text == #"{"type":"response.cancel"}"# {
                return text
            }
            return nil
        }
        #expect(cancelFrames.isEmpty)
        await session.close()
    }

    @Test func bailianCancelResponseDefersUntilResponseCreatedWhenPending() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()

        // Called after response.create and before response.created: must not emit response.cancel yet.
        await session.cancelResponse()
        let cancelCountBeforeCreated = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountBeforeCreated == 0)

        // Once response.created arrives, exactly one deferred response.cancel is sent immediately.
        connection.push(.text(#"{"type":"response.created"}"#))
        let sentDeferredCancel = await spinUntilDecoding {
            connection.sentMessages.filter {
                if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
                return false
            }.count == 1
        }
        #expect(sentDeferredCancel)
        #expect(!session.hasActiveResponse)

        // Repeating cancelResponse after deferred cancel must be a no-op.
        await session.cancelResponse()
        let cancelCountAfterRepeat = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountAfterRepeat == 1)

        await session.close()
    }

    @Test func bailianCancelResponseEmitsOnceWhenActiveAndNoOpAfterRepeatOrDone() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        // First response: active -> cancel once -> repeat cancel is no-op.
        connection.push(.text(#"{"type":"response.created"}"#))
        let firstActive = await spinUntilDecoding { session.hasActiveResponse }
        #expect(firstActive)

        await session.cancelResponse()
        await session.cancelResponse()
        let cancelCountAfterFirst = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountAfterFirst == 1)

        // Second response: active -> response.done -> cancel is no-op.
        connection.push(.text(#"{"type":"response.created"}"#))
        let secondActive = await spinUntilDecoding { session.hasActiveResponse }
        #expect(secondActive)
        connection.push(.text(#"{"type":"response.done"}"#))
        let secondFinished = await spinUntilDecoding { !session.hasActiveResponse }
        #expect(secondFinished)

        await session.cancelResponse()
        let cancelCountAfterDone = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountAfterDone == 1)

        await session.close()
    }

    @Test func bailianIgnoresBenignCancelRaceServerErrors() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
            .text(#"{"type":"error","error":{"code":"invalid_request_error","message":"Cannot cancel response before response.created"}}"#),
            .text(#"{"type":"error","error":{"code":"invalid_request_error","message":"Cancellation failed: no active response found"}}"#),
            .text(#"{"type":"error","error":{"code":"invalid_request_error","message":"Input audio buffer too small"}}"#),
            .text(#"{"type":"response.text.delta","delta":"正常文本"}"#),
            .text(#"{"type":"response.done"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .closeNormally)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")

        var outputs: [RealtimeOutput] = []
        for try await item in session.output {
            outputs.append(item)
        }

        // Benign cancel-race errors are silently dropped while non-benign invalid_request_error passes through.
        #expect(outputs == [
            .error(.server(code: "invalid_request_error", message: "Input audio buffer too small")),
            .textDelta("正常文本"),
            .responseDone,
        ])
        await session.close()
    }

    @Test func bailianLateResponseDoneDoesNotEraseNextTurnDeferredCancel() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        // Turn 1 becomes active and is cancelled; its response.done is still in flight.
        connection.push(.text(#"{"type":"response.created"}"#))
        let turn1Active = await spinUntilDecoding { session.hasActiveResponse }
        #expect(turn1Active)
        await session.cancelResponse()

        let cancelCountAfterTurn1 = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountAfterTurn1 == 1)

        // Turn 2 commits + creates response and is immediately cancelled before Turn 2 response.created.
        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()
        await session.cancelResponse()

        // Turn 1's late response.done arrives before Turn 2's response.created and must NOT erase Turn 2's pending cancel.
        connection.push(.text(#"{"type":"response.done"}"#))
        // Turn 2's response.created arrives next and must trigger the deferred response.cancel.
        connection.push(.text(#"{"type":"response.created"}"#))

        let sentSecondCancel = await spinUntilDecoding {
            connection.sentMessages.filter {
                if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
                return false
            }.count == 2
        }
        #expect(sentSecondCancel)
        #expect(!session.hasActiveResponse)

        await session.close()
    }

    @Test func bailianConsecutiveTurnsBothEmitDeferredCancelInFIFOOrder() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        // Turn 1 submitted and cancelled before response.created.
        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()
        await session.cancelResponse()

        // Turn 2 submitted and cancelled before Turn 1's response.created arrives.
        try await session.send(AudioChunk(samples: [Int16](repeating: 120, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()
        await session.cancelResponse()

        let cancelCountBeforeCreated = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountBeforeCreated == 0)

        // Both response.created frames arrive in FIFO order -> both must emit deferred response.cancel.
        connection.push(.text(#"{"type":"response.created"}"#))
        connection.push(.text(#"{"type":"response.created"}"#))

        let sentBothCancels = await spinUntilDecoding {
            connection.sentMessages.filter {
                if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
                return false
            }.count == 2
        }
        #expect(sentBothCancels)
        #expect(!session.hasActiveResponse)

        await session.close()
    }

    @Test func bailianConcurrentCancelDuringCommitSendDefersAndEmitsCancelOnResponseCreated() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = CommitGatedWebSocketTransport(inbox: script)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = transport.connection

        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 1600), sampleRate: 16_000))

        // Start finishUserTurn() and wait until it is suspended inside connection.send(commit).
        let finishTask = Task {
            try await session.finishUserTurn()
        }
        let commitStarted = await spinUntilDecoding { connection.commitSendAttempts == 1 }
        #expect(commitStarted)

        // Concurrently issue cancelResponse() while commit is still in flight; it must linearize behind finishUserTurn().
        let cancelTask = Task {
            await session.cancelResponse()
        }
        for _ in 0..<20 { await Task.yield() }

        // Release commit so finishUserTurn() completes commit + response.create, followed by cancelResponse() marking the entry.
        connection.openCommitGate()
        try await finishTask.value
        await cancelTask.value

        let cancelCountBeforeCreated = connection.sentMessages.filter {
            if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
            return false
        }.count
        #expect(cancelCountBeforeCreated == 0)

        // Once response.created arrives, exactly 1 deferred response.cancel is emitted.
        connection.push(.text(#"{"type":"response.created"}"#))
        let sentDeferredCancel = await spinUntilDecoding {
            connection.sentMessages.filter {
                if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
                return false
            }.count == 1
        }
        #expect(sentDeferredCancel)
        #expect(!session.hasActiveResponse)

        await session.close()
    }

    @Test func bailianCancelledActiveResponseSuppressesInFlightTextDeltaAndDoneThenNextTurnSucceeds() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        let collected = OSAllocatedUnfairLock(initialState: [RealtimeOutput]())
        let collector = Task {
            for try await item in session.output {
                collected.withLock { $0.append(item) }
            }
        }
        defer { collector.cancel() }

        // Turn 1 starts streaming "<" and is then cancelled by a new user turn.
        connection.push(.text(#"{"type":"response.created"}"#))
        let turn1Active = await spinUntilDecoding { session.hasActiveResponse }
        #expect(turn1Active)
        connection.push(.text(#"{"type":"response.text.delta","delta":"<"}"#))
        let firstDeltaArrived = await spinUntilDecoding {
            collected.withLock { $0 == [.textDelta("<")] }
        }
        #expect(firstDeltaArrived)

        await session.cancelResponse()
        #expect(!session.hasActiveResponse)
        #expect(session.suppressedCancelledResponseCount == 1)

        // Residual in-flight text deltas and response.done from Turn 1 must be silently suppressed.
        connection.push(.text(#"{"type":"response.text.delta","delta":"user:calm><emo:playful>残余文本"}"#))
        connection.push(.text(#"{"type":"response.done"}"#))
        let turn1Suppressed = await spinUntilDecoding { session.suppressedCancelledResponseCount == 0 }
        #expect(turn1Suppressed)

        // Turn 2 proceeds normally and yields its full text + responseDone.
        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()
        connection.push(.text(#"{"type":"response.created"}"#))
        connection.push(.text(#"{"type":"response.text.delta","delta":"<user:calm><emo:neutral>你好"}"#))
        connection.push(.text(#"{"type":"response.done"}"#))

        let turn2Completed = await spinUntilDecoding {
            collected.withLock { $0.contains(.responseDone) }
        }
        #expect(turn2Completed)
        await session.close()
        _ = try? await collector.value

        let outputs = collected.withLock { $0 }
        #expect(outputs == [
            .textDelta("<"),
            .textDelta("<user:calm><emo:neutral>你好"),
            .responseDone,
        ])
    }

    @Test func bailianDeferredCancelOnResponseCreatedSuppressesResidualTextDeltaAndDone() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        let collected = OSAllocatedUnfairLock(initialState: [RealtimeOutput]())
        let collector = Task {
            for try await item in session.output {
                collected.withLock { $0.append(item) }
            }
        }
        defer { collector.cancel() }

        // Turn 1 is committed and immediately cancelled before response.created arrives.
        try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()
        await session.cancelResponse()

        // Deferred cancel fires upon response.created; residual deltas and response.done are suppressed.
        connection.push(.text(#"{"type":"response.created"}"#))
        let deferredCancelSent = await spinUntilDecoding {
            connection.sentMessages.contains {
                if case .text(let text) = $0 { return text == #"{"type":"response.cancel"}"# }
                return false
            }
        }
        #expect(deferredCancelSent)
        #expect(!session.hasActiveResponse)

        connection.push(.text(#"{"type":"response.text.delta","delta":"user:calm><emo:playful>提前取消残余"}"#))
        connection.push(.text(#"{"type":"response.done"}"#))
        let suppressedCleared = await spinUntilDecoding { session.suppressedCancelledResponseCount == 0 }
        #expect(suppressedCleared)

        // Turn 2 completes cleanly with no leaked output from Turn 1.
        try await session.send(AudioChunk(samples: [Int16](repeating: 120, count: 1600), sampleRate: 16_000))
        try await session.finishUserTurn()
        connection.push(.text(#"{"type":"response.created"}"#))
        connection.push(.text(#"{"type":"response.text.delta","delta":"新轮正常"}"#))
        connection.push(.text(#"{"type":"response.done"}"#))

        let turn2Done = await spinUntilDecoding {
            collected.withLock { $0.contains(.responseDone) }
        }
        #expect(turn2Done)
        await session.close()
        _ = try? await collector.value

        let outputs = collected.withLock { $0 }
        #expect(outputs == [
            .textDelta("新轮正常"),
            .responseDone,
        ])
    }

    @Test func bailianBenignCancelRaceErrorClearsSuppressedCounterWithoutSwallowingNextTurn() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        let collected = OSAllocatedUnfairLock(initialState: [RealtimeOutput]())
        let collector = Task {
            for try await item in session.output {
                collected.withLock { $0.append(item) }
            }
        }
        defer { collector.cancel() }

        // Turn 1 becomes active and is cancelled locally; server replies with benign cancel-race error
        // (no active response) instead of response.done.
        connection.push(.text(#"{"type":"response.created"}"#))
        let turn1Active = await spinUntilDecoding { session.hasActiveResponse }
        #expect(turn1Active)
        await session.cancelResponse()
        #expect(session.suppressedCancelledResponseCount == 1)

        connection.push(.text(#"{"type":"error","error":{"code":"invalid_request_error","message":"Cancellation failed: no active response found"}}"#))
        let counterCleared = await spinUntilDecoding { session.suppressedCancelledResponseCount == 0 }
        #expect(counterCleared)

        // Subsequent output must NOT be swallowed even if pushed without a preceding response.created.
        connection.push(.text(#"{"type":"response.text.delta","delta":"恢复后文本"}"#))
        connection.push(.text(#"{"type":"response.done"}"#))
        let nextTurnDone = await spinUntilDecoding {
            collected.withLock { $0.contains(.responseDone) }
        }
        #expect(nextTurnDone)
        await session.close()
        _ = try? await collector.value

        let outputs = collected.withLock { $0 }
        #expect(outputs == [
            .textDelta("恢复后文本"),
            .responseDone,
        ])
    }

    @Test func bailianNon16kInputIsResampledBeforeBase64Append() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        let sentBefore = connection.sentMessages.count
        try await session.send(AudioChunk(samples: [Int16](repeating: 200, count: 4_800), sampleRate: 48_000))
        let appendFrames = connection.sentMessages[sentBefore...].compactMap { message -> [String: Any]? in
            guard case .text(let text) = message,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  object["type"] as? String == "input_audio_buffer.append"
            else { return nil }
            return object
        }
        #expect(!appendFrames.isEmpty)
        let totalBytes = appendFrames.reduce(0) { partial, object in
            guard let base64 = object["audio"] as? String,
                  let bytes = Data(base64Encoded: base64)
            else { return partial }
            return partial + bytes.count
        }
        // 48 kHz input of 100 ms must become roughly 1600 16-bit samples (~3200 bytes),
        // not the raw 9600 input bytes. AVAudioConverter may retain/release a small FIR tail.
        #expect(totalBytes >= 2_500)
        #expect(totalBytes <= 3_600)

        await connection.close(code: 1000, reason: "test complete")
        await session.close()
    }

    @Test func bailianFinishUserTurnWithoutAudioIsEmptyNoop() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)

        await #expect(throws: RealtimeError.notConnected) {
            try await session.finishUserTurn()
        }

        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))
        let sentAfterConnect = connection.sentMessages.count

        try await session.finishUserTurn()
        #expect(connection.sentMessages.count == sentAfterConnect)
        let outboundTypes = connection.sentMessages.compactMap { message -> String? in
            guard case .text(let text) = message,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            else { return nil }
            return object["type"] as? String
        }
        #expect(!outboundTypes.contains("input_audio_buffer.commit"))
        #expect(!outboundTypes.contains("response.create"))

        await connection.close(code: 1000, reason: "test complete")
        await session.close()
    }

    @Test func bailianFinishUserTurnSendsCommitThenResponseCreateExactlyOnce() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        #expect(BailianRealtimeProtocol.makeInputAudioBufferCommitFrame() == #"{"type":"input_audio_buffer.commit"}"#)
        #expect(BailianRealtimeProtocol.makeResponseCreateFrame() == #"{"type":"response.create"}"#)

        try await session.send(AudioChunk(samples: [Int16](repeating: 500, count: 1_600), sampleRate: 16_000))
        try await session.finishUserTurn()

        func type(of message: WebSocketMessage) -> String? {
            guard case .text(let text) = message,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            else { return nil }
            return object["type"] as? String
        }
        let outboundTypes = connection.sentMessages.compactMap(type(of:))
        #expect(outboundTypes == [
            "session.update",
            "input_audio_buffer.append",
            "input_audio_buffer.commit",
            "response.create",
        ])

        // A second finish without new audio must not emit an empty commit/create pair.
        let countAfterFirstFinish = connection.sentMessages.count
        try await session.finishUserTurn()
        #expect(connection.sentMessages.count == countAfterFirstFinish)

        await connection.close(code: 1000, reason: "test complete")
        await session.close()
    }

    @Test func bailianClearDuringHangingAppendInvalidatesOldEpochAndPreservesWireOrder() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = AppendGatedWebSocketTransport(inbox: script)
        let connection = transport.connection
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        defer { connection.openAppendGate() }

        // 3300 samples would ordinarily split into three append frames. Hold the first send so
        // clear is guaranteed to race an in-flight append instead of a merely synchronous fake.
        let sendTask = Task {
            try await session.send(AudioChunk(samples: [Int16](repeating: 100, count: 3_300), sampleRate: 16_000))
        }
        let appendStarted = await spinUntilDecoding { connection.appendSendAttempts == 1 }
        #expect(appendStarted)

        let clearStarted = CompletionBox()
        let clearCompleted = CompletionBox()
        let clearTask = Task {
            clearStarted.markCompleted()
            await session.clearInputBuffer()
            clearCompleted.markCompleted()
        }
        let clearTaskStarted = await spinUntilDecoding { clearStarted.isCompleted }
        #expect(clearTaskStarted)
        for _ in 0..<100 { await Task.yield() }
        // The already-started append is linearized before clear; therefore clear may not pass it
        // on the wire merely because the transport send is still suspended.
        #expect(!clearCompleted.isCompleted)

        connection.openAppendGate()
        try await sendTask.value
        await clearTask.value
        #expect(clearCompleted.isCompleted)

        func type(of message: WebSocketMessage) -> String? {
            guard case .text(let text) = message,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            else { return nil }
            return object["type"] as? String
        }
        let outboundTypes = connection.sentMessages.compactMap(type(of:))
        #expect(outboundTypes == [
            "session.update",
            "input_audio_buffer.append",
            "input_audio_buffer.clear",
        ])
        // The two remaining 100 ms packets belonged to the discarded epoch and must not leak
        // after clear. The late completion of the first packet must not revive uncommitted audio.
        #expect(connection.appendSendAttempts == 1)

        let sentBeforeFinish = connection.sentMessages.count
        try await session.finishUserTurn()
        #expect(connection.sentMessages.count == sentBeforeFinish)
        let finalOutboundTypes = connection.sentMessages.compactMap(type(of:))
        #expect(!finalOutboundTypes.contains("input_audio_buffer.commit"))
        #expect(!finalOutboundTypes.contains("response.create"))

        await connection.close(code: 1000, reason: "test complete")
        await session.close()
    }

    @Test func bailianFinishUserTurnFlushesResamplerTailBeforeCommit() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "unit instructions")
        let connection = try #require(transport.connection(at: 0))

        let samples48k = (0..<4_800).map { index -> Int16 in
            Int16((sin(2.0 * .pi * 440.0 * Double(index) / 48_000.0) * 10_000.0).rounded())
        }
        try await session.send(AudioChunk(samples: samples48k, sampleRate: 48_000))
        let messageCountBeforeFinish = connection.sentMessages.count
        try await session.finishUserTurn()

        func type(of message: WebSocketMessage) -> String? {
            guard case .text(let text) = message,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            else { return nil }
            return object["type"] as? String
        }
        let messages = connection.sentMessages
        let types = messages.compactMap(type(of:))
        let commitIndex = try #require(types.firstIndex(of: "input_audio_buffer.commit"))
        #expect(types[commitIndex + 1] == "response.create")
        #expect(types[..<commitIndex].contains("input_audio_buffer.append"))

        // Flush must enqueue at least one additional append after the original send() returned,
        // and that tail append must precede commit.
        let tailMessages = messages[messageCountBeforeFinish..<commitIndex]
        #expect(!tailMessages.isEmpty)
        #expect(tailMessages.allSatisfy { type(of: $0) == "input_audio_buffer.append" })
        let tailBytes = try tailMessages.reduce(0) { partial, message in
            guard case .text(let text) = message,
                  let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let base64 = object["audio"] as? String,
                  let data = Data(base64Encoded: base64)
            else { return partial }
            return partial + data.count
        }
        #expect(tailBytes > 0)

        await connection.close(code: 1000, reason: "test complete")
        await session.close()
    }

    @Test func bailianConnectMapsHandshakeFailuresAndServerErrors() async throws {
        // HTTP 401/403 -> authFailed; 429 -> rateLimited (before any frame is exchanged).
        for (statusCode, expected) in [(401, RealtimeError.authFailed), (403, RealtimeError.authFailed), (429, RealtimeError.rateLimited)] {
            let transport = RejectingWebSocketTransport(error: .httpRejected(statusCode: statusCode, message: "rejected"))
            let session = try makeBailianSession(transport: transport)
            await #expect(throws: expected) {
                try await session.connect(instructions: "x")
            }
        }

        // Auth error frame during the configuration handshake aborts connect with authFailed.
        let errorScript: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"error","error":{"code":"invalid_api_key","message":"bad credential"}}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [errorScript])
        let session = try makeBailianSession(transport: transport)
        await #expect(throws: RealtimeError.authFailed) {
            try await session.connect(instructions: "x")
        }

        // Driver factory rejects missing primary secret before any network access.
        let driver = BailianRealtimeDriver()
        let profile = ProviderProfile(
            role: .realtimeBrain,
            name: "Unit",
            driverID: BailianRealtimeDriver.driverID,
            customEndpoint: "wss://rt-unit-test.example.com",
            modelName: "unit-test-model"
        )
        #expect(throws: RealtimeError.self) {
            _ = try driver.makeSession(profile: profile, credentials: nil, context: DriverBuildContext())
        }
        #expect(throws: RealtimeError.self) {
            _ = try driver.makeSession(
                profile: profile,
                credentials: ProviderCredentials(primarySecret: "   "),
                context: DriverBuildContext()
            )
        }
    }

    @Test func bailianSessionDeinitFinishesOutputWithoutHanging() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)

        let stream: AsyncThrowingStream<RealtimeOutput, Error>
        do {
            let ephemeral = try makeBailianSession(transport: transport)
            try await ephemeral.connect(instructions: "ephemeral")
            stream = ephemeral.output
        }
        // Releasing the session without close() must terminate the output stream instead of hanging.
        var count = 0
        for try await _ in stream {
            count += 1
        }
        #expect(count == 0)
    }

    @Test func bailianConcurrentConnectAttemptsOnlyCreateOneSession() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = GatedScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)

        let firstConnect = Task {
            try await session.connect(instructions: "first")
        }
        while transport.connectAttempts == 0 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        var secondError: (any Error)?
        do {
            try await session.connect(instructions: "second")
        } catch {
            secondError = error
        }
        guard case .unsupportedConfiguration = secondError as? RealtimeError else {
            Issue.record("Second concurrent connect must be rejected with unsupportedConfiguration")
            return
        }

        transport.openGate()
        try await firstConnect.value
        #expect(transport.connectCount == 1)
        #expect(transport.connection(at: 0)?.closeCount == 0)
        await session.close()
    }

    @Test func bailianCloseDuringSuspendedConnectClosesLateConnection() async throws {
        let script: [WebSocketMessage] = [
            .text(#"{"type":"session.created"}"#),
            .text(#"{"type":"session.updated"}"#),
        ]
        let transport = GatedScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let session = try makeBailianSession(transport: transport)

        let connectTask = Task {
            try await session.connect(instructions: "close race")
        }
        while transport.connectAttempts == 0 {
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        await session.close()
        transport.openGate()

        var connectError: (any Error)?
        do {
            try await connectTask.value
        } catch {
            connectError = error
        }
        #expect(connectError as? RealtimeError == .notConnected)
        #expect(transport.connectCount == 1)
        #expect(transport.connection(at: 0)?.closeCount == 1)
    }

    @Test func fakeManualFinishRecordsCommitCreateOrderAndLoopbackGeneratesReply() async throws {
        let session = FakeRealtimeTextSession(transport: LoopbackMockWebSocketTransport(silenceTriggerMs: 1_000))

        await #expect(throws: RealtimeError.notConnected) {
            try await session.finishUserTurn()
        }

        try await session.connect(instructions: "manual fake")
        try await session.finishUserTurn()
        #expect(session.finishUserTurnCount == 0)
        #expect(session.finishUserTurnFrameTypes.isEmpty)

        let collector = Task<[RealtimeOutput], Error> {
            var events: [RealtimeOutput] = []
            for try await event in session.output {
                events.append(event)
                if event == .responseDone { break }
            }
            return events
        }

        try await session.send(AudioChunk(samples: [Int16](repeating: 12_000, count: 1_600), sampleRate: 16_000))
        try await session.finishUserTurn()

        let events = try await collector.value
        #expect(session.finishUserTurnCount == 1)
        #expect(session.finishUserTurnFrameTypes == ["input_audio_buffer.commit", "response.create"])
        #expect(events.first.map { event in
            if case .userTranscript(_, true) = event { return true }
            return false
        } == true)
        #expect(!events.contains(.speechStarted))
        #expect(events.contains(.speechEnded))
        #expect(events.contains(where: { if case .userTranscript(_, true) = $0 { return true }; return false }))
        #expect(events.last == .responseDone)

        // Clear is discard semantics: buffered audio must not later become a Manual commit.
        try await session.send(AudioChunk(samples: [Int16](repeating: 12_000, count: 1_600), sampleRate: 16_000))
        await session.clearInputBuffer()
        try await session.finishUserTurn()
        #expect(session.finishUserTurnCount == 1)

        await session.close()
    }

    // MARK: - 4. Doubao emotion mapping resource

    @Test func doubaoBundledEmotionMappingLoadsAndContainsNoVoiceField() throws {
        let mapping = try TTSEmotionMapping.loadBundled(for: DoubaoTTSDriver.driverID)
        #expect(mapping.driverID == DoubaoTTSDriver.driverID)
        #expect(mapping.map[.neutral] != nil)
        #expect(mapping.map.count == EmotionTag.allCases.count)
        #expect(mapping.params(for: .happy).string("inlineTag") == "happy")
        #expect(mapping.params(for: .gentle).string("inlineTag") == "whispering")
        #expect(mapping.params(for: .sad).string("inlineTag") == "sad")
        #expect(mapping.params(for: .surprised).string("inlineTag") == "gasps")
        #expect(mapping.params(for: .shy).string("inlinePrefix") == "[trembling] [stammering]")
        #expect(mapping.params(for: .shy).string("pauseStyle") == "hesitantEllipses")
        #expect(mapping.params(for: .playful).string("inlineTag") == "excited")
        #expect(mapping.params(for: .concerned).string("inlineTag") == "tired")
        #expect(mapping.params(for: .neutral).string("instructions") == "情绪表达鲜明自然，语气有感染力")
        for (_, params) in mapping.map {
            #expect(params.parameters["voice"] == nil)
            #expect(params.parameters["voiceID"] == nil)
            #expect(params.parameters["voice_id"] == nil)
        }

        // The raw bundled JSON itself must not define any voice field: voice comes exclusively from the profile.
        let testFileURL = URL(fileURLWithPath: #filePath)
        let resourceURL = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/MMConversation/Resources/tts-emotion-doubao-tts.json")
        let rawJSON = String(decoding: try Data(contentsOf: resourceURL), as: UTF8.self)
        #expect(!rawJSON.contains("\"voice\""))
        #expect(!rawJSON.contains("voice_id"))
        #expect(!rawJSON.contains("voiceID"))
    }

    // MARK: - 5. Doubao endpoint composition & pure decoding

    @Test func doubaoEndpointCompositionAndRejection() throws {
        let url = try DoubaoTTSProtocol.makeWebSocketURL(
            serviceBase: "wss://voice.cn-beijing.volces.com",
            voiceID: "unit-voice-01"
        )
        #expect(url.absoluteString == "wss://voice.cn-beijing.volces.com/api/v3/text-to-speech/unit-voice-01/streaming-input")

        // Voice ID is exactly one RFC 3986 percent-encoded path segment: '/', '?', '%' never become URL structure.
        let encoded = try DoubaoTTSProtocol.makeWebSocketURL(
            serviceBase: "wss://example.com",
            voiceID: "voice id/1?x%"
        )
        #expect(encoded.absoluteString == "wss://example.com/api/v3/text-to-speech/voice%20id%2F1%3Fx%25/streaming-input")
        #expect(DoubaoTTSProtocol.percentEncodePathSegment("aAzZ09-._~") == "aAzZ09-._~")
        #expect(DoubaoTTSProtocol.percentEncodePathSegment("/?#%") == "%2F%3F%23%25")

        for bad in [
            "ws://example.com",
            "https://example.com",
            "wss://example.com/api/v3",
            "wss://example.com?x=1",
            "wss://example.com#frag",
            "wss://user@example.com",
            "",
            "   ",
        ] {
            #expect(throws: TTSError.self) {
                _ = try DoubaoTTSProtocol.makeWebSocketURL(serviceBase: bad, voiceID: "v")
            }
        }
        #expect(throws: TTSError.self) {
            _ = try DoubaoTTSProtocol.makeWebSocketURL(serviceBase: "wss://example.com", voiceID: "  ")
        }
    }

    @Test func doubaoMakeProviderRejectsMissingEndpointModelVoiceAndSecret() throws {
        let transport = ScriptedWebSocketTransport(scripts: [])

        // Missing endpoint.
        #expect(throws: TTSError.self) {
            _ = try makeDoubaoProvider(transport: transport, endpoint: nil)
        }
        // Missing voice.
        #expect(throws: TTSError.self) {
            _ = try makeDoubaoProvider(transport: transport, voiceID: nil)
        }
        // Missing model.
        #expect(throws: TTSError.self) {
            _ = try makeDoubaoProvider(transport: transport, modelName: nil)
        }
        // Missing / blank primary secret.
        let profile = ProviderProfile(
            role: .emotionalTTS,
            name: "Unit TTS",
            driverID: DoubaoTTSDriver.driverID,
            customEndpoint: "wss://tts-unit-test.example.com",
            modelName: "unit-test-model-id",
            voiceID: "unit-voice-01"
        )
        #expect(throws: TTSError.self) {
            _ = try DoubaoTTSDriver().makeProvider(profile: profile, credentials: nil, context: DriverBuildContext())
        }
        #expect(throws: TTSError.self) {
            _ = try DoubaoTTSDriver().makeProvider(
                profile: profile,
                credentials: ProviderCredentials(primarySecret: "  "),
                context: DriverBuildContext()
            )
        }
        // None of the rejected configurations may have touched the network.
        #expect(transport.connectCount == 0)
    }

    @Test func doubaoPureDecodeAlignmentAudioAndErrors() throws {
        // Audio frame: valid base64 decodes; invalid base64 is malformed.
        let audioMessage = DoubaoTTSProtocol.decodeInboundFrame(#"{"event":"audio","audio":"AQI="}"#)
        #expect(audioMessage == .audio(Data([1, 2])))
        let badAudio = DoubaoTTSProtocol.decodeInboundFrame(#"{"event":"audio","audio":"!!!"}"#)
        if case .malformed = badAudio {} else {
            Issue.record("Expected malformed for invalid audio payload")
        }

        // Alignment words carry timestamps and char offsets within the segment text.
        let alignmentFrame = #"{"event":"alignment","text":"你好呀","words":[{"word":"你","startTime":0.0},{"word":"好","startTime":0.15},{"word":"呀","start_time":0.3}]}"#
        guard case .alignment(let alignment) = DoubaoTTSProtocol.decodeInboundFrame(alignmentFrame) else {
            Issue.record("Expected alignment message")
            return
        }
        #expect(alignment.segmentText == "你好呀")
        #expect(alignment.marks.count == 3)
        #expect(alignment.marks[0].text == "你")
        #expect(alignment.marks[0].charOffset == 0)
        #expect(alignment.marks[1].charOffset == 1)
        #expect(alignment.marks[2].charOffset == 2)
        #expect(alignment.marks[2].offsetSeconds == 0.3)

        // Inline tag prefix is stripped before computing char offsets when instructed.
        let taggedFrame = #"{"event":"alignment","text":"[happy] 你好","words":[{"word":"你","startTime":0.1}]}"#
        guard case .alignment(let strippedAlignment) = DoubaoTTSProtocol.decodeInboundFrame(taggedFrame, stripInlineTagPrefix: "happy"),
              case .alignment(let unstrippedAlignment) = DoubaoTTSProtocol.decodeInboundFrame(taggedFrame)
        else {
            Issue.record("Expected alignment messages")
            return
        }
        #expect(strippedAlignment.segmentText == "你好")
        #expect(unstrippedAlignment.segmentText == "[happy] 你好")
        #expect(strippedAlignment.marks.first?.charOffset == 0)
        #expect(unstrippedAlignment.marks.first?.charOffset == 8)

        // Multi-tag control prefixes are stripped as one control preamble, not as spoken text.
        let multiTaggedFrame = #"{"event":"alignment","text":"[trembling] [stammering] 你好","words":[{"word":"你","startTime":0.1}]}"#
        guard case .alignment(let multiStripped) = DoubaoTTSProtocol.decodeInboundFrame(
            multiTaggedFrame,
            stripInlinePrefix: "[trembling] [stammering]"
        ) else {
            Issue.record("Expected multi-tag alignment message")
            return
        }
        #expect(multiStripped.segmentText == "你好")
        #expect(multiStripped.marks.first?.charOffset == 0)

        // Unknown events are ignored; non-JSON is malformed.
        #expect(DoubaoTTSProtocol.decodeInboundFrame(#"{"event":"usage"}"#) == .ignored(type: "usage"))
        if case .malformed = DoubaoTTSProtocol.decodeInboundFrame("not json") {} else {
            Issue.record("Expected malformed for non-JSON frame")
        }

        // Error frames are decoded with secrets redacted.
        let secret = "sk-" + "doubaoUnitRedaction"
        let errorFrame = "{\"event\":\"error\",\"error\":{\"code\":\"UP\(secret)\",\"message\":\"failed with \(secret)\",\"param\":\"text\",\"request_id\":\"req-1\"}}"
        guard case .serverError(let code, let message, let param, let requestID) = DoubaoTTSProtocol.decodeInboundFrame(errorFrame, secrets: [secret]) else {
            Issue.record("Expected serverError message")
            return
        }
        #expect(code?.contains(secret) == false)
        #expect(!message.contains(secret))
        #expect(message.contains("[REDACTED]"))
        #expect(param == "text")
        #expect(requestID == "req-1")
    }

    @Test func doubaoInlinePrefixParsingIsStrictAndTakesPriorityOverLegacyInlineTag() {
        let control = DoubaoTTSProtocol.voiceControl(from: EmotionParameterSet([
            "inlineTag": .string("happy"),
            "inlinePrefix": .string("[trembling] [stammering]"),
        ]))
        #expect(control.inlinePrefix == "[trembling] [stammering]")
        #expect(control.inlineTag == "happy")
        #expect(control.resolvedInlinePrefix == "[trembling] [stammering]")
        #expect(
            DoubaoTTSProtocol.textByApplyingInlinePrefix(
                "你好",
                inlinePrefix: control.inlinePrefix
            ) == "[trembling] [stammering] 你好"
        )

        // The legacy single-tag parameter remains supported when no valid inlinePrefix is configured.
        let legacyControl = DoubaoTTSProtocol.voiceControl(from: EmotionParameterSet([
            "inlineTag": .string("happy"),
        ]))
        #expect(legacyControl.inlineTag == "happy")
        #expect(legacyControl.inlinePrefix == nil)
        #expect(DoubaoTTSProtocol.textByApplyingInlineTag("你好", inlineTag: "happy") == "[happy] 你好")

        // Any malformed bracket sequence, non-tag text, empty tag, or unknown tag invalidates
        // the complete prefix. Validation is all-or-nothing rather than partially emitting tags.
        for invalidPrefix in [
            "[trembling] [not-in-closed-set]",
            "[trembling] trailing [stammering]",
            "[trembling] [stammering",
            "trembling",
            "[]",
            "[happy]x[sad]",
        ] {
            let invalidControl = DoubaoTTSProtocol.voiceControl(from: EmotionParameterSet([
                "inlinePrefix": .string(invalidPrefix),
            ]))
            #expect(invalidControl.inlinePrefix == nil)
            #expect(invalidControl.resolvedInlinePrefix == nil)
            #expect(DoubaoTTSProtocol.textByApplyingInlinePrefix("你好", inlinePrefix: invalidPrefix) == "你好")
        }

        // Only the implemented hesitantEllipses pause style is retained; unknown pause styles
        // are ignored rather than causing a synthesis failure.
        let hesitantPauseControl = DoubaoTTSProtocol.voiceControl(from: EmotionParameterSet([
            "pauseStyle": .string("hesitantEllipses"),
        ]))
        #expect(hesitantPauseControl.pauseStyle == "hesitantEllipses")
        let unknownPauseControl = DoubaoTTSProtocol.voiceControl(from: EmotionParameterSet([
            "pauseStyle": .string("unknownPauseStyle"),
        ]))
        #expect(unknownPauseControl.pauseStyle == nil)
    }

    @Test func doubaoHesitantEllipsesTransformIsExactLengthPreservingAndKeepsFinalPunctuation() {
        let sample = "今天累坏了吧？先歇会儿，我陪着你。"
        let transformed = DoubaoTTSProtocol.textByApplyingHesitantEllipses(sample)
        #expect(transformed == "今天累坏了吧…先歇会儿…我陪着你。")
        #expect(transformed.count == sample.count)
        #expect(transformed.last == "。")

        // All supported full-width/half-width pause punctuation is covered; a target
        // punctuation character that is itself the final non-whitespace character stays intact.
        let punctuationSample = "喂，你好,是吗？真的?天啊！wow!"
        let punctuationTransformed = DoubaoTTSProtocol.textByApplyingHesitantEllipses(punctuationSample)
        #expect(punctuationTransformed == "喂…你好…是吗…真的…天啊…wow!")
        #expect(punctuationTransformed.count == punctuationSample.count)
        #expect(DoubaoTTSProtocol.textByApplyingHesitantEllipses("真的吗？") == "真的吗？")
        #expect(DoubaoTTSProtocol.textByApplyingHesitantEllipses("really?  ") == "really?  ")
        #expect(DoubaoTTSProtocol.textByApplyingHesitantEllipses("真的吗？！") == "真的吗？！")
        #expect(DoubaoTTSProtocol.textByApplyingHesitantEllipses("喂，真的吗？！") == "喂…真的吗？！")
        #expect(DoubaoTTSProtocol.textByApplyingHesitantEllipses("喂，真的吗？哼") == "喂…真的吗…哼")
    }

    @Test func doubaoReplayFixtureAggregationFromSyntheticRecords() throws {
        let pcmBytes = Data([1, 0, 2, 0])
        let records = [
            FixtureFrameRecord(seq: 1, direction: .inbound, kind: .text, timestampMs: 0, text: #"{"event":"ready","session_id":"s1"}"#),
            FixtureFrameRecord(seq: 2, direction: .inbound, kind: .text, timestampMs: 1, text: "{\"event\":\"audio\",\"audio\":\"\(pcmBytes.base64EncodedString())\"}"),
            FixtureFrameRecord(seq: 3, direction: .inbound, kind: .text, timestampMs: 2, text: #"{"event":"alignment","text":"你","words":[{"word":"你","startTime":0.0}]}"#),
            FixtureFrameRecord(seq: 4, direction: .inbound, kind: .binary, timestampMs: 3, base64: "AAAA"),
            FixtureFrameRecord(seq: 5, direction: .inbound, kind: .text, timestampMs: 4, text: #"{"event":"unknown_thing"}"#),
            FixtureFrameRecord(seq: 6, direction: .inbound, kind: .text, timestampMs: 5, text: #"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_CLOSED"}"#),
            FixtureFrameRecord(seq: 7, direction: .outbound, kind: .text, timestampMs: 6, text: #"{"event":"text","content":"x"}"#),
        ]

        let replay = DoubaoTTSProtocol.replayFixture(records)
        #expect(replay.audioFrameCount == 1)
        #expect(replay.audioByteCount == 4)
        #expect(replay.timeMarks.count == 1)
        #expect(replay.finalReasons == [DoubaoTTSProtocol.closedFinalReason])
        // Binary frames and unknown events are ignored; outbound frames are not replayed at all.
        #expect(replay.ignoredTypes.contains("binary"))
        #expect(replay.ignoredTypes.contains("unknown_thing"))
        #expect(replay.serverErrorCount == 0)
        #expect(replay.malformedCount == 0)
    }

    // MARK: - 6. Doubao live provider over mock transport (offline)

    /// Builds one JSON alignment frame without hand-escaping Chinese text or embedded newlines.
    private func doubaoAlignmentMessage(text: String, words: [String], startTime: Double = 0.0, step: Double = 0.05) throws -> WebSocketMessage {
        let wordObjects: [[String: Any]] = words.enumerated().map { index, word in
            var object: [String: Any] = ["word": word]
            object["startTime"] = startTime + Double(index) * step
            return object
        }
        let object: [String: Any] = [
            "event": "alignment",
            "text": text,
            "words": wordObjects,
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return .text(String(decoding: data, as: UTF8.self))
    }

    /// One double-flush-terminated synthesis batch: alignment -> two odd-sized audio frames ->
    /// two flushed finals (one for the text flush and one for the empty alignment-barrier flush).
    /// `sentence` must match the synthesized spoken sentence (after any tested pause-style
    /// transform) because the provider checks alignment-text coverage before finishing the batch.
    /// Audio bytes are the little-endian encoding of samples [1, 2, 3, 4] split at byte offset 5,
    /// which exercises cross-frame odd-byte alignment in PCMByteAligner.
    private func doubaoFlushBatchScript(inlineTag: String?, sentence: String = "你好呀") -> [WebSocketMessage] {
        let allBytes: [UInt8] = [1, 0, 2, 0, 3, 0, 4, 0]
        let frame1 = Data(allBytes[0..<5]).base64EncodedString()
        let frame2 = Data(allBytes[5..<8]).base64EncodedString()
        let alignmentText = inlineTag.map { "[\($0)] \(sentence)" } ?? sentence
        let firstWord = sentence.first.map { String($0) } ?? "你"
        let secondWord = sentence.dropFirst().first.map { String($0) } ?? "好"
        return [
            .text("{\"event\":\"alignment\",\"text\":\"\(alignmentText)\",\"words\":[{\"word\":\"\(firstWord)\",\"startTime\":0.0},{\"word\":\"\(secondWord)\",\"startTime\":5.0}]}"),
            .text("{\"event\":\"audio\",\"audio\":\"\(frame1)\"}"),
            .text("{\"event\":\"audio\",\"audio\":\"\(frame2)\"}"),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
        ]
    }

    /// Full fresh-connection script: ready -> one double-flush-terminated batch.
    private func doubaoHappyPathScript(inlineTag: String?, sentence: String = "你好呀") -> [WebSocketMessage] {
        var script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-unit"}"#),
        ]
        script.append(contentsOf: doubaoFlushBatchScript(inlineTag: inlineTag, sentence: sentence))
        return script
    }

    @Test func doubaoSynthesisPipelineReusesSessionWithFlushBatchesAndPreservesAlignment() async throws {
        var longLivedScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-unit"}"#),
        ]
        longLivedScript.append(contentsOf: doubaoFlushBatchScript(inlineTag: "happy"))
        longLivedScript.append(contentsOf: doubaoFlushBatchScript(inlineTag: "sad"))
        longLivedScript.append(contentsOf: doubaoFlushBatchScript(inlineTag: nil))
        let transport = ScriptedWebSocketTransport(scripts: [longLivedScript])
        let provider = try makeDoubaoProvider(transport: transport)
        #expect(provider.outputFormat == .pcm24kMono)

        // -- happy (inline tag emotion): first batch on the long-lived session --
        let chunks = try await collectChunks(provider.synthesize("你好呀", emotion: .happy))

        // Two audio chunks recovered exactly across the odd-byte frame boundary,
        // plus one trailing metadata-only chunk carrying the late time mark.
        #expect(chunks.count == 3)
        #expect(chunks[0].samples == [1, 2])
        #expect(chunks[1].samples == [3, 4])
        #expect(chunks[2].samples.isEmpty)
        #expect(chunks.allSatisfy { $0.sampleRate == DoubaoTTSProtocol.pcmSampleRate })

        // Early mark attaches to the first audio chunk; late mark survives as trailing metadata.
        #expect(chunks[0].marks.count == 1)
        #expect(chunks[0].marks.first?.text == "你")
        #expect(chunks[0].marks.first?.charOffset == 0)
        #expect(chunks[1].marks.isEmpty)
        #expect(chunks[2].marks.count == 1)
        #expect(chunks[2].marks.first?.text == "好")
        #expect(chunks[2].marks.first?.charOffset == 1)
        #expect(chunks[2].marks.first?.offsetSeconds == 5.0)

        // Connection plumbed to the exact voice-path URL with the API key header.
        #expect(transport.connectCount == 1)
        let connectRecord = try #require(transport.connectRecords.first)
        #expect(connectRecord.url.absoluteString == "wss://tts-unit-test.example.com/api/v3/text-to-speech/unit-voice-01/streaming-input")
        #expect(connectRecord.headers["X-Api-Key"] == Self.ttsTestSecret)

        // The pair of FLUSHED finals finishes only this batch: no close frame and no socket close.
        let connection = try #require(transport.connection(at: 0))
        #expect(connection.closeCount == 0)
        var sent = connection.sentMessages
        #expect(sent.count == 4)
        let initFrame = try parseJSONFrame(sent[0])
        #expect(initFrame["event"] as? String == "init")
        #expect(initFrame["model_id"] as? String == "unit-test-model-id")
        #expect(initFrame["enable_subtitle"] as? Bool == true)
        let outputFormat = try #require(initFrame["output_format"] as? [String: Any])
        #expect(outputFormat["format"] as? String == "pcm")
        #expect(outputFormat["sample_rate"] as? Int == 24_000)
        // Happy's speed/pitch are init-level per-emotion controls and are intentionally
        // not applied to a long-lived session. Only neutral's session-level instructions
        // are fixed in the init frame.
        let voiceSettings = try #require(initFrame["voice_settings"] as? [String: Any])
        #expect(voiceSettings["instructions"] as? [String] == ["情绪表达鲜明自然，语气有感染力"])
        #expect(voiceSettings["speed"] == nil)
        #expect(voiceSettings["volume"] == nil)
        #expect(voiceSettings["pitch"] == nil)

        let happyTextFrame = try parseJSONFrame(sent[1])
        #expect(happyTextFrame["event"] as? String == "text")
        #expect(happyTextFrame["content"] as? String == "[happy] 你好呀")
        #expect(sent[2] == .text(#"{"event":"flush"}"#))
        #expect(sent[3] == .text(#"{"event":"flush"}"#))

        // -- sad: different inline tag, same connection/session --
        let sadChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .sad))
        #expect(sadChunks.count == 3)
        #expect(transport.connectCount == 1)
        #expect(connection.closeCount == 0)
        sent = connection.sentMessages
        #expect(sent.count == 7)
        let sadTextFrame = try parseJSONFrame(sent[4])
        #expect(sadTextFrame["content"] as? String == "[sad] 你好呀")
        #expect(sent[5] == .text(#"{"event":"flush"}"#))
        #expect(sent[6] == .text(#"{"event":"flush"}"#))

        // -- neutral: no inline tag prefix, still the same connection/session --
        let neutralChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(neutralChunks.count == 3)
        #expect(transport.connectCount == 1)
        #expect(connection.closeCount == 0)
        sent = connection.sentMessages
        #expect(sent.count == 10)
        let neutralTextFrame = try parseJSONFrame(sent[7])
        #expect(neutralTextFrame["content"] as? String == "你好呀")
        #expect(sent[8] == .text(#"{"event":"flush"}"#))
        #expect(sent[9] == .text(#"{"event":"flush"}"#))

        // Exact long-session outbound lifecycle: one init, then text+flush+flush per batch, never close.
        var events: [String] = []
        for message in sent {
            let frame = try parseJSONFrame(message)
            events.append(frame["event"] as? String ?? "")
        }
        #expect(events == ["init", "text", "flush", "flush", "text", "flush", "flush", "text", "flush", "flush"])
        #expect(!events.contains("close"))

        // Voice identity never appears in any frame; it lives exclusively in the URL path.
        let sentTexts = sent.compactMap { message -> String? in
            if case .text(let text) = message { return text }
            return nil
        }.joined()
        #expect(!sentTexts.contains("unit-voice-01"))
    }

    @Test func doubaoShyInlinePrefixAndHesitantEllipsesAreSentAndAlignmentOffsetsStayAligned() async throws {
        let originalSentence = "今天累坏了吧？先歇会儿，我陪着你。"
        let spokenSentence = "今天累坏了吧…先歇会儿…我陪着你。"
        let controlPrefix = "[trembling] [stammering]"
        let expectedWireText = "\(controlPrefix) \(spokenSentence)"
        let alignmentMessage = try doubaoAlignmentMessage(
            text: expectedWireText,
            words: spokenSentence.map { String($0) }
        )
        let pcmBytes = Data([1, 0, 2, 0])
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-shy"}"#),
            alignmentMessage,
            .text("{\"event\":\"audio\",\"audio\":\"\(pcmBytes.base64EncodedString())\"}"),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script])
        let provider = try makeDoubaoProvider(transport: transport)

        let chunks = try await collectChunks(provider.synthesize(originalSentence, emotion: .shy))

        // The exact user-calibrated shy wire input is prefix + one space + transformed spoken text.
        let connection = try #require(transport.connection(at: 0))
        let sent = connection.sentMessages
        #expect(sent.count == 4)
        let textFrame = try parseJSONFrame(sent[1])
        #expect(textFrame["event"] as? String == "text")
        #expect(textFrame["content"] as? String == "[trembling] [stammering] 今天累坏了吧…先歇会儿…我陪着你。")

        // Coverage completes against the ellipsized spoken sentence. Because the transform is
        // length-preserving, every remapped mark offset is also the same offset in the original sentence.
        let marks = chunks.flatMap { $0.marks }
        #expect(marks.count == spokenSentence.count)
        #expect(marks.map { $0.text }.joined() == spokenSentence)
        #expect(marks.compactMap { $0.charOffset } == Array(0..<spokenSentence.count))
        #expect(marks.first?.charOffset == 0)
        #expect(marks.last?.charOffset == 16)
    }

    @Test func doubaoInvalidInlinePrefixIsNotSentToNetwork() async throws {
        let originalSentence = "今天累坏了吧？先歇会儿，我陪着你。"
        let spokenSentence = "今天累坏了吧…先歇会儿…我陪着你。"
        let invalidMapping = TTSEmotionMapping(
            driverID: DoubaoTTSDriver.driverID,
            map: [
                .neutral: EmotionParameterSet([:]),
                .shy: EmotionParameterSet([
                    "inlinePrefix": .string("[trembling] [unknown-tag]"),
                    "pauseStyle": .string("hesitantEllipses"),
                ]),
            ]
        )
        let transport = ScriptedWebSocketTransport(scripts: [
            doubaoHappyPathScript(inlineTag: nil, sentence: spokenSentence),
        ])
        let provider = try makeDoubaoProvider(
            transport: transport,
            alignmentGrace: .seconds(1),
            emotionMapping: invalidMapping
        )

        _ = try await collectChunks(provider.synthesize(originalSentence, emotion: .shy))

        let connection = try #require(transport.connection(at: 0))
        let textFrame = try parseJSONFrame(connection.sentMessages[1])
        #expect(textFrame["content"] as? String == spokenSentence)
        #expect((textFrame["content"] as? String)?.contains("unknown-tag") == false)
        #expect((textFrame["content"] as? String)?.contains("[trembling]") == false)
    }

    @Test func doubaoInitWithoutReadyTimesOutAndNextJobCanReconnect() async throws {
        let transport = ScriptedWebSocketTransport(
            scripts: [
                [],
                doubaoHappyPathScript(inlineTag: nil),
            ],
            behavior: .suspend
        )
        let provider = try makeDoubaoProvider(
            transport: transport,
            alignmentGrace: .seconds(1),
            responseTimeout: .milliseconds(50)
        )

        var firstError: (any Error)?
        do {
            _ = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        } catch {
            firstError = error
        }
        #expect(firstError as? TTSError == .synthesisFailed("doubao-tts response timeout before batch completion"))
        #expect(transport.connection(at: 0)?.closeCount == 1)
        #expect(transport.connectCount == 1)

        let recoveredChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(!recoveredChunks.isEmpty)
        #expect(transport.connectCount == 2)
    }

    @Test func doubaoTextFlushWithoutAnyFinalTimesOutAndNextJobCanReconnect() async throws {
        let stalledScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-stalled"}"#),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [
                stalledScript,
                doubaoHappyPathScript(inlineTag: nil),
            ],
            behavior: .suspend
        )
        let provider = try makeDoubaoProvider(
            transport: transport,
            alignmentGrace: .seconds(1),
            responseTimeout: .milliseconds(50)
        )

        var firstError: (any Error)?
        do {
            _ = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        } catch {
            firstError = error
        }
        #expect(firstError as? TTSError == .synthesisFailed("doubao-tts response timeout before batch completion"))
        #expect(transport.connection(at: 0)?.closeCount == 1)
        #expect(transport.connectCount == 1)

        let recoveredChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(!recoveredChunks.isEmpty)
        #expect(transport.connectCount == 2)
    }

    @Test func doubaoReusedConnectionTransportFailureBeforeAudioRetriesOnceInSameStream() async throws {
        let transport = ScriptedWebSocketTransport(
            scripts: [
                doubaoHappyPathScript(inlineTag: nil),
                doubaoHappyPathScript(inlineTag: nil),
            ],
            sendFailuresByConnectionIndex: [
                0: [4: .transportFailure("simulated half-dead reused socket")],
            ]
        )
        let provider = try makeDoubaoProvider(transport: transport)

        // Establish the long-lived ready session. It sends exactly init+text+flush+flush.
        let warmupChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(warmupChunks.count == 3)
        #expect(transport.connectCount == 1)

        // The next job reuses that ready session. Its first text send fails before any audio
        // can be yielded, so the same stream must reconnect, re-init, and resend the full batch once.
        let chunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(chunks.count == 3)
        #expect(chunks[0].samples == [1, 2])
        #expect(chunks[1].samples == [3, 4])
        #expect(transport.connectCount == 2)

        let firstConnection = try #require(transport.connection(at: 0))
        #expect(firstConnection.closeCount == 1)
        // The injected failed text send is not a successful outbound frame; only the warmup batch was sent.
        #expect(firstConnection.sentMessages.count == 4)

        let retryConnection = try #require(transport.connection(at: 1))
        #expect(retryConnection.closeCount == 0)
        #expect(retryConnection.sentMessages.count == 4)
        var events: [String] = []
        for message in retryConnection.sentMessages {
            let frame = try parseJSONFrame(message)
            events.append(frame["event"] as? String ?? "")
        }
        #expect(events == ["init", "text", "flush", "flush"])
        let retriedText = try parseJSONFrame(retryConnection.sentMessages[1])
        #expect(retriedText["content"] as? String == "你好呀")
    }

    @Test func doubaoReusedConnectionResponseTimeoutBeforeAudioRetriesOnceInSameStream() async throws {
        let transport = ScriptedWebSocketTransport(
            scripts: [
                doubaoHappyPathScript(inlineTag: nil),
                doubaoHappyPathScript(inlineTag: nil),
            ],
            behavior: .suspend
        )
        let provider = try makeDoubaoProvider(
            transport: transport,
            alignmentGrace: .seconds(1),
            responseTimeout: .milliseconds(50)
        )

        let warmupChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(warmupChunks.count == 3)
        #expect(transport.connectCount == 1)

        // Reusing the ready session produces no inbound frames. The response watchdog closes
        // that half-dead socket; because no audio was yielded, the same stream retries once.
        let chunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(chunks.count == 3)
        #expect(chunks[0].samples == [1, 2])
        #expect(chunks[1].samples == [3, 4])
        #expect(transport.connectCount == 2)

        let firstConnection = try #require(transport.connection(at: 0))
        #expect(firstConnection.closeCount == 1)
        #expect(firstConnection.sentMessages.count == 7)
        let retryConnection = try #require(transport.connection(at: 1))
        #expect(retryConnection.closeCount == 0)
        #expect(retryConnection.sentMessages.count == 4)
    }

    @Test func doubaoSecondAttemptTransportFailureStopsAfterExactlyOneRetry() async throws {
        let readyOnlyScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-retry-fails"}"#),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [
                doubaoHappyPathScript(inlineTag: nil),
                readyOnlyScript,
            ],
            sendFailuresByConnectionIndex: [
                0: [4: .transportFailure("first reused socket is half-dead")],
                1: [1: .transportFailure("second attempt still broken")],
            ]
        )
        let provider = try makeDoubaoProvider(transport: transport)

        let warmupChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(warmupChunks.count == 3)

        var caught: TTSError?
        do {
            _ = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        } catch let error as TTSError {
            caught = error
        }
        #expect(caught == .synthesisFailed("doubao-tts transport failure: second attempt still broken"))
        #expect(transport.connectCount == 2)
        #expect(transport.connection(at: 0)?.closeCount == 1)
        #expect(transport.connection(at: 1)?.closeCount == 1)
        #expect(transport.connection(at: 1)?.sentMessages.count == 1)
    }

    @Test func doubaoCancelAllDuringRetryResetDoesNotReconnect() async throws {
        let transport = ScriptedWebSocketTransport(
            scripts: [
                doubaoHappyPathScript(inlineTag: nil),
                doubaoHappyPathScript(inlineTag: nil),
            ],
            sendFailuresByConnectionIndex: [
                0: [4: .transportFailure("reused socket failed before cancellation")],
            ]
        )
        let provider = try makeDoubaoProvider(transport: transport)

        let warmupChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(warmupChunks.count == 3)
        let firstConnection = try #require(transport.connection(at: 0))
        firstConnection.holdCloses()
        defer { firstConnection.releaseCloses() }

        let completion = CompletionBox()
        let collector = Task {
            defer { completion.markCompleted() }
            do {
                for try await _ in provider.synthesize("你好呀", emotion: .neutral) {}
            } catch {
                Issue.record("cancelAll should finish the stream without an error: \(error)")
            }
        }

        // The retryable send failure has been detected and the retry is now suspended while
        // disposing its failed socket. Cancel before that close returns.
        var waitRounds = 0
        while firstConnection.closeCount == 0, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitRounds += 1
        }
        guard firstConnection.closeCount == 1 else {
            Issue.record("Timed out waiting for retry reset to close the failed socket")
            collector.cancel()
            _ = await collector.value
            return
        }

        await provider.cancelAll()
        firstConnection.releaseCloses()
        _ = await collector.value
        try await Task.sleep(nanoseconds: 30_000_000)

        #expect(completion.isCompleted)
        #expect(transport.connectCount == 1)
        #expect(firstConnection.closeCount == 1)
    }

    @Test func doubaoTransportFailureAfterEmittedAudioDoesNotRetry() async throws {
        let pcmBytes = Data([1, 0, 2, 0])
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-audio-then-failure"}"#),
            .text("{\"event\":\"audio\",\"audio\":\"\(pcmBytes.base64EncodedString())\"}"),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [script],
            receiveFailuresByConnectionIndex: [
                0: [2: .transportFailure("socket failed after audio")],
            ]
        )
        let provider = try makeDoubaoProvider(transport: transport)

        var chunks: [AudioChunk] = []
        var caught: TTSError?
        do {
            for try await chunk in provider.synthesize("你好呀", emotion: .neutral) {
                chunks.append(chunk)
            }
        } catch let error as TTSError {
            caught = error
        }

        #expect(chunks.count == 1)
        #expect(chunks.first?.samples == [1, 2])
        #expect(caught == .synthesisFailed("doubao-tts transport failure: socket failed after audio"))
        #expect(transport.connectCount == 1)
        #expect(transport.connection(at: 0)?.closeCount == 1)
    }

    @Test func doubaoConnectionClosedBeforeAudioRetriesOnceInSameStream() async throws {
        let closedBeforeAudioScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-closed-before-audio"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [
            closedBeforeAudioScript,
            doubaoHappyPathScript(inlineTag: nil),
        ])
        let provider = try makeDoubaoProvider(transport: transport)

        let chunks = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        #expect(chunks.count == 3)
        #expect(transport.connectCount == 2)
        #expect(transport.connection(at: 0)?.closeCount == 1)
        #expect(transport.connection(at: 1)?.closeCount == 0)
    }

    @Test func doubaoHTTPRejectedHandshakeDoesNotRetry() async throws {
        for statusCode in [401, 403, 429] {
            let transport = RejectingWebSocketTransport(error: .httpRejected(statusCode: statusCode, message: "rejected"))
            let provider = try makeDoubaoProvider(transport: transport)

            var caught: TTSError?
            do {
                _ = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
            } catch let error as TTSError {
                caught = error
            }

            #expect(caught != nil)
            #expect(transport.connectCount == 1)
        }
    }

    @Test func doubaoMalformedServerFrameDoesNotRetry() async throws {
        let malformedScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-malformed"}"#),
            .text("not json"),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [
            malformedScript,
            doubaoHappyPathScript(inlineTag: nil),
        ])
        let provider = try makeDoubaoProvider(transport: transport)

        var caught: TTSError?
        do {
            _ = try await collectChunks(provider.synthesize("你好呀", emotion: .neutral))
        } catch let error as TTSError {
            caught = error
        }

        guard case .synthesisFailed(let message) = caught else {
            Issue.record("Expected malformed-frame synthesisFailed, got \(String(describing: caught))")
            return
        }
        #expect(message.contains("malformed server frame"))
        #expect(transport.connectCount == 1)
        #expect(transport.connection(at: 0)?.closeCount == 1)
    }

    @Test func doubaoCancelledWorkerCleanupCannotDisarmNextJobResponseWatchdog() async throws {
        let stalledScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-stalled-owner"}"#),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [stalledScript, stalledScript],
            behavior: .suspend,
            resumeWaitingOnClose: false
        )
        let provider = try makeDoubaoProvider(
            transport: transport,
            alignmentGrace: .seconds(1),
            responseTimeout: .milliseconds(150)
        )

        let firstStream = provider.synthesize("第一句", emotion: .neutral)
        let firstCollector = Task {
            for try await _ in firstStream {}
        }

        var waitRounds = 0
        while transport.connection(at: 0)?.sentMessages.count != 4, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitRounds += 1
        }
        let firstConnection = try #require(transport.connection(at: 0))
        guard firstConnection.sentMessages.count == 4 else {
            Issue.record("Timed out waiting for first batch activation")
            return
        }

        let secondCompletion = CompletionBox()
        let secondError = ErrorBox()
        let secondCollector = Task {
            defer { secondCompletion.markCompleted() }
            do {
                for try await _ in provider.synthesize("第二句", emotion: .neutral) {}
            } catch {
                secondError.set(error)
            }
        }

        firstCollector.cancel()
        _ = try? await firstCollector.value

        // The first socket's close returns before its pending receive error is delivered,
        // matching URLSession timing. The replacement job therefore arms its response
        // watchdog before the obsolete worker can run its catch/defer cleanup.
        waitRounds = 0
        while transport.connection(at: 1)?.sentMessages.count != 4, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitRounds += 1
        }
        let secondConnection = try #require(transport.connection(at: 1))
        guard secondConnection.sentMessages.count == 4 else {
            Issue.record("Timed out waiting for replacement batch activation")
            secondConnection.finishClose(code: 1001, reason: "test escape hatch")
            return
        }

        firstConnection.finishClose(code: 1000, reason: "stream cancelled")
        try await Task.sleep(nanoseconds: 50_000_000)

        // In this deferred-close mock the watchdog proves itself by closing the socket;
        // the test then delivers the asynchronous receive error that URLSession would deliver.
        waitRounds = 0
        while secondConnection.closeCount == 0, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitRounds += 1
        }
        let watchdogClosedConnection = secondConnection.closeCount == 1
        secondConnection.finishClose(
            code: watchdogClosedConnection ? 1000 : 1001,
            reason: watchdogClosedConnection ? "response timeout" : "test timeout escape hatch"
        )
        _ = await secondCollector.value

        #expect(watchdogClosedConnection)
        #expect(secondCompletion.isCompleted)
        #expect(secondError.error as? TTSError == .synthesisFailed("doubao-tts response timeout before batch completion"))
        #expect(firstConnection.closeCount == 1)
        #expect(secondConnection.closeCount == 1)
    }

    @Test func doubaoLateSplitAlignmentArrivesAfterAudioAsTrailingMetadataAndCompletesStream() async throws {
        // The socket script deliberately stops after both FLUSHED finals. Alignment is pushed
        // later in two segments, mirroring the real service ordering observed on the wire.
        let pcmBytes = Data([1, 0, 2, 0])
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-late-alignment"}"#),
            .text("{\"event\":\"audio\",\"audio\":\"\(pcmBytes.base64EncodedString())\"}"),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [script], behavior: .suspend)
        let provider = try makeDoubaoProvider(transport: transport, alignmentGrace: .seconds(1))

        let sentence = "今天累坏了吧？先歇会儿，我陪着你。"
        let box = ChunkBox()
        let completion = CompletionBox()
        let collector = Task {
            defer { completion.markCompleted() }
            for try await chunk in provider.synthesize(sentence, emotion: .happy) {
                box.append(chunk)
            }
        }

        // Audio is yielded before any alignment arrives (TTS-3), and neither FLUSHED final
        // finishes the stream while alignment coverage is still missing.
        var waitRounds = 0
        while box.count == 0, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitRounds += 1
        }
        #expect(box.count == 1)
        #expect(box.chunks.first?.samples == [1, 2])
        #expect(box.chunks.first?.marks.isEmpty == true)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(!completion.isCompleted)

        let firstSegmentText = "今天累坏了吧？"
        let secondSegmentText = "先歇会儿，我陪着你。"
        let connection = try #require(transport.connection(at: 0))
        connection.push(try doubaoAlignmentMessage(
            text: "[happy] \(firstSegmentText)\n",
            words: firstSegmentText.map { String($0) }
        ))

        // The first segment is incomplete, so even after two finals the stream remains open.
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(!completion.isCompleted)

        connection.push(try doubaoAlignmentMessage(
            text: secondSegmentText,
            words: secondSegmentText.map { String($0) },
            startTime: 0.35
        ))

        try await collector.value
        #expect(completion.isCompleted)

        let chunks = box.chunks
        #expect(chunks.count == 2)
        #expect(chunks[0].samples == [1, 2])
        #expect(chunks[1].samples.isEmpty)
        let trailingMarks = chunks[1].marks
        #expect(trailingMarks.count == 17)
        #expect(trailingMarks.map { $0.text }.joined() == sentence)
        #expect(trailingMarks.first?.text == "今")
        #expect(trailingMarks.first?.charOffset == 0)
        #expect(trailingMarks.last?.text == "。")
        #expect(trailingMarks.last?.charOffset == 16)

        // The batch sent text plus the upfront double-flush alignment barrier and kept the
        // long-lived socket open because coverage completed before the grace deadline.
        let sent = connection.sentMessages
        #expect(sent.count == 4)
        var events: [String] = []
        for message in sent {
            let frame = try parseJSONFrame(message)
            events.append(frame["event"] as? String ?? "")
        }
        #expect(events == ["init", "text", "flush", "flush"])
        #expect(connection.closeCount == 0)
    }

    @Test func doubaoMissingAlignmentFinishesAfterGraceAndDoesNotReuseDoubtfulSession() async throws {
        let pcmBytes = Data([9, 0, 8, 0])
        let missingAlignmentScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-no-alignment"}"#),
            .text("{\"event\":\"audio\",\"audio\":\"\(pcmBytes.base64EncodedString())\"}"),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
            .text(#"{"event":"final","reason":"TTS_STREAM_FINAL_REASON_FLUSHED"}"#),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [missingAlignmentScript, doubaoHappyPathScript(inlineTag: "happy")],
            behavior: .suspend
        )
        let provider = try makeDoubaoProvider(transport: transport, alignmentGrace: .milliseconds(30))

        // No alignment ever arrives. The configurable grace closes the doubtful socket, finishes
        // the stream normally rather than hanging, and preserves the audio already emitted.
        let box = ChunkBox()
        let completion = CompletionBox()
        let collector = Task {
            defer { completion.markCompleted() }
            for try await chunk in provider.synthesize("你好呀", emotion: .happy) {
                box.append(chunk)
            }
        }

        // Normally the 30 ms grace finishes much earlier than this bounded one-second wait.
        // If a regression removes the watchdog, close the mock as a test harness escape hatch so
        // CI fails instead of hanging forever; completedByGrace below then remains false.
        var waitRounds = 0
        while !completion.isCompleted, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 10_000_000)
            waitRounds += 1
        }
        let completedByGrace = completion.isCompleted
        if !completedByGrace, let connection = transport.connection(at: 0) {
            await connection.close(code: 1001, reason: "test timeout escape hatch")
        }
        do {
            try await collector.value
        } catch {
            Issue.record("Missing-alignment stream unexpectedly threw: \(error)")
        }
        #expect(completedByGrace)

        let chunks = box.chunks
        #expect(chunks.count == 1)
        #expect(chunks.first?.samples == [9, 8])
        #expect(chunks.first?.marks.isEmpty == true)
        #expect(transport.connection(at: 0)?.closeCount == 1)

        // Because late metadata could otherwise be misattributed, that connection is not reused;
        // the next synthesis performs a fresh init handshake and still completes normally.
        let recoveredChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .happy))
        #expect(recoveredChunks.count == 3)
        #expect(transport.connectCount == 2)
        let recoveredConnection = try #require(transport.connection(at: 1))
        let recoveredInit = try parseJSONFrame(try #require(recoveredConnection.sentMessages.first))
        #expect(recoveredInit["event"] as? String == "init")
    }

    @Test func doubaoConcurrentlyCreatedSynthesizesAreSerializedAsFlushBatches() async throws {
        var script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-concurrent"}"#),
        ]
        script.append(contentsOf: doubaoFlushBatchScript(inlineTag: "happy", sentence: "第一句"))
        script.append(contentsOf: doubaoFlushBatchScript(inlineTag: "happy", sentence: "第二句"))
        let transport = ScriptedWebSocketTransport(scripts: [script])
        let provider = try makeDoubaoProvider(transport: transport)

        // Both streams are created before either is consumed. The provider must queue them
        // rather than opening two sockets or interleaving frames on the shared session.
        let firstStream = provider.synthesize("第一句", emotion: .happy)
        let secondStream = provider.synthesize("第二句", emotion: .happy)
        let firstChunks = try await collectChunks(firstStream)
        let secondChunks = try await collectChunks(secondStream)
        #expect(firstChunks.count == 3)
        #expect(secondChunks.count == 3)

        #expect(transport.connectCount == 1)
        let connection = try #require(transport.connection(at: 0))
        #expect(connection.closeCount == 0)
        var events: [String] = []
        for message in connection.sentMessages {
            let frame = try parseJSONFrame(message)
            events.append(frame["event"] as? String ?? "")
        }
        #expect(events == ["init", "text", "flush", "flush", "text", "flush", "flush"])
        #expect(!events.contains("close"))
        let firstText = try parseJSONFrame(connection.sentMessages[1])
        let secondText = try parseJSONFrame(connection.sentMessages[4])
        #expect(firstText["content"] as? String == "[happy] 第一句")
        #expect(secondText["content"] as? String == "[happy] 第二句")
    }

    @Test func doubaoEmptySentencePerformsZeroNetworkRequests() async throws {
        let transport = ScriptedWebSocketTransport(scripts: [])
        let provider = try makeDoubaoProvider(transport: transport)

        for sentence in ["", "   ", "\n\t "] {
            let chunks = try await collectChunks(provider.synthesize(sentence, emotion: .happy))
            #expect(chunks.isEmpty)
        }
        #expect(transport.connectCount == 0)
    }

    @Test func doubaoUpstreamErrorDoesNotLeakSecret() async throws {
        let secretEmbedded = Self.ttsTestSecret
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-unit"}"#),
            .text("{\"event\":\"error\",\"error\":{\"code\":\"UPSTREAM\",\"message\":\"failed with key \(secretEmbedded)\",\"request_id\":\"req-9\"}}"),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [
            script,
            doubaoHappyPathScript(inlineTag: "happy"),
        ])
        let provider = try makeDoubaoProvider(transport: transport)

        var caught: TTSError?
        do {
            for try await _ in provider.synthesize("你好呀", emotion: .happy) {}
        } catch let error as TTSError {
            caught = error
        }
        guard case .synthesisFailed(let message) = caught else {
            Issue.record("Expected synthesisFailed, got \(String(describing: caught))")
            return
        }
        #expect(!message.contains(secretEmbedded))
        #expect(message.contains("req-9"))

        // An upstream error invalidates the unknown session state, but the provider remains
        // reusable: the next synthesis reconnects and performs a fresh init handshake.
        let recoveredChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .happy))
        #expect(recoveredChunks.count == 3)
        #expect(transport.connectCount == 2)
        #expect(transport.connection(at: 0)?.closeCount == 1)
        let recoveredConnection = try #require(transport.connection(at: 1))
        let recoveredInit = try parseJSONFrame(try #require(recoveredConnection.sentMessages.first))
        #expect(recoveredInit["event"] as? String == "init")
    }

    @Test func doubaoConnectionFailureAfterAudioDoesNotRetryAndProviderReconnects() async throws {
        // The first connection yields audio and then closes before the batch's FLUSHED final.
        // Retrying at that point could repeat user-audible speech, so only the next job may reconnect.
        let pcmBytes = Data([1, 0, 2, 0])
        let truncatedScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-truncated"}"#),
            .text("{\"event\":\"audio\",\"audio\":\"\(pcmBytes.base64EncodedString())\"}"),
        ]
        let transport = ScriptedWebSocketTransport(scripts: [
            truncatedScript,
            doubaoHappyPathScript(inlineTag: "happy"),
        ])
        let provider = try makeDoubaoProvider(transport: transport)

        var caught: TTSError?
        do {
            for try await _ in provider.synthesize("你好呀", emotion: .happy) {}
        } catch let error as TTSError {
            caught = error
        }
        guard case .synthesisFailed(let message) = caught else {
            Issue.record("Expected synthesisFailed, got \(String(describing: caught))")
            return
        }
        #expect(message.contains("WebSocket closed"))
        #expect(!message.contains(Self.ttsTestSecret))
        #expect(transport.connectCount == 1)

        let recoveredChunks = try await collectChunks(provider.synthesize("你好呀", emotion: .happy))
        #expect(recoveredChunks.count == 3)
        #expect(transport.connectCount == 2)
        #expect(transport.connection(at: 0)?.closeCount == 1)
        let recoveredConnection = try #require(transport.connection(at: 1))
        let recoveredInit = try parseJSONFrame(try #require(recoveredConnection.sentMessages.first))
        #expect(recoveredInit["event"] as? String == "init")
    }

    @Test func doubaoCancellingOneActiveStreamResetsButDoesNotCancelQueuedWork() async throws {
        // Connection 0 becomes ready and then hangs; connection 1 has a complete batch for
        // the queued synthesis that must survive cancellation of the first stream.
        let hangingScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-single-cancel"}"#),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [hangingScript, doubaoHappyPathScript(inlineTag: "happy", sentence: "第二句")],
            behavior: .suspend
        )
        let provider = try makeDoubaoProvider(transport: transport)

        let firstStream = provider.synthesize("第一句", emotion: .happy)
        let firstCollector = Task {
            for try await _ in firstStream {}
        }

        // Wait until the first job is definitely the active batch (init+text+flush+flush sent)
        // before creating the queued second job.
        var waitRounds = 0
        while transport.connection(at: 0) == nil, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waitRounds += 1
        }
        let firstConnection = try #require(transport.connection(at: 0))
        waitRounds = 0
        while firstConnection.sentMessages.count < 4, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waitRounds += 1
        }
        guard firstConnection.sentMessages.count == 4 else {
            Issue.record("Timed out waiting for the first batch to become active")
            return
        }

        let secondStream = provider.synthesize("第二句", emotion: .happy)
        let secondBox = ChunkBox()
        let secondCollector = Task {
            for try await chunk in secondStream {
                secondBox.append(chunk)
            }
        }

        firstCollector.cancel()
        _ = try? await firstCollector.value

        // The queued stream reconnects on a fresh session and completes normally.
        _ = try await secondCollector.value
        #expect(secondBox.count == 3)
        #expect(firstConnection.closeCount == 1)
        #expect(transport.connectCount == 2)
        let secondConnection = try #require(transport.connection(at: 1))
        let secondInit = try parseJSONFrame(try #require(secondConnection.sentMessages.first))
        #expect(secondInit["event"] as? String == "init")
    }

    @Test func doubaoCancelAllStopsActiveStreamAndProviderStaysReusable() async throws {
        // First script ends after one audio frame; receive() then suspends forever (stream never finalizes).
        let pendingAudio = Data([9, 0, 8, 0]).base64EncodedString()
        let hangingScript: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"sess-hang"}"#),
            .text("{\"event\":\"audio\",\"audio\":\"\(pendingAudio)\"}"),
        ]
        let transport = ScriptedWebSocketTransport(
            scripts: [hangingScript, doubaoHappyPathScript(inlineTag: "happy")],
            behavior: .suspend
        )
        let provider = try makeDoubaoProvider(transport: transport)

        let box = ChunkBox()
        let stream = provider.synthesize("你好呀", emotion: .happy)
        let collector = Task {
            for try await chunk in stream {
                box.append(chunk)
            }
        }

        // Wait (bounded) until the first chunk has been delivered before cancelling.
        var waitRounds = 0
        while box.count == 0, waitRounds < 100 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waitRounds += 1
        }
        #expect(box.count == 1)

        await provider.cancelAll()

        // After cancelAll returns, the stream is finished and no further chunks can appear.
        _ = try await collector.value
        #expect(box.count == 1)
        #expect(box.chunks.first?.samples == [9, 8])

        // Even if the server pushes more audio afterwards, nothing more is emitted.
        if let connection = transport.connection(at: 0) {
            connection.push(.text("{\"event\":\"audio\",\"audio\":\"\(pendingAudio)\"}"))
            #expect(connection.closeCount >= 1)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(box.count == 1)

        // A fresh synthesis after cancelAll still completes end-to-end.
        let chunks = try await collectChunks(provider.synthesize("你好呀", emotion: .happy))
        #expect(chunks.count == 3)
        #expect(chunks[0].samples == [1, 2])
        #expect(transport.connectCount == 2)
        let recoveredConnection = try #require(transport.connection(at: 1))
        let recoveredInit = try parseJSONFrame(try #require(recoveredConnection.sentMessages.first))
        #expect(recoveredInit["event"] as? String == "init")
    }

    // MARK: - 7. 009 mid-session instructions update

    @Test func bailianMidSessionUpdateFrameKeepsFullConfigurationAndReplacesInstructions() throws {
        let frame = try parseJSONFrame(.text(BailianRealtimeProtocol.makeSessionUpdateFrame(instructions: "replacement instructions")))
        #expect(frame["type"] as? String == "session.update")
        let session = try #require(frame["session"] as? [String: Any])
        #expect(session["instructions"] as? String == "replacement instructions")
        #expect(session["modalities"] as? [String] == ["text"])
        #expect(session.keys.contains("turn_detection"))
        #expect(session["turn_detection"] is NSNull)
        #expect((session["input_audio_transcription"] as? [String: Any])?["model"] as? String == "qwen3-asr-flash-realtime")
        let audio = try #require(session["audio"] as? [String: Any])
        let input = try #require(audio["input"] as? [String: Any])
        let format = try #require(input["format"] as? [String: Any])
        #expect(format["type"] as? String == "pcm")
        #expect(format["sample_rate"] as? Int == BailianRealtimeProtocol.inputSampleRate)
        #expect(format["sample_format"] as? String == "s16le")
        #expect(format["channels"] as? Int == 1)
        let serialized = String(decoding: try JSONSerialization.data(withJSONObject: frame), as: UTF8.self)
        #expect(!serialized.contains("Authorization"))
        #expect(!serialized.contains("Bearer"))
    }

    private func connectBailianForUpdateTest() async throws -> (BailianRealtimeSession, ScriptedWebSocketConnection) {
        let transport = ScriptedWebSocketTransport(
            scripts: [[
                .text(#"{"type":"session.created"}"#),
                .text(#"{"type":"session.updated"}"#),
            ]],
            behavior: .suspend
        )
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "initial instructions")
        return (session, try #require(transport.connection(at: 0)))
    }

    /// Sends one cancellable update far enough to enter the transport write, cancels its caller,
    /// then sends a replacement. Returns with both frames either wired or ordered behind the gate.
    private func startCancelledUpdateAndReplacementAfterEntry(
        session: BailianRealtimeSession,
        connection: ScriptedWebSocketConnection,
        cancelledInstructions: String,
        replacementInstructions: String
    ) async throws -> Task<Void, any Error> {
        let sendAttemptsBeforeUpdate = connection.sendAttempts
        connection.holdSends()
        let oldTask = Task { try await session.updateInstructions(cancelledInstructions) }
        try #require(await waitUntilDecoding { connection.sendAttempts > sendAttemptsBeforeUpdate })
        oldTask.cancel()
        await #expect(throws: CancellationError.self) { try await oldTask.value }

        let replacementTask = Task { try await session.updateInstructions(replacementInstructions) }
        connection.releaseSends()
        try #require(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains(replacementInstructions)
            }
        })
        return replacementTask
    }

    @Test func bailianUpdateInstructionsWaitsForSessionUpdatedAck() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let updateTask = Task { try await session.updateInstructions("updated instructions") }
        let sent = await spinUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("updated instructions")
            }
        }
        #expect(sent)
        let frame = try parseJSONFrame(try #require(connection.sentMessages.last))
        #expect((frame["session"] as? [String: Any])?["instructions"] as? String == "updated instructions")
        connection.push(.text(#"{"type":"session.updated"}"#))
        try await updateTask.value
        await session.close()
    }

    @Test func bailianUpdateInstructionsServerErrorWakesWaiter() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let updateTask = Task { try await session.updateInstructions("updated instructions") }
        _ = await spinUntilDecoding { connection.sentMessages.count >= 2 }
        connection.push(.text(#"{"type":"error","error":{"code":"invalid_request_error","message":"bad update"}}"#))
        await #expect(throws: RealtimeError.self) {
            try await updateTask.value
        }
        await session.close()
    }

    @Test func bailianUpdateInstructionsCloseWakesWaiterAndConcurrentUpdateIsRejected() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let firstUpdate = Task { try await session.updateInstructions("first update") }
        _ = await spinUntilDecoding { connection.sentMessages.count >= 2 }
        await #expect(throws: RealtimeError.self) {
            try await session.updateInstructions("second overlapping update")
        }
        await session.close()
        await #expect(throws: RealtimeError.self) {
            try await firstUpdate.value
        }
    }

    @Test func bailianAppendUpdateCommitRemainOutboundFIFO() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        try await session.send(AudioChunk(samples: [Int16](repeating: 10, count: 1600), sampleRate: 16_000))
        let updateTask = Task { try await session.updateInstructions("fifo update") }
        _ = await spinUntilDecoding { connection.sentMessages.count >= 3 }
        connection.push(.text(#"{"type":"session.updated"}"#))
        try await updateTask.value
        try await session.finishUserTurn()
        let types = connection.sentMessages.compactMap { message -> String? in
            guard case .text(let text) = message,
                  let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return nil }
            return object["type"] as? String
        }
        #expect(types == [
            "session.update",
            "input_audio_buffer.append",
            "session.update",
            "input_audio_buffer.commit",
            "response.create",
        ])
        await session.close()
    }

    @Test func bailianUpdateInstructionsCallerCancellationWakesWithoutLeakingWaiter() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let updateTask = Task { try await session.updateInstructions("cancelled update") }
        _ = await spinUntilDecoding { connection.sentMessages.count >= 2 }
        updateTask.cancel()
        await #expect(throws: CancellationError.self) {
            try await updateTask.value
        }
        // A stale ack after cancellation is discarded rather than resuming a dead waiter.
        connection.push(.text(#"{"type":"session.updated"}"#))
        await session.close()
    }

    @Test func bailianCancelledUpdateBeforeSerializerEntryNeverReachesWireAndLaterUpdateIsOrdered() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let sendAttemptsBeforeAppend = connection.sendAttempts
        connection.holdSends()
        let appendTask = Task {
            try await session.send(AudioChunk(samples: [Int16](repeating: 7, count: 1600), sampleRate: 16_000))
        }
        #expect(await waitUntilDecoding { connection.sendAttempts > sendAttemptsBeforeAppend })

        let noteTask = Task { try await session.updateInstructions("cancel-before-entry note") }
        try #require(await waitUntilDecoding { session.hasPendingInstructionsUpdate })
        // Pending registration is synchronous at the public call boundary. The note is queued
        // behind the held append and cannot have entered the outbound serializer critical section.
        await #expect(throws: RealtimeError.self) {
            try await session.updateInstructions("overlapping probe")
        }
        noteTask.cancel()
        await #expect(throws: CancellationError.self) { try await noteTask.value }
        connection.releaseSends()
        try await appendTask.value

        let clearTask = Task { try await session.updateInstructions("clear after cancellation") }
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("clear after cancellation")
            }
        })
        // The clear frame can only be written after the sender loop has finished or skipped the
        // earlier note entry. Therefore reaching the clear is a bounded proof that the cancelled
        // note never reached the wire.
        #expect(!connection.sentMessages.contains { message in
            guard case .text(let text) = message else { return false }
            return text.contains("cancel-before-entry note")
        })
        connection.push(.text(#"{"type":"session.updated"}"#))
        try await clearTask.value
        await session.close()
    }

    @Test func bailianCancelledUpdateAfterSerializerEntryKeepsWireOrderBeforeLaterUpdate() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let sendAttemptsBeforeNote = connection.sendAttempts
        connection.holdSends()
        let noteTask = Task { try await session.updateInstructions("cancel-after-entry note") }
        #expect(await waitUntilDecoding { connection.sendAttempts > sendAttemptsBeforeNote })
        noteTask.cancel()
        await #expect(throws: CancellationError.self) { try await noteTask.value }

        let clearTask = Task { try await session.updateInstructions("clear after entry") }
        connection.releaseSends()
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("clear after entry")
            }
        })

        let texts = connection.sentMessages.compactMap { message -> String? in
            guard case .text(let text) = message else { return nil }
            return text
        }
        let clearIndex = try #require(texts.firstIndex(where: { $0.contains("clear after entry") }))
        var wiredUpdateCount = 1
        // Once the transport write has been invoked, cancellation intentionally does not retract
        // the frame. The invariant is only wire order: if it reaches the wire, it is before clear.
        if let noteIndex = texts.firstIndex(where: { $0.contains("cancel-after-entry note") }) {
            #expect(noteIndex < clearIndex)
            wiredUpdateCount += 1
        }
        for _ in 0..<wiredUpdateCount {
            connection.push(.text(#"{"type":"session.updated"}"#))
        }
        try await clearTask.value
        await session.close()
    }

    @Test func bailianCancelledClearAfterEntryCannotOverwriteReplacementNote() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let sendAttemptsBeforeClear = connection.sendAttempts
        connection.holdSends()
        let clearTask = Task { try await session.updateInstructions("in-flight stale clear") }
        #expect(await waitUntilDecoding { connection.sendAttempts > sendAttemptsBeforeClear })
        clearTask.cancel()
        await #expect(throws: CancellationError.self) { try await clearTask.value }

        let noteTask = Task { try await session.updateInstructions("winning replacement note") }
        connection.releaseSends()
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("winning replacement note")
            }
        })

        let texts = connection.sentMessages.compactMap { message -> String? in
            guard case .text(let text) = message else { return nil }
            return text
        }
        let noteIndex = try #require(texts.firstIndex(where: { $0.contains("winning replacement note") }))
        var wiredUpdateCount = 1
        if let clearIndex = texts.firstIndex(where: { $0.contains("in-flight stale clear") }) {
            #expect(clearIndex < noteIndex)
            wiredUpdateCount += 1
        }
        let replacementIndices = texts.indices.filter {
            texts[$0].contains("in-flight stale clear") || texts[$0].contains("winning replacement note")
        }
        #expect(replacementIndices.last == noteIndex)

        for _ in 0..<wiredUpdateCount {
            connection.push(.text(#"{"type":"session.updated"}"#))
        }
        try await noteTask.value
        await session.close()
    }

    @Test func bailianCancelledClearBeforeEntryCannotOverwriteReplacementNote() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let sendAttemptsBeforeAppend = connection.sendAttempts
        connection.holdSends()
        let appendTask = Task {
            try await session.send(AudioChunk(samples: [Int16](repeating: 3, count: 1600), sampleRate: 16_000))
        }
        #expect(await waitUntilDecoding { connection.sendAttempts > sendAttemptsBeforeAppend })

        let clearTask = Task { try await session.updateInstructions("stale clear instructions") }
        try #require(await waitUntilDecoding { session.hasPendingInstructionsUpdate })
        await #expect(throws: RealtimeError.self) {
            try await session.updateInstructions("overlapping probe")
        }
        clearTask.cancel()
        await #expect(throws: CancellationError.self) { try await clearTask.value }

        // The replacement is causally later but must not be blocked by the cancelled waiter.
        // FIFO processing skips the unstarted stale clear, then writes this replacement note.
        let noteTask = Task { try await session.updateInstructions("replacement note instructions") }
        connection.releaseSends()
        try await appendTask.value
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("replacement note instructions")
            }
        })
        #expect(!connection.sentMessages.contains { message in
            guard case .text(let text) = message else { return false }
            return text.contains("stale clear instructions")
        })
        connection.push(.text(#"{"type":"session.updated"}"#))
        try await noteTask.value
        await session.close()
    }


    @Test func bailianBenignCancelRaceErrorDoesNotConsumeUpdateAckOrMiscompleteReplacement() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let replacementTask = try await startCancelledUpdateAndReplacementAfterEntry(
            session: session,
            connection: connection,
            cancelledInstructions: "benign-race stale clear",
            replacementInstructions: "benign-race replacement note"
        )
        try #require(await waitUntilDecoding { session.instructionsUpdateAckCount == 2 })

        // This error is known to belong to response cancellation. It must neither consume the
        // oldest update ACK nor poison the update acknowledgement channel.
        connection.push(.text(#"{"type":"error","error":{"code":"invalid_request_error","message":"Cancellation failed: no active response found"}}"#))
        connection.push(.text(#"{"type":"session.updated"}"#))
        try #require(await waitUntilDecoding { session.instructionsUpdateAckCount == 1 })
        #expect(session.hasPendingInstructionsUpdate)

        // Only the replacement's own in-order ACK may complete it.
        connection.push(.text(#"{"type":"session.updated"}"#))
        try await replacementTask.value
        await session.close()
    }

    @Test func bailianUnknownServerErrorPoisonsUpdateAcksSoStaleAckCannotCompleteReplacement() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let replacementTask = try await startCancelledUpdateAndReplacementAfterEntry(
            session: session,
            connection: connection,
            cancelledInstructions: "unknown-error stale clear",
            replacementInstructions: "unknown-error replacement note"
        )
        try #require(await waitUntilDecoding { session.instructionsUpdateAckCount == 2 })

        connection.push(.text(#"{"type":"error","error":{"code":"server_error","message":"unattributable failure"}}"#))
        try #require(await waitUntilDecoding { session.instructionsUpdateAckCount == 0 })
        // Even if both the stale and replacement acknowledgements arrive afterwards, the channel
        // is already unreliable; success is never reported conservatively.
        connection.push(.text(#"{"type":"session.updated"}"#))
        connection.push(.text(#"{"type":"session.updated"}"#))
        await #expect(throws: RealtimeError.self) {
            try await replacementTask.value
        }
        await session.close()
    }

    @Test func bailianUnknownServerErrorWithoutOutstandingUpdateDoesNotPoisonFutureUpdate() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let errorOutputTask = Task { () -> RealtimeOutput? in
            for try await output in session.output {
                return output
            }
            return nil
        }
        connection.push(.text(#"{"type":"error","error":{"code":"server_error","message":"unrelated transient failure"}}"#))
        let observedError = try #require(await errorOutputTask.value)
        #expect(observedError == .error(.server(code: "server_error", message: "unrelated transient failure")))

        let updateTask = Task { try await session.updateInstructions("future clean update") }
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("future clean update")
            }
        })
        connection.push(.text(#"{"type":"session.updated"}"#))
        try await updateTask.value
        await session.close()
    }


    @Test func bailianPoisonedUpdateStillWritesButNeverReportsSuccess() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let firstTask = Task { try await session.updateInstructions("poison-trigger update") }
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("poison-trigger update")
            }
        })
        connection.push(.text(#"{"type":"error","error":{"code":"server_error","message":"unknown update attribution"}}"#))
        await #expect(throws: RealtimeError.self) { try await firstTask.value }

        // CX-7 best-effort clear/note traffic may still reach the wire in FIFO order, but the
        // caller must conservatively receive failure rather than trusting any later ACK.
        let cleanupTask = Task { try await session.updateInstructions("poisoned best-effort cleanup") }
        await #expect(throws: RealtimeError.self) { try await cleanupTask.value }
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("poisoned best-effort cleanup")
            }
        })
        connection.push(.text(#"{"type":"session.updated"}"#))
        connection.push(.text(#"{"type":"session.updated"}"#))
        await session.close()
    }

    @Test func bailianCloseCode1007MapsToContentFilteredAndRedactsSecret() async throws {
        let secret = Self.realtimeTestSecret
        let transport = ScriptedWebSocketTransport(
            scripts: [[
                .text(#"{"type":"session.created"}"#),
                .text(#"{"type":"session.updated"}"#),
            ]],
            behavior: .suspend,
            receiveFailuresByConnectionIndex: [
                0: [2: .connectionClosed(code: 1007, reason: "Input data may contain inappropriate content. \(secret)")]
            ]
        )
        let session = try makeBailianSession(transport: transport)
        try await session.connect(instructions: "initial instructions")

        let outputTask = Task { () -> RealtimeError? in
            do {
                for try await _ in session.output {}
                return nil
            } catch let error as RealtimeError {
                return error
            }
        }

        let caught = try #require(await outputTask.value)
        guard case .contentFiltered(let reason) = caught else {
            Issue.record("Expected .contentFiltered, got \(caught)")
            return
        }
        #expect(reason.contains("Input data may contain inappropriate content."))
        #expect(!reason.contains(secret))
        await session.close()
    }

    @Test func bailianConnectHandshakeCloseCode1007MapsToContentFiltered() async throws {
        let transport = ScriptedWebSocketTransport(
            scripts: [[]],
            behavior: .suspend,
            receiveFailuresByConnectionIndex: [
                0: [0: .connectionClosed(code: 1007, reason: "Output data may contain inappropriate content.")]
            ]
        )
        let session = try makeBailianSession(transport: transport)
        do {
            try await session.connect(instructions: "initial instructions")
            Issue.record("Expected connect to throw RealtimeError.contentFiltered")
        } catch let error as RealtimeError {
            #expect(error == .contentFiltered(reason: "Output data may contain inappropriate content."))
        }
        await session.close()
    }

    @Test func bailianPendingUpdateInstructionsReceivesContentFilteredOn1007() async throws {
        let (session, connection) = try await connectBailianForUpdateTest()
        let updateTask = Task { try await session.updateInstructions("update that triggers 1007") }
        #expect(await waitUntilDecoding {
            connection.sentMessages.contains { message in
                guard case .text(let text) = message else { return false }
                return text.contains("update that triggers 1007")
            }
        })
        try await Task.sleep(nanoseconds: 20_000_000)
        connection.finishClose(code: 1007, reason: "Input data may contain inappropriate content.")

        do {
            try await updateTask.value
            Issue.record("Expected updateInstructions to throw RealtimeError.contentFiltered")
        } catch let error as RealtimeError {
            #expect(error == .contentFiltered(reason: "Input data may contain inappropriate content."))
        }
        await session.close()
    }

}
