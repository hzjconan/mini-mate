import Foundation
import MMAudio
import MMCore
import os

struct OfflineConversationDependencies: Sendable {
    struct StopPhrasePreparation: Sendable {
        let canPrepareWithoutPrompt: @Sendable () -> Bool
        let beforePrepare: (@Sendable () async -> Void)?

        static let system = Self(
            canPrepareWithoutPrompt: { SystemLocalTranscriber.canPrepareStopPhraseWithoutPrompt },
            beforePrepare: nil
        )
    }

    struct Phrase: Decodable, Sendable {
        let id: String
        let category: String
        let text: String
        let emotion: EmotionTag

        static let perceptionOnlyNotice = Self(
            id: "offlineNotice.perceptionOnly",
            category: "offlineNotice",
            text: "网好像断了。现在听不了语音，我还可以回应你的表情和手势。",
            emotion: .concerned
        )
    }

    private struct Catalog: Decodable {
        let catalogVersion: Int
        let phrases: [Phrase]
    }

    let transcriber: any LocalTranscriber
    let matcher: any IntentMatcher
    let tts: any TTSProvider
    let cachedAudio: (@Sendable (String) async -> [AudioChunk]?)?
    let phraseSelector: (@Sendable (String) async -> Phrase?)?
    let paths: @Sendable () -> AsyncStream<ConversationNetworkPath>
    let refreshContext: (@Sendable () async throws -> String?)?
    let stopPhrasePreparation: StopPhrasePreparation

    init(
        transcriber: any LocalTranscriber = SystemLocalTranscriber(),
        matcher: any IntentMatcher = OfflineIntentMatcher.bundled,
        tts: any TTSProvider = SystemTTSProvider(),
        cachedAudio: (@Sendable (String) async -> [AudioChunk]?)? = nil,
        phraseSelector: (@Sendable (String) async -> Phrase?)? = nil,
        paths: @escaping @Sendable () -> AsyncStream<ConversationNetworkPath> = { ConversationNetworkPath.monitor() },
        refreshContext: (@Sendable () async throws -> String?)? = nil,
        stopPhrasePreparation: StopPhrasePreparation = .system
    ) {
        self.transcriber = transcriber
        self.matcher = matcher
        self.tts = tts
        self.cachedAudio = cachedAudio
        self.phraseSelector = phraseSelector
        self.paths = paths
        self.refreshContext = refreshContext
        self.stopPhrasePreparation = stopPhrasePreparation
    }

    func match(_ transcript: String) -> (OfflineIntent, Phrase) {
        let intent = OfflineIntentMatcher.bundled.intent(matcher.match(transcript).intentID)
        return (intent, phrase(intent.replyCategory))
    }

    func matchAsync(_ transcript: String) async -> (OfflineIntent, Phrase) {
        let intent = OfflineIntentMatcher.bundled.intent(matcher.match(transcript).intentID)
        let selected = await phraseAsync(intent.replyCategory)
        return (intent, selected)
    }

    func phraseAsync(_ category: String) async -> Phrase {
        if let selected = await phraseSelector?(category) {
            return selected
        }
        return phrase(category)
    }

    func phrase(_ category: String) -> Phrase {
        if let phrase = Self.phrases.first(where: { $0.category == category }) { return phrase }
        // A damaged bundle still has deterministic text for loss, recovery and unknown input.
        let text: String
        let emotion: EmotionTag
        switch category {
        case "offlineNotice": (text, emotion) = ("网好像断了，不过我还在这儿陪你。", .concerned)
        case "reconnected": (text, emotion) = ("网回来啦！", .happy)
        default: (text, emotion) = ("这个等网好了我们再聊吧。", .gentle)
        }
        return Phrase(id: category + ".01", category: category, text: text, emotion: emotion)
    }

    func withPresetCache(
        store: PresetCacheStore?,
        identityProvider: (@Sendable () async -> PresetCacheIdentity?)?
    ) -> OfflineConversationDependencies {
        guard let store else { return self }
        let resolvedSelector = self.phraseSelector ?? { category in
            let identity = await identityProvider?()
            guard await store.isPreloadedReady(for: identity) else { return nil }
            guard let picked = await store.selectPhrase(in: category, requirePreloadedAudio: true) else {
                return nil
            }
            return Phrase(
                id: picked.phrase.id,
                category: picked.phrase.category,
                text: picked.phrase.text,
                emotion: picked.phrase.emotion
            )
        }
        let resolvedCachedAudio = self.cachedAudio ?? { phraseID in
            let identity = await identityProvider?()
            if let chunk = await store.preloadedAudioIfReady(forPhraseID: phraseID, expected: identity) {
                return [chunk]
            }
            return nil
        }
        return OfflineConversationDependencies(
            transcriber: transcriber,
            matcher: matcher,
            tts: tts,
            cachedAudio: resolvedCachedAudio,
            phraseSelector: resolvedSelector,
            paths: paths,
            refreshContext: refreshContext,
            stopPhrasePreparation: stopPhrasePreparation
        )
    }

