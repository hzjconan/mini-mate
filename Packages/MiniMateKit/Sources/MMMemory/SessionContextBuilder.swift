import Foundation
import MMCore

public struct SessionContextBuilder: Sendable {
    private let budget: ContextBudget
    private let estimator: TokenEstimator
    public init(budget: ContextBudget = ContextBudget(), estimator: TokenEstimator = TokenEstimator()) {
        self.budget = budget
        self.estimator = estimator
    }
    public func build(personaInstructions: String, facts: [MemoryFactSnapshot], summaries: [SummarySnapshot],
                      currentSessionID: UUID?, moodTrend: MoodTrend?, recentTurns: [RecordedTurn] = []) throws -> BuiltContext {
        guard [budget.persona, budget.facts, budget.summaries, budget.mood, budget.recentTurns].allSatisfy({ $0 >= 0 }) else {
            throw ContextBuildError.invalidBudget
        }
        let reminder = "使用这些信息时要自然，像老朋友一样提起；不要一次性复述，不要编造没有的信息。"
        var counts = Dictionary(uniqueKeysWithValues: ContextSection.allCases.map { ($0, 0) })
        counts[.persona] = estimator.estimate(personaInstructions)
        var sections: [String] = [], dropped: [UUID] = []
        func rendered(_ title: String, _ lines: [String]) -> String {
            (sections.isEmpty ? "" : "\n\n") + title + "\n" + lines.joined(separator: "\n") + (sections.isEmpty ? "\n\n" + reminder : "")
        }
        func add(_ title: String, candidates: [(String, UUID?)], section: ContextSection, limit: Int, reverse: Bool = false) {
            var selected: [(String, UUID?)] = []
            for candidate in candidates {
                let trial = selected + [candidate]
                let lines = (reverse ? Array(trial.reversed()) : trial).map { $0.0 }
                if estimator.estimate(rendered(title, lines)) <= limit { selected = trial }
                else if let id = candidate.1 { dropped.append(id) }
            }
            guard !selected.isEmpty else { return }
            let lines = (reverse ? Array(selected.reversed()) : selected).map { $0.0 }
            let text = rendered(title, lines)
            counts[section] = estimator.estimate(text)
            sections.append(sections.isEmpty ? String(text.dropLast(2 + reminder.count)) : text)
        }
        let categories = ["profile", "relationship", "preference", "event", "other"]
        let active = facts.filter { !$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted {
            if $0.lastConfirmedAt != $1.lastConfirmedAt { return $0.lastConfirmedAt > $1.lastConfirmedAt }
            let a = categories.firstIndex(of: $0.category) ?? 5, b = categories.firstIndex(of: $1.category) ?? 5
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }
        add("【关于用户你已经知道的事】", candidates: active.map { ("- " + $0.content, $0.id) }, section: .facts, limit: budget.facts)
        let ordered = summaries.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }
        var chosen: [SummarySnapshot] = []
        if let currentSessionID, let rolling = ordered.first(where: { $0.sessionID == currentSessionID && $0.kind == "rolling" }) { chosen.append(rolling) }
        var seen = Set<UUID>()
        for summary in ordered where summary.kind == "final" && summary.sessionID != currentSessionID {
            if seen.insert(summary.sessionID).inserted {
                chosen.append(summary)
                if seen.count == 2 { break }
            }
        }
        add("【最近的对话回顾】", candidates: chosen.map { ($0.text, nil) }, section: .summaries, limit: budget.summaries)
        if let dominant = moodTrend?.dominant {
            let names: [UserEmotion: String] = [.happy:"开心",.calm:"平静",.sad:"低落",.tired:"疲惫",.angry:"生气",.anxious:"焦虑"]
            add("【用户最近的状态】", candidates: [("最近几次聊天中，用户的情绪多为\(names[dominant]!)。开场时自然地关心一下，不要直接点破。", nil)], section: .mood, limit: budget.mood)
        }
        add("【当前会话最近的对话】", candidates: recentTurns.suffix(4).reversed().map { ("用户：\($0.userText) / 你：\($0.assistantText)", nil) }, section: .recentTurns, limit: budget.recentTurns, reverse: true)
        return BuiltContext(extraInstructions: sections.isEmpty ? nil : sections.joined() + "\n\n" + reminder, estimatedTokens: counts, droppedFactIDs: dropped)
    }
}
