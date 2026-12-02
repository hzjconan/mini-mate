import Foundation
import MMCore
import MMSecurity

/// DEBUG 临时诊断：TTS 网络探针事件类型。根因确认并修复后应移除。
public enum TTSNetworkProbeEventKind: String, Codable, Sendable, Equatable {
    case runStart = "run_start"
    case connect
    case ready
    case batch
    case close
    case summary
    case runEnd = "run_end"
}

/// One line in the probe JSONL log. Optional fields are omitted when absent.
/// All strings entering `error`/`endReason` are redacted at the probe boundary.
public struct TTSNetworkProbeEvent: Codable, Sendable, Equatable {
    public var event: TTSNetworkProbeEventKind
    public var timestampMs: Double
    public var driverID: String?
    public var endpointHost: String?
    public var connectionIndex: Int?
    public var connectionCount: Int?
    public var batchesPerConnection: Int?
    public var batchIndex: Int?
    /// Attempted batch count on summary events; `plannedBatchCount` is emitted separately.
    public var batchCount: Int?
    public var plannedBatchCount: Int?
    public var testTextCharacterCount: Int?
    public var connectTotalMs: Double?
    public var readyMs: Double?
    public var firstAudioMs: Double?
    public var firstFlushFinalMs: Double?
    public var secondFlushFinalMs: Double?
    public var audioEvents: Int?
    public var audioBytes: Int?
    public var alignmentEvents: Int?
    public var batchCompleteMs: Double?
    public var endReason: String?
    public var closeFinalMs: Double?
    public var attemptedConnectionCount: Int?
    public var completedConnectionCount: Int?
    public var completedBatchCount: Int?
    public var firstBatchFirstAudioMedianMs: Double?
    public var warmBatchFirstAudioMedianMs: Double?
    public var readyMedianMs: Double?
    public var connectMedianMs: Double?
    public var durationMs: Double?
    public var success: Bool?
    public var error: String?

    private enum CodingKeys: String, CodingKey {
        case event
        case timestampMs = "timestamp_ms"
        case driverID = "driver_id"
        case endpointHost = "endpoint_host"
        case connectionIndex = "connection_index"
        case connectionCount = "connection_count"
        case batchesPerConnection = "batches_per_connection"
        case batchIndex = "batch_index"
        case batchCount = "batch_count"
        case plannedBatchCount = "planned_batch_count"
        case testTextCharacterCount = "test_text_character_count"
        case connectTotalMs = "connect_total_ms"
        case readyMs = "ready_ms"
        case firstAudioMs = "first_audio_ms"
        case firstFlushFinalMs = "first_flush_final_ms"
        case secondFlushFinalMs = "second_flush_final_ms"
        case audioEvents = "audio_events"
        case audioBytes = "audio_bytes"
        case alignmentEvents = "alignment_events"
        case batchCompleteMs = "batch_complete_ms"
        case endReason = "end_reason"
        case closeFinalMs = "close_final_ms"
        case attemptedConnectionCount = "attempted_connection_count"
        case completedConnectionCount = "completed_connection_count"
        case completedBatchCount = "completed_batch_count"
        case firstBatchFirstAudioMedianMs = "first_batch_first_audio_median_ms"
        case warmBatchFirstAudioMedianMs = "warm_batch_first_audio_median_ms"
        case readyMedianMs = "ready_median_ms"
        case connectMedianMs = "connect_median_ms"
        case durationMs = "duration_ms"
        case success
        case error
    }

