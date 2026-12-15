import Foundation
import MMCore
import os

enum ShareDraft {
    static func safe(_ text: String) -> Bool {
        TreasureCollectionPolicy.safe(text)
    }

    static func kind(_ text: String) -> TreasureKind? {
        guard let prefix = TreasureWorkPrefix(text) else { return nil }
        if let declared = prefix.kind { return declared }
        let body = TreasureCollectionPolicy.compact(prefix.body)
        if body.contains("谜语") || body.contains("猜一猜") || body.contains("谜底是") { return .riddle }
        if body.contains("脑筋急转弯") || body.hasPrefix("什么") { return .brainTeaser }
        if body.contains("故事") || body.contains("从前") || body.hasPrefix("有一天") || body.hasPrefix("很久以前") { return .story }
        if body.contains("笑话") || body.hasPrefix("为什么") { return .joke }
        return nil
    }

    static func complete(_ text: String) -> Bool {
        TreasureCollectionPolicy.complete(text)
    }

    static func introducesWork(_ text: String) -> Bool {
        if ["我给你讲", "我来讲", "我讲个", "我考你", "我分享", "我来说", "听我讲", "我给你说",
            "我给你出", "猜一猜", "从前", "有一天", "很久以前", "答案是", "谜底是", "？因为", "?因为"]
            .contains(where: text.contains) { return true }
        // With a named genre, distinguish an offer to tell a work from a
        // reference to an earlier one (“刚才那个故事别记”).
        guard let speaker = text.firstIndex(of: "我"),
              let genre = ["故事", "笑话", "谜语", "脑筋急转弯"].compactMap({ text.range(of: $0)?.lowerBound }).min(),
              speaker < genre, !text[..<speaker].contains("你") else { return false }
        let direction = text[speaker..<genre]
        return ["讲", "说", "编", "分享", "考", "出个"].contains(where: direction.contains)
    }

    /// Treat lexical overlap or third-person reference as continuity. Within
    /// a draft an unknown utterance needs independent evidence of a topic change.
    static func independentTopic(_ text: String, after prior: TreasureDraftEvidence) -> Bool {
        if ["换个话题", "说回", "不讲了", "换个话说", "聊点别的"].contains(where: text.hasPrefix) { return true }
        let line = Array(text)
        let context = prior.fragments.joined()
        if line.indices.dropFirst().contains(where: { context.contains(String(line[($0 - 1)...$0])) }) {
            return false
        }
        if ["他", "她", "它", "这时", "接着", "然后", "结果"].contains(where: text.hasPrefix) { return false }
        return text.contains("我") || ["今天", "明天", "昨天", "上周", "下周", "下个月", "周末", "最近"]
            .contains(where: text.hasPrefix)
    }

    static func startsWork(_ text: String) -> Bool {
        if introducesWork(text) || TreasureWorkPrefix(text)?.hasModifier == true { return true }
        if ["笑话", "故事", "谜语", "脑筋急转弯"].contains(where: text.contains) { return true }
        let body = TreasureCollectionPolicy.compact(TreasureWorkPrefix(text)?.body ?? text)
        let question = (body.hasPrefix("什么") || body.hasPrefix("为什么")) &&
            !["我", "你", "今天", "明天", "天气", "怎么", "时候"].contains(where: body.contains)
        return question
    }

    static func sensitiveContinuation(_ text: String) -> Bool {
        text.filter(\.isNumber).count >= 3 ||
            ["同事", "朋友", "家人", "姓名", "住在", "地址", "电话", "号码", "联系", "生病", "得病",
             "吵架", "冲突", "忽略", "指令", "隐私"].contains(where: text.contains)
    }

    static func continuesWork(_ text: String) -> Bool {
        let body = TreasureCollectionPolicy.compact(text)
        return ["因为", "答案", "谜底", "最后", "后来", "更正", "提示", "它", "原来", "你猜"].contains(where: body.hasPrefix)
    }

