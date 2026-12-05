import Foundation
import MMAudio
import MMConversation
import MMCore
import MMEmotion
import MMMemory
import MMPerception
import MMSecurity
import Observation

/// 语音对话组合根错误；所有对外信息均已脱敏且不含密钥。
enum ConversationSetupError: Error, Equatable {
    case missingActiveProfile(ProviderRole)
    case missingCredentials(profileName: String, role: ProviderRole)
    case invalidConfiguration(String)
    case personaLoadFailed(String)
}

/// Composition root: creates and holds module implementations, injected into the view tree.
@MainActor
@Observable
final class AppComposition {
    let clock: any MMCore.Clock
    let credentialStore: any CredentialStore
    let profileStore: any ProviderProfileStore
    let providerRegistry: ProviderRegistry
    let profileStoreLoadError: String?
    @ObservationIgnored private let memoryStore: MemoryStore?
    @ObservationIgnored private var pendingRecorders: [TurnRecorder] = []
    private var failedMemoryWriters: Set<UUID> = []
    private(set) var memoryRevision: UInt64 = 0
    let isMemoryMock: Bool
    private(set) var memoryMaintenanceStatus = "未启用"
    private(set) var memoryPersonaDiagnostic = ""
    #if DEBUG
    private(set) var memoryMoodBudget: Int = 150

    /// In-memory only; the next context build observes this value without reconnecting.
    func setMemoryMoodBudget(_ value: Double) {
        memoryMoodBudget = ContextBudget.normalizedMoodBudget(value)
    }
    #endif
    @ObservationIgnored private let memoryMaintenance: MemoryMaintenance?
    @ObservationIgnored private var memoryTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var memoryBackgroundExpiry: Task<Void, Never>?
    @ObservationIgnored private var memoryRecoveryTask: Task<Void, Never>?


    @MainActor
    func savedMemoryPreview() throws -> MemoryPreview {
        guard let memoryStore else { throw MemoryPreviewError.unavailable }
        return try memoryStore.preview()
    }

    var hasMemoryWriteFailure: Bool { !failedMemoryWriters.isEmpty }
    private enum MemoryPreviewError: Error { case unavailable }