    public init(
        event: TTSNetworkProbeEventKind,
        timestampMs: Double,
        driverID: String? = nil,
        endpointHost: String? = nil,
        connectionIndex: Int? = nil,
        connectionCount: Int? = nil,
        batchesPerConnection: Int? = nil,
        batchIndex: Int? = nil,
        batchCount: Int? = nil,
        plannedBatchCount: Int? = nil,
        testTextCharacterCount: Int? = nil,
        connectTotalMs: Double? = nil,
        readyMs: Double? = nil,
        firstAudioMs: Double? = nil,
        firstFlushFinalMs: Double? = nil,
        secondFlushFinalMs: Double? = nil,
        audioEvents: Int? = nil,
        audioBytes: Int? = nil,
        alignmentEvents: Int? = nil,
        batchCompleteMs: Double? = nil,
        endReason: String? = nil,
        closeFinalMs: Double? = nil,
        attemptedConnectionCount: Int? = nil,
        completedConnectionCount: Int? = nil,
        completedBatchCount: Int? = nil,
        firstBatchFirstAudioMedianMs: Double? = nil,
        warmBatchFirstAudioMedianMs: Double? = nil,
        readyMedianMs: Double? = nil,
        connectMedianMs: Double? = nil,
        durationMs: Double? = nil,
        success: Bool? = nil,
        error: String? = nil
    ) {
        self.event = event
        self.timestampMs = timestampMs
        self.driverID = driverID
        self.endpointHost = endpointHost
        self.connectionIndex = connectionIndex
        self.connectionCount = connectionCount
        self.batchesPerConnection = batchesPerConnection
        self.batchIndex = batchIndex
        self.batchCount = batchCount
        self.plannedBatchCount = plannedBatchCount
        self.testTextCharacterCount = testTextCharacterCount
        self.connectTotalMs = connectTotalMs
        self.readyMs = readyMs
        self.firstAudioMs = firstAudioMs
        self.firstFlushFinalMs = firstFlushFinalMs
        self.secondFlushFinalMs = secondFlushFinalMs
        self.audioEvents = audioEvents
        self.audioBytes = audioBytes
        self.alignmentEvents = alignmentEvents
        self.batchCompleteMs = batchCompleteMs
        self.endReason = endReason
        self.closeFinalMs = closeFinalMs
        self.attemptedConnectionCount = attemptedConnectionCount
        self.completedConnectionCount = completedConnectionCount
        self.completedBatchCount = completedBatchCount
        self.firstBatchFirstAudioMedianMs = firstBatchFirstAudioMedianMs
        self.warmBatchFirstAudioMedianMs = warmBatchFirstAudioMedianMs
        self.readyMedianMs = readyMedianMs
        self.connectMedianMs = connectMedianMs
        self.durationMs = durationMs
        self.success = success
        self.error = error
    }

    /// Replaces non-finite floating-point fields with nil so JSONL encoding stays total.
    public func sanitizingNonFiniteValues() -> TTSNetworkProbeEvent {
        var copy = self
        func finite(_ value: Double?) -> Double? {
            guard let value, value.isFinite else { return nil }
            return value
        }
        copy.timestampMs = finite(copy.timestampMs) ?? 0
        copy.connectTotalMs = finite(copy.connectTotalMs)
        copy.readyMs = finite(copy.readyMs)
        copy.firstAudioMs = finite(copy.firstAudioMs)
        copy.firstFlushFinalMs = finite(copy.firstFlushFinalMs)
        copy.secondFlushFinalMs = finite(copy.secondFlushFinalMs)
        copy.batchCompleteMs = finite(copy.batchCompleteMs)
        copy.closeFinalMs = finite(copy.closeFinalMs)
        copy.firstBatchFirstAudioMedianMs = finite(copy.firstBatchFirstAudioMedianMs)
        copy.warmBatchFirstAudioMedianMs = finite(copy.warmBatchFirstAudioMedianMs)
        copy.readyMedianMs = finite(copy.readyMedianMs)
        copy.connectMedianMs = finite(copy.connectMedianMs)
        copy.durationMs = finite(copy.durationMs)
        return copy
    }

