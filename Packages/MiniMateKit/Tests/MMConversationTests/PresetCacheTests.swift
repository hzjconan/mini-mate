import Foundation
import os
import Testing
import MMAudio
import MMConversation
import MMCore

private final class PresetTestManualClock: MMCore.Clock, @unchecked Sendable {
    private struct State {
        var now: Date
        var sleepers: [(id: UUID, deadline: Date, continuation: CheckedContinuation<Void, any Error>)] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.state = OSAllocatedUnfairLock(initialState: State(now: start))
    }

    var now: Date {
        state.withLock { $0.now }
    }

    var activeSleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    func sleep(for duration: Duration) async throws {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        if seconds <= 0 { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldResumeNow = state.withLock { s -> Bool in
                    if Task.isCancelled {
                        return true
                    }
                    let deadline = s.now.addingTimeInterval(seconds)
                    s.sleepers.append((id: id, deadline: deadline, continuation: continuation))
                    return false
                }
                if shouldResumeNow {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let cancelled = state.withLock { s -> CheckedContinuation<Void, any Error>? in
                guard let idx = s.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return s.sleepers.remove(at: idx).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    func advance(by seconds: TimeInterval) {
        let due = state.withLock { s -> [CheckedContinuation<Void, any Error>] in
            s.now = s.now.addingTimeInterval(seconds)
            var ready: [CheckedContinuation<Void, any Error>] = []
            s.sleepers.removeAll { sleeper in
                if sleeper.deadline <= s.now {
                    ready.append(sleeper.continuation)
                    return true
                }
                return false
            }
            return ready
        }
        for continuation in due {
            continuation.resume()
        }
    }
}

private final class EmptyAudioTTSProvider: TTSProvider, @unchecked Sendable {
    let outputFormat: AudioFormatDescription = .pcm24kMono

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }

    func cancelAll() async {}
}

/// 第 1 句立即产出音频，第 2 句起挂起等待取消，用于 100% 确定性测试中途取消回滚。
private final class PauseOnSecondPhraseTTSProvider: TTSProvider, @unchecked Sendable {
    let outputFormat: AudioFormatDescription = .pcm24kMono
    private let countLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        let index = countLock.withLock { count -> Int in
            let current = count
            count += 1
            return current
        }
        return AsyncThrowingStream { continuation in
            if index == 0 {
                continuation.yield(AudioChunk(samples: [Int16](repeating: 42, count: 240), sampleRate: 24_000))
                continuation.finish()
                return
            }
            continuation.onTermination = { _ in }
        }
    }

    func cancelAll() async {}
}

private func makeTempPresetDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("minimate-preset-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeSmallCatalog(version: Int = 1) -> PresetCatalog {
    PresetCatalog(
        catalogVersion: version,
        phrases: [
            PresetPhrase(id: "filler.01", category: "filler", text: "嗯…我想想。", emotion: .neutral),
            PresetPhrase(id: "filler.02", category: "filler", text: "让我想一下哦。", emotion: .neutral),
            PresetPhrase(id: "filler.03", category: "filler", text: "等我理一理思路。", emotion: .neutral),
            PresetPhrase(id: "greet.01", category: "greet", text: "你来啦！", emotion: .happy),
        ]
    )
}

@Suite("PresetCatalog / PresetCacheStore / PresetSynthesizer / PresetPlayer 确定性单测")
struct PresetCacheTests {

    @Test("PresetCatalog.loadBundled() 完整性与既有 11 条 .01 首位不变性校验")
    func bundledCatalogIntegrity() throws {
        let catalog = try PresetCatalog.loadBundled()
        #expect(catalog.catalogVersion >= 1)
        #expect(catalog.phrases.count >= 40)

        let ids = catalog.phrases.map(\.id)
        #expect(Set(ids).count == ids.count)

        let categories = Set(catalog.phrases.map(\.category))
        let requiredCoreCategories = [
            "greet", "bye", "backchannel", "filler",
            "praise", "offlineNotice", "offlineFallback", "reconnected",
            "action.smile"
        ]
        for category in requiredCoreCategories {
            #expect(categories.contains(category), "Missing category \(category)")
        }
        for action in ActionTag.allCases {
            #expect(categories.contains("action.\(action.rawValue)"), "Missing action.\(action.rawValue)")
        }

        // 既有 11 条 .01 条目必须保留原 ID、原文本且位于各自类别首位
        let preservedFirsts: [(category: String, id: String, text: String)] = [
            ("greet", "greet.01", "你来啦！"),
            ("bye", "bye.01", "拜拜，下次见！"),
            ("praise", "praise.01", "哎呀，你这么说我会害羞的。"),
            ("action.smile", "action.smile.01", "嘿嘿！"),
            ("action.spin", "action.spin.01", "看我转一圈！"),
            ("action.nod", "action.nod.01", "嗯嗯！"),
            ("action.wave", "action.wave.01", "嗨，挥挥手！"),
            ("action.heart", "action.heart.01", "给你比个心！"),
            ("offlineNotice", "offlineNotice.01", "网好像断了，不过我还在这儿陪你。"),
            ("offlineFallback", "offlineFallback.01", "这个等网好了我们再聊吧。"),
            ("reconnected", "reconnected.01", "网回来啦！"),
        ]
        for expected in preservedFirsts {
            let first = catalog.phrases(in: expected.category).first
            #expect(first?.id == expected.id)
            #expect(first?.text == expected.text)
        }
    }

    @Test("P-1 & P-2：24 kHz 与 16 kHz 输入均串行合成并重采样至 24 kHz WAV，原子落盘无残留 staging")
    func synthesize24kAnd16kProducesReady24kCache() async throws {
        for sampleRate in [24_000, 16_000] {
            let root = try makeTempPresetDirectory()
            defer { try? FileManager.default.removeItem(at: root) }

            let catalog = makeSmallCatalog(version: 1)
            let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
            let identity = PresetCacheIdentity(vendor: "mock-tts", voice: "voice-a", catalogVersion: 1)
            let format = AudioFormatDescription(sampleRate: sampleRate, channels: 1, bitsPerSample: 16)
            let tts = FakeTTSProvider(outputFormat: format, millisecondsPerCharacter: 50)
            let synthesizer = DefaultPresetSynthesizer(
                cacheStore: store,
                identityProvider: { identity },
                ttsProviderFactory: { tts }
            )

            #expect(await synthesizer.status() == .missing)

            var progressCounts: [Int] = []
            for try await progress in synthesizer.synthesizeAll() {
                #expect(progress.total == catalog.phrases.count)
                progressCounts.append(progress.completed)
            }
            #expect(progressCounts == Array(0...catalog.phrases.count))
            #expect(await synthesizer.status() == .ready)
            #expect(tts.recordedRequests.count == catalog.phrases.count)

            let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(contents.contains("active"))
            #expect(contents.allSatisfy { !$0.hasPrefix(".staging-") })

            let manifestURL = root.appendingPathComponent("active/manifest.json")
            let manifestData = try Data(contentsOf: manifestURL)
            let manifest = try JSONDecoder().decode(PresetCacheManifest.self, from: manifestData)
            #expect(manifest.sampleRate == 24_000)
            #expect(manifest.vendor == "mock-tts")
            #expect(manifest.voice == "voice-a")
            #expect(manifest.entries.count == catalog.phrases.count)

            let loadedCount = await store.preload(expected: identity)
            #expect(loadedCount == catalog.phrases.count)
            for phrase in catalog.phrases {
                let chunk = await store.preloadedAudio(forPhraseID: phrase.id)
                #expect(chunk != nil)
                #expect(chunk?.sampleRate == 24_000)
                #expect(!(chunk?.samples.isEmpty ?? true))
            }
        }
    }

    @Test("P-3：vendor / voice / catalogVersion / profileUnavailable / corrupted / partial 精确状态判定")
    func cacheStaleAndPartialDetection() async throws {
        let root = try makeTempPresetDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = makeSmallCatalog(version: 1)
        let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
        let identity = PresetCacheIdentity(vendor: "vendor-a", voice: "voice-1", catalogVersion: 1)
        let synthesizer = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { identity },
            ttsProviderFactory: { FakeTTSProvider(millisecondsPerCharacter: 40) }
        )
        for try await _ in synthesizer.synthesizeAll() {}

        #expect(await store.status(for: identity) == .ready)
        #expect(await store.status(for: PresetCacheIdentity(vendor: "vendor-b", voice: "voice-1", catalogVersion: 1)) == .stale(.vendorChanged))
        #expect(await store.status(for: PresetCacheIdentity(vendor: "vendor-a", voice: "voice-2", catalogVersion: 1)) == .stale(.voiceChanged))
        #expect(await store.status(for: PresetCacheIdentity(vendor: "vendor-a", voice: "voice-1", catalogVersion: 2)) == .stale(.catalogVersionChanged))
        #expect(await store.status(for: nil) == .stale(.profileUnavailable))

        // 删除单个 WAV → .partial(done: N-1, total: N)
        let missingWAV = root.appendingPathComponent("active/greet.01.wav")
        try FileManager.default.removeItem(at: missingWAV)
        #expect(await store.status(for: identity) == .partial(done: catalog.phrases.count - 1, total: catalog.phrases.count))

        // 损坏 manifest.json → .stale(.corrupted)
        let manifestURL = root.appendingPathComponent("active/manifest.json")
        try Data("not-json".utf8).write(to: manifestURL, options: .atomic)
        #expect(await store.status(for: identity) == .stale(.corrupted))
    }

    @Test("P-2：已有 v1 有效缓存，二次合成第 3 条失败或中途取消时清理 staging 且旧 active 字节级完好")
    func failedOrCancelledReSynthesisPreservesExistingActiveCache() async throws {
        let root = try makeTempPresetDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = makeSmallCatalog(version: 1)
        let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
        let v1 = PresetCacheIdentity(vendor: "mock-tts", voice: "v1", catalogVersion: 1)
        let synth1 = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { v1 },
            ttsProviderFactory: { FakeTTSProvider(millisecondsPerCharacter: 40) }
        )
        for try await _ in synth1.synthesizeAll() {}

        let manifestURL = root.appendingPathComponent("active/manifest.json")
        let originalManifestBytes = try Data(contentsOf: manifestURL)

        // 场景 A：第 3 条失败
        let v2 = PresetCacheIdentity(vendor: "mock-tts", voice: "v2", catalogVersion: 1)
        let failingTTS = FakeTTSProvider(millisecondsPerCharacter: 40) { sentence, _ in
            if sentence == catalog.phrases[2].text {
                return TTSError.synthesisFailed("boom")
            }
            return nil
        }
        let synthFail = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { v2 },
            ttsProviderFactory: { failingTTS }
        )

