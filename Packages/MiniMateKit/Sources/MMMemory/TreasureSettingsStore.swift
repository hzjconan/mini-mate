import Foundation
import MMCore
import os

/// 个人版固定启用。服务可用性和作品权限由各自的门禁复核。
public struct DailyTreasureSettingsStore: TreasureSettingsStore {
    public init() {}
    public func load() -> TreasureSettingsSnapshot { .init() }
}

/// 测试与预览用内存开关存储。
public final class InMemoryTreasureSettingsStore: TreasureSettingsStore, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<TreasureSettingsSnapshot>

    public init(isEnabled: Bool = true) {
        self.state = OSAllocatedUnfairLock(initialState: TreasureSettingsSnapshot(isEnabled: isEnabled))
    }

    public func load() -> TreasureSettingsSnapshot {
        state.withLock { $0 }
    }

    public func setEnabled(_ enabled: Bool) {
        state.withLock { $0.isEnabled = enabled }
    }

    public func setOnlineCollectionAllowed(_ allowed: Bool) {
        state.withLock { $0.allowsOnlineCollection = allowed }
    }
}