    /// Encodes events as deterministic snake_case JSON Lines. Events that somehow fail
    /// encoding are omitted rather than allowing diagnostics to crash the caller.
    public static func jsonl(for events: [TTSNetworkProbeEvent]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let lines = events.compactMap { event -> String? in
            guard let data = try? encoder.encode(event.sanitizingNonFiniteValues()) else {
                return nil
            }
            return String(decoding: data, as: UTF8.self)
        }
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Aggregate medians derived only from already-redacted probe events.
public struct TTSNetworkProbeSummary: Sendable, Equatable {
    public let connectionCount: Int
    public let batchesPerConnection: Int
    public let attemptedConnectionCount: Int
    public let completedConnectionCount: Int
    /// Number of batch events actually attempted. Planned count is available as
    /// `plannedBatchCount`; keeping these separate prevents a partial run from looking complete.
    public let batchCount: Int
    public let plannedBatchCount: Int
    public let completedBatchCount: Int
    public let firstBatchFirstAudioMedianMs: Double?
    public let warmBatchFirstAudioMedianMs: Double?
    public let readyMedianMs: Double?
    public let connectMedianMs: Double?

    public init(events: [TTSNetworkProbeEvent]) {
        let runStart = events.first { $0.event == .runStart }
        self.connectionCount = runStart?.connectionCount ?? 0
        self.batchesPerConnection = runStart?.batchesPerConnection ?? 0

        let connectEvents = events.filter { $0.event == .connect }
        self.attemptedConnectionCount = connectEvents.count

        let batchEvents = events.filter { $0.event == .batch }
        self.batchCount = batchEvents.count
        self.plannedBatchCount = self.connectionCount * self.batchesPerConnection
        self.completedBatchCount = batchEvents.filter { $0.success == true }.count

        var successfulBatchesByConnection: [Int: Int] = [:]
        for batch in batchEvents where batch.success == true {
            guard let index = batch.connectionIndex else { continue }
            successfulBatchesByConnection[index, default: 0] += 1
        }
        let plannedBatchesPerConnection = self.batchesPerConnection
        if plannedBatchesPerConnection == 0 {
            self.completedConnectionCount = connectEvents.filter { $0.success == true }.count
        } else {
            self.completedConnectionCount = successfulBatchesByConnection.values
                .filter { $0 >= plannedBatchesPerConnection }
                .count
        }

        self.firstBatchFirstAudioMedianMs = Self.median(
            batchEvents
                .filter { $0.batchIndex == 0 }
                .compactMap(\.firstAudioMs)
        )
        self.warmBatchFirstAudioMedianMs = Self.median(
            batchEvents
                .filter { ($0.batchIndex ?? 0) > 0 }
                .compactMap(\.firstAudioMs)
        )
        self.readyMedianMs = Self.median(
            events
                .filter { $0.event == .ready }
                .compactMap(\.readyMs)
        )
        self.connectMedianMs = Self.median(connectEvents.compactMap(\.connectTotalMs))
    }

    /// Compact one-line display used by the DEBUG panel.
    public var compactText: String {
        "连接 \(completedConnectionCount)/\(connectionCount)（尝试 \(attemptedConnectionCount)）"
            + " · 批次 \(completedBatchCount)/\(plannedBatchCount)（尝试 \(batchCount)）"
            + " · 首批 \(Self.formatMilliseconds(firstBatchFirstAudioMedianMs))"
            + " · 热批 \(Self.formatMilliseconds(warmBatchFirstAudioMedianMs))"
            + " · ready \(Self.formatMilliseconds(readyMedianMs))"
            + " · connect \(Self.formatMilliseconds(connectMedianMs))"
    }

    static func median(_ values: [Double]) -> Double? {
        let finiteValues = values.filter(\.isFinite).sorted()
        guard !finiteValues.isEmpty else { return nil }
        let middle = finiteValues.count / 2
        if finiteValues.count % 2 == 1 {
            return finiteValues[middle]
        }
        return (finiteValues[middle - 1] + finiteValues[middle]) / 2.0
    }

    private static func formatMilliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f ms", value)
    }
}

/// Probe tunables. Counts are intentionally injectable so tests can run a single
/// connection/batch without any real network access.
public struct TTSNetworkProbeConfiguration: Sendable, Equatable {
    public static let defaultTestText = "你好，这是一段网络测试。"

    public var connectionCount: Int
    public var batchesPerConnection: Int
    public var testText: String
    public var connectTimeout: Duration
    public var readyTimeout: Duration
    public var batchTimeout: Duration
    public var closeTimeout: Duration
    public var trailingAlignmentGrace: Duration

    public init(
        connectionCount: Int = 2,
        batchesPerConnection: Int = 3,
        testText: String = TTSNetworkProbeConfiguration.defaultTestText,
        connectTimeout: Duration = .seconds(10),
        readyTimeout: Duration = .seconds(10),
        batchTimeout: Duration = .seconds(20),
        closeTimeout: Duration = .seconds(5),
        trailingAlignmentGrace: Duration = .milliseconds(700)
    ) {
        self.connectionCount = connectionCount
        self.batchesPerConnection = batchesPerConnection
        self.testText = testText
        self.connectTimeout = connectTimeout
        self.readyTimeout = readyTimeout
        self.batchTimeout = batchTimeout
        self.closeTimeout = closeTimeout
        self.trailingAlignmentGrace = trailingAlignmentGrace
    }

    /// Bounds malformed inputs instead of crashing or hanging diagnostics. A zero count
    /// is representable for tests and produces a run with no connection attempts.
    public func normalized() -> TTSNetworkProbeConfiguration {
        var copy = self
        copy.connectionCount = min(20, max(0, connectionCount))
        copy.batchesPerConnection = min(20, max(0, batchesPerConnection))
        if testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.testText = Self.defaultTestText
        }
        copy.connectTimeout = Self.clampedTimeout(connectTimeout)
        copy.readyTimeout = Self.clampedTimeout(readyTimeout)
        copy.batchTimeout = Self.clampedTimeout(batchTimeout)
        copy.closeTimeout = Self.clampedTimeout(closeTimeout)
        copy.trailingAlignmentGrace = Self.clampedTimeout(trailingAlignmentGrace)
        return copy
    }

    private static func clampedTimeout(_ duration: Duration) -> Duration {
        let components = duration.components
        let seconds = TimeInterval(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
        guard seconds.isFinite, seconds > 0 else { return .milliseconds(1) }
        return seconds <= 120 ? duration : .seconds(120)
    }
}

public enum TTSNetworkProbeError: Error, Sendable, Equatable, LocalizedError {
    case unsupportedDriver
    case invalidConfiguration(String)
    case timeout(stage: String)
    case serverError(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedDriver:
            return "TTS network probe currently supports only the configured Doubao TTS driver"
        case .invalidConfiguration(let message):
            return message
        case .timeout(let stage):
            return "TTS network probe timed out during \(stage)"
        case .serverError(let message):
            return message
        }
    }
}

