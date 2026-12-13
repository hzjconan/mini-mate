import Foundation

func normalize(_ text: String) -> String {
  String(
    text.folding(
      options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
    ).filter { !$0.isPunctuation && !$0.isWhitespace })
}
func grams(_ text: String) -> Set<String> {
  Set(zip(text, text.dropFirst()).map { String($0) + String($1) })
}

enum RetrievalRoute: String, CaseIterable, Codable {
  case B, C, E1, E2, E3, E, EOff
  case D, DMax, DIntent
  case F, FExpand, FNoMechanism, FNoScene, FW, FWExpand, FWNoMechanism, FWNoScene
  var fusion: Bool { rawValue.hasPrefix("F") }
  var weighted: Bool { rawValue.hasPrefix("FW") }
  var vector: Bool { fusion || rawValue.hasPrefix("D") }
  var base: Self {
    switch self {
    case .FNoMechanism, .FNoScene: .F
    case .FWNoMechanism, .FWNoScene: .FW
    case .EOff: .E
    default: self
    }
  }
  var mechanism: Bool { self != .FNoMechanism && self != .FWNoMechanism }
  var scene: Bool { self != .FNoScene && self != .FWNoScene }

}
enum RetrievalOperation: String, Codable { case offer, empty, clarify }
struct RetrievalParameters: Codable, Equatable {
  var t = 0.0, g = 0.0, w = 0.5
}
struct RetrievalHit: Equatable {
  let id: Int, source: Int, revision: Int
  var score: Double, evidence: Double
  var lexical = 0.0, semantic = 0.0
  init(_ d: RetrievalDocument, _ value: Double, evidence: Double? = nil) {
    id = d.id
    source = d.source
    revision = d.revision
    score = value
    self.evidence = evidence ?? value
  }
  static func before(_ a: Self, _ b: Self) -> Bool {
    a.score == b.score ? a.id < b.id : a.score > b.score
  }
}
struct RetrievalDecision: Equatable {
  var raw = [RetrievalHit](), accepted = [RetrievalHit](), operation = RetrievalOperation.empty,
    allowed = [Int](), clarificationIDs = [Int]()
  func clarifies(_ pair: Set<Int>) -> Bool {
    operation == .clarify && clarificationIDs.count == 2 && Set(clarificationIDs) == pair
  }
  // Revoke the entire result when the consumer has moved on or a version changed.
  func rechecked(_ snapshot: RetrievalPermission, turn: Int) -> Self {
    guard snapshot.turn == turn, snapshot.authorized,
      raw.allSatisfy({ snapshot.accepts(.init(id: $0.id, body: "", revision: $0.revision)) })
    else { return .init() }
    var copy = self
    if !snapshot.reference { copy.allowed = [] }
    return copy
  }
  init(
    _ hits: [RetrievalHit] = [], _ q: RetrievalQuery = .init(""), _ p: RetrievalParameters = .init()
  ) {
    raw = hits
    let selected = hits.filter { $0.evidence >= p.t }
    guard !selected.isEmpty else { return }
    if selected.count > 1 && abs(selected[0].evidence - selected[1].evidence) <= p.g + 1e-12 {
      if q.intent != .chat {
        operation = .clarify
        clarificationIDs = selected.prefix(2).map(\.id)
      }
      return
    }
    accepted = selected
    operation = .offer
    if q.permission.reference && q.turn == q.permission.turn {
      allowed = selected.prefix(3).map(\.id)
    }
  }
}