    private static let phrases: [Phrase] = PresetCatalog.bundled.phrases.map {
        Phrase(id: $0.id, category: $0.category, text: $0.text, emotion: $0.emotion)
    }
}

/// The offline and online paths share a conversation actor, audio device and turn pipeline.
public final class OfflineConversationEngine: ConversationEngine, ConversationEngineDiagnostics {
    private let engine: RealtimeTextConversationEngine

    public var events: AsyncStream<ConversationEvent> { engine.events }
    public var diagnostics: AsyncStream<ConversationDiagnosticsSnapshot> { engine.diagnostics }

    public convenience init(
        audioIO: any AudioIO,
        sessionFactory: @escaping @Sendable () throws -> any RealtimeTextSession,
        ttsProvider: any TTSProvider,
        voiceGateFactory: (@Sendable (VoiceGateKind, VoiceGateParams) -> any VoiceActivityGate)? = nil,
        stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil,
        clock: any MMCore.Clock = SystemClock(),
        config: RealtimeTextConversationEngineConfig = RealtimeTextConversationEngineConfig(),
        onRecordingEvent: (@Sendable (ConversationRecordingEvent) -> Void)? = nil,
        refreshMemoryContext: (@Sendable (MemoryContextRefresh) async throws -> String?)? = nil,
        refreshRecoveryContext: (@Sendable () async throws -> String?)? = nil,
        greetingStateStore: (any GreetingStateStore)? = nil,
        presetCacheStore: PresetCacheStore? = nil,
        presetIdentityProvider: (@Sendable () async -> PresetCacheIdentity?)? = nil,
        presetPlayer: (any PresetPlayer)? = nil,
        treasurePlayback: TreasurePlaybackDependencies? = nil
    ) {
        self.init(audioIO: audioIO, sessionFactory: sessionFactory, ttsProvider: ttsProvider,
                  voiceGateFactory: voiceGateFactory, stopPhraseRecognizer: stopPhraseRecognizer, clock: clock,
                  config: config, onRecordingEvent: onRecordingEvent, refreshMemoryContext: refreshMemoryContext,
                  offline: OfflineConversationDependencies(refreshContext: refreshRecoveryContext),
                  greetingStateStore: greetingStateStore,
                  presetCacheStore: presetCacheStore,
                  presetIdentityProvider: presetIdentityProvider,
                  presetPlayer: presetPlayer,
                  treasurePlayback: treasurePlayback)
    }

    init(
        audioIO: any AudioIO,
        sessionFactory: @escaping @Sendable () throws -> any RealtimeTextSession,
        ttsProvider: any TTSProvider,
        voiceGateFactory: (@Sendable (VoiceGateKind, VoiceGateParams) -> any VoiceActivityGate)? = nil,
        stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil,
        clock: any MMCore.Clock = SystemClock(),
        config: RealtimeTextConversationEngineConfig = RealtimeTextConversationEngineConfig(),
        onRecordingEvent: (@Sendable (ConversationRecordingEvent) -> Void)? = nil,
        refreshMemoryContext: (@Sendable (MemoryContextRefresh) async throws -> String?)? = nil,
        offline: OfflineConversationDependencies,
        greetingStateStore: (any GreetingStateStore)? = nil,
        presetCacheStore: PresetCacheStore? = nil,
        presetIdentityProvider: (@Sendable () async -> PresetCacheIdentity?)? = nil,
        presetPlayer: (any PresetPlayer)? = nil,
        treasurePlayback: TreasurePlaybackDependencies? = nil
    ) {
        let resolvedOffline = offline.withPresetCache(
            store: presetCacheStore,
            identityProvider: presetIdentityProvider
        )
        engine = RealtimeTextConversationEngine(
            audioIO: audioIO, sessionFactory: sessionFactory, ttsProvider: ttsProvider,
            voiceGateFactory: voiceGateFactory, stopPhraseRecognizer: stopPhraseRecognizer,
            clock: clock, config: config, onRecordingEvent: onRecordingEvent, refreshMemoryContext: refreshMemoryContext,
            offline: resolvedOffline, greetingStateStore: greetingStateStore,
            presetPlayer: presetPlayer,
            presetCacheStore: presetCacheStore,
            presetIdentityProvider: presetIdentityProvider,
            treasurePlayback: treasurePlayback
        )
    }

