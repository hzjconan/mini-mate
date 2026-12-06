import Foundation
import MMCore
import NaturalLanguage
import os

public protocol IntentMatcher: Sendable {
    func match(_ text: String) -> IntentMatch
}

public struct IntentMatch: Sendable, Equatable {
    public enum Layer: Sendable, Equatable {
        case keyword, embedding, none
    }

    public let intentID: String
    public let layer: Layer
    public let score: Double?

    public init(intentID: String, layer: Layer, score: Double?) {
        self.intentID = intentID
        self.layer = layer
        self.score = score
    }

    static let fallback = Self(intentID: "fallback", layer: .none, score: nil)
}

struct OfflineIntent: Decodable, Sendable {
    let id: String
    let patterns: [String]
    let examples: [String]
    let action: ActionTag?
    let emotion: EmotionTag
    let replyCategory: String

    static let fallback = Self(
        id: "fallback", patterns: [], examples: [], action: nil, emotion: .gentle,
        replyCategory: "offlineFallback"
    )
}

struct OfflineIntentMatcher: IntentMatcher {
    struct EmbeddingPolicy: Sendable {
        let threshold: Double
        let minimumMargin: Double
    }

    struct Distance: Sendable {
        let intentID: String
        let value: Double
    }

    static let bundled = OfflineIntentMatcher(intents: loadIntents(), policy: productionPolicy)
    // Set only after the fixed-sample device calibration passes the Phase 4 acceptance gate.
    private static let productionPolicy: EmbeddingPolicy? = nil
    private static let embedding = OfflineSentenceEmbedding()

    let intents: [OfflineIntent]
    private let patterns: [(id: String, regex: NSRegularExpression)]
    private let phrases: [String]
    private let policy: EmbeddingPolicy?
    private let distance: (@Sendable (String, String) -> Double?)?

    init(
        intents: [OfflineIntent],
        policy: EmbeddingPolicy? = nil,
        distance: (@Sendable (String, String) -> Double?)? = nil
    ) {
        self.intents = intents
        self.policy = policy
        self.distance = distance
        patterns = intents.filter { $0.id != "fallback" }.flatMap { intent in
            intent.patterns.compactMap { pattern in
                (try? NSRegularExpression(pattern: pattern)).map { (intent.id, $0) }
            }
        }
        phrases = intents.flatMap(\.examples).map(Self.normalize).filter { !$0.isEmpty }.sorted {
            $0.count > $1.count
        }
    }

    func intent(_ id: String) -> OfflineIntent {
        intents.first { $0.id == id } ?? .fallback
    }

    static func prewarm() {
        guard productionPolicy != nil else { return }
        Task.detached(priority: .utility) { embedding.prewarm(examples: bundled.phrases) }
    }

    func match(_ text: String) -> IntentMatch {
        let text = Self.normalize(text)
        if let keyword = keyword(in: text) { return keyword }
        guard let policy else { return .fallback }
        return Self.match(distances: distances(for: text), policy: policy)
    }

