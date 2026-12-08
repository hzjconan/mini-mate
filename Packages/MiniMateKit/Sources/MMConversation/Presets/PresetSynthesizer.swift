import Foundation
import os
import MMAudio
import MMCore

public struct PresetSynthesisProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let currentPhraseID: String?
    public let currentPhraseText: String?

    public init(
        completed: Int,
        total: Int,
        currentPhraseID: String? = nil,
        currentPhraseText: String? = nil
    ) {
        self.completed = completed
        self.total = total
        self.currentPhraseID = currentPhraseID
        self.currentPhraseText = currentPhraseText
    }
}

public enum PresetSynthesisError: Error, Sendable, Equatable, LocalizedError {
    case alreadySynthesizing
    case missingTTSConfiguration(String)
    case emptyAudio(phraseID: String)
    case synthesisFailed(phraseID: String, reason: String)
    case storageFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .alreadySynthesizing:
            return "预合成短句正在生成中，请稍候。"
        case .missingTTSConfiguration(let detail):
            return detail
        case .emptyAudio(let phraseID):
            return "短句 \(phraseID) 未返回有效音频。"
        case .synthesisFailed(let phraseID, let reason):
            return "短句 \(phraseID) 合成失败：\(reason)"
        case .storageFailed(let reason):
            return "保存预合成短句失败：\(reason)"
        case .cancelled:
            return "已取消生成预合成短句。"
        }
    }
}

public protocol PresetSynthesizer: Sendable {
    func status() async -> PresetCacheStatus
    func synthesizeAll() -> AsyncThrowingStream<PresetSynthesisProgress, Error>
}

public final class DefaultPresetSynthesizer: PresetSynthesizer, @unchecked Sendable {
    private struct InFlightState {
        var isSynthesizing: Bool = false
        var done: Int = 0
        var total: Int = 0
    }

    private let cacheStore: PresetCacheStore
    private let identityProvider: @Sendable () async -> PresetCacheIdentity?
    private let ttsProviderFactory: @Sendable () async throws -> any TTSProvider
    private let clock: any MMCore.Clock
    private let state = OSAllocatedUnfairLock(initialState: InFlightState())

    public init(
        cacheStore: PresetCacheStore,
        identityProvider: @escaping @Sendable () async -> PresetCacheIdentity?,
        ttsProviderFactory: @escaping @Sendable () async throws -> any TTSProvider,
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.cacheStore = cacheStore
        self.identityProvider = identityProvider
        self.ttsProviderFactory = ttsProviderFactory
        self.clock = clock
    }

    public func status() async -> PresetCacheStatus {
        let inProgress: (done: Int, total: Int)? = state.withLock { s in
            s.isSynthesizing ? (done: s.done, total: s.total) : nil
        }
        let identity = await identityProvider()
        return await cacheStore.status(for: identity, inProgress: inProgress)
    }

