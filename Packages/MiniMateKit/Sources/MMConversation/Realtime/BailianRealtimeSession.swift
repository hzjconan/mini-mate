import Foundation
import MMAudio
import MMSecurity
import os

/// Result of replaying sanitized Bailian realtime WebSocket fixture frames.
public struct BailianFixtureReplayResult: Sendable, Equatable {
    public let outputs: [RealtimeOutput]
    public let unexpectedAudioCount: Int
    public let ignoredTypes: [String]

    public init(outputs: [RealtimeOutput], unexpectedAudioCount: Int, ignoredTypes: [String]) {
        self.outputs = outputs
        self.unexpectedAudioCount = unexpectedAudioCount
        self.ignoredTypes = ignoredTypes
    }
}

/// Pure protocol helpers for the Bailian / Qwen realtime JSON WebSocket protocol.
///
/// The decoder is deliberately independent of the live session so recorded, sanitized
/// fixtures can be replayed deterministically in offline tests. It never logs frame
/// contents and never treats server-generated audio as assistant text.
public enum BailianRealtimeProtocol {
    public static let realtimePath = "/api-ws/v1/realtime"
    public static let inputSampleRate = 16_000
    public static let samplesPer100Milliseconds = 1_600

    /// Builds the complete realtime WebSocket URL from a user-provided service base URL.
    ///
    /// `serviceBase` must be a bare `wss` base URL: no path other than `/`, no query,
    /// no fragment, and no userinfo. The model is supplied exclusively by `modelName`.
    public static func makeWebSocketURL(serviceBase: String, modelName: String) throws -> URL {
        let trimmedBase = serviceBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime requires a customEndpoint service base URL")
        }
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime requires a non-empty modelName")
        }
        guard !trimmedBase.contains("?"), !trimmedBase.contains("#") else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime endpoint must be a service base URL without query or fragment")
        }
        guard var components = URLComponents(string: trimmedBase),
              components.scheme?.lowercased() == "wss",
              let host = components.host,
              !host.isEmpty
        else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime endpoint must be a valid wss service base URL")
        }
        guard components.user == nil, components.password == nil else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime endpoint must not contain userinfo")
        }
        guard components.query == nil, components.fragment == nil else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime endpoint must not contain query or fragment")
        }
        guard components.path.isEmpty || components.path == "/" else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime endpoint must not contain a protocol path")
        }

        components.path = realtimePath
        components.percentEncodedQuery = "model=\(percentEncodeRFC3986(trimmedModel))"
        components.fragment = nil
        guard let url = components.url else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime endpoint could not be constructed")
        }
        return url
    }

    /// RFC 3986 query-component encoding: only unreserved characters remain literal.
    public static func percentEncodeRFC3986(_ value: String) -> String {
        var encoded = ""
        encoded.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            let isUppercaseLetter = byte >= 65 && byte <= 90
            let isLowercaseLetter = byte >= 97 && byte <= 122
            let isDigit = byte >= 48 && byte <= 57
            let isUnreservedPunctuation = byte == 45 || byte == 46 || byte == 95 || byte == 126
            if isUppercaseLetter || isLowercaseLetter || isDigit || isUnreservedPunctuation {
                encoded.append(String(decoding: [byte], as: UTF8.self))
            } else {
                encoded.append("%")
                let hex = String(byte, radix: 16, uppercase: true)
                if hex.count == 1 {
                    encoded.append("0")
                }
                encoded.append(hex)
            }
        }
        return encoded
    }

    /// Exact text frame used to configure a qwen3.8 realtime session for text-only output,
    /// 16 kHz s16le mono input, Manual turn detection (`turn_detection: null`), and input transcription.
    public static func makeSessionUpdateFrame(instructions: String) -> String {
        let object: [String: Any] = [
            "type": "session.update",
            "session": [
                "modalities": ["text"],
                "instructions": instructions,
                "turn_detection": NSNull(),
                "input_audio_transcription": [
                    "model": "qwen3-asr-flash-realtime",
                ],
                "audio": [
                    "input": [
                        "format": [
                            "type": "pcm",
                            "sample_rate": inputSampleRate,
                            "sample_format": "s16le",
                            "channels": 1,
                            "packing": "interleaved",
                            "channel_layout": "mono",
                        ],
                    ],
                ],
            ],
        ]
        return serializeJSONObject(object)
    }

    public static func makeInputAudioAppendFrame(pcmData: Data) -> String {
        makeInputAudioAppendFrame(base64Audio: pcmData.base64EncodedString())
    }

    public static func makeInputAudioAppendFrame(base64Audio: String) -> String {
        serializeJSONObject([
            "type": "input_audio_buffer.append",
            "audio": base64Audio,
        ])
    }

    public static func makeInputAudioBufferCommitFrame() -> String {
        #"{"type":"input_audio_buffer.commit"}"#
    }

    public static func makeResponseCreateFrame() -> String {
        #"{"type":"response.create"}"#
    }

    public static func makeResponseCancelFrame() -> String {
        #"{"type":"response.cancel"}"#
    }

    public static func makeInputAudioBufferClearFrame() -> String {
        #"{"type":"input_audio_buffer.clear"}"#
    }

    /// Decodes one inbound JSON text frame.
    ///
    /// - Returns: a tuple containing the mapped output (if any), whether the frame is an
    ///   unexpected server audio event in text-only mode, and an ignored unknown type name.
    public static func decodeInboundFrame(
        _ text: String,
        secrets: [String] = []
    ) -> (output: RealtimeOutput?, isUnexpectedAudio: Bool, ignoredType: String?) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              !type.isEmpty
        else {
            return (nil, false, "malformed")
        }

        if isUnexpectedAudioEventType(type) {
            return (nil, true, nil)
        }

        switch type {
        case "session.created",
             "session.updated",
             "input_audio_buffer.committed",
             "input_audio_buffer.cleared",
             "conversation.item.created",
             "response.created",
             "response.output_item.added",
             "response.output_item.done",
             "response.content_part.added",
             "response.content_part.done",
             "response.text.done",
             "response.output_text.done":
            return (nil, false, nil)

        case "input_audio_buffer.speech_started":
            return (.speechStarted, false, nil)

        case "input_audio_buffer.speech_stopped", "input_audio_buffer.speech_ended":
            return (.speechEnded, false, nil)

        case "response.text.delta", "response.output_text.delta":
            let delta = object["delta"] as? String ?? ""
            return (.textDelta(delta), false, nil)

        case "response.done":
            return (.responseDone, false, nil)

        case "conversation.item.input_audio_transcription.delta",
             "conversation.item.input_audio_transcription.text":
            let confirmed = object["text"] as? String ?? ""
            let stash = object["stash"] as? String ?? ""
            let transcript: String
            if object.keys.contains("text") || object.keys.contains("stash") {
                // Qwen-Omni partial transcription is the cumulative snapshot `text + stash`;
                // `delta` may coexist but must not replace that snapshot prefix.
                transcript = confirmed + stash
            } else {
                transcript = object["delta"] as? String ?? ""
            }
            return (.userTranscript(transcript, isFinal: false), false, nil)

        case "conversation.item.input_audio_transcription.completed":
            let transcript = object["transcript"] as? String
                ?? object["text"] as? String
                ?? ""
            return (.userTranscript(transcript, isFinal: true), false, nil)

        case "error":
            return (.error(decodeErrorEvent(object, secrets: secrets)), false, nil)

        default:
            return (nil, false, type)
        }
    }

    /// Replays inbound text frames from a sanitized fixture. Inbound binary frames are
    /// counted as unexpected audio payloads because this driver explicitly requests text-only output.
    public static func replayFixture(
        _ records: [FixtureFrameRecord],
        secrets: [String] = []
    ) -> BailianFixtureReplayResult {
        var outputs: [RealtimeOutput] = []
        var unexpectedAudioCount = 0
        var ignoredTypes: [String] = []

        for record in records where record.direction == .inbound {
            switch record.kind {
            case .text:
                guard let text = record.text else { continue }
                let decoded = decodeInboundFrame(text, secrets: secrets)
                if let output = decoded.output {
                    outputs.append(output)
                }
                if decoded.isUnexpectedAudio {
                    unexpectedAudioCount += 1
                }
                if let ignored = decoded.ignoredType {
                    ignoredTypes.append(ignored)
                }
            case .binary:
                unexpectedAudioCount += 1
            }
        }

        return BailianFixtureReplayResult(
            outputs: outputs,
            unexpectedAudioCount: unexpectedAudioCount,
            ignoredTypes: ignoredTypes
        )
    }

    static func eventType(inText text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return object["type"] as? String
    }

    private static func isUnexpectedAudioEventType(_ type: String) -> Bool {
        // These are model output-audio channel events. Input-buffer events and input
        // transcription events contain "audio" in their names too, but they are control
        // or transcript events and must not be counted as generated audio.
        type == "response.audio.delta"
            || type == "response.audio.done"
            || type == "response.output_audio.delta"
            || type == "response.output_audio.done"
            || type.hasPrefix("response.audio_transcript")
            || type.hasPrefix("response.output_audio_transcript")
    }

    private static func decodeErrorEvent(_ object: [String: Any], secrets: [String]) -> RealtimeError {
        let errorObject = object["error"] as? [String: Any]
        let rawCode = errorObject?["code"] as? String
            ?? errorObject?["type"] as? String
            ?? object["code"] as? String
            ?? object["error_type"] as? String
            ?? "unknown"
        let rawMessage = errorObject?["message"] as? String
            ?? object["message"] as? String
            ?? ""
        let statusCode = errorObject?["status"] as? Int
            ?? errorObject?["status_code"] as? Int
            ?? object["status"] as? Int
            ?? object["status_code"] as? Int

        let code = SecretRedactor.redact(rawCode, secrets: secrets)
        let message = SecretRedactor.redact(rawMessage, secrets: secrets)
        let lowerCode = rawCode.lowercased()
        let lowerMessage = rawMessage.lowercased()

        if statusCode == 401 || statusCode == 403
            || lowerCode.contains("auth")
            || lowerCode.contains("unauthorized")
            || lowerCode.contains("forbidden")
            || lowerCode.contains("api_key")
            || lowerCode.contains("apikey")
            || lowerCode.contains("permission_denied")
            || lowerMessage.contains("unauthorized")
            || lowerMessage.contains("forbidden")
        {
            return .authFailed
        }
        if statusCode == 429
            || lowerCode.contains("rate")
            || lowerCode.contains("throttl")
            || lowerMessage.contains("rate limit")
            || lowerMessage.contains("too many requests")
        {
            return .rateLimited
        }
        return .server(code: code, message: message)
    }

    private static func serializeJSONObject(_ object: [String: Any]) -> String {
        // All values constructed here are JSON-safe strings, numbers, arrays, and dictionaries.
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Driver descriptor/factory for the user-configured Bailian (Qwen realtime) cloud driver.
public struct BailianRealtimeDriver: RealtimeSessionDriver {
    public static let driverID = "bailian-realtime"

    public let descriptor: ProviderDriverDescriptor

    public init() {
        self.descriptor = ProviderDriverDescriptor(
            id: BailianRealtimeDriver.driverID,
            role: .realtimeBrain,
            displayName: "阿里百炼 Qwen Realtime",
            summary: "连接用户配置的百炼 realtime 服务基址，使用 Manual 轮次提交与输入转写，仅输出文字。",
            requiresPrimarySecret: true,
            supportsSecondarySecret: false,
            isBuiltInMock: false
        )
    }

    public func makeSession(
        profile: ProviderProfile,
        credentials: ProviderCredentials?,
        context: DriverBuildContext
    ) throws -> any RealtimeTextSession {
        let endpoint = try BailianRealtimeProtocol.makeWebSocketURL(
            serviceBase: profile.customEndpoint ?? "",
            modelName: profile.modelName ?? ""
        )
        guard let primarySecret = credentials?.primarySecret.trimmingCharacters(in: .whitespacesAndNewlines),
              !primarySecret.isEmpty
        else {
            throw RealtimeError.unsupportedConfiguration("bailian-realtime requires a primary API key")
        }
        return try BailianRealtimeSession(
            endpoint: endpoint,
            primarySecret: primarySecret,
            transport: context.webSocketTransport
        )
    }
}

/// FIFO serializer for post-connect outbound WebSocket frames.
///
/// Actor isolation alone is reentrant across `await`, so an explicit busy/continuation
/// queue is required here. This establishes a wire-order linearization point for input
/// appends versus clear/commit control frames even when their public callers race.
private actor OutboundFrameSerializer {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enqueue(_ operation: @Sendable () async throws -> Void) async throws {
        await acquire()
        do {
            try Task.checkCancellation()
            try await operation()
            release()
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            // Keep isBusy true while ownership passes directly to the next FIFO waiter.
            waiters.removeFirst().resume()
        } else {
            isBusy = false
        }
    }
}

/// ACK wait state for one instructions update. Results are cached so an ack that wins the
/// registration race cannot be lost; all completion paths are exactly-once.
private final class PendingInstructionsUpdate: @unchecked Sendable {
    private struct State {
        var waiters: [CheckedContinuation<Void, any Error>] = []
        var result: Result<Void, any Error>?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func wait() async throws {
        // Cancellation is owned by the public update call site so it can remove the
        // caller-facing registration before waking this waiter. Keeping cancellation out of
        // this primitive avoids a wake/remove race in which a replacement update could still
        // observe the cancelled registration as “already in flight”.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            enum Action {
                case wait
                case success
                case failure(any Error)
            }
            let action = state.withLock { s -> Action in
                if let result = s.result {
                    switch result {
                    case .success: return .success
                    case .failure(let error): return .failure(error)
                    }
                }
                s.waiters.append(continuation)
                return .wait
            }
            switch action {
            case .wait: break
            case .success: continuation.resume()
            case .failure(let error): continuation.resume(throwing: error)
            }
        }
    }

    func markCancelled() {
        state.withLock { $0.cancelled = true }
        finish(.failure(CancellationError()))
    }

    func finish(_ result: Result<Void, any Error>) {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, any Error>] in
            guard s.result == nil else { return [] }
            s.result = result
            let waiters = s.waiters
            s.waiters.removeAll()
            return waiters
        }
        for waiter in waiters {
            switch result {
            case .success: waiter.resume()
            case .failure(let error): waiter.resume(throwing: error)
            }
        }
    }
}