public struct TTSNetworkProbeResult: Sendable, Equatable {
    public let events: [TTSNetworkProbeEvent]
    public let summary: TTSNetworkProbeSummary
    public let jsonl: String
    public let succeeded: Bool
    public let errorMessage: String?

    public init(
        events: [TTSNetworkProbeEvent],
        summary: TTSNetworkProbeSummary,
        jsonl: String,
        succeeded: Bool,
        errorMessage: String?
    ) {
        self.events = events
        self.summary = summary
        self.jsonl = jsonl
        self.succeeded = succeeded
        self.errorMessage = errorMessage
    }
}

/// Independent TTS network probe runner. It opens diagnostic WebSocket connections of
/// its own and never shares, stops, or reuses the conversation engine's TTS connection.
///
/// DEBUG 临时诊断：根因确认并修复后应移除。
public struct TTSNetworkProbe: Sendable {
    private struct Target: Sendable {
        let endpoint: URL
        let endpointHost: String?
        let modelID: String
        let primarySecret: String
    }

    private let transport: any WebSocketTransport
    private let clock: any MMCore.Clock
    private let configuration: TTSNetworkProbeConfiguration

    public init(
        transport: any WebSocketTransport = URLSessionWebSocketTransport(),
        clock: any MMCore.Clock = SystemClock(),
        configuration: TTSNetworkProbeConfiguration = TTSNetworkProbeConfiguration()
    ) {
        self.transport = transport
        self.clock = clock
        self.configuration = configuration
    }

    /// Runs the probe. This API intentionally returns a result instead of throwing so
    /// partial network evidence is preserved even when one connection or batch fails.
    public func run(
        profile: ProviderProfile,
        credentials: ProviderCredentials?
    ) async -> TTSNetworkProbeResult {
        let config = configuration.normalized()
        let runStartedAt = clock.now
        var events: [TTSNetworkProbeEvent] = [
            makeEvent(
                .runStart,
                connectionCount: config.connectionCount,
                batchesPerConnection: config.batchesPerConnection,
                testTextCharacterCount: config.testText.count
            )
        ]

        let target: Target
        do {
            target = try Self.makeTarget(profile: profile, credentials: credentials)
            events[0].driverID = DoubaoTTSDriver.driverID
            events[0].endpointHost = target.endpointHost
        } catch {
            let message = sanitized(error, secrets: [credentials?.primarySecret ?? ""])
            return finishRun(events: events, startedAt: runStartedAt, errorMessage: message)
        }

        let emotionMapping = (try? TTSEmotionMapping.loadBundled(for: DoubaoTTSDriver.driverID))
            ?? DoubaoTTSDriver.fallbackEmotionMapping
        let sessionControl = DoubaoTTSProtocol.voiceControl(from: emotionMapping.params(for: .neutral))
        var firstError: String?

        for connectionIndex in 0..<config.connectionCount {
            if Task.isCancelled {
                firstError = firstError ?? "cancelled"
                break
            }
            let connectionEvents = await runConnection(
                index: connectionIndex,
                target: target,
                sessionControl: sessionControl,
                config: config
            )
            events.append(contentsOf: connectionEvents)
            if firstError == nil {
                firstError = connectionEvents.compactMap(\.error).first
            }
        }

        if Task.isCancelled {
            firstError = firstError ?? "cancelled"
        }
        return finishRun(events: events, startedAt: runStartedAt, errorMessage: firstError)
    }

    private static func makeTarget(
        profile: ProviderProfile,
        credentials: ProviderCredentials?
    ) throws -> Target {
        guard profile.driverID == DoubaoTTSDriver.driverID else {
            throw TTSNetworkProbeError.unsupportedDriver
        }
        let secret = credentials?.primarySecret.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !secret.isEmpty else {
            throw TTSNetworkProbeError.invalidConfiguration("doubao-tts probe requires a primary API key")
        }
        guard let modelID = profile.modelName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !modelID.isEmpty
        else {
            throw TTSNetworkProbeError.invalidConfiguration("doubao-tts probe requires a non-empty profile.modelName for model_id")
        }

        do {
            let endpoint = try DoubaoTTSProtocol.makeWebSocketURL(
                serviceBase: profile.customEndpoint ?? "",
                voiceID: profile.voiceID ?? ""
            )
            return Target(
                endpoint: endpoint,
                endpointHost: endpoint.host,
                modelID: modelID,
                primarySecret: secret
            )
        } catch {
            let message = SecretRedactor.sanitizedErrorMessage(error, secrets: [secret])
            throw TTSNetworkProbeError.invalidConfiguration(message)
        }
    }