    public func start(context: SessionContext) async throws {
        OfflineIntentMatcher.prewarm()
        try await engine.start(context: context)
    }

    public func stop() async { await engine.stop() }
    public func setGazeDecision(_ decision: GazeGateDecision) { engine.setGazeDecision(decision) }
    public func setUserLookingAtScreen(_ isLooking: Bool?) { engine.setUserLookingAtScreen(isLooking) }
    public func setUserMouthSpeaking(_ isSpeaking: Bool?) { engine.setUserMouthSpeaking(isSpeaking) }
    public func setCloudVoiceSuspended(_ suspended: Bool) async { await engine.setCloudVoiceSuspended(suspended) }
    public func setMuted(_ muted: Bool) { engine.setMuted(muted) }
    public func interrupt() { engine.interrupt() }
    public func holdReplies() { engine.holdReplies() }
    public func releaseReplies(discardingTurnsStartedBefore t: TimeInterval) {
        engine.releaseReplies(discardingTurnsStartedBefore: t)
    }
    public func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult {
        await engine.performGreeting(trigger: trigger)
    }
    public func performGreetingDebugPreview(questionID: String?) async -> GreetingPlaybackResult {
        await engine.performGreetingDebugPreview(questionID: questionID)
    }
    public func performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult {
        await engine.performSong(request)
    }
    public func waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome? {
        await engine.waitForSongEnd(songID)
    }
    public func setSongComposing(_ composing: Bool) {
        engine.setSongComposing(composing)
    }
    public func performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult {
        await engine.performSongNotice(notice)
    }
    public func refreshTreasureGags() async { await engine.refreshTreasureGags() }
    public func invalidateInvitation() async { await engine.invalidateInvitation() }
    public func revokeTreasureGags() async { await engine.revokeTreasureGags() }

    public func invalidateTreasurePlayback(treasureID: UUID?, playID: UUID?) async {
        await engine.invalidateTreasurePlayback(treasureID: treasureID, playID: playID)
    }
    public func currentDiagnostics() async -> ConversationDiagnosticsSnapshot { await engine.currentDiagnostics() }
    public func recordThinkingShown(at timestamp: TimeInterval) async { await engine.recordThinkingShown(at: timestamp) }
    public func updateVoiceGateKind(_ kind: VoiceGateKind) async { await engine.updateVoiceGateKind(kind) }
    public func updateVoiceGateParams(_ params: VoiceGateParams) async { await engine.updateVoiceGateParams(params) }
    public func updateBargeInParams(_ params: BargeInParams) async { await engine.updateBargeInParams(params) }
    public func updatePlaybackGain(_ gain: Float) async { await engine.updatePlaybackGain(gain) }
    public func setOutputLevelHoldDuration(_ seconds: TimeInterval) async { await engine.setOutputLevelHoldDuration(seconds) }
    public func resetDiagnostics() async { await engine.resetDiagnostics() }
    public func reconnectNow() async { await engine.reconnectNow() }
    public func updateFillerPolicy(_ policy: FillerPolicy) async { await engine.updateFillerPolicy(policy) }
    public func playDebugPreset(category: String) async -> PresetPlayback? {
        await engine.playDebugPreset(category: category)
    }
    public func setMouthVoiceGateEnabled(_ enabled: Bool) async {
        await engine.setMouthVoiceGateEnabled(enabled)
    }
    func processedInputChunkCount() async -> Int { await engine.processedInputChunkCount() }
}

