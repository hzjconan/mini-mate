import Foundation
import MMAudio
import MMCore

/// 句内 `<act>` 字符偏移 → 音频播放偏移（秒）的纯逻辑解析器（T053 / FR-017）。
public enum ActionTimingResolver {
    /// 优先按 `AudioTimeMark` 字级时间戳解析；无可用时间戳时按 `charOffset / text.count * totalDuration` 回退。
    public static func resolveOffsetSeconds(
        forCharOffset charOffset: Int,
        sentenceText: String,
        marks: [AudioTimeMark],
        totalDuration: TimeInterval?
    ) -> TimeInterval {
        guard !sentenceText.isEmpty else { return 0 }
        let textCount = sentenceText.count
        let k = max(0, min(charOffset, textCount))
        let safeTotal: TimeInterval? = totalDuration.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }

        // 筛选有效时间戳，按 charOffset 升序稳定排序，同 charOffset 保留先到者，并钳制 offsetSeconds 非递减
        let indexedValid: [(index: Int, charOffset: Int, mark: AudioTimeMark)] = marks.enumerated().compactMap { idx, mark in
            guard let offset = mark.charOffset,
                  mark.offsetSeconds.isFinite,
                  mark.offsetSeconds >= 0
            else { return nil }
            return (idx, offset, mark)
        }.sorted { lhs, rhs in
            if lhs.charOffset != rhs.charOffset {
                return lhs.charOffset < rhs.charOffset
            }
            return lhs.index < rhs.index
        }

        var validMarks: [(charOffset: Int, wordLen: Int, offsetSeconds: TimeInterval)] = []
        validMarks.reserveCapacity(indexedValid.count)
        var lastCharOffset: Int?
        var runningTime: TimeInterval = 0
        for item in indexedValid {
            if let last = lastCharOffset, last == item.charOffset {
                continue
            }
            lastCharOffset = item.charOffset
            let monotonicTime = max(runningTime, item.mark.offsetSeconds)
            runningTime = monotonicTime
            validMarks.append((
                charOffset: item.charOffset,
                wordLen: max(1, item.mark.text.count),
                offsetSeconds: monotonicTime
            ))
        }

        let rawResult: TimeInterval
        if !validMarks.isEmpty {
            if k >= textCount {
                rawResult = safeTotal ?? validMarks[validMarks.count - 1].offsetSeconds
            } else if k < validMarks[0].charOffset {
                rawResult = validMarks[0].offsetSeconds
            } else {
                var resolved: TimeInterval = validMarks[validMarks.count - 1].offsetSeconds
                for i in 0..<validMarks.count {
                    let current = validMarks[i]
                    let start = current.charOffset
                    let wordLen = current.wordLen
                    let end = start + wordLen
                    let t0 = current.offsetSeconds

                    if k == start {
                        resolved = t0
                        break
                    }

                    if i < validMarks.count - 1 {
                        let next = validMarks[i + 1]
                        let nextStart = next.charOffset
                        let nextT = max(t0, next.offsetSeconds)
                        let wordEnd = min(end, nextStart)

                        if k > start && k < wordEnd {
                            let denom = max(1, wordEnd - start)
                            resolved = t0 + (Double(k - start) / Double(denom)) * (nextT - t0)
                            break
                        }
                        if k >= wordEnd && k < nextStart {
                            resolved = nextT
                            break
                        }
                    } else {
                        let span = max(wordLen, textCount - start)
                        let endTime = max(t0, safeTotal ?? t0)
                        resolved = t0 + (Double(k - start) / Double(span)) * (endTime - t0)
                        break
                    }
                }
                rawResult = resolved
            }
        } else if let safeTotal {
            rawResult = (Double(k) / Double(textCount)) * safeTotal
        } else {
            rawResult = 0
        }

        let clampedLow = max(0, rawResult.isFinite ? rawResult : 0)
        if let safeTotal {
            return min(safeTotal, clampedLow)
        }
        return clampedLow
    }
}

/// 单句动作动态排程器：支持预取精确排程与首句流式晚到 `marks` / 精确总时长重算。
public struct SentenceActionSchedule: Sendable, Equatable {
    public let sentenceText: String
    public let actions: [SentenceAction]
    public let playbackStartedAt: TimeInterval

