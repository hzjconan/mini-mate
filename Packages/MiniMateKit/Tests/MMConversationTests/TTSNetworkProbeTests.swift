import Foundation
import os
import Testing
@testable import MMConversation
@testable import MMCore
@testable import MMSecurity

// MARK: - Offline scripted WebSocket doubles

private enum ProbeExhaustionBehavior: Sendable {
    case closeNormally
    case suspend
}

private final class ProbeScriptedConnection: WebSocketConnection, Sendable {
    private struct State {
        var inbox: [WebSocketMessage]
        var sent: [WebSocketMessage] = []
        var closeCount = 0
    }

    private let behavior: ProbeExhaustionBehavior
    private let state: OSAllocatedUnfairLock<State>

    init(inbox: [WebSocketMessage], behavior: ProbeExhaustionBehavior = .closeNormally) {
        self.behavior = behavior
        self.state = OSAllocatedUnfairLock(initialState: State(inbox: inbox))
    }

    var sentMessages: [WebSocketMessage] {
        state.withLock { $0.sent }
    }

    var closeCount: Int {
        state.withLock { $0.closeCount }
    }

    func send(_ message: WebSocketMessage) async throws {
        state.withLock { $0.sent.append(message) }
    }

    func receive() async throws -> WebSocketMessage {
        let message = state.withLock { s -> WebSocketMessage? in
            guard !s.inbox.isEmpty else { return nil }
            return s.inbox.removeFirst()
        }
        guard let message else {
            switch behavior {
            case .closeNormally:
                throw WebSocketTransportError.connectionClosed(code: 1000, reason: "script exhausted")
            case .suspend:
                // Timeout tests use cancellation-aware sleep instead of a permanently leaked continuation.
                try await Task.sleep(for: .seconds(30))
                throw WebSocketTransportError.connectionClosed(code: 1000, reason: "script exhausted after suspend")
            }
        }
        return message
    }

    func close(code: Int, reason: String?) async {
        state.withLock { $0.closeCount += 1 }
    }
}

private final class ProbeScriptedTransport: WebSocketTransport, Sendable {
    struct ConnectRecord: Sendable {
        let url: URL
        let headers: [String: String]
    }

    private struct State {
        var scripts: [[WebSocketMessage]]
        var connections: [ProbeScriptedConnection] = []
        var connectRecords: [ConnectRecord] = []
    }

    private let behavior: ProbeExhaustionBehavior
    private let state: OSAllocatedUnfairLock<State>

    init(scripts: [[WebSocketMessage]], behavior: ProbeExhaustionBehavior = .closeNormally) {
        self.behavior = behavior
        self.state = OSAllocatedUnfairLock(initialState: State(scripts: scripts))
    }

    var connectRecords: [ConnectRecord] {
        state.withLock { $0.connectRecords }
    }

    func connection(at index: Int) -> ProbeScriptedConnection? {
        state.withLock { s in
            guard s.connections.indices.contains(index) else { return nil }
            return s.connections[index]
        }
    }

    func connect(url: URL, headers: [String: String]) async throws -> any WebSocketConnection {
        state.withLock { s -> ProbeScriptedConnection in
            s.connectRecords.append(ConnectRecord(url: url, headers: headers))
            let script = s.scripts.isEmpty ? [] : s.scripts.removeFirst()
            let connection = ProbeScriptedConnection(inbox: script, behavior: behavior)
            s.connections.append(connection)
            return connection
        }
    }
}

@Suite("TTSNetworkProbe 离线确定性测试")
struct TTSNetworkProbeTests {
    private func makeProfile(driverID: String = DoubaoTTSDriver.driverID) -> ProviderProfile {
        ProviderProfile(
            role: .emotionalTTS,
            name: "probe-test",
            driverID: driverID,
            customEndpoint: "wss://tts-unit-test.example.com",
            modelName: "unit-model",
            voiceID: "unit-voice"
        )
    }

    private func makeCredentials(secret: String) -> ProviderCredentials {
        ProviderCredentials(primarySecret: secret)
    }

    private func makeProbe(transport: any WebSocketTransport, configuration: TTSNetworkProbeConfiguration) -> TTSNetworkProbe {
        TTSNetworkProbe(
            transport: transport,
            clock: SystemClock(),
            configuration: configuration
        )
    }

