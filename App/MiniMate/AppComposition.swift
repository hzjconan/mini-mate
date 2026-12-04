import Foundation
import MMAudio
import MMConversation
import MMCore
import MMEmotion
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
@Observable
final class AppComposition {
    let clock: any MMCore.Clock
    let credentialStore: any CredentialStore
    let profileStore: any ProviderProfileStore
    let providerRegistry: ProviderRegistry
    let profileStoreLoadError: String?

    init(
        clock: any MMCore.Clock = SystemClock(),
        credentialStore: any CredentialStore = KeychainCredentialStore(),
        profileStore: (any ProviderProfileStore)? = nil,
        providerRegistry: ProviderRegistry = .makeDefault()
    ) {
        self.clock = clock
        self.credentialStore = credentialStore
        self.providerRegistry = providerRegistry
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
    func makeConversationEngine(
        voiceGateKind: VoiceGateKind = .energy,
        voiceGateParams: VoiceGateParams = VoiceGateParams(),
        playbackGain: Float = 0.85,
        outputLevelHoldDuration: TimeInterval = OutputLevelSmoother.defaultHoldDuration,
        bargeInParams: BargeInParams = BargeInParams()
    ) throws -> (engine: any ConversationEngine & ConversationEngineDiagnostics, context: SessionContext) {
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
            )
        )
        return (engine, SessionContext(persona: persona))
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
