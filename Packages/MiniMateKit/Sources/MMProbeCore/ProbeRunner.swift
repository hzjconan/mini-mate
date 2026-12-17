import Foundation
import os
import MMAudio
import MMCore
import MMConversation
import MMSecurity

public struct ProbeExecutionResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Plugin-driven CLI runner for `mm-probe`. Zero hardcoded vendor names.
public struct ProbeRunner: Sendable {
    public static let toneSuiteSamples: [(group: String, fileName: String)] = [
        ("fine", "fine-happy.wav"),
        ("fine", "fine-flat.wav"),
        ("fine", "fine-sad.wav"),
        ("ok", "ok-happy.wav"),
        ("ok", "ok-flat.wav"),
        ("ok", "ok-sad.wav"),
        ("done", "done-happy.wav"),
        ("done", "done-tired.wav"),
        ("done", "done-angry.wav"),
    ]

    private let registry: ProviderRegistry
    private let clock: any MMCore.Clock
    private let memoryTextTransport: (any MemoryTextHTTPTransport)?
    private let singHTTPTransport: (any HTTPDataTransport)?
    private let songComposeTransport: (any HTTPDataTransport)?

    public init(
        registry: ProviderRegistry = .makeDefault(),
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.init(
            registry: registry,
            clock: clock,
            memoryTextTransport: nil,
            singHTTPTransport: nil,
            songComposeTransport: nil
        )
    }

    init(
        registry: ProviderRegistry = .makeDefault(),
        clock: any MMCore.Clock = SystemClock(),
        memoryTextTransport: (any MemoryTextHTTPTransport)? = nil,
        singHTTPTransport: (any HTTPDataTransport)? = nil,
        songComposeTransport: (any HTTPDataTransport)? = nil
    ) {
        self.registry = registry
        self.clock = clock
        self.memoryTextTransport = memoryTextTransport
        self.singHTTPTransport = singHTTPTransport
        self.songComposeTransport = songComposeTransport
    }

    public func run(arguments: [String]) async -> ProbeExecutionResult {
        if arguments.first == "treasure" {
            return await runTreasure(arguments: arguments) { key in
                getenv(key).map { String(cString: $0) }
            }
        }
        return await run(arguments: arguments, environment: ProcessInfo.processInfo.environment)
    }

    public func run(
        arguments: [String],
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        let command: ProbeCommand
        do {
            command = try ProbeArguments.parse(arguments)
        } catch {
            if Self.isLLMRetrieval(arguments) { return TreasureLLMRetrieval.invalidArguments() }
            return ProbeExecutionResult(exitCode: 2, stderr: "\(error)\n")
        }

        switch command {
        case .treasure(let options):
            return await executeTreasure(options) { environment[$0] }
        case .help:
            return ProbeExecutionResult(exitCode: 0, stdout: ProbeArguments.usageText + "\n")
        case .listDrivers(let role):
            let descriptors = role.map { registry.descriptors(for: $0) } ?? registry.allDescriptors()
            return ProbeExecutionResult(exitCode: 0, stdout: ProbeReport.renderDriversTable(descriptors) + "\n")
        case .realtime(let options):
            return await runRealtime(options, environment: environment)
        case .toneSuite(let options):
            return await runToneSuite(options, environment: environment)
        case .tts(let options):
            return await runTTS(options, environment: environment)
        case .recordFixture(let options):
            return await runRecordFixture(options, environment: environment)
        case .memoryText(let options):
            return await runMemoryText(options, environment: environment)
        case .sing(let options):
            return await runSing(options, environment: environment)
        case .singBlind(let options):
            return runSingBlind(options)
        case .songCompose(let options):
            return await runSongCompose(options, environment: environment)
        }
    }

    private static func isLLMRetrieval(_ arguments: [String]) -> Bool {
        arguments.first == "treasure" && zip(arguments, arguments.dropFirst()).contains {
            $0 == "--suite" && $1 == TreasureProbeOptions.Suite.llmRetrieval.rawValue
        }
    }

    public func runTreasure(
        arguments: [String], lookup: @Sendable (String) -> String?
    ) async -> ProbeExecutionResult {
        guard arguments.first == "treasure",
              let options = try? TreasureProbeOptions.parse(Array(arguments.dropFirst())) else {
            if Self.isLLMRetrieval(arguments) { return TreasureLLMRetrieval.invalidArguments() }
            return ProbeExecutionResult(exitCode: 2, stderr: "Invalid treasure arguments.\n")
        }
        return await executeTreasure(options, lookup: lookup)
    }

    static func treasureProfile(
        suite: TreasureProbeOptions.Suite, driverID: String, model: String?
    ) throws -> ProviderProfile {
        let endpoint = suite.usesRetrievalText
            ? TreasureLLMRetrieval.serviceBase(driverID: driverID) : nil
        return try ProviderProfile(role: .realtimeBrain, name: "treasure", driverID: driverID,
                                   customEndpoint: endpoint, memoryModelName: model).validatedAndNormalized()
    }