    func keyword(in text: String) -> IntentMatch? {
        guard !text.isEmpty,
              let pattern = patterns.first(where: { $0.regex.firstMatch(
                  in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)
              )?.range.length == text.utf16.count }) else { return nil }
        return IntentMatch(intentID: pattern.id, layer: .keyword, score: nil)
    }

    func distances(for text: String) -> [Distance] {
        guard allowsEmbedding(text) else { return [] }
        let query: [Double]?
        if distance == nil {
            query = Self.embedding.query(text)
            guard query != nil else { return [] }
        } else {
            query = nil
        }
        return intents.compactMap { intent -> Distance? in
            guard intent.id != "fallback" else { return nil }
            let best = intent.examples.lazy.compactMap { example -> Double? in
                let example = Self.normalize(example)
                if let distance { return distance(text, example) }
                guard let query else { return nil }
                return Self.embedding.distance(query, to: example)
            }.filter(\.isFinite).min()
            return best.map { Distance(intentID: intent.id, value: $0) }
        }.sorted { ($0.value, $0.intentID) < ($1.value, $1.intentID) }
    }

    static func match(distances: [Distance], policy: EmbeddingPolicy) -> IntentMatch {
        guard distances.count >= 2 else { return .fallback }
        let winner = distances[0]
        let gap = distances[1].value - winner.value
        guard winner.value < policy.threshold, gap > 0, gap >= policy.minimumMargin else {
            return .fallback
        }
        return IntentMatch(intentID: winner.intentID, layer: .embedding, score: winner.value)
    }

    private func allowsEmbedding(_ text: String) -> Bool {
        guard !text.isEmpty,
              !["不", "别", "没", "勿", "禁止", "取消"].contains(where: text.contains),
              !["我说过", "他说", "她说", "你说过", "如果", "假如"].contains(where: text.hasPrefix)
        else { return false }

        var firstRange: Range<String.Index>?
        var index = text.startIndex
        while index < text.endIndex {
            if let phrase = phrases.first(where: { text[index...].hasPrefix($0) }) {
                if firstRange != nil { return false }
                let end = text.index(index, offsetBy: phrase.count)
                firstRange = index..<end
                index = end
            } else {
                text.formIndex(after: &index)
            }
        }
        return true
    }

    static func normalize(_ text: String) -> String {
        let normalized = text.folding(options: .widthInsensitive, locale: nil)
        var clean = normalized.filter { !$0.isPunctuation && !$0.isWhitespace }
        while let last = clean.last, "呀吧嘛呢".contains(last) { clean.removeLast() }
        return clean
    }

    private static func loadIntents() -> [OfflineIntent] {
        guard let url = Bundle.module.url(forResource: "offline-intents", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let intents = try? JSONDecoder().decode([OfflineIntent].self, from: data),
              !intents.isEmpty else {
            Logger(subsystem: "MiniMate", category: "offline").error("Offline intent resource unavailable")
            return []
        }
        return intents
    }

    #if DEBUG
    static func prewarmCalibration() -> Bool {
        embedding.prewarm(examples: bundled.phrases)
    }
    #endif
}

private final class OfflineSentenceEmbedding: Sendable {
    private struct Model {
        let embedding: NLEmbedding
        let examples: [String: [Double]]
    }

    private enum State {
        case cold, loading, unavailable, ready(Model)
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State.cold)

    @discardableResult
    func prewarm(examples: [String]) -> Bool {
        let shouldLoad = state.withLockUnchecked { value in
            guard case .cold = value else { return false }
            value = .loading
            return true
        }
        if shouldLoad {
            let model = Self.load(examples: examples)
            state.withLockUnchecked { $0 = model.map(State.ready) ?? .unavailable }
        }
        return state.withLockUnchecked { value in
            if case .ready = value { return true }
            return false
        }
    }

    func query(_ text: String) -> [Double]? {
        state.withLockUnchecked { value in
            guard case .ready(let model) = value else { return nil }
            return Self.unitVector(model.embedding.vector(for: text))
        }
    }

    func distance(_ query: [Double], to example: String) -> Double? {
        state.withLockUnchecked { value in
            guard case .ready(let model) = value, let vector = model.examples[example],
                  query.count == vector.count else { return nil }
            let dot = zip(query, vector).reduce(0) { $0 + $1.0 * $1.1 }
            return 1 - max(-1, min(1, dot))
        }
    }

    private static func load(examples: [String]) -> Model? {
        let language = NLLanguage.simplifiedChinese
        func loadByRevision() -> NLEmbedding? {
            let revision = NLEmbedding.currentSentenceEmbeddingRevision(for: language)
            return revision > 0 ? NLEmbedding.sentenceEmbedding(for: language, revision: revision) : nil
        }
        guard let embedding = NLEmbedding.sentenceEmbedding(for: language)
                ?? NLEmbedding.sentenceEmbedding(for: language)
                ?? loadByRevision()
        else { return nil }

        var vectors: [String: [Double]] = [:]
        for example in Set(examples) {
            vectors[example] = unitVector(embedding.vector(for: example))
        }
        return vectors.isEmpty ? nil : Model(embedding: embedding, examples: vectors)
    }

    private static func unitVector(_ vector: [Double]?) -> [Double]? {
        guard let vector else { return nil }
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0 else { return nil }
        return vector.map { $0 / norm }
    }
}
