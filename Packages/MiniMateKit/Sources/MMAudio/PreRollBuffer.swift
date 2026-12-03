import Foundation

/// 按时长保留最近音频块的 FIFO 环形预缓冲（默认 400 ms，G-1）。
public struct PreRollBuffer: Sendable {
    public let maxDuration: TimeInterval
    public private(set) var currentDuration: TimeInterval = 0

    private var chunks: [AudioChunk] = []

    public var isEmpty: Bool { chunks.isEmpty }
    public var chunkCount: Int { chunks.count }

    public init(maxDuration: TimeInterval = 0.4) {
        if maxDuration.isFinite && maxDuration > 0 {
            self.maxDuration = maxDuration
        } else {
            self.maxDuration = 0
        }
    }

    /// 追加一块音频并按 `maxDuration` 丢弃过老队首块；空块与非法采样率块不计入。
    public mutating func append(_ chunk: AudioChunk) {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else { return }
        guard maxDuration > 0 else { return }

        chunks.append(chunk)
        currentDuration += chunk.duration
        while chunks.count > 1 && currentDuration > maxDuration + 1e-9 {
            let removed = chunks.removeFirst()
            currentDuration -= removed.duration
        }
        if currentDuration < 0 && currentDuration > -1e-9 {
            currentDuration = 0
        }
    }

    /// 按 FIFO 顺序返回当前全部块的只读快照，不清空缓冲。
    public func snapshot() -> [AudioChunk] {
        chunks
    }

    /// 按 FIFO 顺序返回当前全部块并清空缓冲。
    public mutating func drain() -> [AudioChunk] {
        let result = chunks
        chunks.removeAll(keepingCapacity: false)
        currentDuration = 0
        return result
    }

    public mutating func clear() {
        chunks.removeAll(keepingCapacity: false)
        currentDuration = 0
    }
}