    private func executeTreasure(
        _ options: TreasureProbeOptions, lookup: @Sendable (String) -> String?
    ) async -> ProbeExecutionResult {
        if options.suite == .retrieval {
            return await TreasureRetrievalProbe.run(options: options)
        }
        var dependencies = TreasureDependencies(clock: clock, date: clock.now)
        if options.mode == .live {
            guard let id = options.driverID, let descriptor = registry.descriptor(id: id),
                  descriptor.role == .realtimeBrain, !descriptor.isBuiltInMock else {
                if options.suite == .llmRetrieval { return TreasureLLMRetrieval.blocked(.driver, dependencies: dependencies) }
                return .init(exitCode: 2, stderr: "driver\n")
            }
            let primary = "MM_TREASURE_KEY"
            let secondary = "MM_TREASURE_SECONDARY_KEY"
            var environment = [String: String]()
            environment[primary] = lookup(primary)
            if descriptor.supportsSecondarySecret { environment[secondary] = lookup(secondary) }
            do {
                let (credentials, _) = try resolveCredentials(descriptor: descriptor, keyEnv: primary,
                                                              secondaryEnv: secondary, environment: environment)
                let requiresText = options.suite == .text || options.suite.usesRetrievalText
                let model = requiresText
                    ? lookup("MM_TREASURE_TEXT_MODEL")?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                guard !requiresText || model?.isEmpty == false else {
                    if options.suite == .llmRetrieval { return TreasureLLMRetrieval.blocked(.capability, dependencies: dependencies) }
                    return .init(exitCode: 2, stderr: "capability\n")
                }
                let profile = try Self.treasureProfile(suite: options.suite, driverID: id, model: model)
                let authentication = OSAllocatedUnfairLock(initialState: false)
                let failure = OSAllocatedUnfairLock<TextLLMCallFailureCategory?>(initialState: nil)
                dependencies.textFailure = { failure.withLock { $0 } }
                dependencies.authenticationFailed = { authentication.withLock { $0 } }
                let context = DriverBuildContext(clock: clock, textLLMTelemetryHandler: { telemetry in
                    failure.withLock { $0 = telemetry.failureCategory }
                    if telemetry.failureCategory == .authentication || telemetry.failureCategory == .permission {
                        authentication.withLock { $0 = true }
                    }
                })
                dependencies.session = {
                    try registry.makeRealtimeSession(profile: profile, credentials: credentials, context: context)
                }
                dependencies.text = {
                    guard let provider = try registry.makeTextLLMProvider(profile: profile, credentials: credentials,
                                                                          context: context) else {
                        throw TreasureBlock.capability
                    }
                    return provider
                }
            } catch {
                if options.suite == .llmRetrieval { return TreasureLLMRetrieval.blocked(.credentials, dependencies: dependencies) }
                return .init(exitCode: 2, stderr: "credentials\n")
            }
        }
        if options.suite == .llmRetrieval {
            return await TreasureLLMRetrieval.run(options: options, dependencies: dependencies)
        }
        if options.suite == .kqPilot {
            return await TreasureKQPilot.run(options: options, dependencies: dependencies)
        }
        if options.suite == .kqNormalization {
            return await TreasureKQNormalization.run(options: options, dependencies: dependencies)
        }
        return await TreasureProbe.run(options: options, dependencies: dependencies)
    }

    // MARK: - Subcommands