/// Live Bailian realtime session. All network I/O goes through the injected WebSocket transport.
public final class BailianRealtimeSession: RealtimeTextSession, RealtimeSessionAuditable, @unchecked Sendable {
    private struct State {
        struct PendingResponseCreate {
            let id: UInt64
            var shouldCancel: Bool
        }

        var connected = false
        var connecting = false
        var closed = false
        var connectEpoch = 0
        var connection: (any WebSocketConnection)?
        var receiveTask: Task<Void, Never>?
        var unexpectedAudioCount = 0
        var hasUncommittedAudio = false
        /// Incremented whenever uncommitted input is discarded. Append/completion work tagged
        /// with an older epoch must neither reach the wire again nor revive `hasUncommittedAudio`.
        var inputEpoch = 0
        var nextResponseCreateID: UInt64 = 0
        var pendingResponseCreates: [PendingResponseCreate] = []
        struct QueuedInstructionsUpdate {
            let id: UInt64
            let frame: String
            let connection: any WebSocketConnection
            let connectEpoch: Int
            let pending: PendingInstructionsUpdate
        }

        var pendingInstructionsUpdate: PendingInstructionsUpdate?
        var nextInstructionsUpdateID: UInt64 = 0
        var queuedInstructionsUpdates: [QueuedInstructionsUpdate] = []
        /// FIFO shadow of update frames whose transport write has started. `session.updated`
        /// carries no request id, so acknowledgements must be attributed by wire order; otherwise
        /// an ack for a cancelled clear could be mistaken for the replacement note's ack.
        var instructionsUpdateAckQueue: [PendingInstructionsUpdate] = []
        /// Once an unattributable server error intersects outstanding updates, no later
        /// `session.updated` can be trusted. Frames may still be sent for wire-level best-effort
        /// ordering/cleanup, but their callers must never report success on this connection.
        var instructionsUpdateAckChannelPoisoned = false
        var instructionsUpdateSenderActive = false
        var hasActiveResponse = false
        var suppressedCancelledResponses = 0
    }