    private func runConnection(
        index: Int,
        target: Target,
        sessionControl: DoubaoTTSVoiceControl,
        config: TTSNetworkProbeConfiguration
    ) async -> [TTSNetworkProbeEvent] {
        var events: [TTSNetworkProbeEvent] = []
        let secrets = [target.primarySecret]
        let connectStartedAt = clock.now
        let connection: any WebSocketConnection

        let transport = self.transport
        do {
            connection = try await Self.withTimeout(config.connectTimeout, stage: "connect", clock: clock) {
                try await transport.connect(
                    url: target.endpoint,
                    headers: ["X-Api-Key": target.primarySecret]
                )
            }
            events.append(makeEvent(
                .connect,
                driverID: DoubaoTTSDriver.driverID,
                endpointHost: target.endpointHost,
                connectionIndex: index,
                connectionCount: config.connectionCount,
                connectTotalMs: elapsedMilliseconds(since: connectStartedAt),
                success: true
            ))
        } catch {
            events.append(makeEvent(
                .connect,
                driverID: DoubaoTTSDriver.driverID,
                endpointHost: target.endpointHost,
                connectionIndex: index,
                connectionCount: config.connectionCount,
                connectTotalMs: elapsedMilliseconds(since: connectStartedAt),
                endReason: "connect_failed",
                success: false,
                error: sanitized(error, secrets: secrets)
            ))
            return events
        }

        var readySucceeded = false
        let readyStartedAt = clock.now
        do {
            try await performReadyHandshake(
                connection: connection,
                modelID: target.modelID,
                sessionControl: sessionControl,
                secrets: secrets,
                timeout: config.readyTimeout
            )
            events.append(makeEvent(
                .ready,
                driverID: DoubaoTTSDriver.driverID,
                endpointHost: target.endpointHost,
                connectionIndex: index,
                connectionCount: config.connectionCount,
                readyMs: elapsedMilliseconds(since: readyStartedAt),
                success: true
            ))
            readySucceeded = true
        } catch {
            events.append(makeEvent(
                .ready,
                driverID: DoubaoTTSDriver.driverID,
                endpointHost: target.endpointHost,
                connectionIndex: index,
                connectionCount: config.connectionCount,
                readyMs: elapsedMilliseconds(since: readyStartedAt),
                endReason: "ready_failed",
                success: false,
                error: sanitized(error, secrets: secrets)
            ))
        }

        if readySucceeded {
            for batchIndex in 0..<config.batchesPerConnection {
                if Task.isCancelled { break }
                let batchEvent = await runBatch(
                    connection: connection,
                    connectionIndex: index,
                    batchIndex: batchIndex,
                    target: target,
                    config: config
                )
                events.append(batchEvent)
                if batchEvent.success != true {
                    break
                }
            }
        }

        let closeEvent = await performClose(
            connection: connection,
            connectionIndex: index,
            target: target,
            config: config
        )
        events.append(closeEvent)
        await connection.close(code: 1000, reason: "tts network probe complete")
        return events
    }

    private func performReadyHandshake(
        connection: any WebSocketConnection,
        modelID: String,
        sessionControl: DoubaoTTSVoiceControl,
        secrets: [String],
        timeout: Duration
    ) async throws {
        try await Self.withTimeout(timeout, stage: "ready", clock: clock) {
            try await connection.send(.text(DoubaoTTSProtocol.makeInitFrame(
                modelID: modelID,
                control: sessionControl
            )))
            while true {
                let incoming = try await connection.receive()
                guard case .text(let rawText) = incoming else { continue }
                switch DoubaoTTSProtocol.decodeInboundFrame(rawText, secrets: secrets) {
                case .ready:
                    return
                case .serverError(let code, let message, let param, let requestID):
                    throw TTSNetworkProbeError.serverError(Self.formatServerError(
                        code: code,
                        message: message,
                        param: param,
                        requestID: requestID
                    ))
                case .malformed(let reason):
                    throw TTSNetworkProbeError.serverError("malformed server frame during init: \(reason)")
                case .final:
                    throw TTSNetworkProbeError.serverError("session finalized before ready")
                case .audio, .alignment:
                    throw TTSNetworkProbeError.serverError("server sent media before ready")
                case .ignored:
                    continue
                }
            }
        }
    }

