import Foundation
import Testing
@testable import MMAudio

private func preRollChunk(duration: TimeInterval, sampleRate: Int = 16_000, hostTime: UInt64) -> AudioChunk {
    AudioChunk(
        samples: [Int16](repeating: 100, count: Int((Double(sampleRate) * duration).rounded())),
        sampleRate: sampleRate,
        hostTime: hostTime
    )
}

@Suite("PreRollBuffer 确定性测试")
struct PreRollBufferTests {

    @Test("持续追加 20 ms 音频块超过 400 ms 后仅保留最近 400 ms FIFO")
    func retainsMostRecent400Milliseconds() {
        var buffer = PreRollBuffer(maxDuration: 0.4)
        for index in 0..<30 {
            buffer.append(preRollChunk(duration: 0.02, hostTime: UInt64(index)))
        }

        #expect(abs(buffer.currentDuration - 0.4) < 1e-9)
        #expect(buffer.chunkCount == 20)

        let drained = buffer.drain()
        #expect(drained.count == 20)
        #expect(drained.map(\.hostTime) == Array(10..<30).map(UInt64.init))
        #expect(abs(drained.reduce(0.0) { $0 + $1.duration } - 0.4) < 1e-9)
        #expect(buffer.isEmpty)
        #expect(buffer.currentDuration == 0)
        #expect(buffer.chunkCount == 0)
    }

    @Test("100 ms 块序列 drain 返回精确 FIFO 与 hostTime")
    func hundredMillisecondFIFO() {
        var buffer = PreRollBuffer(maxDuration: 0.4)
        for index in 0..<6 {
            buffer.append(preRollChunk(duration: 0.1, hostTime: UInt64(100 + index)))
        }
        #expect(buffer.chunkCount == 4)
        let drained = buffer.drain()
        #expect(drained.map(\.hostTime) == [102, 103, 104, 105])
        #expect(abs(buffer.currentDuration) < 1e-12)
    }

    @Test("空块、非法采样率、单块超长与 maxDuration <= 0 边界安全")
    func invalidAndOversizedInputs() {
        var buffer = PreRollBuffer(maxDuration: 0.4)
        buffer.append(AudioChunk(samples: [], sampleRate: 16_000, hostTime: 1))
        buffer.append(AudioChunk(samples: [1, 2, 3], sampleRate: 0, hostTime: 2))
        buffer.append(AudioChunk(samples: [1, 2, 3], sampleRate: -16_000, hostTime: 3))
        #expect(buffer.isEmpty)
        #expect(buffer.currentDuration == 0)

        // 单块 600 ms 自身超过 400 ms：保留这最新 1 块，避免打开时丢失触发块
        buffer.append(preRollChunk(duration: 0.6, hostTime: 9))
        #expect(buffer.chunkCount == 1)
        #expect(abs(buffer.currentDuration - 0.6) < 1e-9)
        #expect(buffer.drain().map(\.hostTime) == [9])
        #expect(buffer.isEmpty)

        var zeroBuffer = PreRollBuffer(maxDuration: 0)
        zeroBuffer.append(preRollChunk(duration: 0.02, hostTime: 1))
        #expect(zeroBuffer.maxDuration == 0)
        #expect(zeroBuffer.isEmpty)

        var negativeBuffer = PreRollBuffer(maxDuration: -1)
        negativeBuffer.append(preRollChunk(duration: 0.02, hostTime: 1))
        #expect(negativeBuffer.maxDuration == 0)
        #expect(negativeBuffer.isEmpty)

        buffer.append(preRollChunk(duration: 0.1, hostTime: 4))
        buffer.clear()
        #expect(buffer.isEmpty)
        #expect(buffer.currentDuration == 0)
    }
}