    private func outboundEventNames(_ messages: [WebSocketMessage]) -> [String] {
        messages.compactMap { message in
            guard case .text(let text) = message,
                  let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                return nil
            }
            return object["event"] as? String
        }
    }

    @Test("JSONL 使用 snake_case、省略空值且可逐行解析")
    func jsonlSnakeCaseAndOmittedNils() throws {
        let event = TTSNetworkProbeEvent(
            event: .batch,
            timestampMs: 123.5,
            driverID: "doubao-tts",
            connectionIndex: 0,
            batchIndex: 1,
            firstAudioMs: 42.25,
            firstFlushFinalMs: 80,
            audioEvents: 2,
            audioBytes: 128,
            alignmentEvents: 1,
            batchCompleteMs: 95,
            endReason: "second_flush_final",
            success: true
        )

        let jsonl = TTSNetworkProbeEvent.jsonl(for: [event])
        #expect(jsonl.hasSuffix("\n"))
        #expect(jsonl.contains("\"event\":\"batch\""))
        #expect(jsonl.contains("\"first_audio_ms\":42.25"))
        #expect(jsonl.contains("\"first_flush_final_ms\":80"))
        #expect(jsonl.contains("\"batch_complete_ms\":95"))
        #expect(jsonl.contains("\"driver_id\":\"doubao-tts\""))
        #expect(!jsonl.contains("firstAudioMs"))
        #expect(!jsonl.contains("readyMs"))
        #expect(!jsonl.contains("error"))

        let lines = jsonl.split(separator: "\n")
        #expect(lines.count == 1)
        let object = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        #expect(object?["event"] as? String == "batch")
        #expect(object?["first_audio_ms"] as? Double == 42.25)
    }

    @Test("汇总 median 区分首批与热批，偶数样本取中间均值")
    func summaryMediansAndCompletionCounts() {
        func batch(connection: Int, index: Int, firstAudio: Double) -> TTSNetworkProbeEvent {
            TTSNetworkProbeEvent(
                event: .batch,
                timestampMs: 0,
                connectionIndex: connection,
                batchIndex: index,
                firstAudioMs: firstAudio,
                success: true
            )
        }
        let events: [TTSNetworkProbeEvent] = [
            TTSNetworkProbeEvent(
                event: .runStart,
                timestampMs: 0,
                connectionCount: 2,
                batchesPerConnection: 2
            ),
            TTSNetworkProbeEvent(event: .connect, timestampMs: 0, connectionIndex: 0, connectTotalMs: 50, success: true),
            TTSNetworkProbeEvent(event: .connect, timestampMs: 0, connectionIndex: 1, connectTotalMs: 70, success: true),
            TTSNetworkProbeEvent(event: .ready, timestampMs: 0, connectionIndex: 0, readyMs: 20, success: true),
            TTSNetworkProbeEvent(event: .ready, timestampMs: 0, connectionIndex: 1, readyMs: 40, success: true),
            batch(connection: 0, index: 0, firstAudio: 100),
            batch(connection: 1, index: 0, firstAudio: 300),
            batch(connection: 0, index: 1, firstAudio: 150),
            batch(connection: 1, index: 1, firstAudio: 250),
        ]

        let summary = TTSNetworkProbeSummary(events: events)
        #expect(summary.connectionCount == 2)
        #expect(summary.attemptedConnectionCount == 2)
        #expect(summary.completedConnectionCount == 2)
        #expect(summary.batchCount == 4)
        #expect(summary.completedBatchCount == 4)
        #expect(summary.firstBatchFirstAudioMedianMs == 200)
        #expect(summary.warmBatchFirstAudioMedianMs == 200)
        #expect(summary.readyMedianMs == 30)
        #expect(summary.connectMedianMs == 60)
        #expect(summary.compactText.contains("连接 2/2"))
    }

    @Test("边界输入归一化：负数计数夹紧、空文本回退、非正超时夹紧")
    func configurationNormalizesBoundaryInputs() {
        let normalized = TTSNetworkProbeConfiguration(
            connectionCount: -3,
            batchesPerConnection: 0,
            testText: "   ",
            connectTimeout: .milliseconds(0),
            readyTimeout: .milliseconds(-2),
            batchTimeout: .seconds(999),
            closeTimeout: .milliseconds(0),
            trailingAlignmentGrace: .milliseconds(0)
        ).normalized()

        #expect(normalized.connectionCount == 0)
        #expect(normalized.batchesPerConnection == 0)
        #expect(normalized.testText == TTSNetworkProbeConfiguration.defaultTestText)
        #expect(normalized.connectTimeout == .milliseconds(1))
        #expect(normalized.readyTimeout == .milliseconds(1))
        #expect(normalized.batchTimeout == .seconds(120))
        #expect(normalized.closeTimeout == .milliseconds(1))
        #expect(normalized.trailingAlignmentGrace == .milliseconds(1))
    }

    @Test("离线 runner：贴近生产的 init/text/flush/flush/close 流程、指标、汇总与密钥边界")
    func offlineRunnerCompletesAndRedactsSecret() async throws {
        // 拼接构造合成假密钥，避免仓库静态扫描把测试夹具误判为真实硬编码密钥。
        let fakeSecret = "sk-" + "probeSecret123"
        let flushed = DoubaoTTSProtocol.flushedFinalReason
        let closed = DoubaoTTSProtocol.closedFinalReason
        func batchMessages() -> [WebSocketMessage] {
            [
                .text(#"{"event":"audio","audio":"AAAA"}"#),
                .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
                .text(#"{"event":"alignment","text":"你好，这是一段网络测试。","words":[]}"#),
                .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
            ]
        }
        var script: [WebSocketMessage] = [.text(#"{"event":"ready","session_id":"s1"}"#)]
        script.append(contentsOf: batchMessages())
        script.append(contentsOf: batchMessages())
        script.append(.text("{\"event\":\"final\",\"reason\":\"\(closed)\"}"))
        let transport = ProbeScriptedTransport(scripts: [script])
        let configuration = TTSNetworkProbeConfiguration(
            connectionCount: 1,
            batchesPerConnection: 2,
            connectTimeout: .seconds(2),
            readyTimeout: .seconds(2),
            batchTimeout: .seconds(2),
            closeTimeout: .seconds(2)
        )
        let probe = makeProbe(transport: transport, configuration: configuration)

        let result = await probe.run(
            profile: makeProfile(),
            credentials: makeCredentials(secret: fakeSecret)
        )

        #expect(result.succeeded)
        #expect(result.errorMessage == nil)
        #expect(result.summary.completedConnectionCount == 1)
        #expect(result.summary.completedBatchCount == 2)
        #expect(result.summary.batchCount == 2)
        #expect(result.summary.firstBatchFirstAudioMedianMs != nil)
        #expect(result.summary.warmBatchFirstAudioMedianMs != nil)
        #expect(result.events.contains { $0.event == .summary })
        #expect(result.events.last?.event == .runEnd)

        let batchEvents = result.events.filter { $0.event == .batch }
        #expect(batchEvents.count == 2)
        for batch in batchEvents {
            #expect(batch.success == true)
            #expect(batch.firstAudioMs != nil)
            #expect(batch.firstFlushFinalMs != nil)
            #expect(batch.secondFlushFinalMs != nil)
            #expect(batch.audioEvents == 1)
            #expect(batch.audioBytes == 3)
            #expect(batch.alignmentEvents == 1)
        }
        #expect(result.events.contains { $0.event == .close && $0.closeFinalMs != nil && $0.success == true })

        let connectRecord = try #require(transport.connectRecords.first)
        #expect(connectRecord.headers["X-Api-Key"] == fakeSecret)
        #expect(connectRecord.url.path.contains("/api/v3/text-to-speech/unit-voice/streaming-input"))

        let connection = try #require(transport.connection(at: 0))
        #expect(outboundEventNames(connection.sentMessages) == [
            "init", "text", "flush", "flush", "text", "flush", "flush", "close",
        ])
        #expect(connection.closeCount == 1)

        #expect(!result.jsonl.contains(fakeSecret))
        #expect(!result.jsonl.contains("probeSecret123"))
        #expect(result.jsonl.contains("\"first_audio_ms\""))
        #expect(result.jsonl.contains("\"connect_total_ms\""))
        #expect(result.jsonl.contains("\"ready_ms\""))
    }

    @Test("拆分对齐可跨第二个 flushed final 后的宽限期累计完成")
    func splitAlignmentAfterSecondFinalWithinGraceSucceeds() async throws {
        let flushed = DoubaoTTSProtocol.flushedFinalReason
        let closed = DoubaoTTSProtocol.closedFinalReason
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"split"}"#),
            .text(#"{"event":"audio","audio":"AAAA"}"#),
            // Whitespace differences are part of production's coverage-key semantics.
            .text(#"{"event":"alignment","text":"你好， 这是","words":[]}"#),
            .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
            .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
            // Deliberately after the second flush final: production accumulates split segments,
            // so this trailing segment may still complete the current batch inside grace.
            .text(#"{"event":"alignment","text":"一段网络测试。","words":[]}"#),
            .text("{\"event\":\"final\",\"reason\":\"\(closed)\"}"),
        ]
        let transport = ProbeScriptedTransport(scripts: [script])
        let probe = makeProbe(
            transport: transport,
            configuration: TTSNetworkProbeConfiguration(
                connectionCount: 1,
                batchesPerConnection: 1,
                connectTimeout: .seconds(2),
                readyTimeout: .seconds(2),
                batchTimeout: .seconds(2),
                closeTimeout: .seconds(2),
                trailingAlignmentGrace: .milliseconds(500)
            )
        )

        let result = await probe.run(
            profile: makeProfile(),
            credentials: makeCredentials(secret: "split-secret")
        )

        #expect(result.succeeded)
        #expect(result.summary.completedConnectionCount == 1)
        #expect(result.summary.completedBatchCount == 1)
        let batch = try #require(result.events.first { $0.event == .batch })
        #expect(batch.success == true)
        #expect(batch.endReason == "double_flush_final_and_alignment_complete")
        #expect(batch.alignmentEvents == 2)
        #expect(batch.audioEvents == 1)
        #expect(batch.firstFlushFinalMs != nil)
        #expect(batch.secondFlushFinalMs != nil)
    }

    @Test("部分对齐超时后批次失败且不会在同一连接发送下一批 text")
    func incompleteAlignmentTimeoutStopsBatchReuse() async throws {
        let flushed = DoubaoTTSProtocol.flushedFinalReason
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"partial"}"#),
            .text(#"{"event":"audio","audio":"AAAA"}"#),
            .text(#"{"event":"alignment","text":"你好，这是","words":[]}"#),
            .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
            .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
        ]
        let transport = ProbeScriptedTransport(scripts: [script], behavior: .suspend)
        let probe = makeProbe(
            transport: transport,
            configuration: TTSNetworkProbeConfiguration(
                connectionCount: 1,
                batchesPerConnection: 2,
                connectTimeout: .milliseconds(200),
                readyTimeout: .milliseconds(200),
                batchTimeout: .milliseconds(100),
                closeTimeout: .milliseconds(100),
                trailingAlignmentGrace: .milliseconds(20)
            )
        )

        let result = await probe.run(
            profile: makeProfile(),
            credentials: makeCredentials(secret: "partial-secret")
        )

        #expect(!result.succeeded)
        let batchEvents = result.events.filter { $0.event == .batch }
        #expect(batchEvents.count == 1)
        let batch = try #require(batchEvents.first)
        #expect(batch.success == false)
        #expect(batch.endReason == "alignment_incomplete_after_second_flush_final")
        #expect(batch.alignmentEvents == 1)
        #expect(batch.firstAudioMs != nil)
        #expect(batch.firstFlushFinalMs != nil)
        #expect(batch.secondFlushFinalMs != nil)
        #expect(batch.error != nil)

        let connection = try #require(transport.connection(at: 0))
        #expect(outboundEventNames(connection.sentMessages) == [
            "init", "text", "flush", "flush", "close",
        ])
        #expect(outboundEventNames(connection.sentMessages).filter { $0 == "text" }.count == 1)
        #expect(result.summary.attemptedConnectionCount == 1)
        #expect(result.summary.completedConnectionCount == 0)
        #expect(result.summary.batchCount == 1)
        #expect(result.summary.plannedBatchCount == 2)
        #expect(result.summary.completedBatchCount == 0)
        #expect(result.summary.compactText.contains("批次 0/2（尝试 1）"))
        #expect(result.jsonl.contains("\"planned_batch_count\":2"))
    }

    @Test("完全没有对齐时批次超时失败且连接不复用")
    func missingAlignmentTimesOutAndDoesNotReuseConnection() async throws {
        let flushed = DoubaoTTSProtocol.flushedFinalReason
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready","session_id":"missing"}"#),
            .text(#"{"event":"audio","audio":"AAAA"}"#),
            .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
            .text("{\"event\":\"final\",\"reason\":\"\(flushed)\"}"),
        ]
        let transport = ProbeScriptedTransport(scripts: [script], behavior: .suspend)
        let probe = makeProbe(
            transport: transport,
            configuration: TTSNetworkProbeConfiguration(
                connectionCount: 1,
                batchesPerConnection: 2,
                connectTimeout: .milliseconds(200),
                readyTimeout: .milliseconds(200),
                batchTimeout: .milliseconds(100),
                closeTimeout: .milliseconds(100),
                trailingAlignmentGrace: .milliseconds(20)
            )
        )

        let result = await probe.run(
            profile: makeProfile(),
            credentials: makeCredentials(secret: "missing-secret")
        )

        #expect(!result.succeeded)
        let batchEvents = result.events.filter { $0.event == .batch }
        #expect(batchEvents.count == 1)
        let batch = try #require(batchEvents.first)
        #expect(batch.success == false)
        #expect(batch.endReason == "alignment_timeout")
        #expect(batch.alignmentEvents == 0)
        #expect(batch.firstFlushFinalMs != nil)
        #expect(batch.secondFlushFinalMs != nil)

        let connection = try #require(transport.connection(at: 0))
        #expect(outboundEventNames(connection.sentMessages) == [
            "init", "text", "flush", "flush", "close",
        ])
        #expect(result.summary.completedConnectionCount == 0)
        #expect(result.summary.completedBatchCount == 0)
    }

    @Test("服务端错误文本中的密钥在 batch/close/run_end/JSONL 中全部脱敏")
    func serverErrorIsRedacted() async throws {
        let fakeSecret = "sk-" + "redactMe456"
        let script: [WebSocketMessage] = [
            .text(#"{"event":"ready"}"#),
            .text("{\"event\":\"error\",\"error\":{\"code\":\"bad\",\"message\":\"upstream echo \(fakeSecret)\"}}"),
        ]
        let transport = ProbeScriptedTransport(scripts: [script])
        let probe = makeProbe(
            transport: transport,
            configuration: TTSNetworkProbeConfiguration(connectionCount: 1, batchesPerConnection: 1)
        )

        let result = await probe.run(
            profile: makeProfile(),
            credentials: makeCredentials(secret: fakeSecret)
        )

        #expect(!result.succeeded)
        #expect(result.errorMessage != nil)
        #expect(!result.jsonl.contains(fakeSecret))
        #expect(!result.jsonl.contains("redactMe456"))
        #expect(result.jsonl.contains("[REDACTED]"))
    }

    @Test("不支持的 driver 返回清晰配置错误且不做网络连接")
    func unsupportedDriverFailsBeforeNetworking() async {
        let transport = ProbeScriptedTransport(scripts: [])
        let probe = makeProbe(
            transport: transport,
            configuration: TTSNetworkProbeConfiguration(connectionCount: 1, batchesPerConnection: 1)
        )

        let result = await probe.run(
            profile: makeProfile(driverID: "mock-tts"),
            credentials: makeCredentials(secret: "unit-secret")
        )

        #expect(!result.succeeded)
        #expect(result.errorMessage?.contains("supports only") == true)
        #expect(result.events.first?.event == .runStart)
        #expect(result.events.last?.event == .runEnd)
        #expect(!result.events.contains { $0.event == .connect })
        #expect(transport.connectRecords.isEmpty)
    }

    @Test("零连接边界不产生网络连接，但仍输出 run_start/summary/run_end")
    func zeroConnectionBoundaryProducesValidRun() async {
        let transport = ProbeScriptedTransport(scripts: [])
        let probe = makeProbe(
            transport: transport,
            configuration: TTSNetworkProbeConfiguration(connectionCount: 0, batchesPerConnection: 0)
        )

        let result = await probe.run(
            profile: makeProfile(),
            credentials: makeCredentials(secret: "unit-secret")
        )

        #expect(result.succeeded)
        #expect(result.events.map(\.event) == [.runStart, .summary, .runEnd])
        #expect(result.summary.connectionCount == 0)
        #expect(result.summary.batchCount == 0)
        #expect(transport.connectRecords.isEmpty)
        #expect(!result.jsonl.isEmpty)
    }
}
