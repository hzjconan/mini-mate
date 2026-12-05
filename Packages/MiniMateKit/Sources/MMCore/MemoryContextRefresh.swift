import Foundation

public enum MemoryRefreshReason: Sendable, Equatable { case rolling, reconnect }
public struct MemoryContextRefresh: Sendable, Equatable {
    public let sessionID: UUID
    public let completedTurns: Int
    public let reason: MemoryRefreshReason
    public init(sessionID: UUID, completedTurns: Int, reason: MemoryRefreshReason) {
        self.sessionID = sessionID
        self.completedTurns = completedTurns
        self.reason = reason
    }
}