    private let endpoint: URL
    private let primarySecret: String
    private let transport: any WebSocketTransport
    private let pcmConverter: PCMConverter
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let outboundSerializer = OutboundFrameSerializer()
    private let outputStream: AsyncThrowingStream<RealtimeOutput, Error>
    private let outputContinuation: AsyncThrowingStream<RealtimeOutput, Error>.Continuation

    init(
        endpoint: URL,
        primarySecret: String,
        transport: any WebSocketTransport
    ) throws {
        self.endpoint = endpoint
        self.primarySecret = primarySecret
        self.transport = transport
        self.pcmConverter = try PCMConverter(targetSampleRate: BailianRealtimeProtocol.inputSampleRate)
        var captured: AsyncThrowingStream<RealtimeOutput, Error>.Continuation!
        self.outputStream = AsyncThrowingStream { continuation in
            captured = continuation
        }
        self.outputContinuation = captured
    }

    deinit {
        let (connection, task, pendingUpdate, pendingAcks) = state.withLock { s -> ((any WebSocketConnection)?, Task<Void, Never>?, PendingInstructionsUpdate?, [PendingInstructionsUpdate]) in
            s.connected = false
            s.connecting = false
            s.closed = true
            s.connectEpoch += 1
            s.inputEpoch &+= 1
            s.hasUncommittedAudio = false
            s.pendingResponseCreates.removeAll()
            s.hasActiveResponse = false
            s.suppressedCancelledResponses = 0
            let pending = s.pendingInstructionsUpdate
            s.pendingInstructionsUpdate = nil
            let acks = s.instructionsUpdateAckQueue
            s.instructionsUpdateAckQueue.removeAll()
            let connection = s.connection
            let task = s.receiveTask
            s.connection = nil
            s.receiveTask = nil
            return (connection, task, pending, acks)
        }
        pcmConverter.reset()
        task?.cancel()
        pendingUpdate?.finish(.failure(RealtimeError.notConnected))
        for pendingAck in pendingAcks {
            pendingAck.finish(.failure(RealtimeError.notConnected))
        }
        if let connection {
            Task { await connection.close(code: 1000, reason: "session deinit") }
        }
        outputContinuation.finish()
    }