    private func runBatch(
        connection: any WebSocketConnection,
        connectionIndex: Int,
        batchIndex: Int,
        target: Target,
        config: TTSNetworkProbeConfiguration
    ) async -> TTSNetworkProbeEvent {
        let secrets = [target.primarySecret]
        let batchStartedAt = clock.now
        let batchDeadline = batchStartedAt.addingTimeInterval(Self.seconds(config.batchTimeout))
        var firstAudioMs: Double?
        var firstFlushFinalMs: Double?
        var secondFlushFinalMs: Double?
        var audioEvents = 0
        var audioBytes = 0
        var alignmentEvents = 0
        var flushedFinalCount = 0
        var accumulatedAlignmentText = ""
        var alignmentCoverageComplete = false
        let alignmentTargetKey = DoubaoTTSProtocol.alignmentCoverageKey(config.testText)
        var endReason = "error"
        var succeeded = false
        var errorText: String?

        do {
            try await sendWithTimeout(
                connection: connection,
                message: .text(DoubaoTTSProtocol.makeTextFrame(content: config.testText)),
                timeout: config.batchTimeout,
                stage: "batch_text_send"
            )
            try await sendWithTimeout(
                connection: connection,
                message: .text(DoubaoTTSProtocol.makeFlushFrame()),
                timeout: config.batchTimeout,
                stage: "first_flush_send"
            )
            try await sendWithTimeout(
                connection: connection,
                message: .text(DoubaoTTSProtocol.makeFlushFrame()),
                timeout: config.batchTimeout,
                stage: "second_flush_send"
            )

            var trailingAlignmentDeadline: Date?
            receiveLoop: while true {
                let now = clock.now
                var remainingSeconds = batchDeadline.timeIntervalSince(now)
                if let trailingAlignmentDeadline {
                    remainingSeconds = min(remainingSeconds, trailingAlignmentDeadline.timeIntervalSince(now))
                }
                if remainingSeconds <= 0 {
                    if secondFlushFinalMs != nil {
                        endReason = alignmentEvents == 0
                            ? "alignment_timeout"
                            : "alignment_incomplete_after_second_flush_final"
                        throw TTSNetworkProbeError.timeout(stage: "alignment")
                    }
                    throw TTSNetworkProbeError.timeout(stage: "batch")
                }

                let incoming = try await Self.withTimeout(
                    Self.duration(forSeconds: remainingSeconds),
                    stage: "batch_receive",
                    clock: clock
                ) {
                    try await connection.receive()
                }
                guard case .text(let rawText) = incoming else {
                    continue
                }

                switch DoubaoTTSProtocol.decodeInboundFrame(rawText, secrets: secrets) {
                case .ready, .ignored:
                    continue

                case .audio(let bytes):
                    audioEvents += 1
                    audioBytes += bytes.count
                    if firstAudioMs == nil {
                        firstAudioMs = elapsedMilliseconds(since: batchStartedAt)
                    }

                case .alignment(let alignment):
                    alignmentEvents += 1
                    // Match the production barrier semantics: one batch may be split into
                    // multiple alignment segments, and only their accumulated whitespace-insensitive
                    // coverage of the exact text sent in this batch can complete the barrier.
                    accumulatedAlignmentText += alignment.segmentText
                    if !alignmentCoverageComplete,
                       DoubaoTTSProtocol.alignmentCoverageKey(accumulatedAlignmentText) == alignmentTargetKey
                    {
                        alignmentCoverageComplete = true
                    }
                    if alignmentCoverageComplete && flushedFinalCount >= 2 {
                        endReason = "double_flush_final_and_alignment_complete"
                        succeeded = true
                        break receiveLoop
                    }

                case .final(let reason):
                    if reason == DoubaoTTSProtocol.flushedFinalReason {
                        flushedFinalCount += 1
                        if flushedFinalCount == 1 {
                            firstFlushFinalMs = elapsedMilliseconds(since: batchStartedAt)
                        } else if flushedFinalCount == 2 {
                            secondFlushFinalMs = elapsedMilliseconds(since: batchStartedAt)
                            if !alignmentCoverageComplete {
                                trailingAlignmentDeadline = clock.now.addingTimeInterval(
                                    Self.seconds(config.trailingAlignmentGrace)
                                )
                            }
                        }
                        if alignmentCoverageComplete && flushedFinalCount >= 2 {
                            endReason = "double_flush_final_and_alignment_complete"
                            succeeded = true
                            break receiveLoop
                        }
                    } else if reason == DoubaoTTSProtocol.closedFinalReason {
                        throw TTSNetworkProbeError.serverError("session closed before batch completed")
                    }

                case .serverError(let code, let message, let param, let requestID):
                    throw TTSNetworkProbeError.serverError(Self.formatServerError(
                        code: code,
                        message: message,
                        param: param,
                        requestID: requestID
                    ))

                case .malformed(let reason):
                    throw TTSNetworkProbeError.serverError("malformed server frame during batch: \(reason)")
                }
            }
        } catch {
            if secondFlushFinalMs != nil && !alignmentCoverageComplete {
                if endReason == "error" {
                    endReason = alignmentEvents == 0
                        ? "alignment_timeout"
                        : "alignment_incomplete_after_second_flush_final"
                }
            } else {
                endReason = "error"
            }
            errorText = sanitized(error, secrets: secrets)
        }

        return makeEvent(
            .batch,
            driverID: DoubaoTTSDriver.driverID,
            endpointHost: target.endpointHost,
            connectionIndex: connectionIndex,
            connectionCount: config.connectionCount,
            batchesPerConnection: config.batchesPerConnection,
            batchIndex: batchIndex,
            firstAudioMs: firstAudioMs,
            firstFlushFinalMs: firstFlushFinalMs,
            secondFlushFinalMs: secondFlushFinalMs,
            audioEvents: audioEvents,
            audioBytes: audioBytes,
            alignmentEvents: alignmentEvents,
            batchCompleteMs: elapsedMilliseconds(since: batchStartedAt),
            endReason: endReason,
            success: succeeded,
            error: errorText
        )
    }

