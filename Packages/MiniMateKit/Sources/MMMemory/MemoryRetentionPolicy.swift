import Foundation

public struct RetentionSummarySnapshot: Sendable, Equatable {
    public let id: UUID
    public let kind: String
    public let createdAt: Date

    public init(id: UUID, kind: String, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
    }
}

public struct RetentionSessionSnapshot: Sendable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public let endedAt: Date?
    public let mode: String
    public let isSummarized: Bool
    public let turnCount: Int
    public let summaries: [RetentionSummarySnapshot]

    public init(
        id: UUID,
        startedAt: Date,
        endedAt: Date?,
        mode: String,
        isSummarized: Bool,
        turnCount: Int,
        summaries: [RetentionSummarySnapshot]
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.mode = mode
        self.isSummarized = isSummarized
        self.turnCount = turnCount
        self.summaries = summaries
    }
}

public struct RetentionPlan: Sendable, Equatable {
    public let deletedSessionIDs: [UUID]
    public let deletedSummaryIDs: [UUID]

    public var isEmpty: Bool {
        deletedSessionIDs.isEmpty && deletedSummaryIDs.isEmpty
    }

    public init(deletedSessionIDs: [UUID], deletedSummaryIDs: [UUID]) {
        self.deletedSessionIDs = deletedSessionIDs
        self.deletedSummaryIDs = deletedSummaryIDs
    }
}

/// 纯函数：只依据值快照计算记忆保留结果，不访问 SwiftData。
public struct MemoryRetentionPolicy: Sendable {
    public static let finalSummaryLimit = 2
    public static let recentSessionLimit = 3

    public init() {}

    public func plan(sessions: [RetentionSessionSnapshot]) -> RetentionPlan {
        // RT-3: 全局保留最新 finalSummaryLimit 条 final 摘要（createdAt 降序，id.uuidString 升序决胜）
        let allFinals: [(sessionID: UUID, summary: RetentionSummarySnapshot)] = sessions.flatMap { session in
            session.summaries.compactMap { summary in
                summary.kind == "final" ? (session.id, summary) : nil
            }
        }.sorted { lhs, rhs in
            if lhs.summary.createdAt != rhs.summary.createdAt {
                return lhs.summary.createdAt > rhs.summary.createdAt
            }
            return lhs.summary.id.uuidString < rhs.summary.id.uuidString
        }
        let retainedFinals = allFinals.prefix(Self.finalSummaryLimit)
        let retainedFinalSummaryIDs = Set(retainedFinals.map(\.summary.id))
        let sessionsHoldingRetainedFinal = Set(retainedFinals.map(\.sessionID))

        // RT-4: 最近 recentSessionLimit 个已结束的本地会话（与 MoodTrend 排序一致；空会话也占名额）
        let recentLocalSessionIDs = Set(
            sessions
                .filter { $0.mode != "imported" && $0.endedAt != nil }
                .sorted { lhs, rhs in
                    if lhs.endedAt != rhs.endedAt { return lhs.endedAt! > rhs.endedAt! }
                    if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
                .prefix(Self.recentSessionLimit)
                .map(\.id)
        )

        // RT-1 & RT-5: active ∪ pending ∪ 近期本地会话 ∪ 持有保留中 final 的会话
        var retainedSessionIDs = Set<UUID>()
        var deletedSessionIDs: [UUID] = []
        for session in sessions {
            let isActive = session.endedAt == nil
            let isPending = session.endedAt != nil && !session.isSummarized && session.turnCount > 0
            let isRetained = isActive
                || isPending
                || recentLocalSessionIDs.contains(session.id)
                || sessionsHoldingRetainedFinal.contains(session.id)
            if isRetained {
                retainedSessionIDs.insert(session.id)
            } else {
                deletedSessionIDs.append(session.id)
            }
        }

        // RT-2 & RT-3 & RT-6: 仅对保留会话计算需单独删除的摘要（被删会话的摘要随级联删除）
        var deletedSummaryIDs: [UUID] = []
        for session in sessions where retainedSessionIDs.contains(session.id) {
            for summary in session.summaries {
                if summary.kind == "rolling" && session.isSummarized {
                    deletedSummaryIDs.append(summary.id)
                } else if summary.kind == "final" && !retainedFinalSummaryIDs.contains(summary.id) {
                    deletedSummaryIDs.append(summary.id)
                }
            }
        }

        return RetentionPlan(
            deletedSessionIDs: deletedSessionIDs.sorted { $0.uuidString < $1.uuidString },
            deletedSummaryIDs: deletedSummaryIDs.sorted { $0.uuidString < $1.uuidString }
        )
    }
}
