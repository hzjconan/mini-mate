import Foundation
import MMCore

/// Cross-turn state contains no question, answer or transcript. A fresh snapshot
/// and this turn's active authorization are required for every interaction.
struct TreasureChallenge: Sendable {
    let key: TreasureCandidateKey
    let kind: TreasureKind
    let explicitSource: Bool
    let epoch: UInt64
    let seen: Set<UUID>
    var usedHint = false
    var guessedWrong = false

    enum Action: Sendable { case ask, wait, reveal(Bool?) }
    struct Playback: Sendable {
        let state: TreasureChallenge
        let ticket: TreasureQuizTicket
        let action: Action
    }

    static func admits(_ item: TreasureItemSnapshot, explicit: Bool, strategy: String) -> Bool {
        guard item.kind.requiresAnswer, item.hasValidSourceEvidence,
              item.assessmentStrategyVersion == strategy, item.recallPolicy != .disabled,
              explicit || item.recallPolicy == .automatic,
              let answer = TreasureSolution.answer(item.answer), !item.body.isEmpty else { return false }
        return !quotesAnswer(item.body, answer: answer)
    }

    // Structural check only. Semantic equivalence is decided by the judge.
    static func quotesAnswer(_ text: String, answer: String) -> Bool {
        func normalized(_ raw: String) -> String {
            raw.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        }
        let key = normalized(answer)
        return key.isEmpty || normalized(text).contains(key)
    }
}

extension TreasurePlaybackDependencies {
    // 邀请和实际出题使用同一权限、冷却、题面与本地抑制检查。
    func quizCandidates(_ kind: TreasureKind, mine: Bool, seen: Set<UUID>,
                        snapshot: TreasureSnapshot, now: Date) async -> [TreasureItemSnapshot] {
        let scope: TreasureRecallRequest = mine ? .userShared(kind: kind) : .ordinary(kind: kind, forceFresh: false)
        let allowed = TreasurePolicyHost.filterAllowedCandidates(request: scope, snapshot: snapshot,
            strategyVersion: capabilities.strategyVersion, now: now)
        var candidates: [TreasureItemSnapshot] = []
        for item in allowed where !seen.contains(item.id) &&
            TreasureChallenge.admits(item, explicit: mine, strategy: capabilities.strategyVersion) {
            if await controlCoordinator?.isSuppressed(treasureID: item.id) != true { candidates.append(item) }
        }
        return candidates
    }

    func quizAnswer(session: UUID, command: AssistantCommand, text: String,
                    current: TreasureChallenge?, now: Date) async -> LookupAnswer {
        let epoch = lookupEpoch()
        func active() -> Bool {
            !Task.isCancelled && quizEnabled() && isFeatureEnabled() &&
                finalCollectionActive?(session) == true && lookupEpoch() == epoch
        }
        let closed = LookupAnswer.reply("这道题暂时不能继续了，我们先停一下吧。")
        guard active(), judge != nil, recordQuiz != nil else { return closed }
        if command == .quizExit { return .reply("好，我们先不猜啦。") }
        guard let snapshot = try? await readSnapshot(), active() else { return closed }
        let version = snapshot.libraryVersion
        let strategy = capabilities.strategyVersion

        func ticket(_ state: TreasureChallenge) -> TreasureQuizTicket {
            TreasureQuizTicket(key: state.key, sessionID: session, libraryVersion: version, epoch: epoch)
        }
        func say(_ message: String, _ state: TreasureChallenge, _ action: TreasureChallenge.Action) -> LookupAnswer {
            .quiz(message, .init(state: state, ticket: ticket(state), action: action))
        }

        let requested: TreasureKind?
        switch command {
        case .quizRiddle, .quizMyRiddle: requested = .riddle
        case .quizBrain, .quizMyBrain: requested = .brainTeaser
        case .quizNext: requested = current?.kind
        default: requested = nil
        }
        if let kind = requested {
            let mine = command == .quizMyRiddle || command == .quizMyBrain ||
                (command == .quizNext && current?.explicitSource == true)
            let seen = current?.seen ?? []
            let candidates = await quizCandidates(kind, mine: mine, seen: seen, snapshot: snapshot, now: now)
            guard active(), version == currentLibraryVersion() else { return closed }
            guard let item = candidates.min(by: {
                let a = $0.lastUsedAt ?? .distantPast, b = $1.lastUsedAt ?? .distantPast
                if a != b { return a < b }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }) else {
                if command == .quizNext { return .reply("没有别的题啦，这轮先到这里吧。") }
                return .reply(mine ? "我还没有可用的\(kind.displayName)，下次教我一个吧。" :
                    "现在没有适合随机出的\(kind.displayName)。你可以说，用我教过的\(kind.displayName)考考我。")
            }
            let state = TreasureChallenge(key: .init(id: item.id, revision: item.revision), kind: kind,
                explicitSource: mine, epoch: epoch, seen: seen.union([item.id]))
            return say(item.body, state, .ask)
        }

        guard var round = current, round.epoch == epoch,
              let item = snapshot.items.first(where: { $0.id == round.key.id && $0.revision == round.key.revision }),
              item.kind == round.kind, let answer = TreasureSolution.answer(item.answer),
              TreasureChallenge.admits(item, explicit: round.explicitSource, strategy: strategy),
              await controlCoordinator?.isSuppressed(treasureID: item.id) != true,
              active(), version == currentLibraryVersion() else { return closed }
        let solution = "答案是" + answer + (answer.last?.isPunctuation == true ? "" : "。")
        switch command {
        case .quizHint:
            guard !round.usedHint else { return say("没有别的提示了，要揭晓答案吗？", round, .wait) }
            round.usedHint = true
            if let hint = item.hint, !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !TreasureChallenge.quotesAnswer(hint, answer: answer) {
                return say(hint, round, .wait)
            }
            // Collections often contain only the question and solution. Give
            // one verifiable clue without sending the answer to another model.
            let count = answer.filter { !$0.isWhitespace && !$0.isPunctuation }.count
            let clue = count == 2 ? "谜底有两个字。" : "谜底有\(count)个字。"
            guard count > 0, !TreasureChallenge.quotesAnswer(clue, answer: answer) else {
                return say("没有合适的提示，要揭晓答案吗？", round, .wait)
            }
            return say(clue, round, .wait)
        case .quizRepeat: return say(item.body, round, .wait)
        case .quizRetry: return say("好，你再猜猜。", round, .wait)
        case .quizGiveUp, .quizReveal:
            let loss = command == .quizGiveUp && round.guessedWrong
            return say(solution, round, .reveal(loss ? false : nil))
        case .quizGuess:
            let verdict = await judge?(ticket(round), text)
            guard active(), version == currentLibraryVersion(),
                  await controlCoordinator?.isSuppressed(treasureID: item.id) != true,
                  active(), let refreshed = try? await readSnapshot(), refreshed.libraryVersion == version,
                  refreshed.items.contains(item), active() else { return closed }
            switch verdict {
            case .correct: return say("猜对啦！" + solution, round, .reveal(true))
            case .incorrect:
                round.guessedWrong = true
                return say("还没猜对，再试一次吧。", round, .wait)
            case .uncertain: return say("你猜的具体是什么呢？", round, .wait)
            case nil: return say("这次我没法判断，咱们再试一次吧。", round, .wait)
            }
        default: return closed
        }
    }
}
