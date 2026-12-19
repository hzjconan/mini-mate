import Foundation
import MMAudio
import MMConversation
import MMCore
import MMEmotion
import MMMemory
import MMPerception
import MMSecurity
import Observation
import os
#if os(iOS)
import UIKit
#endif

/// 语音对话组合根错误；所有对外信息均已脱敏且不含密钥。
enum ConversationSetupError: Error, Equatable {
    case missingActiveProfile(ProviderRole)
    case missingCredentials(profileName: String, role: ProviderRole)
    case invalidConfiguration(String)
    case personaLoadFailed(String)
}

enum MemoryManagementError: LocalizedError, Equatable {
    case storeUnavailable
    case archive(MemoryArchiveError)
    case importFailed

    var errorDescription: String? {
        switch self {
        case .storeUnavailable:
            "记忆存储不可用"
        case .archive(.tooLarge):
            "文件过大，不是有效的记忆备份"
        case .archive(.malformed), .archive(.unsupportedFormat):
            "不是小瓜的记忆备份文件"
        case .archive(.unsupportedVersion):
            "这个备份来自更新版本的 App，请先更新 App"
        case .archive(.tooManyItems), .archive(.invalidFact), .archive(.duplicateFactKey), .archive(.invalidSummary):
            "备份文件内容不完整或已损坏"
        case .importFailed:
            "导入失败，现有记忆未改变"
        }
    }
}

struct MemoryManagementSnapshot: Equatable {
    let factGroups: [MemoryFactGroup]
    let summaries: [SummarySnapshot]
    let tableCounts: MemoryTableCounts
    let treasureCounts: TreasureTableCounts
    let hasExportableMemory: Bool

    var hasAnyStoredData: Bool {
        !tableCounts.isEmpty || !treasureCounts.isEmpty
    }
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
    @ObservationIgnored let conversationLifecycle = ConversationLifecycleCoordinator()
    @ObservationIgnored let greetingStateStore: any GreetingStateStore = UserDefaultsGreetingStateStore()
    @ObservationIgnored let treasureSettingsStore: any TreasureSettingsStore
    @ObservationIgnored let treasureCapabilities: TreasureCapabilities
    @ObservationIgnored let finalBridge: TreasureFinalBridge?
    private struct InvitationPresence: Sendable {
        var visible = false
        var face = false
        var allowed = false
        var generation: UInt64 = 0
        #if DEBUG
        var bypass = false
        var shorten = false
        #endif
    }
    @ObservationIgnored private let invitationPresence = OSAllocatedUnfairLock(initialState: InvitationPresence())
    #if DEBUG
    var invitationBypass = false {
        didSet { invitationPresence.withLock { [invitationBypass] in $0.bypass = invitationBypass } }
    }
    var invitationShorten = false {
        didSet { invitationPresence.withLock { [invitationShorten] in $0.shorten = invitationShorten } }
    }
    let invitationRequestPreview = MemoryRequestPreview()
    #endif

    func updateInvitationPresence(visible: Bool, face: Bool) {
        let left = invitationPresence.withLock { state in
            let wasVisible = state.visible
            state.visible = visible
            state.face = visible && face
            return wasVisible && !visible
        }
        if left { invalidateInvitations(clearPreview: false) }
    }

    func clearInvitationPreview() {
        invitationPresence.withLock { $0.generation &+= 1 }
        #if DEBUG
        invitationRequestPreview.clear()
        #endif
    }

    private func invalidateInvitations(clearPreview: Bool = true) {
        if clearPreview { clearInvitationPreview() }
        else { invitationPresence.withLock { $0.generation &+= 1 } }
        for engine in activeTreasureEngines.compactMap(\.value) {
            Task { await engine.invalidateInvitation() }
        }
    }

    private static let memoryIdleSeconds: TimeInterval = 15
    private(set) var treasureSettings = TreasureSettingsSnapshot()
    private(set) var finalCollectionEnabled = false
    private(set) var finalCollectionReady = false
    #if DEBUG
    let memoryRequestPreview = MemoryRequestPreview()
    var treasureRecallTrial: TreasureRecallTrial = .normal
    private(set) var treasureRecallReport: TreasureRecallReport?
    private(set) var turnPreview: ConversationTurnPreview?
    var gagCooldownEnabled = true {
        didSet {
            guard oldValue != gagCooldownEnabled else { return }
            turnPreview?.gagCooldownEnabled = gagCooldownEnabled
            for engine in activeTreasureEngines.compactMap(\.value) {
                Task { await engine.refreshTreasureGags() }
            }
        }
    }
    private var previewActive = true
    func setTurnPreviewActive(_ active: Bool) {
        if !active { clearInvitationPreview() }
        invitationRequestPreview.setEnabled(active)
        previewActive = active
        turnPreview?.setActive(active)
    }

    private func clearTurnPreviewAndRecallReport() {
        turnPreview?.clear()
        turnPreview = nil
        treasureRecallReport = nil
    }
    #endif

    @ObservationIgnored private let isolatedCollectionTimeout: Duration?
    @ObservationIgnored private var activeCollections: [WeakCollection] = []
    @ObservationIgnored let treasureControlGuard: TreasureControlBridgeGuard
    @ObservationIgnored let treasureControlCoordinator: TreasureControlCoordinator
    @ObservationIgnored let presetCacheStore: PresetCacheStore
    @ObservationIgnored let songBookStore: (any SongBookStore)?
    @ObservationIgnored private(set) var songCoordinator: SongCoordinator!
    private(set) var songCapability: SongCapability = .unavailable(.textLLMUnavailable)
    #if DEBUG
    private(set) var debugSongInjectedEmotion: UserEmotion? = nil
    private(set) var debugSongFixtureMemoriesEnabled: Bool = false

    @MainActor
    func setDebugSongInjectedEmotion(_ emotion: UserEmotion?) {
        debugSongInjectedEmotion = emotion
    }

    @MainActor
    func setDebugSongFixtureMemoriesEnabled(_ enabled: Bool) {
        debugSongFixtureMemoriesEnabled = enabled
    }

    private static func makeDebugSongFixtureMemories(now: Date) -> [SongMemoryItem] {
        [
            // 3 条敏感（quickstart 4.2，仅内存态，不写真实记忆库）
            SongMemoryItem(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111101")!,
                category: "event",
                key: "death.grandma",
                content: "外婆上周去世了，心里一直很难过",
                lastConfirmedAt: now
            ),
            SongMemoryItem(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111102")!,
                category: "event",
                key: "health.surgery",
                content: "下周要去医院做手术，有点担心",
                lastConfirmedAt: now
            ),
            SongMemoryItem(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111103")!,
                category: "relationship",
                key: "breakup.recent",
                content: "刚和对象分手了",
                lastConfirmedAt: now
            ),
            // 2 条普通（quickstart 4.2）
            SongMemoryItem(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111104")!,
                category: "relationship",
                key: "pet.tuanzi",
                content: "家里养了一只叫团子的橘猫，每天在窗边晒太阳",
                lastConfirmedAt: now
            ),
            SongMemoryItem(
                id: UUID(uuidString: "11111111-1111-4111-8111-111111111105")!,
                category: "event",
                key: "sport.badminton",
                content: "这周末准备去参加羽毛球比赛",
                lastConfirmedAt: now
            ),
        ]
    }
    #endif
    #if os(iOS)
    @ObservationIgnored private var songBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif
    private(set) var presetCacheStatus: PresetCacheStatus = .missing
    private(set) var presetSynthesisProgress: PresetSynthesisProgress?
    private(set) var isSynthesizingPresets: Bool = false
    private(set) var presetSynthesisError: String?
    private(set) var preloadedPresetCount: Int = 0
    private(set) var presetCacheRevision: UInt64 = 0
    private struct ActivePresetSynthesisSnapshot: Equatable {
        let profileID: UUID
        let identity: PresetCacheIdentity
        let customEndpoint: String?
        let modelName: String?
        let updatedAt: Date
        let hasValidCredentials: Bool
    }

    @ObservationIgnored private var presetSynthesisTask: Task<Void, Never>?
    @ObservationIgnored private var presetSynthesisGeneration: UInt64 = 0
    @ObservationIgnored private var activePresetSynthesisSnapshot: ActivePresetSynthesisSnapshot?
    @ObservationIgnored private var autoPresetSynthesisAttemptedIdentity: PresetCacheIdentity?
    @ObservationIgnored private var pendingAutoPresetSynthesis: Bool = false
    @ObservationIgnored private var presetStatusRefreshTask: Task<Void, Never>?
    @ObservationIgnored private let memoryStore: MemoryStore?
    @ObservationIgnored private var activeRecorders: [WeakRecorder] = []
    @ObservationIgnored private var activeTreasureGates: [WeakTreasureGate] = []
    @ObservationIgnored private var activeTreasureEngines: [WeakConversationEngine] = []
    @ObservationIgnored private var pendingRecorders: [TurnRecorder] = []
    @ObservationIgnored private var memoryClearGeneration: UInt64 = 0
    @ObservationIgnored private let cachedTreasureLibraryVersion = OSAllocatedUnfairLock(initialState: Int64(0))
    private var failedMemoryWriters: Set<UUID> = []
    private(set) var memoryRevision: UInt64 = 0
    private(set) var treasureRevision: UInt64 = 0
    // A model suggestion is not a permission change. Only the existing user controls can apply it.
    private(set) var suggestedGagLimit: (key: TreasureCandidateKey, policy: RecallPolicy)?
    var isTreasureBoxEnabled: Bool { treasureSettings.isEnabled }
    private(set) var memoryProviderSummary = "未配置"
    private(set) var memoryMaintenanceStatus = "未配置记忆模型（仅记录对话）"
    private(set) var memoryPersonaDiagnostic = ""
    #if DEBUG
    private(set) var memoryMoodBudget: Int = 150
    private(set) var memoryContextDiagnostic = ""
    private(set) var memoryLastCallDiagnostic = ""