    public var output: AsyncThrowingStream<RealtimeOutput, Error> {
        outputStream
    }

    public var unexpectedAudioEventCount: Int {
        state.withLock { $0.unexpectedAudioCount }
    }

    var hasActiveResponse: Bool {
        state.withLock { $0.hasActiveResponse }
    }

    var suppressedCancelledResponseCount: Int {
        state.withLock { $0.suppressedCancelledResponses }
    }

    /// Internal ordering tests need to know when the synchronous registration portion of an
    /// update task has definitely run; using a second overlapping call alone cannot distinguish
    /// “rejected because the first task registered” from “the probe itself registered first”.
    var hasPendingInstructionsUpdate: Bool {
        state.withLock { $0.pendingInstructionsUpdate != nil }
    }

    /// Wire-facing ACK slots are independently observable in ordering tests. This makes ACK
    /// consumption deterministic without sleeping or guessing when the receive loop ran.
    var instructionsUpdateAckCount: Int {
        state.withLock { $0.instructionsUpdateAckQueue.count }
    }

    public func connect(instructions: String) async throws {
        let connectEpoch = try state.withLock { s -> Int in
            guard !s.connected, !s.connecting, !s.closed, s.connection == nil else {
                throw RealtimeError.unsupportedConfiguration("bailian-realtime session cannot be reconnected")
            }
            s.connecting = true
            s.connectEpoch += 1
            return s.connectEpoch
        }

        let headers = ["Authorization": "Bearer \(primarySecret)"]
        let connection: any WebSocketConnection
        do {
            connection = try await transport.connect(url: endpoint, headers: headers)
        } catch {
            state.withLock { s in
                if s.connectEpoch == connectEpoch {
                    s.connecting = false
                }
            }
            outputContinuation.finish()
            throw mapTransportError(error)
        }

        // `close()`/`deinit` may win the race while `transport.connect` is suspended. In that
        // case no other owner knows about this late socket, so close it immediately instead
        // of registering it as a live session.
        let registered = state.withLock { s -> Bool in
            guard !s.closed,
                  s.connecting,
                  s.connectEpoch == connectEpoch,
                  s.connection == nil
            else {
                return false
            }
            s.connection = connection
            return true
        }
        guard registered else {
            await connection.close(code: 1000, reason: "connect superseded or closed")
            throw RealtimeError.notConnected
        }

        do {
            try await waitForSessionUpdated(connection: connection, instructions: instructions)

            let stateLock = state
            let continuation = outputContinuation
            let secrets = redactionSecrets
            let serializer = outboundSerializer
            let receiveTask = Task { [connection] in
                await Self.receiveLoop(
                    connection: connection,
                    state: stateLock,
                    outboundSerializer: serializer,
                    outputContinuation: continuation,
                    secrets: secrets
                )
            }
            let activated = state.withLock { s -> Bool in
                guard !s.closed,
                      !s.connected,
                      s.connecting,
                      s.connectEpoch == connectEpoch
                else {
                    return false
                }
                s.connected = true
                s.connecting = false
                s.receiveTask = receiveTask
                return true
            }
            guard activated else {
                receiveTask.cancel()
                throw RealtimeError.notConnected
            }
        } catch {
            let wasClosed = state.withLock { s -> Bool in
                s.connected = false
                if s.connectEpoch == connectEpoch {
                    s.connecting = false
                }
                s.connection = nil
                return s.closed
            }
            await connection.close(code: 1000, reason: "connect failed")
            outputContinuation.finish()
            if let realtimeError = error as? RealtimeError {
                throw realtimeError
            }
            if wasClosed {
                throw RealtimeError.notConnected
            }
            throw mapTransportError(error)
        }
    }

    public func send(_ audio: AudioChunk) async throws {
        let (connection, inputEpoch) = try connectedConnectionAndInputEpoch()
        let converted = try pcmConverter.convert(audio)
        guard !converted.samples.isEmpty else { return }
        try await appendAs100MillisecondFrames(converted, connection: connection, inputEpoch: inputEpoch)
    }

