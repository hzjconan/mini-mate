import Foundation

/// 状态机内部专用表情种类（不暴露给云端 `<emo>` 协议与 TTS 情绪映射）。
public enum InternalExpressionKind: String, CaseIterable, Codable, Sendable {
    case pout
}

/// 状态机内部专用表情预设（003 US4 被打断嘟嘴等）。
public struct InternalExpressionPreset: Codable, Sendable, Equatable {
    public let kind: InternalExpressionKind
    public var weights: [String: Float]
    public var blendIn: Duration
    public var blendOut: Duration

    public init(
        kind: InternalExpressionKind,
        weights: [String: Float],
        blendIn: Duration,
        blendOut: Duration
    ) {
        self.kind = kind
        self.weights = weights
        self.blendIn = blendIn
        self.blendOut = blendOut
    }

    public static let defaultPout = InternalExpressionPreset(
        kind: .pout,
        weights: [
            "mouthPucker": 0.85,
            "cheekPuff": 0.35,
            "browDownLeft": 0.30,
            "browDownRight": 0.30,
            "browInnerUp": 0.35,
            "eyeSquintLeft": 0.20,
            "eyeSquintRight": 0.20,
        ],
        blendIn: .milliseconds(180),
        blendOut: .milliseconds(300)
    )

    public static let defaults: [InternalExpressionKind: InternalExpressionPreset] = [
        .pout: .defaultPout,
    ]
}