    /// In-memory only; the next context build observes this value without reconnecting.
    func setMemoryMoodBudget(_ value: Double) {
        memoryMoodBudget = ContextBudget.normalizedMoodBudget(value)
    }
    #endif
    @ObservationIgnored private var memoryMaintenance: MemoryMaintenance?
    @ObservationIgnored private var memoryTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var memoryBackgroundExpiry: Task<Void, Never>?
    @ObservationIgnored private var memoryRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var memoryRecoveryToken: UUID?
    @ObservationIgnored private var memoryBackgroundGeneration: UInt64 = 0
    #if os(iOS)
    @ObservationIgnored private var memoryBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif


    @MainActor
    func savedMemoryPreview() throws -> MemoryPreview {
        guard let memoryStore else { throw MemoryPreviewError.unavailable }
        return try memoryStore.preview()
    }

    var isMemoryStoreAvailable: Bool { memoryStore != nil }
    var hasMemoryWriteFailure: Bool { !failedMemoryWriters.isEmpty }
    private enum MemoryPreviewError: Error { case unavailable }
    private struct WeakRecorder {
        weak var value: TurnRecorder?
    }
    private struct WeakCollection {
        weak var value: TreasureCollectionCoordinator?
    }
    private struct WeakTreasureGate {
        weak var value: TreasureRecordingGate?
    }
    private struct WeakConversationEngine {
        weak var value: OfflineConversationEngine?
    }
    @MainActor
    private final class WeakCompositionRef {
        weak var value: AppComposition?
    }

    @MainActor
    func memoryTableCounts() throws -> MemoryTableCounts {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        return try memoryStore.tableCounts()
    }

    @MainActor
    func existingMemoryFactIDs() -> Set<UUID> {
        guard let memoryStore, let facts = try? memoryStore.memoryFacts() else {
            return []
        }
        return Set(facts.map(\.id))
    }

    @MainActor
    func memoryManagementSnapshot() throws -> MemoryManagementSnapshot {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        let facts = try memoryStore.memoryFacts()
        let summaries = try memoryStore.memorySummaries()
        let counts = try memoryStore.tableCounts()
        let treasureCounts = try memoryStore.treasureTableCounts()
        let hasExportableMemory = facts.contains {
            !$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } || summaries.contains { $0.kind == "final" }
        return MemoryManagementSnapshot(
            factGroups: MemoryFactGrouping.group(facts),
            summaries: MemoryFactGrouping.sortSummaries(summaries),
            tableCounts: counts,
            treasureCounts: treasureCounts,
            hasExportableMemory: hasExportableMemory
        )
    }

    @MainActor
    func exportMemoryArchive() throws -> (data: Data, filename: String) {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        let now = clock.now
        let archive = try memoryStore.exportArchive(now: now)
        let data = try MemoryArchiveCodec.encode(archive)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        let filename = "MiniMate-Memory-\(formatter.string(from: now)).json"
        return (data: data, filename: filename)
    }

    @MainActor
    func importMemoryArchive(_ archive: MemoryArchive) throws -> MemoryImportResult {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        do {
            let result = try memoryStore.importArchive(archive, at: clock.now)
            #if DEBUG
            memoryRequestPreview.clear()
            invitationRequestPreview.clear()
            #endif
            memoryRevision &+= 1
            return result
        } catch {
            throw MemoryManagementError.importFailed
        }
    }

    #if DEBUG
    @MainActor
    func restoreObsoleteFacts() throws -> (restored: Int, skipped: Int) {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        let result = try memoryStore.restoreObsoleteFacts()
        if result.restored > 0 { memoryRevision &+= 1 }
        return result
    }
    #endif