    public func finishUserTurn() async throws {
        let (connection, inputEpoch) = try connectedConnectionAndInputEpoch()

        // Manual turns end at the local gate boundary. Drain the streaming resampler's FIR
        // tail before committing so the final phoneme is not left inside AVAudioConverter.
        if let tail = try pcmConverter.flush(), !tail.samples.isEmpty {
            try await appendAs100MillisecondFrames(tail, connection: connection, inputEpoch: inputEpoch)
        }

        do {
            // Keep commit and response.create in one serialized wire unit. The uncommitted-audio
            // check must happen inside that FIFO unit: an append serialized ahead of finish is then
            // guaranteed either to have completed/marked the epoch or to have been discarded. If
            // clear/close won the discard race before this unit starts, the stale input epoch makes
            // finish a no-op; once the unit starts it is linearized before later control frames.
            try await outboundSerializer.enqueue { [state] in
                guard self.isInputEpochCurrent(inputEpoch) else { return }
                let shouldCommit = state.withLock { $0.hasUncommittedAudio }
                guard shouldCommit else { return }
                try await connection.send(.text(BailianRealtimeProtocol.makeInputAudioBufferCommitFrame()))
                // Once commit is accepted by the transport, the server owns the buffered audio;
                // even a later response.create failure must not cause a duplicate commit retry.
                let createID = state.withLock { s -> UInt64? in
                    s.hasUncommittedAudio = false
                    guard s.connected, !s.closed else { return nil }
                    s.nextResponseCreateID &+= 1
                    let id = s.nextResponseCreateID
                    s.pendingResponseCreates.append(State.PendingResponseCreate(id: id, shouldCancel: false))
                    return id
                }
                guard let createID else { return }
                do {
                    try await connection.send(.text(BailianRealtimeProtocol.makeResponseCreateFrame()))
                } catch {
                    state.withLock { s in
                        s.pendingResponseCreates.removeAll { $0.id == createID }
                    }
                    throw error
                }
            }
        } catch {
            if error is CancellationError { throw error }
            throw mapTransportError(error)
        }
    }

    public func cancelResponse() async {
        let hasConnection = state.withLock { s in
            s.connected && !s.closed && s.connection != nil
        }
        guard hasConnection else { return }
        try? await outboundSerializer.enqueue { [state] in
            let connection = state.withLock { s -> (any WebSocketConnection)? in
                guard s.connected, !s.closed, let connection = s.connection else {
                    return nil
                }
                for index in s.pendingResponseCreates.indices {
                    s.pendingResponseCreates[index].shouldCancel = true
                }
                if s.hasActiveResponse {
                    s.hasActiveResponse = false
                    s.suppressedCancelledResponses += 1
                    return connection
                }
                return nil
            }
            guard let connection else { return }
            try await connection.send(.text(BailianRealtimeProtocol.makeResponseCancelFrame()))
        }
    }

    public func updateInstructions(_ instructions: String) async throws {
        let frame = BailianRealtimeProtocol.makeSessionUpdateFrame(instructions: instructions)
        let (pending, startSender, ackChannelPoisoned) = try state.withLock { s -> (PendingInstructionsUpdate, Bool, Bool) in
            guard s.connected, !s.closed, let connection = s.connection else {
                throw RealtimeError.notConnected
            }
            guard s.pendingInstructionsUpdate == nil else {
                throw RealtimeError.unsupportedConfiguration("instructions update already in flight")
            }
            s.nextInstructionsUpdateID &+= 1
            let id = s.nextInstructionsUpdateID
            let pending = PendingInstructionsUpdate()
            let poisoned = s.instructionsUpdateAckChannelPoisoned
            if !poisoned {
                s.pendingInstructionsUpdate = pending
            }
            s.queuedInstructionsUpdates.append(State.QueuedInstructionsUpdate(
                id: id,
                frame: frame,
                connection: connection,
                connectEpoch: s.connectEpoch,
                pending: pending
            ))
            let shouldStart = !s.instructionsUpdateSenderActive
            if shouldStart { s.instructionsUpdateSenderActive = true }
            return (pending, shouldStart, poisoned)
        }
        if ackChannelPoisoned {
            // Preserve best-effort wire delivery while making the unreliable acknowledgement
            // contract explicit. The result is cached before wait(), so this cannot hang.
            pending.finish(.failure(Self.unreliableInstructionsUpdateAckError()))
        }
        if startSender {
            Task { [self] in
                await runInstructionsUpdateSender()
            }
        }
        return try await withTaskCancellationHandler {
            try await pending.wait()
        } onCancel: { [state, pending] in
            // Remove the caller-facing registration before waking the waiter. This ordering
            // closes the race where a replacement update started by the woken caller could
            // otherwise be rejected as already-in-flight. Registration removal does not retract
            // a frame already inside the transport write; the FIFO queue still orders that write
            // ahead of the replacement frame.
            state.withLock { s in
                if s.pendingInstructionsUpdate === pending {
                    s.pendingInstructionsUpdate = nil
                }
            }
            pending.markCancelled()
        }
    }

    /// Single FIFO sender for mid-session instructions updates. Enqueue order is established
    /// synchronously in the state lock at each public call site; this loop is the only consumer,
    /// so a frame that reaches the wire is always linearized before every later update frame.
    private func runInstructionsUpdateSender() async {
        while true {
            guard let entry = state.withLock({ s -> State.QueuedInstructionsUpdate? in
                guard !s.queuedInstructionsUpdates.isEmpty else {
                    s.instructionsUpdateSenderActive = false
                    return nil
                }
                return s.queuedInstructionsUpdates.removeFirst()
            }) else { return }

            let validBeforeSend = state.withLock { s in
                s.connected && !s.closed && s.connectEpoch == entry.connectEpoch
            }
            guard validBeforeSend, !entry.pending.isCancelled else { continue }

            do {
                try await outboundSerializer.enqueue { [state, pending = entry.pending] in
                    // Revalidate and reserve this frame's ACK slot in one critical-section step.
                    // Cancellation after this point may still allow the frame to reach the wire,
                    // but the sender loop cannot start the next update until this write finishes.
                    let registeredForAck = state.withLock { s -> Bool in
                        guard s.connected,
                              !s.closed,
                              s.connectEpoch == entry.connectEpoch,
                              !pending.isCancelled
                        else { return false }
                        if !s.instructionsUpdateAckChannelPoisoned {
                            s.instructionsUpdateAckQueue.append(pending)
                        }
                        return true
                    }
                    guard registeredForAck else { return }
                    do {
                        try await entry.connection.send(.text(entry.frame))
                    } catch {
                        Self.removeInstructionsUpdateAck(pending, state: state)
                        throw error
                    }
                }
            } catch {
                failInstructionsUpdateIfCurrent(entry.pending, error: mapTransportError(error))
            }
        }
    }

