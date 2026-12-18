import Foundation

/// Transient character offsets only. The store rechecks them against the approved originals.
package struct TreasureQuote: Sendable, Equatable {
    package enum Part: Sendable { case body, hint, answer }
    package let part: Part
    package let turnID: UUID
    package let turn: Int
    package let range: Range<Int>
    package let text: String
    private let confirmation: TreasureTurnFragment.ConfirmedGuess?
    package var resolvedText: String { confirmation?.answer ?? text }

    private static func significant(_ c: Character) -> Bool {
        !c.isWhitespace && !"，。？！、：；,.?!:;“”‘’".contains(c)
    }

    package init?(fragment: TreasureTurnFragment, quote: String, part: Part) {
        let chars = Array(fragment.userFinalText)
        let offsets = chars.indices.filter { Self.significant(chars[$0]) }
        let needle = quote.filter(Self.significant)
        guard !needle.isEmpty, needle.count <= offsets.count else { return nil }
        let normalized = offsets.map { chars[$0] }
        let length = needle.count
        var found: Range<Int>?
        for i in 0...(offsets.count - length) where normalized[i..<(i + length)].elementsEqual(needle) {
            guard found == nil else { return nil }
            var end = offsets[i + length - 1] + 1
            while end < chars.count && "。？！.?!".contains(chars[end]) { end += 1 }
            found = offsets[i]..<end
        }
        guard let found else { return nil }
        if fragment.confirmedGuess != nil {
            // Only the entire user confirmation may stand for an answer.
            guard part == .answer, needle.count == offsets.count else { return nil }
        }
        confirmation = fragment.confirmedGuess
        self.part = part
        turnID = fragment.turnID
        turn = fragment.turnNumber
        range = found
        text = String(chars[found])
    }

    package func follows(_ prior: Self?) -> Bool {
        guard let prior else { return true }
        return turn > prior.turn || (turn == prior.turn && range.lowerBound >= prior.range.upperBound)
    }

    // A retry can be the source of the answer without contributing any
    // words to the question or hint. Preserve its ID, never the assistant text.
    package static func sourceIDs(_ quotes: [Self]) -> [UUID] {
        var ids: [UUID] = []
        for quote in quotes {
            if let guess = quote.confirmation?.guessTurn, ids.last != guess { ids.append(guess) }
            if ids.last != quote.turnID { ids.append(quote.turnID) }
        }
        return ids
    }

    static func validate(_ candidate: TreasureCandidate, fragments: [TreasureTurnFragment]) -> Bool {
        let quotes = candidate.quotes
        var prior: Self?
        for quote in quotes {
            guard quote.follows(prior),
                  let fragment = fragments.first(where: { $0.turnID == quote.turnID }),
                  Self(fragment: fragment, quote: quote.text, part: quote.part) == quote else { return false }
            prior = quote
        }
        let body = quotes.prefix { $0.part == .body }
        let rest = quotes.dropFirst(body.count)
        let hints = rest.prefix { $0.part == .hint }
        let answers = rest.dropFirst(hints.count)
        if let confirmed = answers.first(where: { $0.confirmation != nil })?.confirmation {
            guard answers.count == 1, candidate.kind.requiresAnswer,
                  body.first?.turnID == confirmed.questionTurn,
                  let guess = fragments.first(where: { $0.turnID == confirmed.guessTurn }),
                  let answer = answers.first, guess.turnNumber == answer.turn - 1 else { return false }
        }
        return !candidate.isExplicitlyUserOriginal && sourceIDs(quotes) == candidate.sourceTurnIDs &&
            !body.isEmpty && hints.count <= 1 && answers.allSatisfy { $0.part == .answer } &&
            candidate.kind.requiresAnswer == !answers.isEmpty && (candidate.kind.requiresAnswer || hints.isEmpty) &&
            candidate.body == body.map(\.text).joined() && candidate.hint == hints.first?.text &&
            candidate.answer == (answers.isEmpty ? nil : answers.map(\.resolvedText).joined()) &&
            candidate.sourceExcerpt == quotes.map(\.text).joined()
    }
}