    private func performClose(
        connection: any WebSocketConnection,
        connectionIndex: Int,
        target: Target,
        config: TTSNetworkProbeConfiguration
    ) async -> TTSNetworkProbeEvent {
        let secrets = [target.primarySecret]
        let closeStartedAt = clock.now
        let deadline = closeStartedAt.addingTimeInterval(Self.seconds(config.closeTimeout))
        var closeFinalMs: Double?
        var succeeded = false
        var errorText: String?

        do {
            try await sendWithTimeout(
                connection: connection,
                message: .text(DoubaoTTSProtocol.makeCloseFrame()),
                timeout: config.closeTimeout,
                stage: "close_send"
            )
            closeLoop: while true {
                let remainingSeconds = deadline.timeIntervalSince(clock.now)
                guard remainingSeconds > 0 else {
                    throw TTSNetworkProbeError.timeout(stage: "close")
                }
                let incoming = try await Self.withTimeout(
                    Self.duration(forSeconds: remainingSeconds),
                    stage: "close_receive",
                    clock: clock
                ) {
                    try await connection.receive()
                }
                guard case .text(let rawText) = incoming else {
                    continue
                }
                switch DoubaoTTSProtocol.decodeInboundFrame(rawText, secrets: secrets) {
                case .final(let reason):
                    if reason == DoubaoTTSProtocol.closedFinalReason {
                        closeFinalMs = elapsedMilliseconds(since: closeStartedAt)
                        succeeded = true
                        break closeLoop
                    }
                case .serverError(let code, let message, let param, let requestID):
                    throw TTSNetworkProbeError.serverError(Self.formatServerError(
                        code: code,
                        message: message,
                        param: param,
                        requestID: requestID
                    ))
                case .ready, .audio, .alignment, .ignored, .malformed:
                    continue
                }
            }
        } catch {
            errorText = sanitized(error, secrets: secrets)
        }

        return makeEvent(
            .close,
            driverID: DoubaoTTSDriver.driverID,
            endpointHost: target.endpointHost,
            connectionIndex: connectionIndex,
            connectionCount: config.connectionCount,
            endReason: succeeded ? "closed_final" : "close_incomplete",
            closeFinalMs: closeFinalMs,
            success: succeeded,
            error: errorText
        )
    }

    private func sendWithTimeout(
        connection: any WebSocketConnection,
        message: WebSocketMessage,
        timeout: Duration,
        stage: String
    ) async throws {
        try await Self.withTimeout(timeout, stage: stage, clock: clock) {
            try await connection.send(message)
        }
    }

    private func finishRun(
        events: [TTSNetworkProbeEvent],
        startedAt: Date,
        errorMessage: String?
    ) -> TTSNetworkProbeResult {
        var allEvents = events
        let summary = TTSNetworkProbeSummary(events: events)
        allEvents.append(makeEvent(
            .summary,
            driverID: events.first?.driverID,
            endpointHost: events.first?.endpointHost,
            connectionCount: summary.connectionCount,
            batchesPerConnection: summary.batchesPerConnection,
            batchCount: summary.batchCount,
            plannedBatchCount: summary.plannedBatchCount,
            attemptedConnectionCount: summary.attemptedConnectionCount,
            completedConnectionCount: summary.completedConnectionCount,
            completedBatchCount: summary.completedBatchCount,
            firstBatchFirstAudioMedianMs: summary.firstBatchFirstAudioMedianMs,
            warmBatchFirstAudioMedianMs: summary.warmBatchFirstAudioMedianMs,
            readyMedianMs: summary.readyMedianMs,
            connectMedianMs: summary.connectMedianMs
        ))
        allEvents.append(makeEvent(
            .runEnd,
            driverID: events.first?.driverID,
            endpointHost: events.first?.endpointHost,
            durationMs: elapsedMilliseconds(since: startedAt),
            success: errorMessage == nil,
            error: errorMessage
        ))
        return TTSNetworkProbeResult(
            events: allEvents,
            summary: summary,
            jsonl: TTSNetworkProbeEvent.jsonl(for: allEvents),
            succeeded: errorMessage == nil,
            errorMessage: errorMessage
        )
    }