    private static func removeInstructionsUpdateAck(
        _ pending: PendingInstructionsUpdate,
        state: OSAllocatedUnfairLock<State>
    ) {
        state.withLock { s in
            s.instructionsUpdateAckQueue.removeAll { $0 === pending }
        }
    }

    /// Consumes the oldest sent update acknowledgement. Registrations are caller-facing and may
    /// already have been removed by cancellation; the ACK queue is wire-facing and must remain
    /// ordered independently so stale ACKs cannot complete a newer replacement update early.
    private static func takeNextInstructionsUpdateAck(
        state: OSAllocatedUnfairLock<State>
    ) -> PendingInstructionsUpdate? {
        state.withLock { s in
            guard !s.instructionsUpdateAckQueue.isEmpty else { return nil }
            let pending = s.instructionsUpdateAckQueue.removeFirst()
            if s.pendingInstructionsUpdate === pending {
                s.pendingInstructionsUpdate = nil
            }
            return pending
        }
    }

    private static func unreliableInstructionsUpdateAckError() -> RealtimeError {
        .unsupportedConfiguration("instructions update acknowledgement channel unreliable")
    }

    /// Conservatively invalidates the update acknowledgement channel after an unattributable
    /// server error. Benign errors that are known to belong to response cancellation are filtered
    /// before this function and therefore neither consume ACK slots nor poison the channel.
    private static func poisonInstructionsUpdateAckChannelIfOutstanding(
        state: OSAllocatedUnfairLock<State>,
        error: RealtimeError
    ) {
        let (pendingUpdate, pendingAcks) = state.withLock { s -> (PendingInstructionsUpdate?, [PendingInstructionsUpdate]) in
            let hasOutstanding = s.pendingInstructionsUpdate != nil
                || !s.instructionsUpdateAckQueue.isEmpty
                || !s.queuedInstructionsUpdates.isEmpty
            guard hasOutstanding else { return (nil, []) }
            s.instructionsUpdateAckChannelPoisoned = true
            let pending = s.pendingInstructionsUpdate
            s.pendingInstructionsUpdate = nil
            let acks = s.instructionsUpdateAckQueue
            s.instructionsUpdateAckQueue.removeAll()
            return (pending, acks)
        }
        pendingUpdate?.finish(.failure(error))
        for pendingAck in pendingAcks {
            pendingAck.finish(.failure(error))
        }
    }

    private func failInstructionsUpdateIfCurrent(_ pending: PendingInstructionsUpdate, error: any Error) {
        state.withLock { s in
            if s.pendingInstructionsUpdate === pending {
                s.pendingInstructionsUpdate = nil
            }
        }
        // Even when cancellation already removed the caller-facing registration, finishing is
        // exactly-once and therefore harmless; it also covers a caller that has not yet started
        // waiting but will observe the cached send failure.
        pending.finish(.failure(error))
    }

    public func clearInputBuffer() async {
        // Discard initiation is an epoch boundary even though the clear frame itself is queued
        // behind any append already on the wire. Late completions from that old epoch can no
        // longer revive the uncommitted-audio bit, and their remaining frames are suppressed.
        state.withLock { s in
            s.inputEpoch &+= 1
            s.hasUncommittedAudio = false
        }
        pcmConverter.reset()
        let connection = state.withLock { s -> (any WebSocketConnection)? in
            s.connected && !s.closed ? s.connection : nil
        }
        guard let connection else { return }
        try? await outboundSerializer.enqueue {
            try await connection.send(.text(BailianRealtimeProtocol.makeInputAudioBufferClearFrame()))
        }
    }

    private func connectedConnectionAndInputEpoch() throws -> (connection: any WebSocketConnection, inputEpoch: Int) {
        let pair = try state.withLock { s -> (any WebSocketConnection, Int)? in
            guard s.connected, !s.closed else {
                throw RealtimeError.notConnected
            }
            guard let connection = s.connection else { return nil }
            return (connection, s.inputEpoch)
        }
        guard let pair else {
            throw RealtimeError.notConnected
        }
        return pair
    }

    private func isInputEpochCurrent(_ inputEpoch: Int) -> Bool {
        state.withLock { s in
            s.connected && !s.closed && s.inputEpoch == inputEpoch
        }
    }

