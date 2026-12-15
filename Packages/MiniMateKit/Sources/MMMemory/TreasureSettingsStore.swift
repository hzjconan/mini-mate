import Foundation
import MMCore
import os

/// 基于独立 UserDefaults suite 的百宝箱总开关持久化；仅存布尔值，绝不存内容正文。
public final class UserDefaultsTreasureSettingsStore: TreasureSettingsStore, @unchecked Sendable {
    private enum Keys {
        static let isEnabled = "minimate.treasure.isEnabled"
    }

    private let defaults: UserDefaults?
    private let lock = OSAllocatedUnfairLock(initialState: ())

    public init(suiteName: String = "minimate.treasure") {
        self.defaults = UserDefaults(suiteName: suiteName)
    }

    public func load() -> TreasureSettingsSnapshot {
        lock.withLock {
            guard let defaults else { return TreasureSettingsSnapshot(isEnabled: false) }
            return TreasureSettingsSnapshot(isEnabled: defaults.bool(forKey: Keys.isEnabled))
        }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.withLock {
            defaults?.set(enabled, forKey: Keys.isEnabled)
        }
    }
}

/// 测试与预览用内存开关存储。
public final class InMemoryTreasureSettingsStore: TreasureSettingsStore, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<TreasureSettingsSnapshot>

    public init(isEnabled: Bool = false) {
        self.state = OSAllocatedUnfairLock(initialState: TreasureSettingsSnapshot(isEnabled: isEnabled))
    }

    public func load() -> TreasureSettingsSnapshot {
        state.withLock { $0 }
    }

    public func setEnabled(_ enabled: Bool) {
        state.withLock { $0.isEnabled = enabled }
    }
}
