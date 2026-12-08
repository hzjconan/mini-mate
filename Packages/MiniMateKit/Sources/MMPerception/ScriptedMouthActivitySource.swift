public struct ScriptedMouthActivitySource: MouthActivitySource {
    private let frames: [MouthActivityFrame]

    public init(frames: [MouthActivityFrame]) {
        self.frames = frames
    }

    public func mouthActivity() -> AsyncStream<MouthActivityFrame> {
        AsyncStream { continuation in
            for frame in frames {
                continuation.yield(frame)
            }
            continuation.finish()
        }
    }
}
