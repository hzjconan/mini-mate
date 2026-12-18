import Foundation
import MMCore

/// 保留原有轮号。只裁剪本次发送的副本，不能把尾段作为下一批脱离上下文的发言。
struct MemoryTranscript {
    let turns: [RecordedTurn]
    let clippedID: UUID?

    init(_ source: [RecordedTurn], limit: Int) {
        var remaining = limit
        var prefix: [RecordedTurn] = []
        var clipped: UUID?
        for turn in source {
            guard remaining > 0 else { break }
            let length = turn.userText.count
            if length <= remaining {
                prefix.append(turn)
                remaining -= length
                continue
            }
            // 助手可能复述未发送的尾段，截断轮只发送用户前缀。
            clipped = turn.id
            prefix.append(RecordedTurn(id: turn.id, startedAt: turn.startedAt, endedAt: turn.endedAt,
                userText: String(turn.userText.prefix(remaining)), userEmotion: turn.userEmotion,
                assistantText: "", assistantEmotions: [], wasInterrupted: turn.wasInterrupted,
                answerLatencyMs: turn.answerLatencyMs))
            break
        }
        turns = prefix
        clippedID = clipped
    }
}