    @MainActor
    init(
        clock: any MMCore.Clock = SystemClock(),
        credentialStore: any CredentialStore = KeychainCredentialStore(),
        profileStore: (any ProviderProfileStore)? = nil,
        providerRegistry: ProviderRegistry = .makeDefault()
    ) {
        self.clock = clock
        self.credentialStore = credentialStore
        self.providerRegistry = providerRegistry
        #if DEBUG
        self.isMemoryMock = true
        self.memoryMaintenanceStatus = "Mock 待机"
        #else
        self.isMemoryMock = false
        self.memoryMaintenanceStatus = "未启用"
        #endif
        do {
            let store: MemoryStore
            #if DEBUG
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appending(path: "MemoryMock-v1", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            store = try MemoryStore(url: directory.appending(path: "memory.store"))
            #else
            store = try MemoryStore()
            #endif
            try store.recoverOpenSessions()
            self.memoryStore = store
            #if DEBUG
            self.memoryMaintenance = MemoryMaintenance(store: store, provider: MockTextLLMProvider(), clock: clock)
            #else
            self.memoryMaintenance = nil
            #endif
        } catch {
            self.memoryStore = nil
            self.memoryMaintenance = nil
        }
        if let profileStore {
            self.profileStore = profileStore
            self.profileStoreLoadError = nil
        } else {
            do {
                self.profileStore = try JSONFileProviderProfileStore.appDefault()
                self.profileStoreLoadError = nil
            } catch {
                self.profileStore = InMemoryProviderProfileStore()
                self.profileStoreLoadError = SecretRedactor.sanitizedErrorMessage(error)
            }
        }
        recoverMemory()
    }

    func makePerceptionSource() -> (any PerceptionSource)? {
        #if os(iOS)
        ARKitPerceptionSource(clock: clock)
        #else
        nil
        #endif
    }

    func makeEmotionStateMachine() -> any EmotionStateMachine {
        RuleBasedEmotionStateMachine(presets: ExpressionPreset.bundledDefaults, clock: clock)
    }

    /// 按当前 Active Profile 动态组装方案 B 对话引擎；不在 UI 层硬编码任何厂商或密钥。
    @MainActor
    func makeConversationEngine(
        voiceGateKind: VoiceGateKind = .energy,
        voiceGateParams: VoiceGateParams = VoiceGateParams(),
        playbackGain: Float = 0.85,
        outputLevelHoldDuration: TimeInterval = OutputLevelSmoother.defaultHoldDuration,
        bargeInParams: BargeInParams = BargeInParams()
    ) async throws -> BuiltConversation {
        guard let realtimeProfile = profileStore.activeProfile(for: .realtimeBrain) else {
            throw ConversationSetupError.missingActiveProfile(.realtimeBrain)
        }
        guard let ttsProfile = profileStore.activeProfile(for: .emotionalTTS) else {
            throw ConversationSetupError.missingActiveProfile(.emotionalTTS)
        }

        let realtimeCredentials = try credentialStore.load(for: realtimeProfile.id)
        let ttsCredentials = try credentialStore.load(for: ttsProfile.id)
        try validateRequiredCredentials(realtimeCredentials, profile: realtimeProfile)
        try validateRequiredCredentials(ttsCredentials, profile: ttsProfile)

        let driverContext = DriverBuildContext(clock: clock)
        let ttsProvider: any TTSProvider
        do {
            // 先构造一次做配置预校验；Realtime/TTS 构造均为纯对象创建，不触发网络连接，且直接复用预校验构造的 TTSProvider。
            _ = try providerRegistry.makeRealtimeSession(
                profile: realtimeProfile,
                credentials: realtimeCredentials,
                context: driverContext
            )
            ttsProvider = try providerRegistry.makeTTSProvider(
                profile: ttsProfile,
                credentials: ttsCredentials,
                context: driverContext
            )
        } catch {
            throw ConversationSetupError.invalidConfiguration(SecretRedactor.sanitizedErrorMessage(error))
        }

        let registry = providerRegistry
        let realtimeProfileCopy = realtimeProfile
        let realtimeCredentialsCopy = realtimeCredentials
        let sessionFactory: @Sendable () throws -> any RealtimeTextSession = {
            try registry.makeRealtimeSession(
                profile: realtimeProfileCopy,
                credentials: realtimeCredentialsCopy,
                context: driverContext
            )
        }

        let persona: Persona
        do {
            persona = try Persona.loadBundled()
        } catch {
            throw ConversationSetupError.personaLoadFailed(SecretRedactor.sanitizedErrorMessage(error))
        }

        #if os(iOS)
        let audioIO: any AudioIO = AVAudioEngineIO()
        let stopPhraseRecognizer: (any StopPhraseRecognizer)? = OnDeviceStopPhraseRecognizer(clock: clock)
        #else
        let audioIO: any AudioIO = FakeAudioIO(clock: clock)
        let stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil
        #endif

        let recorder = memoryStore.map { store in
            let writerID = UUID()
            return TurnRecorder(store: store, vendor: realtimeProfile.driverID, onWriteStatus: { [weak self] succeeded in
                guard let self else { return }
                if succeeded { self.failedMemoryWriters.remove(writerID) }
                else { self.failedMemoryWriters.insert(writerID) }
                self.memoryRevision &+= 1
            }, onCommittedEvent: { [weak self] event in
                if case .sessionEnded(let id, _) = event { self?.scheduleFinalMemory(id) }
            })
        }
        try await recorder?.flush()
        let extra = try buildMemoryContext(persona: persona, currentSessionID: nil)
        let refresh: (@Sendable (MemoryContextRefresh) async throws -> String?)?
        if let memoryMaintenance, let memoryStore, isMemoryMock {
            refresh = { [weak self] request in
                try await recorder?.flush()
                try Task.checkCancellation()
                if request.completedTurns > 0 {
                    do {
                        _ = try await memoryMaintenance.maintain(sessionID: request.sessionID, kind: "rolling", recorder: recorder)
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        // Reconnect may use the latest committed summary plus recent turns.
                        if request.reason == .rolling { throw error }
                    }
                }
                try Task.checkCancellation()
                return try await MainActor.run {
                    guard let self else { throw CancellationError() }
                    _ = memoryStore // Keep this scene's selected store alive across the refresh.
                    return try self.buildMemoryContext(persona: persona, currentSessionID: request.sessionID)
                }
            }
        } else { refresh = nil }
        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: sessionFactory,
            ttsProvider: ttsProvider,
            stopPhraseRecognizer: stopPhraseRecognizer,
            clock: clock,
            config: RealtimeTextConversationEngineConfig(
                driverID: realtimeProfile.driverID,
                voiceGateKind: voiceGateKind,
                voiceGateParams: voiceGateParams,
                playbackGain: playbackGain,
                outputLevelHoldDuration: outputLevelHoldDuration,
                bargeInParams: bargeInParams
            ),
            onRecordingEvent: recorder.map { recorder in
                { @Sendable event in recorder.enqueue(event) }
            },
            refreshMemoryContext: refresh
        )
        return BuiltConversation(engine: engine, context: SessionContext(persona: persona, extraInstructions: extra), recorder: recorder)
    }