    private func runRealtime(
        _ options: RealtimeProbeOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        guard let descriptor = registry.descriptor(id: options.driverID), descriptor.role == .realtimeBrain else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Unknown realtime driver '\(options.driverID)'. Run `mm-probe list-drivers --role realtime`.\n"
            )
        }

        let resolvedCreds: ProviderCredentials?
        let secrets: [String]
        do {
            (resolvedCreds, secrets) = try resolveCredentials(
                descriptor: descriptor,
                keyEnv: options.keyEnv,
                secondaryEnv: options.secondaryEnv,
                environment: environment
            )
        } catch let err as MissingEnvError {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(err.message)\n")
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(error)\n")
        }

        let inputURL = URL(fileURLWithPath: options.inputPath)
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            return ProbeExecutionResult(exitCode: 2, stderr: "Input audio file not found: \(options.inputPath)\n")
        }

        let validatedProfile: ProviderProfile
        do {
            validatedProfile = try ProviderProfile(
                role: .realtimeBrain,
                name: "probe-\(options.driverID)",
                driverID: options.driverID,
                customEndpoint: options.endpoint,
                modelName: options.model
            ).validatedAndNormalized()
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration: \(error)\n")
        }

        do {
            let turn = try await executeRealtimeTurn(
                profile: validatedProfile,
                sampleURL: inputURL,
                groupName: nil,
                credentials: resolvedCreds,
                chunkMs: options.chunkMs,
                silenceMs: options.silenceMs,
                pace: options.pace,
                timeoutSeconds: options.timeoutSeconds,
                transportOverride: nil
            )
            let report = ProbeReport.renderRealtimeReport(driverID: options.driverID, result: turn)
            return ProbeExecutionResult(exitCode: 0, stdout: report + "\n")
        } catch {
            return ProbeExecutionResult(
                exitCode: 1,
                stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
            )
        }
    }

    private func runToneSuite(
        _ options: ToneSuiteOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        guard let descriptor = registry.descriptor(id: options.driverID), descriptor.role == .realtimeBrain else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Unknown realtime driver '\(options.driverID)'. Run `mm-probe list-drivers --role realtime`.\n"
            )
        }

        let resolvedCreds: ProviderCredentials?
        let secrets: [String]
        do {
            (resolvedCreds, secrets) = try resolveCredentials(
                descriptor: descriptor,
                keyEnv: options.keyEnv,
                secondaryEnv: options.secondaryEnv,
                environment: environment
            )
        } catch let err as MissingEnvError {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(err.message)\n")
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(error)\n")
        }

        let samplesDirURL = resolveSamplesDirectory(explicit: options.samplesDir)
        var present: [(group: String, url: URL)] = []
        var missing: [String] = []
        for entry in Self.toneSuiteSamples {
            let url = samplesDirURL.appendingPathComponent(entry.fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                present.append((entry.group, url))
            } else {
                missing.append(url.path)
            }
        }

        if !missing.isEmpty && !options.allowPartial {
            let listing = missing.joined(separator: "\n  - ")
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Missing required voice sample(s) (pass --allow-partial to skip missing):\n  - \(listing)\n"
            )
        }
        guard !present.isEmpty else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "No voice samples found in \(samplesDirURL.path).\n"
            )
        }

        let validatedProfile: ProviderProfile
        do {
            validatedProfile = try ProviderProfile(
                role: .realtimeBrain,
                name: "probe-\(options.driverID)",
                driverID: options.driverID,
                customEndpoint: options.endpoint,
                modelName: options.model
            ).validatedAndNormalized()
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration: \(error)\n")
        }

        var results: [RealtimeTurnResult] = []
        do {
            for item in present {
                let turn = try await executeRealtimeTurn(
                    profile: validatedProfile,
                    sampleURL: item.url,
                    groupName: item.group,
                    credentials: resolvedCreds,
                    chunkMs: options.chunkMs,
                    silenceMs: options.silenceMs,
                    pace: options.pace,
                    timeoutSeconds: options.timeoutSeconds,
                    transportOverride: nil
                )
                results.append(turn)
            }
            let report = ProbeReport.renderToneSuiteReport(driverID: options.driverID, results: results)
            return ProbeExecutionResult(exitCode: 0, stdout: report + "\n")
        } catch {
            return ProbeExecutionResult(
                exitCode: 1,
                stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
            )
        }
    }

    private func runTTS(
        _ options: TTSProbeOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        guard let descriptor = registry.descriptor(id: options.driverID), descriptor.role == .emotionalTTS else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Unknown TTS driver '\(options.driverID)'. Run `mm-probe list-drivers --role tts`.\n"
            )
        }

        let resolvedCreds: ProviderCredentials?
        let secrets: [String]
        do {
            (resolvedCreds, secrets) = try resolveCredentials(
                descriptor: descriptor,
                keyEnv: options.keyEnv,
                secondaryEnv: options.secondaryEnv,
                environment: environment
            )
        } catch let err as MissingEnvError {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(err.message)\n")
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(error)\n")
        }

        let mappingOverride: TTSEmotionMapping?
        if let mappingPath = options.mappingPath {
            let mappingURL = URL(fileURLWithPath: mappingPath)
            guard FileManager.default.fileExists(atPath: mappingURL.path) else {
                return ProbeExecutionResult(exitCode: 2, stderr: "Mapping file not found: \(mappingPath)\n")
            }
            do {
                mappingOverride = try TTSEmotionMapping.load(fromFile: mappingURL)
            } catch {
                return ProbeExecutionResult(
                    exitCode: 2,
                    stderr: "Invalid mapping JSON at \(mappingPath): \(error)\n"
                )
            }
        } else {
            mappingOverride = nil
        }

        let profile: ProviderProfile
        do {
            profile = try ProviderProfile(
                role: .emotionalTTS,
                name: "probe-\(options.driverID)",
                driverID: options.driverID,
                customEndpoint: options.endpoint,
                modelName: options.model,
                voiceID: options.voice
            ).validatedAndNormalized()
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration: \(error)\n")
        }
        let context = DriverBuildContext(
            clock: clock,
            emotionMappingOverride: mappingOverride
        )

        do {
            let provider = try registry.makeTTSProvider(
                profile: profile,
                credentials: resolvedCreds,
                context: context
            )
            let outDir = URL(fileURLWithPath: options.outputDir, isDirectory: true)
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

            var results: [TTSEmotionResult] = []
            for emotion in options.emotions {
                let start = clock.now
                var firstChunkMs: Double?
                var chunks: [AudioChunk] = []
                var markCount = 0

                let stream = provider.synthesize(options.text, emotion: emotion)
                for try await chunk in stream {
                    if firstChunkMs == nil {
                        firstChunkMs = clock.now.timeIntervalSince(start) * 1000.0
                    }
                    chunks.append(chunk)
                    markCount += chunk.marks.count
                }

                let outputFile = outDir.appendingPathComponent("\(emotion.rawValue).wav")
                try WAVCodec.writeWAV(
                    chunks: chunks,
                    sampleRate: provider.outputFormat.sampleRate,
                    to: outputFile
                )
                let duration = chunks.reduce(0.0) { $0 + $1.duration }
                results.append(TTSEmotionResult(
                    emotion: emotion,
                    outputPath: outputFile.path,
                    ttfbMs: firstChunkMs,
                    durationSeconds: duration,
                    chunkCount: chunks.count,
                    markCount: markCount
                ))
            }

            let report = ProbeReport.renderTTSReport(driverID: options.driverID, results: results)
            return ProbeExecutionResult(exitCode: 0, stdout: report + "\n")
        } catch {
            return ProbeExecutionResult(
                exitCode: 1,
                stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
            )
        }
    }

    private func runRecordFixture(
        _ options: RecordFixtureOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        guard let descriptor = registry.descriptor(id: options.driverID), descriptor.role == .realtimeBrain else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Unknown realtime driver '\(options.driverID)'. Run `mm-probe list-drivers --role realtime`.\n"
            )
        }

        let resolvedCreds: ProviderCredentials?
        let secrets: [String]
        do {
            (resolvedCreds, secrets) = try resolveCredentials(
                descriptor: descriptor,
                keyEnv: options.keyEnv,
                secondaryEnv: options.secondaryEnv,
                environment: environment
            )
        } catch let err as MissingEnvError {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(err.message)\n")
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "\(error)\n")
        }

        let inputURL = URL(fileURLWithPath: options.inputPath)
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            return ProbeExecutionResult(exitCode: 2, stderr: "Input audio file not found: \(options.inputPath)\n")
        }

        let validatedProfile: ProviderProfile
        do {
            validatedProfile = try ProviderProfile(
                role: .realtimeBrain,
                name: "probe-\(options.driverID)",
                driverID: options.driverID,
                customEndpoint: options.endpoint,
                modelName: options.model
            ).validatedAndNormalized()
        } catch {
            return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration: \(error)\n")
        }

        let baseTransport: any WebSocketTransport = descriptor.isBuiltInMock
            ? LoopbackMockWebSocketTransport()
            : URLSessionWebSocketTransport()
        let recorder = RecordingWebSocketTransport(
            underlying: baseTransport,
            secrets: secrets,
            clock: clock
        )

        do {
            let turn = try await executeRealtimeTurn(
                profile: validatedProfile,
                sampleURL: inputURL,
                groupName: nil,
                credentials: resolvedCreds,
                chunkMs: options.chunkMs,
                silenceMs: options.silenceMs,
                pace: options.pace,
                timeoutSeconds: options.timeoutSeconds,
                transportOverride: recorder
            )
            let jsonl = try recorder.encodeJSONLines()
            let outputURL = URL(fileURLWithPath: options.outputPath)
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try jsonl.write(to: outputURL, options: .atomic)
            return ProbeExecutionResult(
                exitCode: 0,
                stdout: "Recorded \(recorder.records.count) sanitized frame(s) to \(outputURL.path) (V4 audio events: \(turn.unexpectedAudioCount)).\n"
            )
        } catch {
            return ProbeExecutionResult(
                exitCode: 1,
                stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
            )
        }
    }

    private func runMemoryText(
        _ options: MemoryTextProbeOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        guard let apiKey = environment[options.keyEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty
        else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Missing required credential environment variable '\(options.keyEnv)'.\n"
            )
        }

        let transport = memoryTextTransport ?? URLSessionMemoryTextHTTPTransport()
        do {
            let report = try await MemoryTextProbeRunner(transport: transport, clock: clock).run(
                options: options,
                apiKey: apiKey
            )
            let rendered = ProbeReport.renderMemoryTextReport(report)
            let exitCode: Int32 = (report.stopReason == nil || report.stopReason == "max-calls-reached") ? 0 : 1
            return ProbeExecutionResult(exitCode: exitCode, stdout: rendered + "\n")
        } catch {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: [apiKey]) + "\n"
            )
        }
    }

    private func runSing(
        _ options: SingProbeOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        let outDir = URL(fileURLWithPath: options.outputDir, isDirectory: true)

        switch options.route {
        case .a, .c:
            guard let driverID = options.driverID,
                  let descriptor = registry.descriptor(id: driverID),
                  descriptor.role == .emotionalTTS
            else {
                let missing = options.driverID ?? ""
                return ProbeExecutionResult(
                    exitCode: 2,
                    stderr: "Unknown TTS driver '\(missing)'. Run `mm-probe list-drivers --role tts`.\n"
                )
            }

            let resolvedCreds: ProviderCredentials?
            let secrets: [String]
            do {
                (resolvedCreds, secrets) = try resolveCredentials(
                    descriptor: descriptor,
                    keyEnv: options.keyEnv,
                    secondaryEnv: options.secondaryEnv,
                    environment: environment
                )
            } catch let err as MissingEnvError {
                return ProbeExecutionResult(exitCode: 2, stderr: "\(err.message)\n")
            } catch {
                return ProbeExecutionResult(exitCode: 2, stderr: "\(error)\n")
            }

            let profile: ProviderProfile
            do {
                profile = try ProviderProfile(
                    role: .emotionalTTS,
                    name: "probe-sing-\(driverID)",
                    driverID: driverID,
                    customEndpoint: options.endpoint,
                    modelName: options.model,
                    voiceID: options.voice
                ).validatedAndNormalized()
            } catch {
                return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration: \(error)\n")
            }

            do {
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            } catch {
                return ProbeExecutionResult(
                    exitCode: 1,
                    stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
                )
            }

            var results: [SingSampleResult] = []
            var failures: [(sample: String, message: String)] = []

            if options.route == .a {
                for variant in options.variants {
                    let provider: any TTSProvider
                    do {
                        let mapping = SingRouteA.mapping(driverID: driverID, variant: variant)
                        let context = DriverBuildContext(clock: clock, emotionMappingOverride: mapping)
                        provider = try registry.makeTTSProvider(
                            profile: profile,
                            credentials: resolvedCreds,
                            context: context
                        )
                    } catch {
                        return ProbeExecutionResult(
                            exitCode: 1,
                            stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
                        )
                    }

                    let prefix = "route-\(variant.rawValue)"
                    for songIndex in options.songIndices {
                        let sampleLabel = "\(prefix)-song\(songIndex)"
                        let lyrics = SingProbeLyrics.default[songIndex - 1]
                        let text = SingRouteA.text(for: lyrics)
                        do {
                            let start = clock.now
                            var chunks: [AudioChunk] = []
                            for try await chunk in provider.synthesize(text, emotion: .neutral) {
                                chunks.append(chunk)
                            }
                            let elapsedMs = max(0, clock.now.timeIntervalSince(start) * 1000.0)
                            let totalSamples = chunks.reduce(0) { $0 + $1.samples.count }
                            guard totalSamples > 0 else {
                                throw SingProbeError.emptyAudio("route a")
                            }
                            let outputFile = outDir.appendingPathComponent("\(sampleLabel).wav")
                            try WAVCodec.writeWAV(
                                chunks: chunks,
                                sampleRate: provider.outputFormat.sampleRate,
                                to: outputFile
                            )
                            let duration = chunks.reduce(0.0) { $0 + $1.duration }
                            results.append(SingSampleResult(
                                samplePrefix: prefix,
                                songIndex: songIndex,
                                durationSeconds: duration,
                                generationMs: elapsedMs,
                                outputPath: outputFile.path
                            ))
                        } catch {
                            failures.append((sampleLabel, SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)))
                        }
                    }
                }
            } else {
                let provider: any TTSProvider
                do {
                    let context = DriverBuildContext(clock: clock)
                    provider = try registry.makeTTSProvider(
                        profile: profile,
                        credentials: resolvedCreds,
                        context: context
                    )
                } catch {
                    return ProbeExecutionResult(
                        exitCode: 1,
                        stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
                    )
                }

                let prefix = "route-c"
                for songIndex in options.songIndices {
                    let sampleLabel = "\(prefix)-song\(songIndex)"
                    let lyrics = SingProbeLyrics.default[songIndex - 1]
                    do {
                        let start = clock.now
                        var lineSources: [(audio: AudioChunk, marks: [AudioTimeMark])] = []
                        lineSources.reserveCapacity(lyrics.count)
                        var totalSourceSamples = 0

                        for line in lyrics {
                            var samples: [Int16] = []
                            var marks: [AudioTimeMark] = []
                            var detectedRate = provider.outputFormat.sampleRate
                            for try await chunk in provider.synthesize(line, emotion: .neutral) {
                                detectedRate = chunk.sampleRate
                                samples.append(contentsOf: chunk.samples)
                                marks.append(contentsOf: chunk.marks)
                            }
                            totalSourceSamples += samples.count
                            lineSources.append((AudioChunk(samples: samples, sampleRate: detectedRate), marks))
                        }

                        guard totalSourceSamples > 0 else {
                            throw SingProbeError.emptyAudio("route c")
                        }

                        let sketch = MelodySketcher.sketch(lyrics: lyrics, bpm: options.bpm, seed: options.seed)
                        let rendered = try LocalPitchSinger.render(lines: lineSources, sketch: sketch)
                        let elapsedMs = max(0, clock.now.timeIntervalSince(start) * 1000.0)
                        let outputFile = outDir.appendingPathComponent("\(sampleLabel).wav")
                        try WAVCodec.writeWAV(chunks: [rendered], sampleRate: rendered.sampleRate, to: outputFile)
                        results.append(SingSampleResult(
                            samplePrefix: prefix,
                            songIndex: songIndex,
                            durationSeconds: rendered.duration,
                            generationMs: elapsedMs,
                            outputPath: outputFile.path
                        ))
                    } catch {
                        failures.append((sampleLabel, SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)))
                    }
                }
            }

            let report = ProbeReport.renderSingReport(results: results, failures: failures)
            let stderr = failures.map { "\($0.sample): \($0.message)" }.joined(separator: "\n")
            return ProbeExecutionResult(
                exitCode: failures.isEmpty ? 0 : 1,
                stdout: report + "\n",
                stderr: stderr.isEmpty ? "" : stderr + "\n"
            )

        case .b:
            guard let apiKey = environment[options.keyEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !apiKey.isEmpty
            else {
                return ProbeExecutionResult(
                    exitCode: 2,
                    stderr: "Missing required credential environment variable '\(options.keyEnv)' for route b.\n"
                )
            }
            let secrets = [apiKey]

            guard let endpointString = options.endpoint,
                  let endpointURL = URL(string: endpointString),
                  let speaker = options.speaker
            else {
                return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration for route b.\n")
            }

            do {
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            } catch {
                return ProbeExecutionResult(
                    exitCode: 1,
                    stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
                )
            }

            let transport = singHTTPTransport ?? URLSessionHTTPDataTransport()
            let prefix = "route-b"
            var results: [SingSampleResult] = []
            var failures: [(sample: String, message: String)] = []

            for songIndex in options.songIndices {
                let sampleLabel = "\(prefix)-song\(songIndex)"
                let lyrics = SingProbeLyrics.default[songIndex - 1]
                let text = SingRouteA.text(for: lyrics)
                do {
                    let start = clock.now
                    let request = try DoubaoSingModeProbe.makeRequest(
                        endpoint: endpointURL,
                        apiKey: apiKey,
                        resourceID: options.resourceID,
                        speaker: speaker,
                        text: text,
                        bpm: options.bpm,
                        singMode: options.singMode,
                        requestID: UUID()
                    )
                    let response = try await transport.send(request)
                    guard response.statusCode == 200 else {
                        throw SingProbeError.httpStatus(response.statusCode)
                    }
                    let samples = try DoubaoSingModeProbe.parseChunkedBody(response.body)
                    let elapsedMs = max(0, clock.now.timeIntervalSince(start) * 1000.0)
                    let chunk = AudioChunk(samples: samples, sampleRate: 24_000)
                    let outputFile = outDir.appendingPathComponent("\(sampleLabel).wav")
                    try WAVCodec.writeWAV(chunks: [chunk], sampleRate: 24_000, to: outputFile)
                    results.append(SingSampleResult(
                        samplePrefix: prefix,
                        songIndex: songIndex,
                        durationSeconds: chunk.duration,
                        generationMs: elapsedMs,
                        outputPath: outputFile.path
                    ))
                } catch {
                    failures.append((sampleLabel, SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)))
                }
            }

            let report = ProbeReport.renderSingReport(results: results, failures: failures)
            let stderr = failures.map { "\($0.sample): \($0.message)" }.joined(separator: "\n")
            return ProbeExecutionResult(
                exitCode: failures.isEmpty ? 0 : 1,
                stdout: report + "\n",
                stderr: stderr.isEmpty ? "" : stderr + "\n"
            )

        case .volcMusic:
            guard let accessKey = environment[options.akEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !accessKey.isEmpty
            else {
                return ProbeExecutionResult(
                    exitCode: 2,
                    stderr: "Missing required credential environment variable '\(options.akEnv)' for route volc-music.\n"
                )
            }
            guard let secretKey = environment[options.skEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !secretKey.isEmpty
            else {
                return ProbeExecutionResult(
                    exitCode: 2,
                    stderr: "Missing required credential environment variable '\(options.skEnv)' for route volc-music.\n"
                )
            }
            let secrets = [accessKey, secretKey]

            guard let endpointString = options.endpoint,
                  let endpointURL = URL(string: endpointString)
            else {
                return ProbeExecutionResult(exitCode: 2, stderr: "Invalid probe configuration for route volc-music.\n")
            }

            do {
                try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            } catch {
                return ProbeExecutionResult(
                    exitCode: 1,
                    stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: secrets) + "\n"
                )
            }

            let transport = singHTTPTransport ?? URLSessionHTTPDataTransport()
            let prefix = "route-volcmusic"
            var results: [SingSampleResult] = []
            var failures: [(sample: String, message: String)] = []

            for songIndex in options.songIndices {
                let sampleLabel = "\(prefix)-song\(songIndex)"
                let lyrics = SingProbeLyrics.default[songIndex - 1]
                do {
                    let start = clock.now
                    let submitRequest = try VolcMusicProbe.makeSubmitRequest(
                        endpointBase: endpointURL,
                        billing: options.billing,
                        lyrics: lyrics,
                        prompt: options.prompt,
                        modelVersion: options.modelVersion,
                        duration: options.durationSeconds,
                        lang: options.lang,
                        gender: options.gender,
                        timbre: options.timbre,
                        genre: options.genre,
                        genreExtra: options.genreExtra,
                        mood: options.mood,
                        instrument: options.instrument,
                        scene: options.scene,
                        key: options.key,
                        kmode: options.kmode,
                        tempo: options.tempo,
                        accessKey: accessKey,
                        secretKey: secretKey,
                        date: clock.now
                    )
                    let submitResp = try await transport.send(submitRequest)
                    guard submitResp.statusCode == 200 else {
                        throw SingProbeError.httpStatus(submitResp.statusCode)
                    }
                    let submitted = try VolcMusicProbe.parseSubmitResponse(submitResp.body)

                    var resolvedURL: URL?
                    var reportedDuration = 0.0
                    let deadline = start.addingTimeInterval(options.timeoutSeconds)

                    while resolvedURL == nil {
                        if clock.now >= deadline {
                            throw SingProbeError.renderFailed("timed out waiting for Volcengine music task \(submitted.taskID)")
                        }
                        let queryRequest = try VolcMusicProbe.makeQueryRequest(
                            endpointBase: endpointURL,
                            taskID: submitted.taskID,
                            accessKey: accessKey,
                            secretKey: secretKey,
                            date: clock.now
                        )
                        let queryResp = try await transport.send(queryRequest)
                        guard queryResp.statusCode == 200 else {
                            throw SingProbeError.httpStatus(queryResp.statusCode)
                        }
                        switch try VolcMusicProbe.parseQueryResponse(queryResp.body) {
                        case .pending:
                            let sleepMs = max(1, Int((options.pollIntervalSeconds * 1000.0).rounded()))
                            try await clock.sleep(for: .milliseconds(sleepMs))
                        case .succeeded(let audioURL, let durationSeconds):
                            resolvedURL = audioURL
                            reportedDuration = durationSeconds
                        case .failed(let code, let message):
                            throw SingProbeError.serviceError(code: code, message: message)
                        }
                    }

                    guard let downloadURL = resolvedURL else {
                        throw SingProbeError.invalidResponse
                    }
                    var downloadReq = URLRequest(url: downloadURL)
                    downloadReq.httpMethod = "GET"
                    downloadReq.timeoutInterval = 60
                    let downloadResp = try await transport.send(downloadReq)
                    guard downloadResp.statusCode == 200 else {
                        throw SingProbeError.httpStatus(downloadResp.statusCode)
                    }
                    guard !downloadResp.body.isEmpty else {
                        throw SingProbeError.emptyAudio("route volc-music")
                    }

                    let chunk: AudioChunk
                    if let decoded = try? WAVCodec.decodePCM16MonoWAV(downloadResp.body),
                       decoded.sampleRate == 24_000,
                       !decoded.samples.isEmpty
                    {
                        chunk = decoded
                    } else {
                        let ext = downloadURL.pathExtension.isEmpty ? "audio" : downloadURL.pathExtension
                        let tmpFile = FileManager.default.temporaryDirectory
                            .appendingPathComponent("minimate-volcmusic-\(UUID().uuidString).\(ext)")
                        try downloadResp.body.write(to: tmpFile, options: .atomic)
                        defer { try? FileManager.default.removeItem(at: tmpFile) }
                        chunk = try WAVCodec.loadAudioFile(at: tmpFile, targetSampleRate: 24_000)
                    }

                    guard !chunk.samples.isEmpty else {
                        throw SingProbeError.emptyAudio("route volc-music")
                    }

                    let elapsedMs = max(0, clock.now.timeIntervalSince(start) * 1000.0)
                    let outputFile = outDir.appendingPathComponent("\(sampleLabel).wav")
                    try WAVCodec.writeWAV(chunks: [chunk], sampleRate: chunk.sampleRate, to: outputFile)
                    results.append(SingSampleResult(
                        samplePrefix: prefix,
                        songIndex: songIndex,
                        durationSeconds: chunk.duration > 0 ? chunk.duration : reportedDuration,
                        generationMs: elapsedMs,
                        outputPath: outputFile.path
                    ))
                } catch {
                    failures.append((sampleLabel, SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)))
                }
            }

            let report = ProbeReport.renderSingReport(results: results, failures: failures)
            let stderr = failures.map { "\($0.sample): \($0.message)" }.joined(separator: "\n")
            return ProbeExecutionResult(
                exitCode: failures.isEmpty ? 0 : 1,
                stdout: report + "\n",
                stderr: stderr.isEmpty ? "" : stderr + "\n"
            )
        }
    }

    private func runSingBlind(_ options: SingBlindOptions) -> ProbeExecutionResult {
        let inDir = URL(fileURLWithPath: options.inputDir, isDirectory: true)
        let outDir = URL(fileURLWithPath: options.outputDir, isDirectory: true)
        let fm = FileManager.default

        let entries: [String]
        do {
            entries = try fm.contentsOfDirectory(atPath: inDir.path)
        } catch {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "No route-*.wav samples found in \(options.inputDir).\n"
            )
        }

        let pattern = /^route-[a-z0-9]+-song[0-9]+\.wav$/
        let matched = entries.filter { name in
            guard name.wholeMatch(of: pattern) != nil else { return false }
            var isDir: ObjCBool = false
            let fullPath = inDir.appendingPathComponent(name).path
            return fm.fileExists(atPath: fullPath, isDirectory: &isDir) && !isDir.boolValue
        }

        guard !matched.isEmpty else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "No route-*.wav samples found in \(options.inputDir).\n"
            )
        }

        var outIsDir: ObjCBool = false
        if fm.fileExists(atPath: outDir.path, isDirectory: &outIsDir) {
            let existing = (try? fm.contentsOfDirectory(atPath: outDir.path)) ?? []
            if !outIsDir.boolValue || !existing.isEmpty {
                return ProbeExecutionResult(
                    exitCode: 2,
                    stderr: "Output directory must be empty: \(options.outputDir).\n"
                )
            }
        }

        do {
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
            let shuffled = SingBlindShuffler.shuffled(matched, seed: options.seed)
            var keyLines = ["sample,source"]
            var scoreLines = ["sample,singing_1to5,sounds_like_xiaogua_1to5,intelligible_1to5"]

            for (idx, sourceName) in shuffled.enumerated() {
                let sampleName = SingBlindShuffler.sampleName(idx + 1)
                let srcURL = inDir.appendingPathComponent(sourceName)
                let dstURL = outDir.appendingPathComponent(sampleName)
                try fm.copyItem(at: srcURL, to: dstURL)
                keyLines.append("\(sampleName),\(sourceName)")
                scoreLines.append("\(sampleName),,,")
            }

            let keyURL = inDir.appendingPathComponent("blind-key.csv")
            let scoreURL = outDir.appendingPathComponent("score-sheet.csv")
            try (keyLines.joined(separator: "\n") + "\n").write(to: keyURL, atomically: true, encoding: .utf8)
            try (scoreLines.joined(separator: "\n") + "\n").write(to: scoreURL, atomically: true, encoding: .utf8)

            return ProbeExecutionResult(
                exitCode: 0,
                stdout: "Copied \(shuffled.count) samples to \(options.outputDir). Key written to \(keyURL.path) (do not open before scoring).\n"
            )
        } catch {
            return ProbeExecutionResult(
                exitCode: 1,
                stderr: "\(error)\n"
            )
        }
    }

    private func runSongCompose(
        _ options: SongComposeProbeOptions,
        environment: [String: String]
    ) async -> ProbeExecutionResult {
        guard let apiKey = environment[options.keyEnv]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty
        else {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: "Missing required credential environment variable '\(options.keyEnv)'.\n"
            )
        }

        let transport = songComposeTransport ?? URLSessionHTTPDataTransport()
        do {
            let report = try await SongComposeProbeRunner(transport: transport, clock: clock).run(
                options: options,
                apiKey: apiKey
            )
            let rendered = ProbeReport.renderSongComposeReport(report)
            let exitCode: Int32 = report.passedCount == report.executedCount ? 0 : 1
            return ProbeExecutionResult(exitCode: exitCode, stdout: rendered + "\n")
        } catch {
            return ProbeExecutionResult(
                exitCode: 2,
                stderr: SecretRedactor.sanitizedErrorMessage(error, secrets: [apiKey]) + "\n"
            )
        }
    }

    // MARK: - Helpers

    private struct MissingEnvError: Error {
        let message: String
    }

    private func resolveCredentials(
        descriptor: ProviderDriverDescriptor,
        keyEnv: String,
        secondaryEnv: String?,
        environment: [String: String]
    ) throws -> (ProviderCredentials?, [String]) {
        let primary = environment[keyEnv]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondary = secondaryEnv.flatMap { environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }

        if descriptor.requiresPrimarySecret {
            guard let primary, !primary.isEmpty else {
                throw MissingEnvError(
                    message: "Missing required credential environment variable '\(keyEnv)' for driver '\(descriptor.id)'."
                )
            }
        }

        guard let primary, !primary.isEmpty else {
            return (nil, [])
        }
        let nonEmptySecondary = (secondary?.isEmpty == false) ? secondary : nil
        var secrets = [primary]
        if let nonEmptySecondary {
            secrets.append(nonEmptySecondary)
        }
        return (ProviderCredentials(primarySecret: primary, secondarySecret: nonEmptySecondary), secrets)
    }

    private func resolveSamplesDirectory(explicit: String?) -> URL {
        if let explicit {
            return URL(fileURLWithPath: explicit, isDirectory: true)
        }
        let candidates = [
            URL(fileURLWithPath: "../../Assets/voice-samples", isDirectory: true),
            URL(fileURLWithPath: "Assets/voice-samples", isDirectory: true),
        ]
        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return candidates[0]
    }

    private func executeRealtimeTurn(
        profile: ProviderProfile,
        sampleURL: URL,
        groupName: String?,
        credentials: ProviderCredentials?,
        chunkMs: Int,
        silenceMs: Int,
        pace: Double,
        timeoutSeconds: Double,
        transportOverride: (any WebSocketTransport)?
    ) async throws -> RealtimeTurnResult {
        let audio = try WAVCodec.loadAudioFile(at: sampleURL, targetSampleRate: 16_000)
        let instructions = try Persona.loadBundled().makeInstructions()

        let context = DriverBuildContext(
            clock: clock,
            webSocketTransport: transportOverride ?? URLSessionWebSocketTransport()
        )
        let session = try registry.makeRealtimeSession(
            profile: profile,
            credentials: credentials,
            context: context
        )

        try await session.connect(instructions: instructions)
        defer {
            Task { await session.close() }
        }

        let collector = Task<TurnCollection, Error> {
            var parser = TagParser()
            var rawText = ""
            var cleanText = ""
            var userEmotion: UserEmotion?
            var emotions: [EmotionTag] = []
            var actions: [ActionTag] = []
            var commands: [AssistantCommand] = []
            var transcript: String?
            var speechEndedAt: Date?
            var firstTextAt: Date?

            for try await event in session.output {
                switch event {
                case .speechStarted:
                    break
                case .speechEnded:
                    speechEndedAt = clock.now
                case .userTranscript(let text, let isFinal):
                    if isFinal || transcript == nil {
                        transcript = text
                    }
                case .textDelta(let delta):
                    if firstTextAt == nil {
                        firstTextAt = clock.now
                    }
                    rawText += delta
                    let segments = parser.feed(delta)
                    Self.apply(segments, cleanText: &cleanText, userEmotion: &userEmotion, emotions: &emotions, actions: &actions, commands: &commands)
                case .responseDone:
                    let trailing = parser.finish()
                    Self.apply(trailing, cleanText: &cleanText, userEmotion: &userEmotion, emotions: &emotions, actions: &actions, commands: &commands)
                    let latencyMs: Double? = {
                        guard let end = speechEndedAt, let first = firstTextAt else { return nil }
                        return max(0, first.timeIntervalSince(end) * 1000.0)
                    }()
                    return TurnCollection(
                        rawText: rawText,
                        cleanText: cleanText,
                        userEmotion: userEmotion,
                        emotions: emotions,
                        actions: actions,
                        commands: commands,
                        transcript: transcript,
                        firstTextLatencyMs: latencyMs
                    )
                case .error(let err):
                    throw err
                }
            }

            if Task.isCancelled {
                throw RealtimeError.network(underlying: "Timed out waiting for realtime response")
            }

            let trailing = parser.finish()
            Self.apply(trailing, cleanText: &cleanText, userEmotion: &userEmotion, emotions: &emotions, actions: &actions, commands: &commands)
            return TurnCollection(
                rawText: rawText,
                cleanText: cleanText,
                userEmotion: userEmotion,
                emotions: emotions,
                actions: actions,
                commands: commands,
                transcript: transcript,
                firstTextLatencyMs: nil
            )
        }

        defer { collector.cancel() }

        // Stream resampled audio in chunks. The optional trailing silence is kept only as
        // input-tail compatibility padding; in Manual mode it is not the mechanism that
        // triggers a response.
        let samplesPerChunk = max(1, (16_000 * chunkMs) / 1000)
        var offset = 0
        while offset < audio.samples.count {
            let end = min(audio.samples.count, offset + samplesPerChunk)
            let slice = Array(audio.samples[offset..<end])
            try await session.send(AudioChunk(samples: slice, sampleRate: 16_000))
            offset = end
            if pace > 0 {
                let delayMs = Double(chunkMs) / pace
                try await clock.sleep(for: .milliseconds(Int(delayMs.rounded())))
            }
        }

        let silenceSampleCount = (16_000 * silenceMs) / 1000
        var silenceRemaining = silenceSampleCount
        while silenceRemaining > 0 {
            let count = min(samplesPerChunk, silenceRemaining)
            try await session.send(AudioChunk(samples: [Int16](repeating: 0, count: count), sampleRate: 16_000))
            silenceRemaining -= count
            if pace > 0 {
                let delayMs = Double(chunkMs) / pace
                try await clock.sleep(for: .milliseconds(Int(delayMs.rounded())))
            }
        }

        // Manual turn submission is required after all input audio (including any
        // compatibility trailing padding) has been appended. Waiting here without an
        // explicit commit + response.create would incorrectly rely on server-side VAD.
        try await session.finishUserTurn()

        let timeoutTask = Task {
            try await clock.sleep(for: .seconds(timeoutSeconds))
            collector.cancel()
        }
        defer { timeoutTask.cancel() }

        let collected = try await collector.value
        let unexpectedAudio = (session as? any RealtimeSessionAuditable)?.unexpectedAudioEventCount ?? 0
        await session.close()

        return RealtimeTurnResult(
            sampleName: sampleURL.lastPathComponent,
            groupName: groupName,
            rawText: collected.rawText,
            cleanText: collected.cleanText,
            userEmotion: collected.userEmotion,
            assistantEmotions: collected.emotions,
            actions: collected.actions,
            commands: collected.commands,
            userTranscript: collected.transcript,
            firstTextLatencyMs: collected.firstTextLatencyMs,
            unexpectedAudioCount: unexpectedAudio
        )
    }

    private struct TurnCollection: Sendable {
        let rawText: String
        let cleanText: String
        let userEmotion: UserEmotion?
        let emotions: [EmotionTag]
        let actions: [ActionTag]
        let commands: [AssistantCommand]
        let transcript: String?
        let firstTextLatencyMs: Double?
    }

    private static func apply(
        _ segments: [TaggedSegment],
        cleanText: inout String,
        userEmotion: inout UserEmotion?,
        emotions: inout [EmotionTag],
        actions: inout [ActionTag],
        commands: inout [AssistantCommand]
    ) {
        for segment in segments {
            switch segment {
            case .userEmotion(let u):
                if userEmotion == nil { userEmotion = u }
            case .emotion(let e):
                emotions.append(e)
            case .action(let a):
                actions.append(a)
            case .command(let c):
                commands.append(c)
            case .text(let t):
                cleanText += t
            }
        }
    }
}