    private func makeEvent(
        _ kind: TTSNetworkProbeEventKind,
        driverID: String? = nil,
        endpointHost: String? = nil,
        connectionIndex: Int? = nil,
        connectionCount: Int? = nil,
        batchesPerConnection: Int? = nil,
        batchIndex: Int? = nil,
        batchCount: Int? = nil,
        plannedBatchCount: Int? = nil,
        testTextCharacterCount: Int? = nil,
        connectTotalMs: Double? = nil,
        readyMs: Double? = nil,
        firstAudioMs: Double? = nil,
        firstFlushFinalMs: Double? = nil,
        secondFlushFinalMs: Double? = nil,
        audioEvents: Int? = nil,
        audioBytes: Int? = nil,
        alignmentEvents: Int? = nil,
        batchCompleteMs: Double? = nil,
        endReason: String? = nil,
        closeFinalMs: Double? = nil,
        attemptedConnectionCount: Int? = nil,
        completedConnectionCount: Int? = nil,
        completedBatchCount: Int? = nil,
        firstBatchFirstAudioMedianMs: Double? = nil,
        warmBatchFirstAudioMedianMs: Double? = nil,
        readyMedianMs: Double? = nil,
        connectMedianMs: Double? = nil,
        durationMs: Double? = nil,
        success: Bool? = nil,
        error: String? = nil
    ) -> TTSNetworkProbeEvent {
        TTSNetworkProbeEvent(
            event: kind,
            timestampMs: clock.now.timeIntervalSince1970 * 1000,
            driverID: driverID,
            endpointHost: endpointHost,
            connectionIndex: connectionIndex,
            connectionCount: connectionCount,
            batchesPerConnection: batchesPerConnection,
            batchIndex: batchIndex,
            batchCount: batchCount,
            plannedBatchCount: plannedBatchCount,
            testTextCharacterCount: testTextCharacterCount,
            connectTotalMs: connectTotalMs,
            readyMs: readyMs,
            firstAudioMs: firstAudioMs,
            firstFlushFinalMs: firstFlushFinalMs,
            secondFlushFinalMs: secondFlushFinalMs,
            audioEvents: audioEvents,
            audioBytes: audioBytes,
            alignmentEvents: alignmentEvents,
            batchCompleteMs: batchCompleteMs,
            endReason: endReason,
            closeFinalMs: closeFinalMs,
            attemptedConnectionCount: attemptedConnectionCount,
            completedConnectionCount: completedConnectionCount,
            completedBatchCount: completedBatchCount,
            firstBatchFirstAudioMedianMs: firstBatchFirstAudioMedianMs,
            warmBatchFirstAudioMedianMs: warmBatchFirstAudioMedianMs,
            readyMedianMs: readyMedianMs,
            connectMedianMs: connectMedianMs,
            durationMs: durationMs,
            success: success,
            error: error
        )
    }

    private static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        stage: String,
        clock: any MMCore.Clock,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await clock.sleep(for: timeout)
                throw TTSNetworkProbeError.timeout(stage: stage)
            }
            do {
                guard let result = try await group.next() else {
                    throw TTSNetworkProbeError.timeout(stage: stage)
                }
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    private static func formatServerError(
        code: String?,
        message: String,
        param: String?,
        requestID: String?
    ) -> String {
        var parts: [String] = []
        if let code, !code.isEmpty {
            parts.append("code \(code)")
        }
        parts.append(message)
        if let param, !param.isEmpty {
            parts.append("param \(param)")
        }
        if let requestID, !requestID.isEmpty {
            parts.append("request_id \(requestID)")
        }
        return parts.joined(separator: " · ")
    }

    private func elapsedMilliseconds(since start: Date) -> Double {
        let value = clock.now.timeIntervalSince(start) * 1000
        guard value.isFinite, value >= 0 else { return 0 }
        return (value * 10).rounded() / 10
    }

    private func sanitized(_ error: any Error, secrets: [String]) -> String {
        if error is CancellationError {
            return "cancelled"
        }
        return SecretRedactor.redact(
            SecretRedactor.sanitizedErrorMessage(error, secrets: secrets),
            secrets: secrets
        )
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }

    private static func duration(forSeconds seconds: TimeInterval) -> Duration {
        guard seconds.isFinite, seconds > 0 else { return .milliseconds(1) }
        let milliseconds = min(120_000, max(1, Int((seconds * 1000).rounded(.up))))
        return .milliseconds(milliseconds)
    }
}