    @MainActor
    private func buildMemoryContext(persona: Persona, currentSessionID: UUID?) throws -> String? {
        guard isMemoryMock, let memoryStore else { return nil }
        let instructions = persona.makeInstructions()
        #if DEBUG
        let budget = ContextBudget(mood: memoryMoodBudget)
        #else
        let budget = ContextBudget()
        #endif
        let result = try SessionContextBuilder(budget: budget).build(personaInstructions: instructions,
            facts: memoryStore.memoryFacts(), summaries: memoryStore.memorySummaries(), currentSessionID: currentSessionID,
            moodTrend: MoodTrend.calculate(sessions: memoryStore.moodSessions()),
            recentTurns: currentSessionID.flatMap { try memoryStore.memorySession(id: $0)?.turns } ?? [])
        let count = result.estimatedTokens[.persona] ?? 0
        memoryPersonaDiagnostic = "人格本地估算 \(count) / 参考800" + (count > 800 ? "（超参考，仅提示）" : "")
        return result.extraInstructions
    }

    @MainActor
    private func scheduleFinalMemory(_ sessionID: UUID) {
        guard let memoryMaintenance else { return }
        let taskID = UUID()
        memoryMaintenanceStatus = "Mock 整理中"
        memoryTasks[taskID] = Task { @MainActor [weak self] in
            defer { self?.memoryTasks.removeValue(forKey: taskID); self?.memoryRevision &+= 1 }
            do {
                _ = try await memoryMaintenance.maintain(sessionID: sessionID, kind: "final", recorder: nil)
                self?.memoryMaintenanceStatus = "Mock 已整理"
            } catch {
                self?.memoryMaintenanceStatus = "待下次前台重试"
            }
        }
    }

    @MainActor
    func recoverMemory() {
        memoryBackgroundExpiry?.cancel()
        memoryBackgroundExpiry = nil
        guard let memoryMaintenance, memoryRecoveryTask == nil else { return }
        memoryRecoveryTask = Task { @MainActor [weak self] in
            defer { self?.memoryRecoveryTask = nil; self?.memoryRevision &+= 1 }
            await memoryMaintenance.recoverPending()
        }
    }