    private func appendAs100MillisecondFrames(
        _ converted: AudioChunk,
        connection: any WebSocketConnection,
        inputEpoch: Int
    ) async throws {
        // Qwen realtime recommends 100 ms packets. Split only already-converted 16 kHz
        // output into at most 1600 samples per append frame.
        var offset = 0
        while offset < converted.samples.count {
            guard isInputEpochCurrent(inputEpoch) else { return }
            let end = min(converted.samples.count, offset + BailianRealtimeProtocol.samplesPer100Milliseconds)
            let slice = Array(converted.samples[offset..<end])
            let packet = AudioChunk(samples: slice, sampleRate: BailianRealtimeProtocol.inputSampleRate)
            let frame = BailianRealtimeProtocol.makeInputAudioAppendFrame(pcmData: packet.pcmData)
            do {
                try await outboundSerializer.enqueue { [state] in
                    guard self.isInputEpochCurrent(inputEpoch) else { return }
                    try await connection.send(.text(frame))
                    state.withLock { s in
                        if s.connected, !s.closed, s.inputEpoch == inputEpoch {
                            s.hasUncommittedAudio = true
                        }
                    }
                }
            } catch {
                if error is CancellationError { throw error }
                throw mapTransportError(error)
            }
            // A clear/close that raced the in-flight send invalidates the remainder of this
            // converted input; the frame already on the wire is ordered before that clear.
            guard isInputEpochCurrent(inputEpoch) else { return }
            offset = end
        }
    }

    public func close() async {
        let (connection, task, pendingUpdate, pendingAcks) = state.withLock { s -> ((any WebSocketConnection)?, Task<Void, Never>?, PendingInstructionsUpdate?, [PendingInstructionsUpdate]) in
            s.connected = false
            s.connecting = false
            s.closed = true
            s.connectEpoch += 1
            s.inputEpoch &+= 1
            s.hasUncommittedAudio = false
            s.pendingResponseCreates.removeAll()
            s.hasActiveResponse = false
            s.suppressedCancelledResponses = 0
            let pending = s.pendingInstructionsUpdate
            s.pendingInstructionsUpdate = nil
            let acks = s.instructionsUpdateAckQueue
            s.instructionsUpdateAckQueue.removeAll()
            let connection = s.connection
            let task = s.receiveTask
            s.connection = nil
            s.receiveTask = nil
            return (connection, task, pending, acks)
        }
        pcmConverter.reset()
        task?.cancel()
        pendingUpdate?.finish(.failure(RealtimeError.notConnected))
        for pendingAck in pendingAcks {
            pendingAck.finish(.failure(RealtimeError.notConnected))
        }
        await connection?.close(code: 1000, reason: "normal closure")
        outputContinuation.finish()
    }

    private func waitForSessionUpdated(
        connection: any WebSocketConnection,
        instructions: String
    ) async throws {
        var didSendSessionUpdate = false
        while !Task.isCancelled {
            let incoming = try await connection.receive()
            guard case .text(let text) = incoming else {
                incrementUnexpectedAudioCount()
                continue
            }

            let eventType = BailianRealtimeProtocol.eventType(inText: text)
            if eventType == "session.created" {
                guard !didSendSessionUpdate else { continue }
                try await connection.send(.text(BailianRealtimeProtocol.makeSessionUpdateFrame(instructions: instructions)))
                didSendSessionUpdate = true
                continue
            }
            if eventType == "session.updated" {
                guard didSendSessionUpdate else {
                    throw RealtimeError.network(underlying: "Received session.updated before session.created")
                }
                return
            }

            let decoded = BailianRealtimeProtocol.decodeInboundFrame(text, secrets: redactionSecrets)
            if let output = decoded.output, case .error(let realtimeError) = output {
                throw realtimeError
            }
            recordDecodedFrame(decoded)
        }
        throw RealtimeError.network(underlying: "Cancelled while waiting for session.updated")
    }

    private static func receiveLoop(
        connection: any WebSocketConnection,
        state: OSAllocatedUnfairLock<State>,
        outboundSerializer: OutboundFrameSerializer,
        outputContinuation: AsyncThrowingStream<RealtimeOutput, Error>.Continuation,
        secrets: [String]
    ) async {
        while !Task.isCancelled {
            do {
                let incoming = try await connection.receive()
                switch incoming {
                case .text(let text):
                    let eventType = BailianRealtimeProtocol.eventType(inText: text)
                    if eventType == "session.updated" {
                        if let pending = takeNextInstructionsUpdateAck(state: state) {
                            pending.finish(.success(()))
                        }
                        continue
                    }
                    if eventType == "response.created" {
                        let shouldSendDeferredCancel = state.withLock { s -> Bool in
                            if !s.pendingResponseCreates.isEmpty {
                                let pending = s.pendingResponseCreates.removeFirst()
                                if pending.shouldCancel {
                                    s.hasActiveResponse = false
                                    guard s.connected && !s.closed else { return false }
                                    s.suppressedCancelledResponses += 1
                                    return true
                                } else {
                                    s.hasActiveResponse = true
                                    s.suppressedCancelledResponses = 0
                                    return false
                                }
                            } else {
                                s.hasActiveResponse = true
                                s.suppressedCancelledResponses = 0
                                return false
                            }
                        }
                        if shouldSendDeferredCancel {
                            try? await outboundSerializer.enqueue { [state] in
                                let isConnected = state.withLock { s in
                                    s.connected && !s.closed
                                }
                                guard isConnected else { return }
                                try await connection.send(.text(BailianRealtimeProtocol.makeResponseCancelFrame()))
                            }
                        }
                    }
                    let decoded = BailianRealtimeProtocol.decodeInboundFrame(text, secrets: secrets)
                    if let output = decoded.output,
                       case .error(let realtimeError) = output
                    {
                        let isResponseCancelError = if case .server(let code, let message) = realtimeError {
                            isBenignCancelRaceError(code: code, message: message)
                        } else {
                            false
                        }
                        // Errors known to belong to response cancellation neither consume update
                        // ACK slots nor poison the channel. Every unattributable error is conservative.
                        if !isResponseCancelError {
                            poisonInstructionsUpdateAckChannelIfOutstanding(state: state, error: realtimeError)
                        }
                    }
                    recordDecodedFrame(decoded, state: state, outputContinuation: outputContinuation)
                case .binary:
                    incrementUnexpectedAudioCount(state: state)
                }
            } catch {
                finishAfterReceiveError(
                    error,
                    state: state,
                    outputContinuation: outputContinuation,
                    secrets: secrets
                )
                return
            }
        }
    }