    public func synthesizeAll() -> AsyncThrowingStream<PresetSynthesisProgress, Error> {
        let total = cacheStore.catalog.phrases.count
        let acquired = state.withLock { s -> Bool in
            if s.isSynthesizing { return false }
            s.isSynthesizing = true
            s.done = 0
            s.total = total
            return true
        }
        guard acquired else {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: PresetSynthesisError.alreadySynthesizing)
            }
        }

        return AsyncThrowingStream { continuation in
            let worker = Task { [weak self] in
                guard let self else {
                    continuation.finish(throwing: PresetSynthesisError.cancelled)
                    return
                }
                await self.runSynthesis(continuation: continuation)
            }
            continuation.onTermination = { _ in
                worker.cancel()
            }
        }
    }

    private func runSynthesis(
        continuation: AsyncThrowingStream<PresetSynthesisProgress, Error>.Continuation
    ) async {
        let catalog = cacheStore.catalog
        let total = catalog.phrases.count
        var stagingURL: URL?
        var ttsProvider: (any TTSProvider)?

        defer {
            state.withLock { s in
                s.isSynthesizing = false
                s.done = 0
                s.total = 0
            }
        }

        do {
            try Task.checkCancellation()

            guard let identity = await identityProvider() else {
                throw PresetSynthesisError.missingTTSConfiguration("请先在设置中配置并启用情感语音服务。")
            }

            let provider: any TTSProvider
            do {
                provider = try await ttsProviderFactory()
            } catch let error as PresetSynthesisError {
                throw error
            } catch {
                throw PresetSynthesisError.missingTTSConfiguration(
                    SecretRedactor.sanitizedErrorMessage(error)
                )
            }
            ttsProvider = provider

            let staging = cacheStore.makeStagingDirectoryURL()
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            } catch {
                throw PresetSynthesisError.storageFailed(SecretRedactor.sanitizedErrorMessage(error))
            }
            stagingURL = staging

            continuation.yield(PresetSynthesisProgress(completed: 0, total: total))

            var entries: [String: PresetCacheManifest.Entry] = [:]
            entries.reserveCapacity(total)

            for (index, phrase) in catalog.phrases.enumerated() {
                try Task.checkCancellation()

                var chunks: [AudioChunk] = []
                do {
                    for try await chunk in provider.synthesize(phrase.text, emotion: phrase.emotion) {
                        try Task.checkCancellation()
                        if !chunk.samples.isEmpty {
                            chunks.append(chunk)
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as PresetSynthesisError {
                    throw error
                } catch {
                    throw PresetSynthesisError.synthesisFailed(
                        phraseID: phrase.id,
                        reason: SecretRedactor.sanitizedErrorMessage(error)
                    )
                }

                try Task.checkCancellation()
                guard !chunks.isEmpty else {
                    throw PresetSynthesisError.emptyAudio(phraseID: phrase.id)
                }

                let fileName = "\(phrase.id).wav"
                let wavURL = staging.appendingPathComponent(fileName, isDirectory: false)
                do {
                    try WAVCodec.writeWAV(
                        chunks: chunks,
                        sampleRate: PresetCacheStore.targetSampleRate,
                        to: wavURL
                    )
                } catch {
                    throw PresetSynthesisError.storageFailed(SecretRedactor.sanitizedErrorMessage(error))
                }

                let writtenDuration: TimeInterval
                if let writtenData = try? Data(contentsOf: wavURL),
                   let decoded = try? WAVCodec.decodePCM16MonoWAV(writtenData),
                   decoded.sampleRate > 0
                {
                    writtenDuration = Double(decoded.samples.count) / Double(decoded.sampleRate)
                } else {
                    writtenDuration = chunks.reduce(0.0) { $0 + $1.duration }
                }

                entries[phrase.id] = PresetCacheManifest.Entry(
                    fileName: fileName,
                    durationSeconds: writtenDuration
                )

                let completed = index + 1
                state.withLock { s in
                    s.done = completed
                }
                continuation.yield(PresetSynthesisProgress(
                    completed: completed,
                    total: total,
                    currentPhraseID: phrase.id,
                    currentPhraseText: phrase.text
                ))
            }

            try Task.checkCancellation()

            let manifest = PresetCacheManifest(
                vendor: identity.vendor,
                voice: identity.voice,
                catalogVersion: identity.catalogVersion,
                sampleRate: PresetCacheStore.targetSampleRate,
                generatedAt: clock.now,
                entries: entries
            )
            do {
                try await cacheStore.commitStagingDirectory(staging, manifest: manifest)
                stagingURL = nil
            } catch {
                throw PresetSynthesisError.storageFailed(SecretRedactor.sanitizedErrorMessage(error))
            }

            _ = await cacheStore.preload(expected: identity)
            continuation.finish()
        } catch is CancellationError {
            if let ttsProvider {
                await ttsProvider.cancelAll()
            }
            if let stagingURL {
                try? FileManager.default.removeItem(at: stagingURL)
            }
            continuation.finish(throwing: PresetSynthesisError.cancelled)
        } catch {
            if let ttsProvider {
                await ttsProvider.cancelAll()
            }
            if let stagingURL {
                try? FileManager.default.removeItem(at: stagingURL)
            }
            continuation.finish(throwing: error)
        }
    }
}
