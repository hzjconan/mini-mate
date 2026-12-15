import Foundation
import MMCore

/// 会话内完整新作缓存（供 FR-03 "再讲一遍" 使用；未播完、被停用、删除、全清或切会话即失效）。
public struct TreasureCompletedFreshCache: Sendable, Equatable {
    public let playID: UUID
    public let kind: TreasureKind
    public let text: String
    public let emotion: EmotionTag
    public let libraryVersionAtCompletion: Int64

    public init(
        playID: UUID,
        kind: TreasureKind,
        text: String,
        emotion: EmotionTag,
        libraryVersionAtCompletion: Int64
    ) {
        self.playID = playID
        self.kind = kind
        self.text = text
        self.emotion = emotion
        self.libraryVersionAtCompletion = libraryVersionAtCompletion
    }
}

/// 会话内完整已播收藏记录（供 FR-03 "再讲一遍" 与隐式控制目标使用）。
public struct TreasureCompletedStoredRef: Sendable, Equatable {
    public let itemID: UUID
    public let revision: Int
    public let kind: TreasureKind

    public init(itemID: UUID, revision: Int, kind: TreasureKind) {
        self.itemID = itemID
        self.revision = revision
        self.kind = kind
    }
}

/// T022 轻量交付历史与 C2 近期窗助手。
public struct TreasureRecentHistory: Sendable, Equatable {
    public private(set) var lastCompletedFresh: TreasureCompletedFreshCache?
    public private(set) var lastCompletedStored: TreasureCompletedStoredRef?
    public private(set) var lastCompletedWasStored: Bool = false

    public init() {}

    /// 跨会话计算同类型最近 `limit` 条（默认 2 条）已首音交付所涉及的全部来源 ID。
    /// 新作（无 `sourceRefs`）同样占 1 格，多来源全部展开进排除集。
    public static func excludedSourceIDs(
        in deliveries: [TreasureDeliverySnapshot],
        kind: TreasureKind,
        limit: Int = 2
    ) -> Set<UUID> {
        guard limit > 0 else { return [] }
        let sorted = sameKindSortedDeliveries(in: deliveries, kind: kind)
        var excluded: Set<UUID> = []
        for delivery in sorted.prefix(limit) {
            if let primary = delivery.primaryTreasureID {
                excluded.insert(primary)
            }
            for ref in delivery.sourceRefs {
                excluded.insert(ref.treasureID)
            }
        }
        return excluded
    }

    /// 检查同类型最近 1 条已首音交付是否使用了旧素材（`.userRetell` / `.adaptation`），用于 C2 #2 避免连续怀旧。
    public static func wasLastDeliveryStoredSource(
        in deliveries: [TreasureDeliverySnapshot],
        kind: TreasureKind
    ) -> Bool {
        guard let latest = sameKindSortedDeliveries(in: deliveries, kind: kind).first else {
            return false
        }
        return latest.source != .fresh
    }

    /// 检查某次新作播放 ID 是否已被停用、删除或本地抑制，供 "再讲一遍" 前复核。
    public static func isPlayIDDisabledOrMissing(
        _ playID: UUID,
        in snapshot: TreasureSnapshot,
        suppressedPlayIDs: Set<UUID>
    ) -> Bool {
        if suppressedPlayIDs.contains(playID) {
            return true
        }
        guard let delivery = snapshot.deliveries.first(where: { $0.playID == playID }) else {
            return true
        }
        return delivery.isDisabledMarker
    }

    /// 点名/重听例外：可越过冷却与近两次窗口，但 `.disabled`、已删、缺来源证据或本地抑制一律返回 `nil`。
    public static func isItemAvailableForNamedRepeat(
        _ itemID: UUID,
        in snapshot: TreasureSnapshot,
        suppressedTreasureIDs: Set<UUID>
    ) -> TreasureItemSnapshot? {
        guard !suppressedTreasureIDs.contains(itemID) else { return nil }
        guard let item = snapshot.items.first(where: { $0.id == itemID }) else { return nil }
        guard item.recallPolicy != .disabled, item.hasValidSourceEvidence else { return nil }
        return item
    }

    /// 供测试及后续演进复用的确定性 `select` 策略（生产默认仍使用 `disabledBaseline` 恒返 `.fresh`）。
    public static let defaultPhase3Selector: @Sendable (TreasureSelectInput) async -> TreasureSelectionProposal = { input in
        guard !input.allowedCandidates.isEmpty else {
            switch input.request {
            case .ordinary: return .fresh
            case .named, .userShared: return .noMatch
            }
        }
        switch input.request {
        case .ordinary(_, let forceFresh):
            if forceFresh { return .fresh }
            let index = abs(input.selectionSample) % input.allowedCandidates.count
            return .replay(input.allowedCandidates[index].key)
        case .named(let targetID):
            if let matched = input.allowedCandidates.first(where: { $0.key.id == targetID }) {
                return .replay(matched.key)
            }
            return .noMatch
        case .userShared:
            let index = abs(input.selectionSample) % input.allowedCandidates.count
            return .replay(input.allowedCandidates[index].key)
        }
    }

    public mutating func recordCompletedFresh(_ cache: TreasureCompletedFreshCache) {
        lastCompletedFresh = cache
        lastCompletedWasStored = false
    }

    public mutating func recordCompletedStored(itemID: UUID, revision: Int, kind: TreasureKind) {
        lastCompletedStored = TreasureCompletedStoredRef(itemID: itemID, revision: revision, kind: kind)
        lastCompletedWasStored = true
    }

    public mutating func invalidate(treasureID: UUID?, playID: UUID?) {
        if treasureID == nil && playID == nil {
            clearSession()
            return
        }
        if let playID, lastCompletedFresh?.playID == playID {
            lastCompletedFresh = nil
            if !lastCompletedWasStored {
                lastCompletedWasStored = false
            }
        }
        if let treasureID, lastCompletedStored?.itemID == treasureID {
            lastCompletedStored = nil
            if lastCompletedWasStored {
                lastCompletedWasStored = false
            }
        }
    }

    public mutating func clearSession() {
        lastCompletedFresh = nil
        lastCompletedStored = nil
        lastCompletedWasStored = false
    }

    private static func sameKindSortedDeliveries(
        in deliveries: [TreasureDeliverySnapshot],
        kind: TreasureKind
    ) -> [TreasureDeliverySnapshot] {
        deliveries
            .filter { $0.kind == kind }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt {
                    return lhs.startedAt > rhs.startedAt
                }
                return lhs.playID.uuidString < rhs.playID.uuidString
            }
    }
}