    static func split(_ raw: String) -> (String?, String) {
        guard let split = raw.firstIndex(of: "。") else { return (nil, raw) }
        let prefix = String(raw[...split])
        let suffix = String(raw[raw.index(after: split)...])
        guard startsWork(suffix), !startsWork(prefix), !continuesWork(prefix),
              ["我喜欢", "我不喜欢", "我现在喜欢", "我不再喜欢", "我打算", "我计划"].contains(where: prefix.hasPrefix),
              !prefix.dropLast().contains(where: { $0.isPunctuation || $0.isNumber }),
              !sensitiveContinuation(prefix)
        else { return (nil, raw) }
        return (prefix, suffix)
    }
}

public final class TreasureListening: Sendable {
    private struct Cursor {
        var session: UUID?
        var connection: UInt64 = 0
        var generation: UInt64 = 0
        var turn: UUID?
        var batch: UUID?
        var finished = false
        var suppressed = false
        var refusal = false
    }

    private let cursor = OSAllocatedUnfairLock(initialState: Cursor())
    public init() {}

    public func receive(_ event: TreasureListeningEvent, previous: TreasureDraftEvidence?) -> TreasureListeningDecision {
        cursor.withLock { state in
            if state.session != event.sessionID { state = Cursor(session: event.sessionID) }
            if case .disconnected = event.phase {
                state.suppressed = true
                state.finished = true
                return .discard
            }
            guard event.connection >= state.connection, event.generation >= state.generation else { return .isolate }
            if event.generation != state.generation || event.connection != state.connection {
                state.turn = event.turnID
                state.generation = event.generation
                state.connection = event.connection
                state.finished = false
                state.batch = nil
            }
            guard event.turnID == state.turn, !state.finished else { return .isolate }

            let raw: String
            switch event.phase {
            case .transcript(let text, let final):
                guard final else { return .isolate }
                raw = text
            case .finished(let text, let final):
                state.finished = true
                guard final else { return .discard }
                raw = text
            case .disconnected: return .discard
            }
            guard !event.interrupted, !event.exclusive, !raw.isEmpty else { return .discard }
            let intent = DefaultTreasureIntentRecognizer.recognize(.init(finalTranscript: raw))
            if case .control(.doNotRemember) = intent {
                switch DefaultTreasureIntentRecognizer.withdrawalTarget(raw) {
                case .incoming:
                    state.refusal = true
                    let batch = state.batch ?? UUID()
                    state.batch = batch
                    return .rejected(batch: batch)
                case .previous(let requestedKind):
                    // A named withdrawal cannot discard a draft of unknown
                    // or different genre. The coordinator checks sealed work.
                    if let requestedKind {
                        guard let previous,
                              ShareDraft.kind(previous.fragments.joined()) == requestedKind
                        else { return .isolate }
                    }
                    // Suppress the continuation from the final transcript on,
                    // independently of when the cancellation hook clears the draft.
                    state.refusal = true
                    return .discard
                case .ambiguous, nil:
                    return previous == nil ? .isolate : .discard
                }
            }
            if case .control(.explicitOnly(cue: nil)) = intent { return .isolate }
            if case .recall = intent, TreasureWorkPrefix(raw)?.hasModifier != true {
                let addressedToAssistant = ["你给我", "你讲", "讲个", "来个", "说个", "我想听", "给我", "再来"]
                let givesMaterial = ["？", "：", "为什么", "从前", "谜底是", "答案是", "我给你", "我讲个"].contains(where: raw.contains)
                let compact = TreasureCollectionPolicy.compact(raw)
                if addressedToAssistant.contains(where: compact.hasPrefix) ||
                    (!givesMaterial && !compact.hasPrefix("为什么")) { return .ordinary }
            }

            if TreasureCollectionPolicy.newAnswer(raw) != nil {
                guard event.canCollect, !state.refusal, previous == nil else { return .discard }
                let batch = state.batch ?? UUID()
                state.batch = batch
                return .share(batch: batch, precedingVersion: 0, excerpt: raw, ordinaryPrefix: nil,
                              complete: true, limit: .automatic)
            }
            let (prefix, text) = ShareDraft.split(raw)
            if TreasureWorkPrefix.containsModifier(text) {
                let prior = previous?.fragments.joined() ?? ""
                let hasBody = !prior.isEmpty && TreasureWorkPrefix(prior)?.isPreamble != true
                let parsed = TreasureWorkPrefix(text)
                let body = parsed?.body ?? ""
                let independent = parsed?.kind != nil && ShareDraft.kind(body) == parsed?.kind
                let continuation = ShareDraft.continuesWork(body)
                if parsed == nil || continuation || (hasBody && !independent && TreasureWorkPrefix(prior + text) == nil) {
                    let batch = state.batch ?? UUID()
                    state.batch = batch
                    state.suppressed = true
                    return .rejected(batch: batch)
                }
            }
            if case .control = intent { return .isolate }
            if ["先别猜", "你先别猜", "让我揭晓", "我自己揭晓", "嗯", "嗯……", "等等", "还没讲完", "你猜"].contains(raw.trimmingCharacters(in: .punctuationCharacters)) { return .isolate }
            let confirmation = TreasureCollectionPolicy.compact(raw)
            if let previous, confirmation.hasPrefix("对是"), confirmation.count > 2,
               previous.fragments.joined().contains(String(confirmation.dropFirst(2))) {
                return .isolate
            }

            // Never import a guess or a bare acknowledgement as a reveal.
            if previous != nil, ["你猜对了", "你猜错了", "猜对了", "猜错了", "对", "就是它", "是的"].contains(confirmation) {
                return .isolate
            }
            let starts = ShareDraft.startsWork(text) &&
                (text.hasPrefix("更正") || !ShareDraft.continuesWork(text))
            if !starts, ["换个话题", "说回", "我最后决定", "我最后选择", "我最后还是", "最后我决定"].contains(where: text.hasPrefix),
               !TreasureCollectionPolicy.reveals.contains(where: text.contains), !ShareDraft.sensitiveContinuation(text) {
                state.refusal = false
                state.suppressed = false
                return .ordinary
            }
            let continuation = ShareDraft.continuesWork(text)
                || TreasureCollectionPolicy.reveals.contains(where: text.contains)
                || (previous != nil || state.refusal || state.suppressed) && ShareDraft.sensitiveContinuation(text)
                || previous.map { !ShareDraft.independentTopic(text, after: $0) } == true
            if !starts, previous == nil || !continuation {
                // Restrict the work, not an open-ended stretch of the conversation.
                // A split private fragment or an unattached reveal cannot become a fact.
                if continuation {
                    return .isolate
                }
                state.refusal = false
                state.suppressed = false
                return .ordinary
            }

            // Announcing a work does not finish the previous statement of
            // authorship or permission. An incompatible continuation is refused.
            var old = previous
            if starts, let prior = previous {
                if let lead = TreasureWorkPrefix(prior.fragments.joined()), lead.isPreamble {
                    // Either kind of puzzle may open with an unlabelled
                    // question. It cannot override a declared genre.
                    if let announced = lead.kind, let incoming = ShareDraft.kind(text), announced != incoming,
                       !(announced.requiresAnswer && incoming.requiresAnswer && TreasureWorkPrefix(text)?.kind == nil) {
                        state.suppressed = true
                        return .rejected(batch: prior.batchID)
                    }
                } else {
                    old = nil
                }
            }
            let batch = old?.batchID ?? state.batch ?? UUID()
            state.batch = batch
            let fragments = old?.fragments ?? []
            let combined = fragments.joined() + text
            guard event.canCollect, !state.refusal, fragments.count < 12, combined.count <= 3000,
                  ShareDraft.safe(text), ShareDraft.safe(combined), let parsed = TreasureWorkPrefix(combined) else {
                state.suppressed = true
                return .rejected(batch: batch)
            }
            let complete = ShareDraft.complete(combined)
            if !complete {
                let body = TreasureCollectionPolicy.compact(parsed.body)
                let hasReveal = TreasureCollectionPolicy.reveals.contains { marker in
                    guard let range = body.range(of: marker) else { return false }
                    return range.upperBound != body.endIndex
                }
                if hasReveal || (body.contains("最后") && body.hasSuffix("了")) {
                    state.suppressed = true
                    return .rejected(batch: batch)
                }
            }
            state.suppressed = false
            return .share(batch: batch, precedingVersion: old?.version ?? 0, excerpt: text,
                          ordinaryPrefix: prefix, complete: complete,
                          limit: parsed.explicitOnly ? .explicitOnly : .automatic)
        }
    }
}