struct RetrievalIndex {
  struct Storage: Codable, Equatable {
    var documents = [Int: RetrievalDocument]()
    var names = [String: Set<Int>]()
    var postings = [String: Set<Int>]()
    var lengths = [Int: [Int]]()
    var total = 0
    var vectors = [Int: [Data]]()
  }
  let route: RetrievalRoute
  let embedding: (any RetrievalEmbedding)?
  var storage = Storage()
  init(documents: [RetrievalDocument], route: RetrievalRoute, embedding: (any RetrievalEmbedding)?)
    throws
  {
    try self.init(documents: documents, route: route, embedding: embedding, prepared: nil)
  }
  init(
    documents: [RetrievalDocument], route: RetrievalRoute, embedding: (any RetrievalEmbedding)?,
    prepared: DocumentVectors?
  ) throws {
    self.route = route
    self.embedding = embedding
    // With no prepared corpus, deduplicate fields locally within this build.
    // Neither incremental updates nor queries retain this temporary cache.
    var fields = prepared?.fields ?? [:]
    for d in documents { try upsert(d, cache: &fields) }
  }
  private func fields(_ d: RetrievalDocument) -> [Set<String>] {
    if route.vector && !route.fusion { return [[]] }
    let values = [
      d.body, d.entity, route.mechanism ? d.mechanism : "", route.scene ? d.scene : "", d.cue,
    ]
    let count: Int =
      switch route {
      case .B, .C: 1
      case .E1: 2
      case .E2: 3
      case .E3: 4
      default: 5
      }
    return values.prefix(count).map { grams(normalize($0)) }
  }
  mutating func upsert(_ d: RetrievalDocument) throws {
    var fields = [String: Data]()
    try upsert(d, cache: &fields)
  }
  private mutating func upsert(_ d: RetrievalDocument, cache: inout [String: Data]) throws {
    if let old = storage.documents[d.id], old.revision >= d.revision { return }
    if route.vector {
      guard let embedding else { throw RetrievalError.vector }
      func unit(_ text: String) throws -> Data {
        if let value = cache[text] { return value }
        let value = try embedding.unit(text)
        cache[text] = value
        return value
      }
      let body = try unit(d.body)
      var vectors = [body]
      if route != .D {
        vectors.append(
          try route.mechanism && !d.mechanism.isEmpty ? unit(d.mechanism) : body)
        vectors.append(try route.scene && !d.scene.isEmpty ? unit(d.scene) : body)
      }
      storage.vectors[d.id] = vectors
    }
    if let old = storage.documents[d.id] {

      storage.total -= storage.lengths[d.id]![0]
      storage.names[normalize(old.name)]?.remove(d.id)
      if storage.names[normalize(old.name)]?.isEmpty == true {
        storage.names[normalize(old.name)] = nil
      }
      for (j, set) in fields(old).enumerated() {
        for g in set {
          storage.postings[g]?.remove(d.id * 8 + j)
          if storage.postings[g]?.isEmpty == true { storage.postings[g] = nil }
        }
      }
    }
    let sets = fields(d)
    storage.documents[d.id] = d
    storage.names[normalize(d.name), default: []].insert(d.id)
    storage.lengths[d.id] = sets.map(\.count)
    storage.total += sets[0].count
    for (j, set) in sets.enumerated() {
      for g in set { storage.postings[g, default: []].insert(d.id * 8 + j) }
    }
  }
  func search(_ query: RetrievalQuery, parameters: RetrievalParameters) throws -> RetrievalDecision
  {
    let result = try ranked(query, parameters: parameters)
    return result.rechecked(query.permission, turn: query.turn)
  }
  private func ranked(_ query: RetrievalQuery, parameters: RetrievalParameters) throws
    -> RetrievalDecision
  {
    var input = query.text
    if (route == .FExpand || route == .FWExpand) && normalize(input).count >= 2 {
      switch query.intent {
      case .specific: input += "回忆"
      case .similar: input += "类似反转"
      case .chat: input += "日常场景"
      }
    }
    let text = normalize(input)
    guard !normalize(query.text).isEmpty, query.turn == query.permission.turn,
      !storage.documents.isEmpty
    else { return .init() }
    var scores = [Int: Double]()
    if route != .C { for id in storage.names[text] ?? [] { scores[id] = 1 } }
    let tokens = grams(text)
    var overlap = [Int: Int]()
    let n = Double(storage.documents.count)
    let avg = Double(storage.total) / n
    for g in tokens.sorted() {
      guard let entries = storage.postings[g] else { continue }
      for key in entries {
        if route == .C && avg > 0 {
          let id = key / 8
          let ratio = Double(storage.lengths[id]![0]) / avg
          scores[id, default: 0] +=
            log((n + 1) / (Double(entries.count) + 0.5)) * 2.2 / (1 + 1.2 * (0.25 + 0.75 * ratio))
        } else {
          overlap[key, default: 0] += 1
        }
      }
    }
    for (key, count) in overlap {
      let id = key / 8
      let length = storage.lengths[id]![key % 8]
      scores[id] = max(scores[id] ?? 0, Double(count) / Double(length + tokens.count - count))
    }
    let hits = scores.compactMap { id, s -> RetrievalHit? in
      guard s.isFinite, s > 0, let d = storage.documents[id], query.permission.accepts(d) else {
        return nil
      }
      return RetrievalHit(d, s, evidence: route == .C ? s / (1 + s) : s)
    }.sorted(by: RetrievalHit.before)
    guard route.vector, let embedding, normalize(query.text).count >= 2 else {
      return RetrievalDecision(hits, query, parameters)
    }
    let v = try embedding.unit(input)
    let j: Int =
      switch query.intent {
      case .specific: 0
      case .similar: 1
      case .chat: 2
      }
    var semantic = [RetrievalHit]()
    for (id, vectors) in storage.vectors {
      guard let d = storage.documents[id], query.permission.accepts(d) else { continue }
      let score =
        route == .DIntent ? v.cosine(vectors[j]) : vectors.reduce(0.0) { max($0, v.cosine($1)) }
      if score > 0 && score.isFinite { semantic.append(.init(d, score)) }
    }
    semantic.sort(by: RetrievalHit.before)
    guard route.fusion else { return RetrievalDecision(semantic, query, parameters) }
    var merged = [Int: RetrievalHit]()
    for (channel, list) in [hits, semantic].enumerated() {
      for (rank, h) in list.prefix(5).enumerated() {
        var x = merged[h.id] ?? RetrievalHit(storage.documents[h.id]!, 0)
        if channel == 0 { x.lexical = h.score } else { x.semantic = h.score }
        x.score += 1 / Double(61 + rank)
        x.evidence = max(x.lexical, x.semantic)
        merged[h.id] = x
      }
    }
    let ranked =
      route.weighted
      ? Self.weight(Array(merged.values), parameters.w)
      : merged.values.sorted(by: RetrievalHit.before)
    return RetrievalDecision(ranked, query, parameters)
  }
  static func weight(_ hits: [RetrievalHit], _ w: Double) -> [RetrievalHit] {
    hits.map { h in
      var copy = h
      copy.score = w * h.lexical + (1 - w) * h.semantic
      return copy
    }.sorted(by: RetrievalHit.before)
  }
}
