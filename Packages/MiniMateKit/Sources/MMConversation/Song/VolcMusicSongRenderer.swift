import CryptoKit
import Foundation
import MMAudio
import MMCore
import MMSecurity

/// Production `SongRenderer` backed by Volcengine Doubao Music `v5.0` (`GenSongForTime` + `QuerySong`).
public actor VolcMusicSongRenderer: SongRenderer {
    public static let routeIDValue = "volc-music-v5"
    public static let defaultVoiceID = "volc-music-v5-default"
    public static let defaultTimeout: Duration = .seconds(180)
    public static let defaultPollInterval: Duration = .seconds(2)
    public static let targetSampleRate = 24_000
    public static let minDuration: TimeInterval = 5.0
    public static let maxDuration: TimeInterval = 60.0

    public nonisolated let routeID: String = VolcMusicSongRenderer.routeIDValue

    private let endpointBase: URL
    private let accessKey: String
    private let secretKey: String
    private let modelVersion: String
    private let billing: VolcMusicBillingMode
    private let requestedDuration: Int?
    private let transport: any HTTPDataTransport
    private let clock: any MMCore.Clock
    private let pollInterval: Duration

    private var activeTasks: [UUID: Task<SongAudio, Error>] = [:]

    public init(
        endpointBase: URL = URL(string: VolcMusicProtocol.defaultEndpoint)!,
        accessKey: String,
        secretKey: String,
        modelVersion: String = VolcMusicProtocol.defaultModelVersion,
        billing: VolcMusicBillingMode = .postpaid,
        requestedDuration: Int? = nil,
        transport: any HTTPDataTransport = URLSessionHTTPDataTransport(),
        clock: any MMCore.Clock = SystemClock(),
        pollInterval: Duration = VolcMusicSongRenderer.defaultPollInterval
    ) {
        self.endpointBase = endpointBase
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.modelVersion = modelVersion
        self.billing = billing
        self.requestedDuration = requestedDuration
        self.transport = transport
        self.clock = clock
        self.pollInterval = pollInterval
    }

    public func render(
        _ draft: SongDraft,
        voiceID: String,
        timeout: Duration = VolcMusicSongRenderer.defaultTimeout
    ) async throws -> SongAudio {
        let trimmedVoice = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVoiceID = trimmedVoice.isEmpty ? Self.defaultVoiceID : trimmedVoice
        let taskID = UUID()

        let endpointBase = self.endpointBase
        let accessKey = self.accessKey
        let secretKey = self.secretKey
        let modelVersion = self.modelVersion
        let billing = self.billing
        let requestedDuration = self.requestedDuration
        let transport = self.transport
        let clock = self.clock
        let pollInterval = self.pollInterval
        let secrets = [accessKey, secretKey]

        let worker = Task.detached(priority: nil) { () async throws -> SongAudio in
            try await withThrowingTaskGroup(of: SongAudio.self) { group in
                group.addTask {
                    try await Self.executeRender(
                        draft: draft,
                        resolvedVoiceID: resolvedVoiceID,
                        endpointBase: endpointBase,
                        accessKey: accessKey,
                        secretKey: secretKey,
                        modelVersion: modelVersion,
                        billing: billing,
                        requestedDuration: requestedDuration,
                        transport: transport,
                        clock: clock,
                        pollInterval: pollInterval,
                        secrets: secrets
                    )
                }
                group.addTask {
                    try await clock.sleep(for: timeout)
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

    private static func executeRender(
        draft: SongDraft,
        resolvedVoiceID: String,
        endpointBase: URL,
        accessKey: String,
        secretKey: String,
        modelVersion: String,
        billing: VolcMusicBillingMode,
        requestedDuration: Int?,
        transport: any HTTPDataTransport,
        clock: any MMCore.Clock,
        pollInterval: Duration,
        secrets: [String]
    ) async throws -> SongAudio {
        try Task.checkCancellation()

        // 1. Submit song generation task
        let prompt = VolcMusicProtocol.buildPrompt(for: draft)
        let effectiveDuration = requestedDuration ?? VolcMusicProtocol.recommendedDuration(for: draft)
        let submitRequest: URLRequest
        do {
            submitRequest = try VolcMusicProtocol.makeSubmitRequest(
                endpointBase: endpointBase,
                billing: billing,
                lyrics: draft.lyrics,
                prompt: prompt,
                modelVersion: modelVersion,
                duration: effectiveDuration,
                accessKey: accessKey,
                secretKey: secretKey,
                date: clock.now
            )
        } catch {
            throw mapError(error, secrets: secrets)
        }

        let submitResponse = try await sendRequest(submitRequest, transport: transport, secrets: secrets)
        let submitResult: VolcMusicSubmitResult
        do {
            submitResult = try VolcMusicProtocol.parseSubmitResponse(submitResponse.body)
        } catch {
            throw mapError(error, secrets: secrets)
        }

        // 2. Poll QuerySong until succeeded or failed
        var resolvedAudioURL: URL?
        pollLoop: while true {
            try Task.checkCancellation()
            let queryRequest: URLRequest
            do {
                queryRequest = try VolcMusicProtocol.makeQueryRequest(
                    endpointBase: endpointBase,
                    taskID: submitResult.taskID,
                    accessKey: accessKey,
                    secretKey: secretKey,
                    date: clock.now
                )
            } catch {
                throw mapError(error, secrets: secrets)
            }

            let queryResponse = try await sendRequest(queryRequest, transport: transport, secrets: secrets)
            let status: VolcMusicTaskStatus
            do {
                status = try VolcMusicProtocol.parseQueryResponse(queryResponse.body)
            } catch {
                throw mapError(error, secrets: secrets)
            }

            switch status {
            case .pending:
                try await clock.sleep(for: pollInterval)
            case .succeeded(let url, _):
                resolvedAudioURL = url
                break pollLoop
            case .failed(let code, let message):
                let sanitized = SecretRedactor.redact("VolcMusic generation failed (\(code)): \(message)", secrets: secrets)
                throw SongRenderError.transport(sanitized)
            }
        }
        guard let audioURL = resolvedAudioURL else {
            throw SongRenderError.transport("Missing audio URL")
        }

        try Task.checkCancellation()

        // 3. Download audio file
        var downloadRequest = URLRequest(url: audioURL)
        downloadRequest.httpMethod = "GET"
        downloadRequest.timeoutInterval = 60
        let audioResponse = try await sendRequest(downloadRequest, transport: transport, secrets: secrets)
        guard !audioResponse.body.isEmpty else {
            throw SongRenderError.emptyAudio
        }

        try Task.checkCancellation()

        // 4. Convert to 24 kHz mono Int16 via temporary file + WAVCodec.loadAudioFile
        let ext = audioURL.pathExtension.isEmpty ? "wav" : audioURL.pathExtension
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("volc-song-\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            try audioResponse.body.write(to: tempURL, options: .atomic)
        } catch {
            throw mapError(error, secrets: secrets)
        }

        let chunk: AudioChunk
        do {
            chunk = try WAVCodec.loadAudioFile(at: tempURL, targetSampleRate: targetSampleRate)
        } catch {
            throw mapError(error, secrets: secrets)
        }

        // 5. Validate non-empty & duration [5 s, 60 s] (RD-3)
        guard !chunk.samples.isEmpty else {
            throw SongRenderError.emptyAudio
        }
        let duration = Double(chunk.samples.count) / Double(chunk.sampleRate)
        guard duration >= minDuration && duration <= maxDuration else {
            throw SongRenderError.durationOutOfRange(duration)
        }

        // 6. Compute SHA-256 over canonical written WAV bytes (RD-2)
        let wavData: Data
        do {
            wavData = try WAVCodec.encodeWAV(chunk)
        } catch {
            throw mapError(error, secrets: secrets)
        }
        let sha256 = SHA256.hash(data: wavData).map { String(format: "%02x", $0) }.joined()

        try Task.checkCancellation()

        return SongAudio(
            chunk: chunk,
            duration: duration,
            routeID: Self.routeIDValue,
            voiceID: resolvedVoiceID,
            sha256: sha256
        )
    }

    private static func sendRequest(
        _ request: URLRequest,
        transport: any HTTPDataTransport,
        secrets: [String]
    ) async throws -> HTTPDataResponse {
        let response: HTTPDataResponse
        do {
            response = try await transport.send(request)
        } catch is CancellationError {
            throw SongRenderError.cancelled
        } catch HTTPDataTransportError.timedOut {
            throw SongRenderError.timedOut
        } catch {
            throw mapError(error, secrets: secrets)
        }

        guard (200..<300).contains(response.statusCode) else {
            let bodyPreview = String(decoding: response.body.prefix(256), as: UTF8.self)
            let sanitized = SecretRedactor.redact(
                "HTTP \(response.statusCode): \(bodyPreview)",
                secrets: secrets
            )
            throw SongRenderError.transport(sanitized)
        }
        return response
    }

    private static func mapError(_ error: Error, secrets: [String]) -> SongRenderError {
        if let renderError = error as? SongRenderError {
            return renderError
        }
        if error is CancellationError {
            return .cancelled
        }
        if let httpError = error as? HTTPDataTransportError {
            switch httpError {
            case .timedOut:
                return .timedOut
            case .invalidResponse:
                return .transport("Invalid HTTP response")
            case .transportFailure(let message):
                return .transport(SecretRedactor.redact(message, secrets: secrets))
            }
        }
        if let protoError = error as? VolcMusicProtocolError {
            switch protoError {
            case .invalidEndpoint:
                return .transport("Invalid VolcMusic endpoint")
            case .invalidResponse:
                return .transport("Invalid VolcMusic response payload")
            case .serviceError(let code, let message):
                let sanitized = SecretRedactor.redact("VolcMusic error \(code): \(message)", secrets: secrets)
                return .transport(sanitized)
            }
        }
        return .transport(SecretRedactor.sanitizedErrorMessage(error, secrets: secrets))
    }
}

/// Registered `SongRendererDriver` for Volcengine Doubao Music `v5.0`.
/// Requires `primarySecret` (AccessKey) and `secondarySecret` (SecretKey), both stored exclusively in Keychain.
public struct VolcMusicSongRendererDriver: SongRendererDriver {
    public static let driverID = "volc-music-v5"

    public let descriptor = ProviderDriverDescriptor(
        id: VolcMusicSongRendererDriver.driverID,
        role: .songRenderer,
        displayName: "火山豆包音乐 v5.0",
        summary: "使用火山引擎豆包音乐大模型 v5.0（按量后付费），将原创歌词唱成带极简钢琴轻伴奏的短歌；主凭证填 AccessKey，附加凭证填 SecretKey。",
        requiresPrimarySecret: true,
        supportsSecondarySecret: true,
        isBuiltInMock: false
    )

    public init() {}

    public func makeRenderer(
        profile: ProviderProfile,
        credentials: ProviderCredentials?,
        context: DriverBuildContext
    ) throws -> any SongRenderer {
        guard let accessKey = credentials?.primarySecret.trimmingCharacters(in: .whitespacesAndNewlines),
              !accessKey.isEmpty
        else {
            throw ProviderRegistryError.missingPrimarySecret(driverID: Self.driverID)
        }
        guard let secretKey = credentials?.secondarySecret?.trimmingCharacters(in: .whitespacesAndNewlines),
              !secretKey.isEmpty
        else {
            throw ProviderRegistryError.missingSecondarySecret(driverID: Self.driverID)
        }

        let endpointBase: URL
        if let custom = profile.customEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty
        {
            guard let parsed = URL(string: custom), parsed.host != nil else {
                throw ProviderProfileError.invalidEndpoint(custom)
            }
            endpointBase = parsed
        } else {
            endpointBase = URL(string: VolcMusicProtocol.defaultEndpoint)!
        }

        let modelVersion = profile.modelName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModelVersion = (modelVersion?.isEmpty == false) ? modelVersion! : VolcMusicProtocol.defaultModelVersion

        return VolcMusicSongRenderer(
            endpointBase: endpointBase,
            accessKey: accessKey,
            secretKey: secretKey,
            modelVersion: resolvedModelVersion,
            transport: context.httpDataTransport,
            clock: context.clock
        )
    }
}
