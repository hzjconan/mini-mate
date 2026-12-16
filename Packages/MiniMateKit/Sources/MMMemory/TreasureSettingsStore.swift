import Foundation
import MMCore
import os

/// 百宝箱总开关和在线收藏偏好分别保存，仅存布尔值。
public final class UserDefaultsTreasureSettingsStore: TreasureSettingsStore, @unchecked Sendable {
    private enum Keys {
        static let isEnabled = "minimate.treasure.isEnabled"
        static let allowsOnlineCollection = "minimate.treasure.allowsOnlineCollection"
    }

    private let defaults: UserDefaults?
    private let lock = OSAllocatedUnfairLock(initialState: ())

    public init(suiteName: String = "minimate.treasure") {
        self.defaults = UserDefaults(suiteName: suiteName)
    }

    public func load() -> TreasureSettingsSnapshot {
        lock.withLock {
            guard let defaults else { return TreasureSettingsSnapshot(allowsOnlineCollection: false) }
            let choice = defaults.object(forKey: Keys.allowsOnlineCollection)
            return TreasureSettingsSnapshot(
                isEnabled: defaults.bool(forKey: Keys.isEnabled),
                allowsOnlineCollection: choice == nil || (choice as? Bool) == true
            )
        }
    }

    public func setEnabled(_ enabled: Bool) {
        lock.withLock {
            defaults?.set(enabled, forKey: Keys.isEnabled)
        }
    }

    public func setOnlineCollectionAllowed(_ allowed: Bool) {
        lock.withLock { defaults?.set(allowed, forKey: Keys.allowsOnlineCollection) }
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

    public func setOnlineCollectionAllowed(_ allowed: Bool) {
        state.withLock { $0.allowsOnlineCollection = allowed }
    }
}
