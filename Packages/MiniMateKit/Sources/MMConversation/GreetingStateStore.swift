import Foundation
import os

public struct GreetingStateSnapshot: Sendable, Equatable {
    public var hasConsumedFirstGreeting: Bool
    public var lastQuestionID: String?

    public init(hasConsumedFirstGreeting: Bool = false, lastQuestionID: String? = nil) {
        self.hasConsumedFirstGreeting = hasConsumedFirstGreeting
        self.lastQuestionID = lastQuestionID
    }
}

public protocol GreetingStateStore: Sendable {
    func load() -> GreetingStateSnapshot
    func saveFirstGreetingConsumed()
    func saveLastQuestionID(_ id: String)
    func reset()
}

/// 009：基于独立 UserDefaults suite 的本机首次问候状态；只保存布尔与问题 ID。
public final class UserDefaultsGreetingStateStore: GreetingStateStore, @unchecked Sendable {
    private enum Keys {
        static let consumed = "minimate.greeting.hasConsumedFirstGreeting"
        static let lastQuestionID = "minimate.greeting.lastQuestionID"
    }

    private let defaults: UserDefaults?
    private let lock = OSAllocatedUnfairLock(initialState: ())

    public init(suiteName: String = "minimate.greeting") {
        self.defaults = UserDefaults(suiteName: suiteName)
    }

    public func load() -> GreetingStateSnapshot {
        lock.withLock {
            guard let defaults else { return GreetingStateSnapshot() }
            return GreetingStateSnapshot(
                hasConsumedFirstGreeting: defaults.bool(forKey: Keys.consumed),
                lastQuestionID: defaults.string(forKey: Keys.lastQuestionID)
            )
        }
    }

    public func saveFirstGreetingConsumed() {
        lock.withLock {
            defaults?.set(true, forKey: Keys.consumed)
        }
    }

    public func saveLastQuestionID(_ id: String) {
        lock.withLock {
            defaults?.set(id, forKey: Keys.lastQuestionID)
        }
    }

    public func reset() {
        lock.withLock {
            defaults?.removeObject(forKey: Keys.consumed)
            defaults?.removeObject(forKey: Keys.lastQuestionID)
        }
    }
}

/// 测试与预览用内存实现。
public final class InMemoryGreetingStateStore: GreetingStateStore, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: GreetingStateSnapshot())

    public init() {}

    public func load() -> GreetingStateSnapshot {
        state.withLock { $0 }
    }

    public func saveFirstGreetingConsumed() {
        state.withLock { $0.hasConsumedFirstGreeting = true }
    }

    public func saveLastQuestionID(_ id: String) {
        state.withLock { $0.lastQuestionID = id }
    }

    public func reset() {
        state.withLock { $0 = GreetingStateSnapshot() }
    }
}
