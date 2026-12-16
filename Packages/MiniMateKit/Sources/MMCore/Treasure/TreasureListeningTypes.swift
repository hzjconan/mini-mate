import Foundation
import os

public struct TreasureListeningEvent: Sendable {
    public enum Phase: Sendable {
        case transcript(String, final: Bool)
        case finished(String, final: Bool)
        case disconnected
    }
    public let sessionID: UUID
    public let connection: UInt64
    public let turnID: UUID
    public let generation: UInt64
    public let time: Date
    public let phase: Phase
    public let interrupted: Bool
    /// Transient engine signal. Ordinary recording still reports the interruption.
    package var interruptedByUserSpeech = false
    public let exclusive: Bool
    public let canCollect: Bool

    public init(sessionID: UUID, connection: UInt64, turnID: UUID, generation: UInt64,
                time: Date, phase: Phase, interrupted: Bool, exclusive: Bool, canCollect: Bool = true) {
        self.canCollect = canCollect
        self.sessionID = sessionID
        self.connection = connection
        self.turnID = turnID
        self.generation = generation
        self.time = time
        self.phase = phase
        self.interrupted = interrupted
        self.exclusive = exclusive
    }
}

/// Only a transient view of the Gate's current draft. Never retained by the listener.
public struct TreasureDraftEvidence: Sendable {
    public let batchID: UUID
    public let version: Int
    public let fragments: [String]

    public init(batchID: UUID, version: Int, fragments: [String]) {
        self.batchID = batchID
        self.version = version
        self.fragments = fragments
    }
}

/// Emitted only by the recording gate. No transcript, title or provider data.
public enum TreasureListeningProgress: Sendable {
    case sessionStarted, sessionEnded
    case accepted(batch: UUID, turns: Int, sealed: Bool)
    case isolated(batch: UUID)
    case ended(batch: UUID)
    case ordinary, blocked, missingFinal, interrupted
}

public enum TreasureListeningDecision: Sendable, Equatable {
    case ordinary
    case isolate
    case discard
    case rejected(batch: UUID)

    public var targetBatch: UUID? {
        switch self {
        case .share(let id, _, _, _, _, _), .rejected(let id): id
        default: nil
        }
    }

    case share(batch: UUID, precedingVersion: Int, excerpt: String, ordinaryPrefix: String?,
               complete: Bool, limit: RecallPolicy)
}

/// Shared only by the paired gate and coordinator of one composition.
public final class TreasureSealIssuer: Sendable {
    public init() {}
}

/// Minted only by the recording gate, never by extraction or assessment.
public struct TreasureSealedEvidence: Sendable {
    public let session: UUID
    public let batch: UUID
    public let generation: UInt64
    public let version: Int
    public let library: Int64
    public let fragments: [TreasureTurnFragment]
    public let limit: RecallPolicy
    // A copy of an issued batch shares the same one-shot claim. Reconstructing
    // the public fields cannot confer authority, even with the same identifiers.
    private final class Registration: Sendable {
        let claimed = OSAllocatedUnfairLock(initialState: false)
        let issuer: TreasureSealIssuer
        let current: @Sendable () -> Bool
        let release: @Sendable () -> Void

        init(issuer: TreasureSealIssuer, current: @escaping @Sendable () -> Bool, release: @escaping @Sendable () -> Void) {
            self.issuer = issuer
            self.current = current
            self.release = release
        }

        deinit { release() }
    }

    private var registration: Registration?
    package var isCurrent: Bool { registration?.current() == true }

