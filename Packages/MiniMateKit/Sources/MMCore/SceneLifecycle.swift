/// Tokens prevent suspended scene cleanup from scheduling background work after a later transition.
public struct SceneLifecycle: Sendable {
    public private(set) var isActive = true
    private var generation: UInt64 = 0
    public init() {}
    @discardableResult public mutating func enterBackground() -> UInt64 {
        generation &+= 1
        isActive = false
        return generation
    }
    public mutating func enterForeground() {
        generation &+= 1
        isActive = true
    }
    public func allowsBackgroundWork(generation token: UInt64) -> Bool {
        !isActive && generation == token
    }
}