    private func recordDecodedFrame(
        _ decoded: (output: RealtimeOutput?, isUnexpectedAudio: Bool, ignoredType: String?)
    ) {
        Self.recordDecodedFrame(decoded, state: state, outputContinuation: outputContinuation)
    }

    private static func recordDecodedFrame(
        _ decoded: (output: RealtimeOutput?, isUnexpectedAudio: Bool, ignoredType: String?),
        state: OSAllocatedUnfairLock<State>,
        outputContinuation: AsyncThrowingStream<RealtimeOutput, Error>.Continuation
    ) {
        if decoded.isUnexpectedAudio {
            incrementUnexpectedAudioCount(state: state)
        }
        if let ignoredType = decoded.ignoredType {
            Logger(subsystem: "com.minimate.MMConversation", category: "BailianRealtime")
                .debug("Ignoring unsupported Bailian realtime event type: \(ignoredType, privacy: .public)")
        }
        if let output = decoded.output {
            switch output {
            case .error(.server(let code, let message)) where isBenignCancelRaceError(code: code, message: message):
                state.withLock { s in
                    if !s.hasActiveResponse && s.suppressedCancelledResponses > 0 {
                        s.suppressedCancelledResponses -= 1
                    }
                }
                Logger(subsystem: "com.minimate.MMConversation", category: "BailianRealtime")
                    .debug("Ignoring benign Bailian response.cancel race error")
                return

            case .textDelta:
                let shouldSuppress = state.withLock { s in
                    s.suppressedCancelledResponses > 0 && !s.hasActiveResponse
                }
                if shouldSuppress {
                    return
                }

            case .responseDone:
                let shouldYield = state.withLock { s -> Bool in
                    if s.hasActiveResponse {
                        s.hasActiveResponse = false
                        return true
                    } else if s.suppressedCancelledResponses > 0 {
                        s.suppressedCancelledResponses -= 1
                        return false
                    } else {
                        return true
                    }
                }
                if !shouldYield {
                    return
                }

            default:
                break
            }
            outputContinuation.yield(output)
        }
    }

    private static func isBenignCancelRaceError(code: String, message: String) -> Bool {
        guard code.lowercased() == "invalid_request_error" else { return false }
        let lowerMessage = message.lowercased()
        return lowerMessage.contains("cannot cancel response before response.created")
            || lowerMessage.contains("no active response")
    }

    private func incrementUnexpectedAudioCount() {
        Self.incrementUnexpectedAudioCount(state: state)
    }

    private static func incrementUnexpectedAudioCount(state: OSAllocatedUnfairLock<State>) {
        state.withLock { $0.unexpectedAudioCount += 1 }
    }

    private var redactionSecrets: [String] {
        [primarySecret, "Bearer \(primarySecret)"]
    }

    private static func finishAfterReceiveError(
        _ error: any Error,
        state: OSAllocatedUnfairLock<State>,
        outputContinuation: AsyncThrowingStream<RealtimeOutput, Error>.Continuation,
        secrets: [String]
    ) {
        let (wasClosed, pendingUpdate, pendingAcks) = state.withLock { s -> (Bool, PendingInstructionsUpdate?, [PendingInstructionsUpdate]) in
            s.connected = false
            s.pendingResponseCreates.removeAll()
            s.hasActiveResponse = false
            s.suppressedCancelledResponses = 0
            let pending = s.pendingInstructionsUpdate
            s.pendingInstructionsUpdate = nil
            let acks = s.instructionsUpdateAckQueue
            s.instructionsUpdateAckQueue.removeAll()
            return (s.closed, pending, acks)
        }
        let pendingError: RealtimeError
        if wasClosed || Task.isCancelled || isNormalClosure(error) {
            pendingError = RealtimeError.notConnected
        } else if let reason = contentFilteredReason(error, secrets: secrets) {
            pendingError = RealtimeError.contentFiltered(reason: reason)
        } else {
            let sanitized = SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)
            pendingError = RealtimeError.network(underlying: sanitized)
        }
        pendingUpdate?.finish(.failure(pendingError))
        for pendingAck in pendingAcks {
            pendingAck.finish(.failure(pendingError))
        }
        if wasClosed || Task.isCancelled || isNormalClosure(error) {
            outputContinuation.finish()
        } else {
            outputContinuation.finish(throwing: pendingError)
        }
    }

    private static func isNormalClosure(_ error: any Error) -> Bool {
        guard let transportError = error as? WebSocketTransportError else { return false }
        if case .connectionClosed(let code, _) = transportError {
            return code == 1000
        }
        return false
    }

    private static func contentFilteredReason(_ error: any Error, secrets: [String]) -> String? {
        guard let transportError = error as? WebSocketTransportError,
              case .connectionClosed(let code, let reason) = transportError,
              code == 1007
        else { return nil }
        return SecretRedactor.redact(reason, secrets: secrets)
    }

    private func mapTransportError(_ error: any Error) -> RealtimeError {
        if let realtimeError = error as? RealtimeError {
            return realtimeError
        }
        if let reason = Self.contentFilteredReason(error, secrets: redactionSecrets) {
            return .contentFiltered(reason: reason)
        }
        if let transportError = error as? WebSocketTransportError,
           case .httpRejected(let statusCode, _) = transportError
        {
            switch statusCode {
            case 401, 403:
                return .authFailed
            case 429:
                return .rateLimited
            default:
                break
            }
        }
        return .network(underlying: sanitizedErrorDescription(error))
    }

    private func sanitizedErrorDescription(_ error: any Error) -> String {
        SecretRedactor.sanitizedErrorMessage(error, secrets: redactionSecrets)
    }
}