    package func claim(from issuer: TreasureSealIssuer) -> Bool {
        guard let registration, registration.issuer === issuer, registration.current() else { return false }
        return registration.claimed.withLock { claimed in
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    package init(session: UUID, batch: UUID, generation: UInt64, version: Int, library: Int64,
                 fragments: [TreasureTurnFragment], limit: RecallPolicy) {
        self.session = session
        self.batch = batch
        self.generation = generation
        self.version = version
        self.library = library
        self.fragments = fragments
        self.limit = limit
    }

    @_spi(RecordingGate)
    public func registered(by issuer: TreasureSealIssuer, isCurrent: @escaping @Sendable () -> Bool,
                           release: @escaping @Sendable () -> Void) -> Self {
        var copy = self
        copy.registration = Registration(issuer: issuer, current: isCurrent, release: release)
        return copy
    }
}

public struct TreasureSaveReceipt: Sendable, Equatable {
    public let id: UUID
    public let revision: Int
    public let library: Int64
    public let created: Bool
    public let corrected: Bool
    package let storedKind: TreasureKind?

    package init(id: UUID, revision: Int, library: Int64, created: Bool, corrected: Bool,
                 storedKind: TreasureKind? = nil) {
        self.storedKind = storedKind
        self.id = id
        self.revision = revision
        self.library = library
        self.created = created
        self.corrected = corrected
    }
}

/// The transaction rechecks the live permit on the main actor.
public struct TreasureAuthorizedSave: Sendable {
    package struct Amendment: Sendable {
        package let seal: TreasureSealedEvidence
        package let answer: String
        package let receipt: TreasureSaveReceipt?
        package init(seal: TreasureSealedEvidence, answer: String, receipt: TreasureSaveReceipt?) {
            self.seal = seal
            self.answer = answer
            self.receipt = receipt
        }
    }
    package let amendment: Amendment?
    public let evidence: TreasureSealedEvidence
    public let draft: TreasureCommitDraft
    public let currentLimit: @Sendable () -> RecallPolicy?

    package init(evidence: TreasureSealedEvidence, draft: TreasureCommitDraft,
                 amendment: Amendment? = nil, currentLimit: @escaping @Sendable () -> RecallPolicy?) {
        self.amendment = amendment
        self.evidence = evidence
        self.draft = draft
        self.currentLimit = currentLimit
    }
}

/// A single prefix grammar for draft continuity, literal extraction and
/// attribution. The remainder is an unmodified substring of user evidence.
package struct TreasureWorkPrefix {
    // Existing spoken-control suffix normalization. For identity checks
    // preserve tense and uncertainty. Never use the key as source text.
    package static func withoutSpeechTail(_ text: String, control: Bool) -> String {
        var rest = text[...]
        while let last = rest.last, "了吧呀啊哦啦".contains(last) {
            if !control && (last == "了" || last == "吧" || rest.count == 1) { break }
            rest = rest.dropLast()
        }
        return String(rest)
    }

    /// The source chooses a single closing boundary, longest first.
    /// Both inputs are compact comparison keys, never replacement prose.
    package static func storyClosing(in source: String) -> String? {
        ["故事讲完了", "讲完了"].first(where: source.hasSuffix)
    }

    package static func storyIdentity(body: String, source: String) -> String {
        guard let closing = storyClosing(in: source) else { return body }
        // Older clients could store the full closing or consume just
        // its prefix. Remove only an overlap proven by the same excerpt.
        for length in [closing.count, closing.count - "讲完了".count] where length > 0 && body.count > length {
            if body.hasSuffix(closing.prefix(length)), source.hasSuffix(body + closing.dropFirst(length)) {
                return String(body.dropLast(length))
            }
        }
        return body
    }

    package static let original = "这是我原创的"
    package static let restrictions = [
        "只在点名时讲", "只在我点名时讲", "只有我点名时讲", "只在我点名时", "只有我点名时",
        "点名时再讲", "我点名再讲", "点名的时候再讲"
    ].sorted { $0.count > $1.count }
    private static let genres: [(String, TreasureKind)] = [
        ("脑筋急转弯", .brainTeaser), ("猜一猜", .riddle), ("谜语", .riddle),
        ("笑话", .joke), ("故事", .story)
    ]
    private static let modifiers = [
        original, "不是我原创的", "这是我听来的", "听来的", "帮我收藏", "更正", "我给你讲个", "我讲个"
    ] + restrictions
    package static let tokens = modifiers + genres.map(\.0)

    package static func containsModifier(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace && !$0.isPunctuation }
        return modifiers.contains(where: compact.contains) || compact.contains("原创")
    }

    package let body: String
    package let kind: TreasureKind?
    package let originalClaim: Bool
    package let explicitOnly: Bool
    package let hasModifier: Bool
    package var isPreamble: Bool { body.isEmpty && (hasModifier || kind != nil) }

    package init?(_ raw: String) {
        let separators = CharacterSet(charactersIn: "，。！：、 !:,").union(.whitespacesAndNewlines)
        var rest = raw.trimmingCharacters(in: separators)
        for address in ["嗯", "小瓜", "那个", "哎", "诶", "嘿"] where rest.hasPrefix(address) {
            rest = String(rest.dropFirst(address.count)).trimmingCharacters(in: separators)
        }
        var seen = Set<String>()
        var genre: TreasureKind?
        var attribution: Bool?
        while let token = Self.tokens.first(where: rest.hasPrefix) {
            let fresh = seen.insert(token).inserted
            if let declared = Self.genres.first(where: { $0.0 == token })?.1 {
                guard genre == nil || genre == declared else { return nil }
                genre = declared
            } else if !fresh {
                return nil
            } else if token == Self.original || token == "不是我原创的" || token == "听来的" || token == "这是我听来的" {
                let claim = token == Self.original
                guard attribution == nil || attribution == claim else { return nil }
                attribution = claim
            } else if token == "更正", seen.count != 1 {
                return nil
            }
            rest = String(rest.dropFirst(token.count)).trimmingCharacters(in: separators)
        }
        // Removing controls from the middle would invent a new quotation.
        // A prefix is separable, any residual modifier rejects the entire work.
        guard !Self.containsModifier(rest) else { return nil }
        body = rest
        kind = genre
        originalClaim = attribution == true
        explicitOnly = !seen.isDisjoint(with: Self.restrictions)
        hasModifier = !seen.isDisjoint(with: Self.modifiers)
    }
}