        var caughtError: (any Error)?
        do {
            for try await _ in synthFail.synthesizeAll() {}
        } catch {
            caughtError = error
        }
        #expect(caughtError != nil)
        let afterFailBytes = try Data(contentsOf: manifestURL)
        #expect(afterFailBytes == originalManifestBytes)
        let rootItemsAfterFail = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(rootItemsAfterFail.allSatisfy { !$0.hasPrefix(".staging-") })
        #expect(await store.status(for: v1) == .ready)

        // 场景 B：中途取消流（第 1 条完成后消费端 break，第 2 条挂起被取消）
        let synthCancel = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { v2 },
            ttsProviderFactory: { PauseOnSecondPhraseTTSProvider() }
        )

        var sawFirstCompletion = false
        for try await progress in synthCancel.synthesizeAll() {
            if progress.completed >= 1 {
                sawFirstCompletion = true
                break
            }
        }
        #expect(sawFirstCompletion == true)

        // 等待 worker 收到 onTermination 取消并清理 staging 目录
        while await synthCancel.status() != .stale(.voiceChanged) {
            await Task.yield()
        }

        let afterCancelBytes = try Data(contentsOf: manifestURL)
        #expect(afterCancelBytes == originalManifestBytes)
        let rootItemsAfterCancel = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(rootItemsAfterCancel.allSatisfy { !$0.hasPrefix(".staging-") })
        #expect(await store.status(for: v1) == .ready)
    }

    @Test("异常反例：并发重复合成抛 alreadySynthesizing、空音频抛 emptyAudio、路径穿越判 corrupted")
    func concurrencyEmptyAudioAndPathTraversalGuards() async throws {
        let root = try makeTempPresetDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = makeSmallCatalog(version: 1)
        let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
        let identity = PresetCacheIdentity(vendor: "mock-tts", voice: "v1", catalogVersion: 1)

        // 1. 并发重复调用 synthesizeAll()
        let clock = PresetTestManualClock()
        let slowTTS = FakeTTSProvider(millisecondsPerCharacter: 40, chunkDelay: .milliseconds(100), clock: clock)
        let synth = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { identity },
            ttsProviderFactory: { slowTTS }
        )

        let firstTask = Task {
            for try await _ in synth.synthesizeAll() {}
        }
        // 等待第一个流确定进入 inFlight（status 从 .missing 变为 .partial）
        while await synth.status() == .missing {
            await Task.yield()
        }

        var duplicateError: PresetSynthesisError?
        do {
            for try await _ in synth.synthesizeAll() {}
        } catch let error as PresetSynthesisError {
            duplicateError = error
        }
        #expect(duplicateError == .alreadySynthesizing)

        firstTask.cancel()
        clock.advance(by: 1.0)
        _ = await firstTask.result

        // 2. 空音频输出抛 .emptyAudio
        let emptySynth = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { identity },
            ttsProviderFactory: { EmptyAudioTTSProvider() }
        )
        var emptyError: PresetSynthesisError?
        do {
            for try await _ in emptySynth.synthesizeAll() {}
        } catch let error as PresetSynthesisError {
            emptyError = error
        }
        #expect(emptyError == .emptyAudio(phraseID: catalog.phrases[0].id))

        // 3. manifest 含 ../evil.wav 路径穿越判 .stale(.corrupted)
        let activeDir = root.appendingPathComponent("active", isDirectory: true)
        try FileManager.default.createDirectory(at: activeDir, withIntermediateDirectories: true)
        let evilFile = root.appendingPathComponent("evil.wav")
        try WAVCodec.writeWAV(
            chunks: [AudioChunk(samples: [Int16](repeating: 100, count: 240), sampleRate: 24_000)],
            sampleRate: 24_000,
            to: evilFile
        )
        var evilEntries: [String: PresetCacheManifest.Entry] = [:]
        for phrase in catalog.phrases {
            evilEntries[phrase.id] = .init(fileName: "../evil.wav", durationSeconds: 0.01)
        }
        let evilManifest = PresetCacheManifest(
            vendor: identity.vendor,
            voice: identity.voice,
            catalogVersion: identity.catalogVersion,
            sampleRate: 24_000,
            generatedAt: Date(),
            entries: evilEntries
        )
        let manifestData = try JSONEncoder().encode(evilManifest)
        try manifestData.write(to: activeDir.appendingPathComponent("manifest.json"), options: .atomic)

        #expect(await store.status(for: identity) == .stale(.corrupted))
        #expect(await store.audioFileURL(forPhraseID: catalog.phrases[0].id, expected: identity) == nil)
        #expect(await store.preload(expected: identity) == 0)
    }

    @Test("PP-1–PP-5：预加载、防连重、interruptible/emitsEmotion 开关、stop 返回 .stopped、失效清空内存")
    func presetPlayerContracts() async throws {
        let root = try makeTempPresetDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = makeSmallCatalog(version: 1)
        let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
        let v1 = PresetCacheIdentity(vendor: "mock-tts", voice: "v1", catalogVersion: 1)
        let synth = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { v1 },
            ttsProviderFactory: { FakeTTSProvider(millisecondsPerCharacter: 40) }
        )
        for try await _ in synth.synthesizeAll() {}

        let currentIdentityLock = OSAllocatedUnfairLock<PresetCacheIdentity?>(initialState: v1)
        let emittedEventsLock = OSAllocatedUnfairLock<[ConversationEvent]>(initialState: [])
        let recordedLatenciesLock = OSAllocatedUnfairLock<[TimeInterval]>(initialState: [])
        let clock = PresetTestManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(200), clock: clock)
        try await audioIO.start()

        let player = DefaultPresetPlayer(
            cacheStore: store,
            audioIO: audioIO,
            identityProvider: { currentIdentityLock.withLock { $0 } },
            clock: clock,
            onEvent: { event in emittedEventsLock.withLock { $0.append(event) } },
            onPlayLatency: { latency in recordedLatenciesLock.withLock { $0.append(latency) } },
            randomIndex: { _ in 0 }
        )
        await player.preload()
        #expect(await player.hasReadyPhrase(in: "filler") == true)

        // 1. 连续两次播放同类别不重复
        let play1Task = Task {
            await player.play(category: "filler", turnID: UUID(), interruptible: true, emitsEmotion: true)
        }
        while clock.activeSleeperCount == 0 || audioIO.playbackWaiterCount == 0 {
            await Task.yield()
        }
        clock.advance(by: 0.25)
        let playback1 = await play1Task.value
        #expect(playback1?.result == .completed)

        let play2Task = Task {
            await player.play(category: "filler", turnID: UUID(), interruptible: true, emitsEmotion: true)
        }
        while clock.activeSleeperCount == 0 || audioIO.playbackWaiterCount == 0 {
            await Task.yield()
        }
        clock.advance(by: 0.25)
        let playback2 = await play2Task.value
        #expect(playback2?.result == .completed)
        #expect(playback1?.phrase.id != playback2?.phrase.id)
        #expect(recordedLatenciesLock.withLock { $0.count } == 2)

        // 2. interruptible: false + emitsEmotion: false 经 flush() 不中断、不发情绪事件
        let eventCountBefore = emittedEventsLock.withLock { $0.count }
        let nonIntTurn = UUID()
        let nonIntTask = Task {
            await player.play(category: "greet", turnID: nonIntTurn, interruptible: false, emitsEmotion: false)
        }
        while clock.activeSleeperCount == 0 || audioIO.playbackWaiterCount == 0 {
            await Task.yield()
        }
        await audioIO.flush()
        clock.advance(by: 0.25)
        let nonIntPlayback = await nonIntTask.value
        #expect(nonIntPlayback?.result == .completed)
        #expect(emittedEventsLock.withLock { $0.count } == eventCountBefore)
        let lastEnqueued = audioIO.enqueuedItems.last
        #expect(lastEnqueued?.turnID == nonIntTurn)
        #expect(lastEnqueued?.interruptible == false)

        // 3. stop(turnID:) 定向打断返回 .stopped
        let stopTurn = UUID()
        let stopTask = Task {
            await player.play(category: "filler", turnID: stopTurn, interruptible: false, emitsEmotion: true)
        }
        while clock.activeSleeperCount == 0 || audioIO.playbackWaiterCount == 0 {
            await Task.yield()
        }
        await player.stop(turnID: stopTurn)
        let stoppedPlayback = await stopTask.value
        #expect(stoppedPlayback?.result == .stopped)
        #expect(audioIO.cancelledTurnIDs.contains(stopTurn))

        // 4. 切换 voice 导致缓存失效后，preload() 清空内存且 play() 返回 nil
        currentIdentityLock.withLock { $0 = PresetCacheIdentity(vendor: "mock-tts", voice: "v2", catalogVersion: 1) }
        await player.preload()
        #expect(await player.hasReadyPhrase(in: "filler") == false)
        let stalePlayback = await player.play(category: "filler")
        #expect(stalePlayback == nil)
    }

    @Test("PF-11：photo.askReady 多条轮换，连续选择多次相邻两次不重复")
    func photoAskReadyRotationNeverRepeatsConsecutively() async throws {
        let root = try makeTempPresetDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let catalog = PresetCatalog(
            catalogVersion: 2,
            phrases: [
                PresetPhrase(id: "photo.askReady.01", category: "photo.askReady", text: "准备好了吗？", emotion: .playful),
                PresetPhrase(id: "photo.askReady.02", category: "photo.askReady", text: "摆好姿势了吗？", emotion: .playful),
                PresetPhrase(id: "photo.askReady.03", category: "photo.askReady", text: "可以拍了吗？", emotion: .playful),
            ]
        )
        let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
        var previousID: String?
        for step in 0..<12 {
            let selected = await store.selectPhrase(
                in: "photo.askReady",
                requirePreloadedAudio: false,
                randomIndex: { count in step % count }
            )
            #expect(selected != nil)
            if let previousID {
                #expect(selected?.phrase.id != previousID)
            }
            previousID = selected?.phrase.id
        }
    }
}