    @MainActor
    func limitBackgroundMemoryWork() {
        guard let memoryMaintenance else { return }
        memoryBackgroundExpiry?.cancel()
        memoryBackgroundExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            memoryMaintenance.cancel()
            self?.memoryMaintenanceStatus = "待前台恢复"
        }
    }

    #if DEBUG
    @MainActor
    func memoryDebugSnapshot() throws -> (facts: [MemoryFactSnapshot], summaries: [SummarySnapshot]) {
        guard isMemoryMock, let memoryStore else { return ([], []) }
        return (try memoryStore.memoryFacts(), try memoryStore.memorySummaries())
    }

    /// Fixed fictional fixture; every write passes through the isolated store's real recorder.
    @MainActor
    func importMemoryDemo() async {
        guard isMemoryMock, let memoryStore else { return }
        memoryRecoveryTask?.cancel()
        memoryMaintenance?.cancel()
        memoryBackgroundExpiry?.cancel()
        memoryMaintenanceStatus = "导入虚构演示中"
        do {
            let texts = ["我有一只猫叫团子，正在准备考试。", "我的猫改名叫丸子了。", "我已经完成考试了。"]
            let summaries = ["[MOCK 演示] 用户养猫团子并准备考试。", "[MOCK 演示] 猫改名为丸子。", "[MOCK 演示] 用户已完成考试。"]
            let recorder = TurnRecorder(store: memoryStore, vendor: "memory-demo")
            for index in 0..<3 {
                let id = UUID(uuidString: "00000000-0000-0000-0004-00000000000\(index + 1)")!
                if try memoryStore.memorySession(id: id)?.isSummarized == true { continue }
                let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 60))
                let turn = RecordedTurn(id: UUID(uuidString: "00000000-0000-0000-0005-00000000000\(index + 1)")!,
                    startedAt: date, endedAt: date.addingTimeInterval(1), userText: texts[index], userEmotion: "calm",
                    assistantText: "记住啦。", assistantEmotions: ["happy"], wasInterrupted: false, answerLatencyMs: nil)
                recorder.enqueue(.sessionStarted(id, date))
                recorder.enqueue(.turnFinished(id, turn))
                recorder.enqueue(.sessionEnded(id, date.addingTimeInterval(2)))
                try await recorder.flush()
                let known = try memoryStore.memoryFacts().filter { !$0.isObsolete }.sorted { $0.id.uuidString < $1.id.uuidString }
                    .map { "- [\($0.key)] \($0.content)" }.joined(separator: "\n")
                let expectedUser = "【已知事实】\n" + known + "\n\n【对话记录】\n#1 用户（语气：calm）：" + texts[index] + "\n#1 助手：记住啦。"
                let facts: [ExtractedFact]
                if index == 0 {
                    facts = [ExtractedFact(category: "relationship", key: "pet.cat.name", content: "用户养了一只叫团子的猫"),
                             ExtractedFact(category: "event", key: "study.exam", content: "用户正在准备考试")]
                } else if index == 1 {
                    facts = [ExtractedFact(category: "relationship", key: "pet.cat.name", content: "用户的猫现在叫丸子")]
                } else { facts = [] }
                let extraction = MemoryExtraction(summary: summaries[index], facts: facts, obsolete: index == 2 ? ["study.exam"] : [])
                let provider = MemoryDemoProvider(expectedUser: expectedUser, response: try JSONEncoder().encode(extraction))
                let maintenance = MemoryMaintenance(store: memoryStore, provider: provider, clock: clock)
                _ = try await maintenance.maintain(sessionID: id, kind: "final", recorder: recorder)
            }
            memoryMaintenanceStatus = "虚构演示已导入（重复导入幂等）"
        } catch {
            memoryMaintenanceStatus = "演示导入失败，独立库保留待重试"
        }
        memoryRevision &+= 1
    }
    #endif

    struct BuiltConversation {
        let engine: any ConversationEngine & ConversationEngineDiagnostics
        let context: SessionContext
        let recorder: TurnRecorder?
    }

    @MainActor
    func finishRecording(_ recorder: TurnRecorder?) async {
        var awaitingCommit = pendingRecorders
        pendingRecorders.removeAll(keepingCapacity: true)
        if let recorder { awaitingCommit.append(recorder) }
        for recorder in awaitingCommit {
            do {
                try await recorder.flush()
            } catch {
                pendingRecorders.append(recorder)
            }
        }
    }

    #if DEBUG
    /// DEBUG 临时诊断：在组合根内部读取 Active TTS Profile 与 Keychain 凭证并运行独立网络探针。
    /// Profile 与密钥不暴露给 SwiftUI；返回结果中的事件/错误已由 probe 脱敏。根因确认并修复后应移除。
    @MainActor
    func runTTSNetworkProbe() async throws -> TTSNetworkProbeResult {
        guard let ttsProfile = profileStore.activeProfile(for: .emotionalTTS) else {
            throw ConversationSetupError.missingActiveProfile(.emotionalTTS)
        }
        let ttsCredentials = try credentialStore.load(for: ttsProfile.id)
        try validateRequiredCredentials(ttsCredentials, profile: ttsProfile)

        // 每次运行都创建独立 transport/probe；不会复用或中断当前对话引擎的 TTS 连接。
        let probe = TTSNetworkProbe()
        return await probe.run(profile: ttsProfile, credentials: ttsCredentials)
    }
    #endif

    private func validateRequiredCredentials(
        _ credentials: ProviderCredentials?,
        profile: ProviderProfile
    ) throws {
        guard providerRegistry.descriptor(id: profile.driverID)?.requiresPrimarySecret == true else {
            return
        }
        let secret = credentials?.primarySecret.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !secret.isEmpty else {
            throw ConversationSetupError.missingCredentials(profileName: profile.name, role: profile.role)
        }
    }
}

#if DEBUG
/// This provider only accepts the exact synthetic fixture request, never arbitrary dialogue.
private struct MemoryDemoProvider: TextLLMProvider {
    let expectedUser: String
    let response: Data
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        let expectedSystem = """
        你是对话记忆整理助手。根据给出的对话记录与已知事实，输出 JSON，不要输出任何其他内容。
        规则：
        1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
        2. facts：只抽取关于用户本人的、之后可能有用的事实；每条一句话；为每条给出 category 与 key。
           category 只能是 profile / preference / relationship / event / other。
           key 用小写英文点分路径表示主题，如 pet.cat.name、study.exam。
        3. obsolete：列出已知事实中，被这段对话明确否定或已经过时的 key。
        4. 不要抽取关于助手自己的内容；不要猜测。
        """
        guard system == expectedSystem, user == expectedUser else { throw TextLLMError.invalidResponse }
        return response
    }
}
#endif