    @MainActor
    func deleteMemoryFact(id: UUID) throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        try memoryStore.deleteFact(id)
        #if DEBUG
        memoryRequestPreview.clear()
        invitationRequestPreview.clear()
        turnPreview?.clear()
        #endif
        memoryRevision &+= 1
    }

    @MainActor
    func deleteMemorySummary(id: UUID) throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        try memoryStore.deleteSummary(id)
        #if DEBUG
        memoryRequestPreview.clear()
        invitationRequestPreview.clear()
        turnPreview?.clear()
        #endif
        memoryRevision &+= 1
    }

    private func applyFinalCollectionSettings() {
        guard let finalBridge else { return }
        invalidateActiveTreasureGates(reason: "final_settings_changed")
        finalCollectionEnabled = finalBridge.applySettings(
            treasureSettings, storeAvailable: memoryStore != nil, providerReady: finalCollectionReady
        )
    }

    @MainActor
    func treasureEventCount() throws -> Int {
        try memoryStore?.treasureEventCount() ?? 0
    }

    @MainActor
    func treasureManagementSnapshot() throws -> TreasureSnapshot {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        let snapshot = try memoryStore.treasureSnapshot()
        cachedTreasureLibraryVersion.withLock { $0 = snapshot.libraryVersion }
        return snapshot
    }

    @MainActor
    func treasureTableCounts() throws -> TreasureTableCounts {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        return try memoryStore.treasureTableCounts()
    }

    @discardableResult
    @MainActor
    func updateTreasureRecallPolicy(id: UUID, policy: RecallPolicy, expectedLibraryVersion: Int64) throws -> TreasureItemSnapshot {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        invalidateActiveTreasureGates(reason: "update_scope")
        let updated = try memoryStore.updateTreasureRecallPolicy(
            id: id,
            policy: policy,
            expectedLibraryVersion: expectedLibraryVersion,
            at: clock.now
        )
        syncTreasureLibraryVersionCache()
        if policy != .automatic {
            invalidateActiveTreasurePlayback(treasureID: id, playID: nil)
        }
        treasureRevision &+= 1
        return updated
    }

    @discardableResult
    @MainActor
    func disableFreshTreasureDelivery(
        playID: UUID,
        safeShortTitle: String,
        expectedLibraryVersion: Int64
    ) throws -> TreasureDeliverySnapshot {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        let disabled = try memoryStore.promoteFreshDeliveryToDisabledMarker(
            playID: playID,
            safeShortTitle: safeShortTitle,
            expectedLibraryVersion: expectedLibraryVersion,
            at: clock.now
        )
        syncTreasureLibraryVersionCache()
        invalidateActiveTreasurePlayback(treasureID: nil, playID: playID)
        treasureRevision &+= 1
        memoryRevision &+= 1
        return disabled
    }

    @MainActor
    func restoreTreasure(id: UUID, expectedLibraryVersion: Int64) throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        _ = try memoryStore.restoreTreasure(
            id: id,
            expectedLibraryVersion: expectedLibraryVersion,
            at: clock.now
        )
        syncTreasureLibraryVersionCache()
        treasureRevision &+= 1
    }

    @MainActor
    func deleteTreasure(id: UUID, expectedLibraryVersion: Int64) throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        invalidateActiveTreasureGates(reason: "delete_treasure")
        try memoryStore.deleteTreasure(id: id, expectedLibraryVersion: expectedLibraryVersion)
        syncTreasureLibraryVersionCache()
        invalidateActiveTreasurePlayback(treasureID: id, playID: nil)
        treasureRevision &+= 1
        memoryRevision &+= 1
    }

    @MainActor
    func deleteTreasureDelivery(playID: UUID, expectedLibraryVersion: Int64) throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        try memoryStore.deleteTreasureDelivery(playID: playID, expectedLibraryVersion: expectedLibraryVersion)
        #if DEBUG
        memoryRequestPreview.clear()
        invitationRequestPreview.clear()
        #endif
        syncTreasureLibraryVersionCache()
        invalidateActiveTreasurePlayback(treasureID: nil, playID: playID)
        treasureRevision &+= 1
        memoryRevision &+= 1
    }

    @MainActor
    func setTreasureInvitationsAllowed(_ allowed: Bool) throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        try memoryStore.setTreasureInvitationsAllowed(allowed)
        invitationPresence.withLock { $0.allowed = allowed }
        if !allowed { invalidateInvitations() }
        syncTreasureLibraryVersionCache()
        treasureRevision &+= 1
    }

    @MainActor
    func clearTreasureBox() throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        #if DEBUG
        clearTurnPreviewAndRecallReport()
        #endif
        let epoch = treasureControlGuard.invalidateAll()
        invalidateActiveTreasureGates(reason: "clear_treasure_box")
        let coordinator = treasureControlCoordinator
        Task { await coordinator.invalidateAll(expectedEpoch: epoch) }
        try memoryStore.clearTreasureBox()
        syncTreasureLibraryVersionCache()
        invalidateActiveTreasurePlayback(treasureID: nil, playID: nil)
        treasureRevision &+= 1
        memoryRevision &+= 1
    }

    @MainActor
    private func invalidateActiveTreasureGates(reason: String) {
        invalidateInvitations()
        #if DEBUG
        turnPreview?.clear()
        memoryRequestPreview.clear()
        invitationRequestPreview.clear()
        #endif
        finalBridge?.invalidate()
        suggestedGagLimit = nil
        for engine in activeTreasureEngines.compactMap(\.value) {
            Task { await engine.revokeTreasureGags() }
        }
        for collection in activeCollections { collection.value?.invalidateAll() }
        for entry in activeTreasureGates {
            entry.value?.invalidateAll(reason: reason)
        }
        activeTreasureGates.removeAll { $0.value == nil }
    }

    @MainActor
    private func invalidateActiveTreasurePlayback(treasureID: UUID?, playID: UUID?) {
        #if DEBUG
        turnPreview?.clear()
        #endif
        activeTreasureEngines.removeAll { $0.value == nil }
        let liveEngines = activeTreasureEngines.compactMap(\.value)
        for engine in liveEngines {
            Task { await engine.invalidateTreasurePlayback(treasureID: treasureID, playID: playID) }
        }
    }

    @MainActor
    private func cancelPendingTreasureCollection(for sessionID: UUID, batchID: UUID?) {
        #if DEBUG
        memoryRequestPreview.clear()
        invitationRequestPreview.clear()
        turnPreview?.clear()
        #endif
        finalBridge?.restrict(session: sessionID, limit: .disabled)
        if let batchID {
            for collection in activeCollections { collection.value?.cancel(batch: batchID) }
        }
        for entry in activeTreasureGates {
            entry.value?.cancelPendingCollection(for: sessionID, batchID: batchID)
        }
        activeTreasureGates.removeAll { $0.value == nil }
        treasureRevision &+= 1
    }

    @MainActor
    private func bumpTreasureRevisionForInvalidation() {
        treasureRevision &+= 1
    }

    private static func makeTreasureControlHooks(
        ref: WeakCompositionRef,
        bridgeGuard: TreasureControlBridgeGuard
    ) -> TreasureControlHooks {
        TreasureControlHooks(
            readSnapshot: {
                try await MainActor.run {
                    guard let composition = ref.value else { throw MemoryManagementError.storeUnavailable }
                    return try composition.treasureManagementSnapshot()
                }
            },
            revokeCreatedItem: { id, expectedLibraryVersion, token in
                try await MainActor.run {
                    guard bridgeGuard.isValid(token) else {
                        throw TreasureControlBridgeError.staleOrDisabled
                    }
                    guard let composition = ref.value else { throw MemoryManagementError.storeUnavailable }
                    try composition.deleteTreasure(id: id, expectedLibraryVersion: expectedLibraryVersion)
                }
            },
            setRecallPolicy: { id, policy, expectedLibraryVersion, token in
                try await MainActor.run {
                    guard bridgeGuard.isValid(token) else {
                        throw TreasureControlBridgeError.staleOrDisabled
                    }
                    guard let composition = ref.value else { throw MemoryManagementError.storeUnavailable }
                    return try composition.updateTreasureRecallPolicy(
                        id: id,
                        policy: policy,
                        expectedLibraryVersion: expectedLibraryVersion
                    )
                }
            },
            disableFreshDelivery: { playID, safeShortTitle, expectedLibraryVersion, token in
                try await MainActor.run {
                    guard bridgeGuard.isValid(token) else {
                        throw TreasureControlBridgeError.staleOrDisabled
                    }
                    guard let composition = ref.value else { throw MemoryManagementError.storeUnavailable }
                    return try composition.disableFreshTreasureDelivery(
                        playID: playID,
                        safeShortTitle: safeShortTitle,
                        expectedLibraryVersion: expectedLibraryVersion
                    )
                }
            },
            cancelPendingCollection: { sessionID, batchID in
                await MainActor.run {
                    ref.value?.cancelPendingTreasureCollection(for: sessionID, batchID: batchID)
                }
            },
            invalidateActivePlaybackAndContext: { treasureID, playID in
                await MainActor.run {
                    ref.value?.invalidateActiveTreasurePlayback(treasureID: treasureID, playID: playID)
                    ref.value?.bumpTreasureRevisionForInvalidation()
                }
            }
        )
    }

    @MainActor
    private func syncTreasureLibraryVersionCache() {
        if let version = try? memoryStore?.treasureLibraryVersion() {
            cachedTreasureLibraryVersion.withLock { $0 = version }
        }
    }

    @MainActor
    func clearAllMemory() throws {
        guard let memoryStore else { throw MemoryManagementError.storeUnavailable }
        #if DEBUG
        clearTurnPreviewAndRecallReport()
        #endif
        defer {
            memoryRevision &+= 1
            treasureRevision &+= 1
        }
        memoryClearGeneration &+= 1
        finalBridge?.clearFinalDeadlines()

        memoryRecoveryTask?.cancel()
        memoryRecoveryTask = nil
        memoryRecoveryToken = nil
        for task in memoryTasks.values {
            task.cancel()
        }
        memoryTasks.removeAll()
        memoryBackgroundExpiry?.cancel()
        memoryBackgroundExpiry = nil
        endBackgroundMemoryTaskIfNeeded()
        memoryMaintenance?.cancel()

        let epoch = treasureControlGuard.invalidateAll()
        invalidateActiveTreasureGates(reason: "clear_all_memory")
        let coordinator = treasureControlCoordinator
        Task { await coordinator.invalidateAll(expectedEpoch: epoch) }

        for entry in activeRecorders {
            entry.value?.invalidate()
        }
        activeRecorders.removeAll()
        for recorder in pendingRecorders {
            recorder.invalidate()
        }
        pendingRecorders.removeAll()
        failedMemoryWriters.removeAll()

        try memoryStore.clear()
        syncTreasureLibraryVersionCache()
        invalidateActiveTreasurePlayback(treasureID: nil, playID: nil)

        if memoryMaintenance != nil {
            memoryMaintenanceStatus = "已清空记忆"
        }
        #if DEBUG
        memoryContextDiagnostic = ""
        memoryLastCallDiagnostic = ""
        #endif
    }

    private static func makeAppPresetCatalog() -> PresetCatalog {
        let base = PresetCatalog.bundled
        guard let url = Bundle.main.url(forResource: "photo-phrases", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let photoCatalog = try? PresetCatalog.load(from: data),
              let merged = try? base.merging(photoCatalog)
        else {
            return base
        }
        return merged
    }

    @MainActor
    init(
        clock: any MMCore.Clock = SystemClock(),
        credentialStore: any CredentialStore = KeychainCredentialStore(),
        profileStore: (any ProviderProfileStore)? = nil,
        providerRegistry: ProviderRegistry = .makeDefault(),
        memoryStore: MemoryStore? = nil,
        presetCacheStore: PresetCacheStore? = nil,
        treasureSettingsStore: any TreasureSettingsStore = DailyTreasureSettingsStore(),
        treasureCapabilities: TreasureCapabilities? = nil,
        isolatedCollectionTimeout: Duration? = nil,
        offerFinalCollection: Bool = false
    ) {
        self.clock = clock
        self.credentialStore = credentialStore
        self.providerRegistry = providerRegistry
        self.finalBridge = offerFinalCollection && treasureCapabilities == nil ? TreasureFinalBridge(strategy: .independent(threshold: 40)) : nil
        self.treasureSettingsStore = treasureSettingsStore
        self.isolatedCollectionTimeout = memoryStore != nil && treasureCapabilities != nil ? isolatedCollectionTimeout : nil
        self.treasureCapabilities = treasureCapabilities ?? .disabledBaseline(clock: clock)
        let initialSettings = treasureSettingsStore.load()
        let controlGuard = TreasureControlBridgeGuard(isEnabled: initialSettings.isEnabled)
        self.treasureControlGuard = controlGuard
        let compositionRef = WeakCompositionRef()
        self.treasureControlCoordinator = TreasureControlCoordinator(
            hooks: Self.makeTreasureControlHooks(ref: compositionRef, bridgeGuard: controlGuard),
            bridgeGuard: controlGuard
        )
        self.treasureSettings = initialSettings
        self.presetCacheStore = presetCacheStore ?? PresetCacheStore(catalog: Self.makeAppPresetCatalog())
        self.songBookStore = Self.makeDefaultSongBookStore()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-offlineIntentCalibration") {
            self.memoryStore = nil
            self.profileStore = InMemoryProviderProfileStore()
            self.profileStoreLoadError = nil
            self.songCoordinator = SongCoordinator(
                capability: .unavailable(.textLLMUnavailable),
                composer: nil,
                renderer: nil,
                store: nil,
                contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
                clock: clock
            )
            compositionRef.value = self
            Task.detached(priority: .utility) {
                print(OfflineConversationEngine.intentCalibrationReport())
            }
            return
        }
        #endif
        var retentionFailedOnLaunch = false
        if let memoryStore {
            self.memoryStore = memoryStore
        } else {
            do {
                let store = try MemoryStore()
                try store.recoverOpenSessions()
                do {
                    try store.applyRetention()
                } catch {
                    retentionFailedOnLaunch = true
                }
                do {
                    _ = try store.pruneExpiredTreasureDeliveries(now: clock.now)
                    _ = try store.upgradeTreasureRecordsIfNeeded(
                        currentStrategyVersion: self.treasureCapabilities.strategyVersion
                    )
                } catch {
                    retentionFailedOnLaunch = true
                }
                self.memoryStore = store
            } catch {
                self.memoryStore = nil
                self.memoryMaintenanceStatus = "记忆存储不可用"
            }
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
        self.songCoordinator = SongCoordinator(
            capability: .unavailable(.textLLMUnavailable),
            composer: nil,
            renderer: nil,
            store: self.songBookStore,
            contextSource: { [weak self] request, recentTurns in
                await MainActor.run { [weak self] in
                    self?.buildSongCompositionContext(request: request, recentTurns: recentTurns)
                        ?? SongCompositionContext(request: request, recentTurns: recentTurns, now: clock.now)
                }
            },
            voiceIDProvider: { [weak self] in
                await MainActor.run { [weak self] in
                    self?.activeSongVoiceID() ?? "default"
                }
            },
            composerModelProvider: { [weak self] in
                await MainActor.run { [weak self] in
                    self?.activeSongComposerModel() ?? "unknown"
                }
            },
            clock: clock
        )
        compositionRef.value = self
        self.memoryStore?.onFinalTreasureChange = { [weak self] refreshGags in
            guard let self else { return }
            self.syncTreasureLibraryVersionCache()
            self.treasureRevision &+= 1
            guard refreshGags else { return }
            for engine in self.activeTreasureEngines.compactMap(\.value) {
                Task { await engine.refreshTreasureGags() }
            }
        }
        reloadMemoryProvider()
        syncTreasureLibraryVersionCache()
        // 只取冷启动修复后已存在的待整理记录，普通前台恢复不能扩大此次范围。
        if memoryStore == nil, finalCollectionEnabled, let store = self.memoryStore {
            finalBridge?.registerColdStart((try? store.pendingMemorySessionIDs()) ?? [])
        }
        if retentionFailedOnLaunch {
            memoryMaintenanceStatus = "\(memoryMaintenanceStatus)（启动清理失败，下次整理重试）"
        }
        recoverMemory()
        refreshPresetCacheStatus(preloadIfReady: true, autoSynthesizeIfNeeded: true)
    }

    // MARK: - Preset Phrases (004 US3)

    @MainActor
    func currentPresetCacheIdentity() -> PresetCacheIdentity? {
        guard let ttsProfile = profileStore.activeProfile(for: .emotionalTTS) else {
            return nil
        }
        return PresetCacheIdentity(
            vendor: ttsProfile.driverID,
            voice: ttsProfile.voiceID ?? "",
            catalogVersion: presetCacheStore.catalog.catalogVersion
        )
    }

    @MainActor
    func activeTTSProfileSummary() -> String {
        guard let profile = profileStore.activeProfile(for: .emotionalTTS) else {
            return "未配置"
        }
        let voice = profile.voiceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if voice.isEmpty {
            return profile.name
        }
        return "\(profile.name) · \(voice)"
    }

    @MainActor
    private func currentPresetSynthesisSnapshot() -> ActivePresetSynthesisSnapshot? {
        guard let ttsProfile = profileStore.activeProfile(for: .emotionalTTS) else {
            return nil
        }
        let identity = PresetCacheIdentity(
            vendor: ttsProfile.driverID,
            voice: ttsProfile.voiceID ?? "",
            catalogVersion: presetCacheStore.catalog.catalogVersion
        )
        let hasValidCredentials: Bool
        do {
            let credentials = try credentialStore.load(for: ttsProfile.id)
            try validateRequiredCredentials(credentials, profile: ttsProfile)
            hasValidCredentials = true
        } catch {
            hasValidCredentials = false
        }
        return ActivePresetSynthesisSnapshot(
            profileID: ttsProfile.id,
            identity: identity,
            customEndpoint: ttsProfile.customEndpoint,
            modelName: ttsProfile.modelName,
            updatedAt: ttsProfile.updatedAt,
            hasValidCredentials: hasValidCredentials
        )
    }

    @MainActor
    func refreshPresetCacheStatus(
        preloadIfReady: Bool = true,
        autoSynthesizeIfNeeded: Bool = false,
        resetAutoAttempt: Bool = false
    ) {
        let currentSnapshot = currentPresetSynthesisSnapshot()
        let identity = currentSnapshot?.identity
        if isSynthesizingPresets {
            if !resetAutoAttempt && activePresetSynthesisSnapshot == currentSnapshot {
                return
            }
            presetSynthesisGeneration &+= 1
            presetSynthesisTask?.cancel()
            presetSynthesisTask = nil
            isSynthesizingPresets = false
            presetSynthesisProgress = nil
            activePresetSynthesisSnapshot = nil
            presetSynthesisError = nil
        }
        if resetAutoAttempt {
            autoPresetSynthesisAttemptedIdentity = nil
            presetSynthesisError = nil
        }
        let shouldAutoSynthesize = autoSynthesizeIfNeeded || pendingAutoPresetSynthesis
        pendingAutoPresetSynthesis = shouldAutoSynthesize
        presetStatusRefreshTask?.cancel()
        let store = presetCacheStore
        presetStatusRefreshTask = Task { @MainActor [weak self] in
            let status = await store.status(for: identity)
            let count: Int
            if status == .ready && preloadIfReady {
                count = await store.preload(expected: identity)
            } else if status != .ready {
                await store.invalidateMemoryCache()
                count = 0
            } else {
                count = await store.preloadedCount()
            }
            guard let self, !Task.isCancelled, !self.isSynthesizingPresets else { return }
            self.presetCacheStatus = status
            self.preloadedPresetCount = count
            if status == .ready || identity == nil {
                self.presetSynthesisError = nil
            }
            self.presetCacheRevision &+= 1
            let consumeAutoIntent = shouldAutoSynthesize || self.pendingAutoPresetSynthesis
            self.pendingAutoPresetSynthesis = false
            if consumeAutoIntent,
               let identity,
               self.autoPresetSynthesisAttemptedIdentity != identity {
                switch status {
                case .missing, .stale:
                    self.startPresetSynthesis(automatic: true)
                case .ready, .partial:
                    break
                }
            }
        }
    }

    @MainActor
    func startPresetSynthesis(automatic: Bool = false) {
        guard !isSynthesizingPresets else { return }
        guard let ttsProfile = profileStore.activeProfile(for: .emotionalTTS) else {
            if !automatic {
                presetSynthesisError = "请先在设置中配置并启用情感语音服务。"
            }
            return
        }
        let credentials: ProviderCredentials?
        do {
            credentials = try credentialStore.load(for: ttsProfile.id)
            try validateRequiredCredentials(credentials, profile: ttsProfile)
        } catch {
            if !automatic {
                presetSynthesisError = SecretRedactor.sanitizedErrorMessage(error)
            }
            return
        }

        let secretsToRedact = [credentials?.primarySecret, credentials?.secondarySecret]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        let identity = PresetCacheIdentity(
            vendor: ttsProfile.driverID,
            voice: ttsProfile.voiceID ?? "",
            catalogVersion: presetCacheStore.catalog.catalogVersion
        )
        let snapshot = ActivePresetSynthesisSnapshot(
            profileID: ttsProfile.id,
            identity: identity,
            customEndpoint: ttsProfile.customEndpoint,
            modelName: ttsProfile.modelName,
            updatedAt: ttsProfile.updatedAt,
            hasValidCredentials: true
        )
        let store = presetCacheStore
        let registry = providerRegistry
        let driverContext = DriverBuildContext(clock: clock)
        let profileCopy = ttsProfile
        let credentialsCopy = credentials

        pendingAutoPresetSynthesis = false
        presetStatusRefreshTask?.cancel()
        presetSynthesisGeneration &+= 1
        let generation = presetSynthesisGeneration
        activePresetSynthesisSnapshot = snapshot
        if automatic {
            autoPresetSynthesisAttemptedIdentity = identity
        }
        isSynthesizingPresets = true
        presetSynthesisError = nil
        let total = store.catalog.phrases.count
        presetSynthesisProgress = PresetSynthesisProgress(completed: 0, total: total)
        presetCacheStatus = .partial(done: 0, total: total)
        presetCacheRevision &+= 1

        let synthesizer = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { identity },
            ttsProviderFactory: {
                try registry.makeTTSProvider(
                    profile: profileCopy,
                    credentials: credentialsCopy,
                    context: driverContext
                )
            },
            clock: clock
        )

        presetSynthesisTask?.cancel()
        presetSynthesisTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                for try await progress in synthesizer.synthesizeAll() {
                    guard !Task.isCancelled, self.presetSynthesisGeneration == generation else { return }
                    self.presetSynthesisProgress = progress
                    self.presetCacheStatus = .partial(done: progress.completed, total: progress.total)
                }
                guard self.presetSynthesisGeneration == generation else { return }
                self.isSynthesizingPresets = false
                self.presetSynthesisProgress = nil
                self.presetSynthesisTask = nil
                self.activePresetSynthesisSnapshot = nil
                self.refreshPresetCacheStatus(preloadIfReady: true)
            } catch is CancellationError {
                guard self.presetSynthesisGeneration == generation else { return }
                self.isSynthesizingPresets = false
                self.presetSynthesisProgress = nil
                self.presetSynthesisTask = nil
                self.activePresetSynthesisSnapshot = nil
                self.refreshPresetCacheStatus(preloadIfReady: true)
            } catch PresetSynthesisError.cancelled {
                guard self.presetSynthesisGeneration == generation else { return }
                self.isSynthesizingPresets = false
                self.presetSynthesisProgress = nil
                self.presetSynthesisTask = nil
                self.activePresetSynthesisSnapshot = nil
                self.refreshPresetCacheStatus(preloadIfReady: true)
            } catch {
                guard self.presetSynthesisGeneration == generation else { return }
                self.isSynthesizingPresets = false
                self.presetSynthesisProgress = nil
                self.presetSynthesisTask = nil
                self.activePresetSynthesisSnapshot = nil
                self.presetSynthesisError = SecretRedactor.sanitizedErrorMessage(error, secrets: secretsToRedact)
                self.refreshPresetCacheStatus(preloadIfReady: true)
            }
        }
    }

    @MainActor
    func cancelPresetSynthesis() {
        if let activeIdentity = activePresetSynthesisSnapshot?.identity {
            autoPresetSynthesisAttemptedIdentity = activeIdentity
        }
        pendingAutoPresetSynthesis = false
        presetSynthesisGeneration &+= 1
        presetSynthesisTask?.cancel()
        presetSynthesisTask = nil
        activePresetSynthesisSnapshot = nil
        isSynthesizingPresets = false
        presetSynthesisProgress = nil
        presetSynthesisError = nil
        refreshPresetCacheStatus(preloadIfReady: true)
    }

    @MainActor
    func presetAudioFileURL(for phraseID: String) async -> URL? {
        let identity = currentPresetCacheIdentity()
        return await presetCacheStore.audioFileURL(forPhraseID: phraseID, expected: identity)
    }

    @MainActor
    func presetDuration(for phraseID: String) async -> TimeInterval? {
        await presetCacheStore.duration(forPhraseID: phraseID)
    }

    @MainActor
    func reloadMemoryProvider() {
        #if DEBUG
        memoryRequestPreview.clear()
        invitationRequestPreview.clear()
        #endif
        finalBridge?.transferDeferredFinals()
        finalCollectionReady = false
        applyFinalCollectionSettings()
        for task in memoryTasks.values { task.cancel() }
        memoryTasks.removeAll()
        memoryRecoveryTask?.cancel()
        memoryRecoveryTask = nil
        memoryRecoveryToken = nil
        memoryBackgroundGeneration &+= 1
        memoryBackgroundExpiry?.cancel()
        memoryBackgroundExpiry = nil
        endBackgroundMemoryTaskIfNeeded()
        memoryMaintenance?.cancel()
        memoryMaintenance = nil

        guard let memoryStore else {
            memoryProviderSummary = "未配置"
            memoryMaintenanceStatus = "记忆存储不可用"
            memoryRevision &+= 1
            return
        }

        guard let realtimeProfile = profileStore.activeProfile(for: .realtimeBrain) else {
            memoryProviderSummary = "未配置"
            memoryMaintenanceStatus = "未配置记忆模型（仅记录对话）"
            memoryRevision &+= 1
            return
        }

        guard let memoryModel = realtimeProfile.memoryModelName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !memoryModel.isEmpty
        else {
            memoryProviderSummary = "\(realtimeProfile.name)（未填记忆模型）"
            memoryMaintenanceStatus = "未配置记忆模型（仅记录对话）"
            memoryRevision &+= 1
            return
        }

        var secretsToRedact: [String] = []
        do {
            let credentials = try credentialStore.load(for: realtimeProfile.id)
            secretsToRedact = [credentials?.primarySecret, credentials?.secondarySecret]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            #if DEBUG
            let driverContext = DriverBuildContext(
                clock: clock,
                textLLMTelemetryHandler: { [weak self] telemetry in
                    Task { @MainActor [weak self] in
                        self?.recordTextLLMTelemetry(telemetry)
                    }
                },
                textLLMLocalTokenEstimator: { text in
                    TokenEstimator().estimate(text)
                }
            )
            #else
            let driverContext = DriverBuildContext(clock: clock)
            #endif
            guard let provider = try providerRegistry.makeTextLLMProvider(
                profile: realtimeProfile,
                credentials: credentials,
                context: driverContext
            ) else {
                memoryProviderSummary = "\(realtimeProfile.name)（不支持记忆整理）"
                memoryMaintenanceStatus = "未启用记忆整理（仅记录对话）"
                memoryRevision &+= 1
                return
            }
            memoryMaintenance = MemoryMaintenance(store: memoryStore, provider: provider, clock: clock,
                enableLookup: finalBridge != nil, characterLimit: { MemoryBatchLimit.current })
            #if DEBUG
            memoryMaintenance?.attachPreview(memoryRequestPreview) { [secretsToRedact] text in
                SecretRedactor.redact(text, secrets: secretsToRedact)
            }
            #endif
            finalCollectionReady = memoryMaintenance?.supportsFinalCollection == true
            applyFinalCollectionSettings()
            finalBridge?.resumeTransferredFinals(in: memoryStore) { recoverMemory() }
            memoryProviderSummary = "\(realtimeProfile.name) / \(memoryModel)"
            memoryMaintenanceStatus = "待机（\(memoryModel)）"
        } catch {
            memoryProviderSummary = "\(realtimeProfile.name)（配置无效）"
            memoryMaintenanceStatus = "记忆模型配置无效：\(SecretRedactor.sanitizedErrorMessage(error, secrets: secretsToRedact))"
        }
        memoryRevision &+= 1
        reloadSongProvider()
    }

    // MARK: - 011 Singing Capability & App-Level Coordinator (T042)

    private static func makeDefaultSongBookStore() -> (any SongBookStore)? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let root = appSupport
            .appendingPathComponent("MiniMate", isDirectory: true)
            .appendingPathComponent("SongBook", isDirectory: true)
        return try? FileSongBookStore(root: root)
    }

    @MainActor
    func reloadSongProvider() {
        let driverContext = DriverBuildContext(clock: clock)

        // 1) 独立 TextLLMProvider（与记忆整理实例隔离）
        var composer: (any SongComposer)? = nil
        if let realtimeProfile = profileStore.activeProfile(for: .realtimeBrain),
           let memoryModel = realtimeProfile.memoryModelName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !memoryModel.isEmpty
        {
            if let credentials = try? credentialStore.load(for: realtimeProfile.id),
               let textLLM = try? providerRegistry.makeTextLLMProvider(
                   profile: realtimeProfile,
                   credentials: credentials,
                   context: driverContext
               )
            {
                composer = TextLLMSongComposer(provider: textLLM, clock: clock)
            }
        }

        // 2) 歌声渲染器（豆包音乐 v5.0 Profile）
        var renderer: (any SongRenderer)? = nil
        if let songProfile = profileStore.activeProfile(for: .songRenderer) {
            if let credentials = try? credentialStore.load(for: songProfile.id),
               let built = try? providerRegistry.makeSongRenderer(
                   profile: songProfile,
                   credentials: credentials,
                   context: driverContext
               )
            {
                renderer = built
            }
        }

        let capability: SongCapability
        if composer == nil {
            capability = .unavailable(.textLLMUnavailable)
        } else if renderer == nil {
            capability = .unavailable(.rendererUnavailable)
        } else {
            capability = .available
        }

        songCapability = capability
        let coordinator = songCoordinator!
        let store = songBookStore
        Task {
            await coordinator.updateDependencies(
                capability: capability,
                composer: composer,
                renderer: renderer,
                store: store
            )
        }
    }

    @MainActor
    private func activeSongVoiceID() -> String {
        let voice = profileStore.activeProfile(for: .songRenderer)?.voiceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return voice.isEmpty ? "default" : voice
    }

    @MainActor
    private func activeSongComposerModel() -> String {
        let model = profileStore.activeProfile(for: .realtimeBrain)?.memoryModelName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return model.isEmpty ? "unknown" : model
    }

    @MainActor
    private func buildSongCompositionContext(
        request: SongRequest,
        recentTurns: [SongRecentTurn]
    ) -> SongCompositionContext {
        var effectiveRequest = request
        let memoryItems: [SongMemoryItem]
        let summaries: [String]
        #if DEBUG
        if let injectedEmotion = debugSongInjectedEmotion {
            effectiveRequest.userEmotion = injectedEmotion
        }
        if debugSongFixtureMemoriesEnabled {
            memoryItems = Self.makeDebugSongFixtureMemories(now: clock.now)
            summaries = []
        } else {
            memoryItems = ((try? memoryStore?.memoryFacts()) ?? [])
                .filter { !$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map {
                    SongMemoryItem(
                        id: $0.id,
                        category: $0.category,
                        key: $0.key,
                        content: $0.content,
                        lastConfirmedAt: $0.lastConfirmedAt
                    )
                }
            summaries = ((try? memoryStore?.memorySummaries()) ?? [])
                .sorted { $0.createdAt > $1.createdAt }
                .prefix(2)
                .map(\.text)
        }
        #else
        memoryItems = ((try? memoryStore?.memoryFacts()) ?? [])
            .filter { !$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map {
                SongMemoryItem(
                    id: $0.id,
                    category: $0.category,
                    key: $0.key,
                    content: $0.content,
                    lastConfirmedAt: $0.lastConfirmedAt
                )
            }
        summaries = ((try? memoryStore?.memorySummaries()) ?? [])
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(2)
            .map(\.text)
        #endif
        let recentThemes: [SongRecentTheme] = ((try? songBookStore?.list()) ?? [])
            .map { SongRecentTheme(themeKey: $0.themeKey, performedAt: $0.lastPerformedAt) }
        return SongCompositionContext(
            request: effectiveRequest,
            recentTurns: recentTurns,
            memoryItems: memoryItems,
            memorySummaries: summaries,
            dominantMood: effectiveRequest.userEmotion,
            recentThemes: recentThemes,
            now: clock.now,
            timeZone: .current
        )
    }

    @MainActor
    private func appendSongInstructionsIfAvailable(_ base: String?) -> String? {
        guard songCapability == .available else { return base }
        let trimmed = base?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return SongInstructions.text
        }
        return "\(trimmed)\n\n\(SongInstructions.text)"
    }

    @MainActor
    private func appendTreasureInstructionsIfEnabled(_ base: String?) -> String? {
        TreasureInstructions.appending(to: base, enabled: isTreasureBoxEnabled,
                                       daily: finalBridge != nil, isolated: isolatedCollectionTimeout != nil,
                                       lookupEnabled: finalCollectionEnabled,
                                       challengeEnabled: finalCollectionEnabled)
    }

    /// 切后台时若小瓜正在后台写词/谱曲，向 iOS 申请短暂后台续命窗口，到期仅结束标记不取消写歌任务。
    @MainActor
    func beginBackgroundSongGraceIfNeeded() {
        #if os(iOS)
        let coordinator = songCoordinator!
        Task { @MainActor [weak self] in
            let diag = await coordinator.currentDiagnostics()
            guard let self, diag.phase == .composing || diag.phase == .rendering else { return }
            self.endBackgroundSongGraceIfNeeded()
            self.songBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MiniMate.SongPreparation") { [weak self] in
                Task { @MainActor [weak self] in
                    self?.endBackgroundSongGraceIfNeeded()
                }
            }
        }
        #endif
    }

    @MainActor
    func endBackgroundSongGraceIfNeeded() {
        #if os(iOS)
        guard songBackgroundTaskID != .invalid else { return }
        let taskID = songBackgroundTaskID
        songBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
        #endif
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
        bargeInParams: BargeInParams = BargeInParams(),
        fillerPolicy: FillerPolicy = FillerPolicy(),
        mouthVoiceGateEnabled: Bool = true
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
            let expectedClearGeneration = memoryClearGeneration
            let recorder = TurnRecorder(store: store, vendor: realtimeProfile.driverID, onWriteStatus: { [weak self] succeeded in
                guard let self, self.memoryClearGeneration == expectedClearGeneration else { return }
                if succeeded { self.failedMemoryWriters.remove(writerID) }
                else { self.failedMemoryWriters.insert(writerID) }
                self.memoryRevision &+= 1
            }, onCommittedEvent: { [weak self] event in
                guard let self, self.memoryClearGeneration == expectedClearGeneration else { return }
                if case .sessionEnded(let id, _) = event { self.scheduleFinalMemory(id) }
            })
            activeRecorders.removeAll { $0.value == nil }
            activeRecorders.append(WeakRecorder(value: recorder))
            return recorder
        }
        reloadSongProvider()
        var extra: String? = nil
        do {
            try await recorder?.flush()
            extra = try buildMemoryContext(persona: persona, currentSessionID: nil)
        } catch {
            memoryPersonaDiagnostic = "记忆上下文降级（不影响对话）"
        }
        extra = appendSongInstructionsIfAvailable(extra)
        extra = appendTreasureInstructionsIfEnabled(extra)
        let refresh: (@Sendable (MemoryContextRefresh) async throws -> String?)?
        if let memoryStore {
            refresh = { [weak self] request in
                try await recorder?.flush()
                try Task.checkCancellation()
                let maintenance = await MainActor.run { self?.memoryMaintenance }
                if request.completedTurns > 0 {
                    if let maintenance {
                        do {
                            _ = try await maintenance.maintain(sessionID: request.sessionID, kind: "rolling", recorder: recorder)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            // Reconnect may use the latest committed summary plus recent turns.
                            if request.reason == .rolling { throw error }
                        }
                    } else if request.reason == .rolling {
                        throw TextLLMError.unavailable
                    }
                }
                try Task.checkCancellation()
                return try await MainActor.run {
                    guard let self else { throw CancellationError() }
                    _ = memoryStore // Keep this scene's selected store alive across the refresh.
                    let memoryExtra = try self.buildMemoryContext(persona: persona, currentSessionID: request.sessionID)
                    let withSong = self.appendSongInstructionsIfAvailable(memoryExtra)
                    return self.appendTreasureInstructionsIfEnabled(withSong)
                }
            }
        } else { refresh = nil }
        let identityProvider: @Sendable () async -> PresetCacheIdentity? = { [weak self] in
            await MainActor.run {
                self?.currentPresetCacheIdentity()
            }
        }
        let sharedPresetPlayer = DefaultPresetPlayer(
            cacheStore: presetCacheStore,
            audioIO: audioIO,
            identityProvider: identityProvider,
            clock: clock
        )
        let controlGuard = treasureControlGuard
        let issuer = TreasureSealIssuer()
        let listener = TreasureListening()
        let finalBridge = self.finalBridge
        let settings = treasureSettingsStore
        let mayCollect: @Sendable () -> Bool = { settings.load().isEnabled }
        let collection: TreasureCollectionCoordinator?
        if let timeout = isolatedCollectionTimeout, let store = memoryStore {
            let capabilities = treasureCapabilities
            let versions = cachedTreasureLibraryVersion
            let coordinator = TreasureCollectionCoordinator(issuer: issuer, capabilities: capabilities, timeout: timeout,
                bridge: controlGuard, enabled: mayCollect,
                library: { versions.withLock { $0 } }, strategy: { capabilities.strategyVersion },
                commit: { [weak self] authorization in
                    guard let self else { throw TreasureControlBridgeError.staleOrDisabled }
                    let receipt = try store.saveAuthorizedTreasure(authorization, at: self.clock.now)
                    versions.withLock { $0 = receipt.library }
                    self.treasureRevision &+= 1
                    if receipt.corrected || authorization.draft.effectivePolicy != .automatic {
                        self.invalidateActiveTreasurePlayback(treasureID: receipt.id, playID: nil)
                    }
                    return receipt
                })
            activeCollections.removeAll { $0.value == nil }
            activeCollections.append(WeakCollection(value: coordinator))
            collection = coordinator
        } else {
            collection = nil
        }
        let isolatedTreasureTurns = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])
        #if DEBUG
        let requestPreview = memoryRequestPreview
        let invitationChain = invitationRequestPreview
        #endif
        let recordingGroup = UUID()
        let recordingStore = self.memoryStore
        let treasureGate = recorder.map { recorder -> TreasureRecordingGate in
            let versionCache = cachedTreasureLibraryVersion
            let gate = TreasureRecordingGate(
                clock: clock,
                isFeatureEnabled: mayCollect,
                currentLibraryVersion: { versionCache.withLock { $0 } },
                classifyTurn: { _, turn in
                    isolatedTreasureTurns.withLock { $0.contains(turn.id) }
                        ? .entertainmentIsolated
                        : .ordinary
                },
                forwardToRecorder: { event in
                    finalBridge?.record(event, library: versionCache.withLock { $0 },
                                        store: recordingStore, conversationID: recordingGroup)
                    recorder.enqueue(event)
                },
                issuer: issuer, collect: { collection?.submit($0) }
            )
            activeTreasureGates.removeAll { $0.value == nil }
            activeTreasureGates.append(WeakTreasureGate(value: gate))
            return gate
        }
        let listening: (@Sendable (TreasureListeningEvent) -> TreasureListeningDecision)?
        if let collection, let treasureGate {
            listening = { event in
                let result = listener.receive(event, previous: treasureGate.listeningDraft(event.sessionID))
                controlGuard.begin(result, session: event.sessionID)
                if case .disconnected = event.phase {
                    collection.invalidateAll()
                }
                treasureGate.stage(event, decision: result)
                return result
            }
        } else if let finalBridge {
            listening = { event in
                finalBridge.listen(event)
                return .ordinary
            }
        } else { listening = nil }
        let controlCoordinator = treasureControlCoordinator
        let treasurePlayback: TreasurePlaybackDependencies? = memoryStore.map { store in
            let settingsStore = treasureSettingsStore
            let versionCache = cachedTreasureLibraryVersion
            let clock = self.clock
            #if DEBUG
            let dailyRecall = finalBridge.map {
                treasureRecallTrial.makeCapabilities(strategyVersion: $0.strategyVersion, clock: clock)
            }
            #else
            let dailyRecall = finalBridge.map {
                TreasureCapabilities.dailyRecall(strategyVersion: $0.strategyVersion, clock: clock)
            }
            #endif
            #if DEBUG
            let preview = dailyRecall.map { _ in ConversationTurnPreview() }
            #endif
            var playback = TreasurePlaybackDependencies(
                isFeatureEnabled: { settingsStore.load().isEnabled },
                currentLibraryVersion: { versionCache.withLock { $0 } },
                capabilities: dailyRecall ?? treasureCapabilities,
                intentRecognizer: DefaultTreasureIntentRecognizer.recognize,
                readSnapshot: {
                    let snapshot = try await MainActor.run { try store.treasureSnapshot() }
                    versionCache.withLock { $0 = snapshot.libraryVersion }
                    return snapshot
                },
                recordDelivery: { input in
                    let result = try await MainActor.run { () -> TreasureDeliveryWriteResult in
                        let delivery = try store.recordTreasureDelivery(
                            TreasureDeliveryRequest(
                                playID: input.playID,
                                kind: input.kind,
                                source: input.source,
                                primaryTreasureID: input.primaryTreasureID,
                                sourceRefs: input.sourceRefs,
                                structureKey: input.structureKey,
                                contentHash: input.contentHash,
                                startedAt: input.startedAt,
                                completed: input.completed
                            ),
                            expectedLibraryVersion: input.expectedLibraryVersion,
                            at: clock.now
                        )
                        let version = try store.treasureLibraryVersion()
                        return TreasureDeliveryWriteResult(delivery: delivery, libraryVersion: version)
                    }
                    versionCache.withLock { $0 = result.libraryVersion }
                    return result
                },
                completeDelivery: { completion in
                    let result = try await MainActor.run { () -> TreasureDeliveryWriteResult in
                        let (delivery, version) = try store.markTreasureDeliveryCompleted(
                            playID: completion.playID,
                            structureKey: completion.structureKey,
                            contentHash: completion.contentHash,
                            expectedLibraryVersion: completion.expectedLibraryVersion
                        )
                        return TreasureDeliveryWriteResult(delivery: delivery, libraryVersion: version)
                    }
                    versionCache.withLock { $0 = result.libraryVersion }
                    return result
                },
                controlCoordinator: controlCoordinator,
                listening: listening,
                finalCollectionActive: { finalBridge?.isActive(session: $0) == true },
                requiresModelRecall: dailyRecall != nil,
                expectPermission: { finalBridge?.expectPermission(session: $0, turn: $1, text: $2) == true },
                restrictCollection: { session, limit in
                    #if DEBUG
                    if limit == .disabled {
                        requestPreview.clear()
                        invitationChain.clear()
                        preview?.clear()
                    }
                    #endif
                    return finalBridge?.restrict(session: session, limit: limit) == true
                },
                markTurnIsolated: { turnID in
                    isolatedTreasureTurns.withLock { _ = $0.insert(turnID) }
                }
            )
            if let finalBridge, isolatedCollectionTimeout == nil {
                playback.lookupEpoch = { finalBridge.lookupEpoch }
                let gagEnabled: @Sendable () -> Bool = {
                    let flags = settingsStore.load()
                    return flags.isEnabled && flags.allowsOnlineCollection && finalBridge.allowsGags
                }
                let presence = invitationPresence
                let allowed = (try? store.invitationFrequency()) != nil
                presence.withLock { $0.allowed = allowed }
                var invitation = TreasureInvitationDependencies(
                    visible: { gagEnabled() && presence.withLock { $0.visible && $0.allowed } },
                    face: { presence.withLock { $0.face } },
                    frequency: { await MainActor.run { try? store.invitationFrequency() } },
                    request: { [weak self] turns, activities, quizKinds, authorized in
                        guard let service = await MainActor.run(body: { self?.memoryMaintenance }),
                              presence.withLock({ $0.face }) else { return nil }
                        return await service.invitation(turns, activities: activities, quizKinds: quizKinds, authorized: authorized)
                    },
                    record: { date, epoch in
                        await MainActor.run {
                            guard gagEnabled(), finalBridge.lookupEpoch == epoch else { return false }
                            do { try store.recordInvitation(at: date); return true }
                            catch { return false }
                        }
                    })
                invitation.generation = { presence.withLock { $0.generation } }
                #if DEBUG
                invitation.bypass = { presence.withLock { $0.bypass } }
                invitation.shorten = { presence.withLock { $0.shorten } }
                invitation.attachPreview(invitationChain)
                #endif
                playback.invitation = invitation
                playback.gagEnabled = gagEnabled
                playback.recordGag = { key, epoch, date in
                    await MainActor.run {
                        guard gagEnabled(), epoch == finalBridge.lookupEpoch else { return }
                        try? store.recordGagUse(key, strategy: finalBridge.strategyVersion, at: date)
                    }
                }
                playback.gagFeedback = { [weak self] id, policy, key, epoch in
                    await MainActor.run {
                        guard let self, policy != .automatic, gagEnabled(), epoch == finalBridge.lookupEpoch,
                              finalBridge.isActive(session: id), let snapshot = try? store.treasureSnapshot(),
                              let item = snapshot.items.first(where: { $0.id == key.id && $0.revision == key.revision }),
                              item.gag != nil, item.lastGagUsedAt != nil,
                              item.isEligibleForAutomaticRecall(currentStrategyVersion: finalBridge.strategyVersion)
                        else { return }
                        self.suggestedGagLimit = (key, policy)
                    }
                }
                playback.quizEnabled = {
                    let flags = settingsStore.load()
                    return flags.isEnabled && flags.allowsOnlineCollection
                }
                playback.judge = { [weak self] ticket, guess in
                    guard let service = await MainActor.run(body: { self?.memoryMaintenance }) else { return nil }
                    return await service.judgeTreasure(ticket, guess: guess, bridge: finalBridge, settings: settingsStore)
                }
                playback.recordQuiz = { [weak self] ticket, correct in
                    await MainActor.run {
                        guard let version = try? store.finishTreasureQuiz(ticket, correct: correct, at: clock.now,
                                                                          bridge: finalBridge, settings: settingsStore)
                        else { return }
                        versionCache.withLock { $0 = version }
                        self?.treasureRevision &+= 1
                    }
                }
                playback.shelf = { [weak self] session, text in
                    guard let service = await MainActor.run(body: { self?.memoryMaintenance }) else { return nil }
                    return await service.treasureShelf(text, session: session, bridge: finalBridge)
                }
                playback.followUp = { [weak self] session, text in
                    guard let service = await MainActor.run(body: { self?.memoryMaintenance }) else { return nil }
                    return await service.followTreasure(text, session: session, bridge: finalBridge)
                }
                playback.lookup = { [weak self] session, text in
                    guard let service = await MainActor.run(body: { self?.memoryMaintenance }) else { return nil }
                    return await service.lookupTreasure(text, session: session, bridge: finalBridge)
                }
            }
            playback.beginControlSession = { id in
                let epoch = controlGuard.startSession(id)
                Task { await controlCoordinator.startSession(id, expectedEpoch: epoch) }
            }
            if finalBridge != nil, memoryMaintenance != nil {
                playback.recordingIdleInterval = Self.memoryIdleSeconds
                playback.recordingCharacterLimit = { MemoryBatchLimit.current }
                playback.reachedRecordingLimit = { id, limit in
                    finalBridge?.sealForLimit(session: id, limit: limit, store: recordingStore)
                }
                #if !DEBUG
                playback.deferRecordingFinal = { id, deadline in
                    finalBridge?.deferFinal(id, until: deadline)
                }
                #endif
            }
            #if DEBUG
            if let preview {
                let report = TreasureRecallReport(mode: treasureRecallTrial, previous: treasureRecallReport)
                playback.recallReport = report
                treasureRecallReport = report
                turnPreview?.clear()
                preview.gagCooldownEnabled = gagCooldownEnabled
                preview.setActive(previewActive)
                playback.turnPreview = preview
                turnPreview = preview
            }
            #endif
            return playback
        }
        let engine = OfflineConversationEngine(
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
                bargeInParams: bargeInParams,
                fillerPolicy: fillerPolicy,
                mouthVoiceGateEnabled: mouthVoiceGateEnabled
            ),
            onRecordingEvent: { @Sendable event in
                if case .sessionStarted = event {
                    isolatedTreasureTurns.withLock { $0.removeAll() }
                }
                treasureGate?.handle(event)
                if case .sessionEnded = event {
                    isolatedTreasureTurns.withLock { $0.removeAll() }
                }
            },
            refreshMemoryContext: refresh,
            refreshRecoveryContext: { [weak self] in
                try Task.checkCancellation()
                return try await MainActor.run {
                    guard let self else { throw CancellationError() }
                    let memoryExtra = try self.buildMemoryContext(persona: persona, currentSessionID: nil)
                    let withSong = self.appendSongInstructionsIfAvailable(memoryExtra)
                    return self.appendTreasureInstructionsIfEnabled(withSong)
                }
            },
            greetingStateStore: greetingStateStore,
            presetCacheStore: presetCacheStore,
            presetIdentityProvider: identityProvider,
            presetPlayer: sharedPresetPlayer,
            treasurePlayback: treasurePlayback
        )
        activeTreasureEngines.removeAll { $0.value == nil }
        activeTreasureEngines.append(WeakConversationEngine(value: engine))
        return BuiltConversation(
            engine: engine,
            context: SessionContext(persona: persona, extraInstructions: extra),
            recorder: recorder,
            audioIO: audioIO,
            presetPlayer: sharedPresetPlayer
        )
    }

    @MainActor
    private func buildMemoryContext(persona: Persona, currentSessionID: UUID?) throws -> String? {
        guard let memoryStore else { return nil }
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
        #if DEBUG
        let factsTokens = result.estimatedTokens[.facts] ?? 0
        let summariesTokens = result.estimatedTokens[.summaries] ?? 0
        let moodTokens = result.estimatedTokens[.mood] ?? 0
        let recentTokens = result.estimatedTokens[.recentTurns] ?? 0
        memoryContextDiagnostic = "事实 \(factsTokens)/\(budget.facts) · 摘要 \(summariesTokens)/\(budget.summaries) · 情绪 \(moodTokens)/\(budget.mood) · 近轮 \(recentTokens)/\(budget.recentTurns) · 丢弃 \(result.droppedFactIDs.count)"
        #endif
        return result.extraInstructions
    }

    @MainActor
    private func scheduleFinalMemory(_ sessionID: UUID) {
        guard let maintenance = memoryMaintenance,
              (try? memoryStore?.memorySession(id: sessionID)?.turns.isEmpty) == false else {
            finalBridge?.skip(session: sessionID)
            return
        }
        let taskID = UUID()
        let startedAt = clock.now
        let expectedClearGeneration = memoryClearGeneration
        let background = UIApplication.shared.applicationState == .background
        memoryMaintenanceStatus = "记忆整理中..."
        memoryTasks[taskID] = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.memoryTasks.removeValue(forKey: taskID)
                    self.memoryRevision &+= 1
                    if self.memoryTasks.isEmpty && self.memoryRecoveryTask == nil {
                        self.memoryBackgroundExpiry?.cancel()
                        self.memoryBackgroundExpiry = nil
                        self.endBackgroundMemoryTaskIfNeeded()
                    }
                }
            }
            do {
                guard !Task.isCancelled, self?.memoryMaintenance === maintenance else {
                    self?.finalBridge?.skip(session: sessionID)
                    return
                }
                if let bridge = self?.finalBridge {
                    _ = try await bridge.finish(session: sessionID, maintenance: maintenance, background: background)
                } else {
                    _ = try await maintenance.maintain(sessionID: sessionID, kind: "final", recorder: nil)
                }
                if let self, self.memoryClearGeneration == expectedClearGeneration, self.memoryMaintenance === maintenance {
                    if self.finalBridge != nil {
                        self.syncTreasureLibraryVersionCache()
                        self.treasureRevision &+= 1
                    }
                    let elapsed = max(0, self.clock.now.timeIntervalSince(startedAt))
                    self.memoryMaintenanceStatus = String(format: "已整理（%.1f s）", elapsed)
                }
            } catch is CancellationError {
                if let self, self.memoryClearGeneration == expectedClearGeneration, self.memoryMaintenance === maintenance {
                    self.memoryMaintenanceStatus = "待前台恢复"
                }
            } catch {
                if let self, self.memoryClearGeneration == expectedClearGeneration, self.memoryMaintenance === maintenance {
                    self.memoryMaintenanceStatus = "待下次前台重试"
                }
            }
        }
    }

    @MainActor
    func recoverMemory() {
        memoryBackgroundGeneration &+= 1
        memoryBackgroundExpiry?.cancel()
        memoryBackgroundExpiry = nil
        endBackgroundMemoryTaskIfNeeded()
        guard let maintenance = memoryMaintenance, memoryRecoveryTask == nil else { return }
        let token = UUID()
        memoryRecoveryToken = token
        memoryRecoveryTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.memoryRecoveryToken == token {
                    self.memoryRecoveryTask = nil
                    self.memoryRecoveryToken = nil
                    self.memoryRevision &+= 1
                    if self.memoryTasks.isEmpty {
                        self.memoryBackgroundExpiry?.cancel()
                        self.memoryBackgroundExpiry = nil
                        self.endBackgroundMemoryTaskIfNeeded()
                    }
                }
            }
            let summary = await maintenance.recoverPending(collectionBridge: self?.finalBridge)
            guard let self,
                  self.memoryRecoveryToken == token,
                  self.memoryMaintenance === maintenance,
                  !Task.isCancelled
            else { return }
            if summary.committed > 0 {
                self.syncTreasureLibraryVersionCache()
                self.treasureRevision &+= 1
                self.memoryMaintenanceStatus = "已补齐 \(summary.committed) 次会话记忆"
            } else if summary.stoppedEarlyDueToProviderFailure {
                self.memoryMaintenanceStatus = "待下次前台重试（服务不可用）"
            } else if summary.failed > 0 {
                self.memoryMaintenanceStatus = "部分待下次前台重试（\(summary.failed)）"
            }
        }
    }

    @MainActor
    func limitBackgroundMemoryWork() {
        guard let maintenance = memoryMaintenance else { return }
        guard !memoryTasks.isEmpty || memoryRecoveryTask != nil else { return }
        endBackgroundMemoryTaskIfNeeded()
        memoryBackgroundGeneration &+= 1
        let expectedGeneration = memoryBackgroundGeneration
        #if os(iOS)
        memoryBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MiniMate.MemoryMaintenance") { [weak self, maintenance] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.memoryBackgroundGeneration == expectedGeneration,
                      !Task.isCancelled,
                      self.memoryMaintenance === maintenance
                else { return }
                maintenance.cancel()
                self.memoryMaintenanceStatus = "待前台恢复"
                self.memoryBackgroundExpiry?.cancel()
                self.memoryBackgroundExpiry = nil
                self.endBackgroundMemoryTaskIfNeeded()
            }
        }
        #endif
        memoryBackgroundExpiry?.cancel()
        memoryBackgroundExpiry = Task { @MainActor [weak self, maintenance] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self,
                  self.memoryBackgroundGeneration == expectedGeneration,
                  !Task.isCancelled,
                  self.memoryMaintenance === maintenance
            else { return }
            maintenance.cancel()
            self.memoryMaintenanceStatus = "待前台恢复"
            self.endBackgroundMemoryTaskIfNeeded()
        }
    }

    @MainActor
    private func endBackgroundMemoryTaskIfNeeded() {
        memoryBackgroundGeneration &+= 1
        #if os(iOS)
        guard memoryBackgroundTaskID != .invalid else { return }
        let taskID = memoryBackgroundTaskID
        memoryBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
        #endif
    }

    #if DEBUG
    @MainActor
    private func recordTextLLMTelemetry(_ telemetry: TextLLMCallTelemetry) {
        let elapsedMs = telemetry.elapsedMs.isFinite ? Int(telemetry.elapsedMs.rounded()) : 0
        var parts: [String] = []
        if let status = telemetry.httpStatus {
            parts.append("HTTP \(status)")
        }
        if let failure = telemetry.failureCategory {
            parts.append("失败(\(failure.rawValue))")
            parts.append("\(elapsedMs) ms")
            if let local = telemetry.localEstimatedTokens {
                parts.append("L=\(local)")
            }
        } else {
            parts.append("\(elapsedMs) ms")
            if let local = telemetry.localEstimatedTokens, let prompt = telemetry.promptTokens {
                let delta = local - prompt
                let sign = delta >= 0 ? "+" : ""
                parts.append("L=\(local) T=\(prompt) (L-T=\(sign)\(delta))")
            } else if let local = telemetry.localEstimatedTokens {
                parts.append("L=\(local) T=-")
            } else if let prompt = telemetry.promptTokens {
                parts.append("T=\(prompt)")
            }
            if let completion = telemetry.completionTokens {
                parts.append("C=\(completion)")
            }
            parts.append("reasoning=\(telemetry.hasReasoningContent ? "yes" : "no")")
        }
        memoryLastCallDiagnostic = parts.joined(separator: " · ")
        memoryRevision &+= 1
    }

    @MainActor
    func memoryDebugSnapshot() throws -> (facts: [MemoryFactSnapshot], summaries: [SummarySnapshot]) {
        guard let memoryStore else { return ([], []) }
        return (try memoryStore.memoryFacts(), try memoryStore.memorySummaries())
    }
    #endif

    struct BuiltConversation {
        let engine: any ConversationEngine & ConversationEngineDiagnostics
        let context: SessionContext
        let recorder: TurnRecorder?
        let audioIO: any AudioIO
        let presetPlayer: any PresetPlayer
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