    private var estimatedDuration: TimeInterval
    private var enqueuedDuration: TimeInterval
    private var marks: [AudioTimeMark]
    private var isComplete: Bool
    private var dispatched: [Bool]

    public init(
        sentenceText: String,
        actions: [SentenceAction],
        playbackStartedAt: TimeInterval,
        estimatedDuration: TimeInterval,
        marks: [AudioTimeMark] = [],
        enqueuedDuration: TimeInterval = 0,
        isComplete: Bool = false
    ) {
        self.sentenceText = sentenceText
        self.actions = actions
        self.playbackStartedAt = playbackStartedAt.isFinite ? playbackStartedAt : 0
        self.estimatedDuration = (estimatedDuration.isFinite && estimatedDuration > 0) ? estimatedDuration : 0
        self.enqueuedDuration = (enqueuedDuration.isFinite && enqueuedDuration > 0) ? enqueuedDuration : 0
        self.marks = marks
        self.isComplete = isComplete
        self.dispatched = Array(repeating: false, count: actions.count)
    }

    public var hasPendingActions: Bool {
        dispatched.contains(false)
    }

    public var effectiveDuration: TimeInterval {
        if isComplete && enqueuedDuration > 0 {
            return enqueuedDuration
        }
        return max(estimatedDuration, enqueuedDuration)
    }

    /// 增量注入新到达的 `marks` 与累计已入队时长；流结束时置 `isComplete = true` 锁定精确句长。
    public mutating func update(
        marks: [AudioTimeMark],
        enqueuedDuration: TimeInterval,
        isComplete: Bool
    ) {
        if !marks.isEmpty {
            self.marks.append(contentsOf: marks)
        }
        if enqueuedDuration.isFinite && enqueuedDuration > 0 {
            self.enqueuedDuration = max(self.enqueuedDuration, enqueuedDuration)
        }
        if isComplete {
            self.isComplete = true
        }
    }

    /// 弹出在 `now` 时刻已到点（`targetOffset <= elapsed + tolerance`）的全部未发动作（按原序）。
    public mutating func popDueActions(
        at now: TimeInterval,
        tolerance: TimeInterval = 1e-6
    ) -> [ActionTag] {
        guard hasPendingActions else { return [] }
        let safeNow = now.isFinite ? now : playbackStartedAt
        let safeTolerance = tolerance.isFinite ? max(0, tolerance) : 0
        let elapsed = max(0, safeNow - playbackStartedAt)
        let duration: TimeInterval? = effectiveDuration > 0 ? effectiveDuration : nil

        var due: [ActionTag] = []
        for index in actions.indices where !dispatched[index] {
            let targetOffset = ActionTimingResolver.resolveOffsetSeconds(
                forCharOffset: actions[index].charOffset,
                sentenceText: sentenceText,
                marks: marks,
                totalDuration: duration
            )
            if targetOffset <= elapsed + safeTolerance {
                dispatched[index] = true
                due.append(actions[index].action)
            }
        }
        return due
    }

    /// 返回距离下一个未发动作的等待秒数；全部已发时返回 `nil`。
    public func nextWakeDelay(at now: TimeInterval) -> TimeInterval? {
        guard hasPendingActions else { return nil }
        let safeNow = now.isFinite ? now : playbackStartedAt
        let elapsed = max(0, safeNow - playbackStartedAt)
        let duration: TimeInterval? = effectiveDuration > 0 ? effectiveDuration : nil

        var minTarget: TimeInterval?
        for index in actions.indices where !dispatched[index] {
            let targetOffset = ActionTimingResolver.resolveOffsetSeconds(
                forCharOffset: actions[index].charOffset,
                sentenceText: sentenceText,
                marks: marks,
                totalDuration: duration
            )
            if let existing = minTarget {
                minTarget = min(existing, targetOffset)
            } else {
                minTarget = targetOffset
            }
        }
        guard let minTarget else { return nil }
        return max(0, minTarget - elapsed)
    }

    /// 句子自然播完时兜底排空所有剩余未发动作（按原序）。
    public mutating func drainRemainingActions() -> [ActionTag] {
        guard hasPendingActions else { return [] }
        var remaining: [ActionTag] = []
        for index in actions.indices where !dispatched[index] {
            dispatched[index] = true
            remaining.append(actions[index].action)
        }
        return remaining
    }
}
