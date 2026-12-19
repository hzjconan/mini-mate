import Foundation
import MMCore

/// 同步读取形象页及授权代次，异步读写仍由宿主持有的记忆服务执行。
public struct TreasureInvitationDependencies: Sendable {
    public typealias Request = @Sendable ([TreasureInvitation.Turn], [TreasureInvitation.Activity], [TreasureKind],
        @escaping @Sendable () -> Bool) async -> TreasureInvitation?
    public var generation: @Sendable () -> UInt64 = { 0 }
    let visible: @Sendable () -> Bool
    let face: @Sendable () -> Bool
    let frequency: @Sendable () async -> TreasureInvitationFrequency?
    let request: Request
    let record: @Sendable (Date, UInt64) async -> Bool
    var draw: @Sendable () -> Int = { Int.random(in: 0..<24) }
    var delay: @Sendable () -> Int = { Int.random(in: 10...60) }
    #if DEBUG
    public var bypass: @Sendable () -> Bool = { false }
    public var shorten: @Sendable () -> Bool = { false }
    var beginPreview: @Sendable (UUID) -> MemoryRequestPreview.Handle? = { _ in nil }
    public mutating func attachPreview(_ preview: MemoryRequestPreview, redact: @escaping @Sendable (String) -> String = { _ in "[已隐藏]" }) {
        beginPreview = { preview.begin(session: $0, kind: "invitation", redact: redact) }
    }
    #endif

    public init(visible: @escaping @Sendable () -> Bool, face: @escaping @Sendable () -> Bool,
                frequency: @escaping @Sendable () async -> TreasureInvitationFrequency?,
                request: @escaping Request, record: @escaping @Sendable (Date, UInt64) async -> Bool) {
        self.visible = visible
        self.face = face
        self.frequency = frequency
        self.request = request
        self.record = record
    }
}