#if DEBUG
extension OfflineConversationEngine {
    /// Evaluates the shipping normalizer and embedding on fixed local input only.
    public static func intentCalibrationReport() -> String {
        let matcher = OfflineIntentMatcher.bundled
        guard OfflineIntentMatcher.prewarmCalibration() else { return "OFFLINE_INTENT_CALIBRATION unavailable" }

        let positives: [(String, [String])] = [
            ("greet", ["你好", "早上好", "早啊小瓜", "好久不见小瓜", "哈喽"]),
            ("bye", ["再见", "晚安", "我要先离开了", "待会儿见", "回头见啦"]),
            ("praise", ["你真可爱", "喜欢你", "你做得太棒了", "小瓜好招人喜欢", "你真的很讨人喜欢"]),
            ("smile", ["笑一个", "笑一下", "露个笑脸给我看看", "给我一个笑容", "对我微笑一下"]),
            ("spin", ["转个圈", "转一下", "给我原地旋转一圈", "在原地转一个圈给我看看", "原地转一转"]),
            ("nod", ["点点头", "点个头", "轻轻点一下头", "给我点一下头", "把头点一下"]),
            ("wave", ["挥挥手", "招招手", "朝我挥动你的手", "抬起手来挥一挥", "摆摆你的手"]),
            ("heart", ["比个心", "比心", "用手做个爱心吧", "用手摆个爱心给我", "给我做一个心形手势"]),
        ]
        let negatives = [
            "今天天气怎么样", "你会做饭吗", "别转圈", "先挥挥手再转个圈", "我说过笑一下",
            "如果我走了记得关灯", "别点头呀", "我要买一个新手机", "我刚刚走过一个转角", "红色的心形糖果",
            "你觉得今天会下雨吗", "现在几点了", "不要跟我比心", "先点个头再比个心", "她说好棒",
            "我刚读到一首诗", "昨晚我睡得很迟", "公园有个圆形喷泉", "那朵花看起来很可爱", "这个电影有点搞笑",
        ]

        struct Sample {
            let text: String
            let expected: String
            let blind: Bool
            let keyword: IntentMatch?
            let distances: [OfflineIntentMatcher.Distance]

            func match(policy: OfflineIntentMatcher.EmbeddingPolicy?) -> IntentMatch {
                if let keyword { return keyword }
                if let policy { return OfflineIntentMatcher.match(distances: distances, policy: policy) }
                return .fallback
            }
        }

        func sample(_ text: String, expected: String, blind: Bool) -> Sample {
            let normalized = OfflineIntentMatcher.normalize(text)
            return Sample(text: text, expected: expected, blind: blind, keyword: matcher.keyword(in: normalized),
                          distances: matcher.distances(for: normalized))
        }
        let samples = positives.flatMap { expected, texts in
            texts.enumerated().map { index, text in sample(text, expected: expected, blind: index >= 3) }
        } + negatives.enumerated().map { index, text in sample(text, expected: "fallback", blind: index >= 10) }

        let calibration = samples.filter { !$0.blind }
        let blind = samples.filter(\.blind)
        typealias Policy = OfflineIntentMatcher.EmbeddingPolicy
        func score(_ set: [Sample], policy: Policy?) -> (correct: Int, wrongActions: Int, falseAccepts: Int) {
            let matches = set.map { ($0.expected, $0.match(policy: policy).intentID) }
            return (
                matches.count { $0.0 != "fallback" && $0.0 == $0.1 },
                matches.count { $0.0 != "fallback" && $0.1 != "fallback" && $0.0 != $0.1 },
                matches.count { $0.0 == "fallback" && $0.1 != "fallback" }
            )
        }

        let calibrationRankings = calibration.filter { $0.keyword == nil }.map(\.distances)
        let thresholds = Set(calibrationRankings.compactMap { $0.first?.value.nextUp }).sorted()
        let margins = Set(calibrationRankings.compactMap { distances -> Double? in
            distances.count >= 2 ? distances[1].value - distances[0].value : nil
        } + [0]).filter { $0 >= 0 }.sorted(by: >)

        var best: Policy?
        var bestCount = score(calibration, policy: nil).correct
        for threshold in thresholds {
            for margin in margins {
                let policy = Policy(threshold: threshold, minimumMargin: margin)
                let result = score(calibration, policy: policy)
                if result.wrongActions == 0, result.falseAccepts == 0, result.correct > bestCount {
                    best = policy
                    bestCount = result.correct
                }
            }
        }

        let baseline = score(blind, policy: nil)
        let measured = score(blind, policy: best)
        let passed = best != nil && measured.wrongActions == 0 && measured.falseAccepts == 0
            && measured.correct > baseline.correct
        var lines = [
            "OFFLINE_INTENT_CALIBRATION BEGIN",
            "OFFLINE_INTENT_CALIBRATION policy=\(best.map { "threshold=\($0.threshold) margin=\($0.minimumMargin)" } ?? "none")",
            "OFFLINE_INTENT_CALIBRATION blindBaseline=\(baseline.correct)/16 blindCorrect=\(measured.correct)/16 wrongActions=\(measured.wrongActions) falseAccepts=\(measured.falseAccepts)/10 passed=\(passed)",
        ]
        for input in samples {
            let outcome = input.match(policy: best)
            let nearest = input.distances.prefix(2).map { "\($0.intentID):\($0.value)" }.joined(separator: ",")
            lines.append("OFFLINE_INTENT_CALIBRATION \(input.blind ? "blind" : "fit") | \(input.text) | expected=\(input.expected) got=\(outcome.intentID)/\(outcome.layer) | \(nearest)")
        }
        lines.append("OFFLINE_INTENT_CALIBRATION END")
        return lines.joined(separator: "\n")
    }
}
#endif
