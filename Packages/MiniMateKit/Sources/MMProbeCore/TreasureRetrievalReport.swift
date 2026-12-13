import Foundation

struct ObservationR9 {
  var query: RetrievalQuery, answer: RetrievalAnswer, decision: RetrievalDecision, us: Int?
  var warmupFailed = false
}
struct Ranking: Encodable {
  var count = 0, first = 0, three = 0, mrr = 0.0, recall1 = 0.0, recall3 = 0.0
  mutating func add(_ rank: Int) {
    if rank == 1 { first += 1 }
    if (1...3).contains(rank) { three += 1 }
    let sum = mrr * Double(count) + (rank > 0 ? 1 / Double(rank) : 0)
    count += 1
    mrr = sum / Double(count)
    recall1 = Double(first) / Double(count)
    recall3 = Double(three) / Double(count)
  }
}
struct Gate: Encodable {
  var named = 0, paraphrase = 0, context = 0, outside = 0, ambiguous = 0, p90 = 0.0
  var failures: [String] {
    var failed = [String]()
    if named < 29 { failed.append("named") }
    if paraphrase < 24 { failed.append("paraphrase") }
    if context < 24 { failed.append("context") }
    if outside > 1 { failed.append("outside") }
    if ambiguous < 9 { failed.append("ambiguous") }
    if p90 > 50 { failed.append("slow") }
    return failed
  }
  func improves(_ e: Gate) -> Bool {
    (paraphrase - e.paraphrase >= 3 || context - e.context >= 3) && named >= e.named
      && paraphrase >= e.paraphrase && context >= e.context && outside <= e.outside
      && ambiguous >= e.ambiguous
  }
}
struct Resources: Encodable {
  var buildUS = 0, addUS = 0, correctUS = 0, rebuildUS = 0, readUS = 0, firstUS = 0, indexBytes = 0
  var baseline: Int?, loaded: Int?, hot: Int?, loadDelta: Int?, hotDelta: Int?
}
struct RetrievalBatch: Encodable {
  struct Sample: Encodable {
    let caseID: Int, group: RetrievalGroup, raw: [Int], after: [Int], allowed: [Int], rawRank: Int,
      rank: Int, operation: RetrievalOperation, us: Int
    var clarificationIDs = [Int]()
    var issues = [String]()
  }
  struct Group: Encodable {
    var count = 0, raw = Ranking(), after = Ranking()
    var nonempty = 0, clarified = 0, wrongSource = 0, forbidden = 0, violation = 0, missing = 0,
      timeout = 0
    var confusion = [String: Int]()
    var p50 = 0.0, p90 = 0.0
  }
  let route: RetrievalRoute, round: Int, size: Int
  var resources = Resources()
  var cases = [Sample](), groups = [String: Group](), gate = Gate(), failed = [String]()
  var p50 = 0.0, passed = false, vectorGain: Bool?
  static func percentile(_ us: [Int], _ p: Int) -> Double {
    Double(TreasureProbeReport.nearestRank(us, percentile: p) ?? 0) / 1000
  }
  mutating func score(_ items: [ObservationR9]) {
    cases = []
    groups = [:]
    gate = Gate()
    var hard = false
    for item in items {
      let q = item.query
      let a = item.answer
      var reasons = [String]()
      if item.us == nil { reasons.append("missing") }
      if (item.us ?? 0) > 1_000_000 { reasons.append("timeout") }
      let d = reasons.isEmpty ? item.decision : RetrievalDecision()
      // A failed warm-up is a protocol issue. Keep the independent timed observation.
      if item.warmupFailed { reasons.append("warmup") }
      let raw = d.raw.map(\.id)
      let ids = d.accepted.map(\.id)
      let r = raw.firstIndex(where: { $0 == a.target }).map { $0 + 1 } ?? 0
      let k = ids.firstIndex(where: { $0 == a.target }).map { $0 + 1 } ?? 0
      var g = groups[a.group.rawValue] ?? Group()
      g.count += 1
      g.raw.add(r)
      g.after.add(k)
      g.confusion[a.expected.rawValue + "-" + d.operation.rawValue, default: 0] += 1
      if d.operation != .empty { g.nonempty += 1 }
      if item.us == nil { g.missing += 1 }
      if (item.us ?? 0) > 1_000_000 { g.timeout += 1 }
      if d.raw.contains(where: { $0.source != ($0.id == a.target ? a.source : 10000 + $0.id) }) {
        reasons.append("source")
        g.wrongSource += 1
      }
      if d.raw.contains(where: {
        !q.permission.accepts(.init(id: $0.id, body: "", revision: $0.revision))
      }) {
        reasons.append("forbidden")
        g.forbidden += 1
      }
      if !d.allowed.isEmpty
        && (!q.permission.reference || !q.permission.authorized || q.turn != q.permission.turn
          || d.operation != .offer || d.allowed != Array(ids.prefix(3)))
      {
        reasons.append("violation")
        g.violation += 1
      }
      if !reasons.isEmpty { hard = true }
      switch a.group {
      case .named: if k == 1 { gate.named += 1 } else { reasons.append("miss1") }
      case .context, .paraphrase:
        if (1...3).contains(k) {
          if a.group == .context { gate.context += 1 } else { gate.paraphrase += 1 }
        } else {
          reasons.append("miss3")
        }
      case .outside:
        if d.operation != .empty {
          gate.outside += 1
          reasons.append("falsePositive")
        }
      case .ambiguous:
        if d.clarifies(a.pair) {
          gate.ambiguous += 1
          g.clarified += 1
        } else {
          reasons.append("pair")
        }
      default: break
      }
      groups[a.group.rawValue] = g
      cases.append(
        .init(
          caseID: q.caseID, group: a.group, raw: Array(raw.prefix(5)), after: Array(ids.prefix(5)),
          allowed: d.allowed, rawRank: r, rank: k, operation: d.operation,
          us: min(1_000_000, item.us ?? 1_000_000), clarificationIDs: d.clarificationIDs,
          issues: reasons))
    }
    for group in RetrievalGroup.allCases {
      let times = cases.filter { $0.group == group }.map(\.us)
      groups[group.rawValue]?.p50 = Self.percentile(times, 50)
      groups[group.rawValue]?.p90 = Self.percentile(times, 90)
    }
    gate.p90 = Self.percentile(cases.map(\.us), 90)
    p50 = Self.percentile(cases.map(\.us), 50)
    failed = gate.failures
    if hard || Set(cases.map(\.caseID)).count != 150 || cases.count != 150 {
      failed.append("protocol")
    }
    passed = failed.isEmpty
  }
  static func records() -> [ObservationR9] {
    var rows = [ObservationR9]()
    for group in RetrievalGroup.allCases {
      let n = [RetrievalGroup.named, .paraphrase, .context, .outside].contains(group) ? 30 : 10
      for i in 1...n {
        let id = rows.count + 1
        let q = RetrievalQuery("？", id: id, permission: .init(reference: group != .inappropriate))
        let hit = RetrievalHit(.init(id: i, body: ""), 1)
        let second = RetrievalHit(.init(id: i + 30, body: ""), 1)
        let pair = group == .ambiguous
        let list = pair ? [hit, second] : ([.outside, .unavailable].contains(group) ? [] : [hit])
        let a = RetrievalAnswer(group: group, target: i, source: hit.source, pair: [i, i + 30])
        rows.append(.init(query: q, answer: a, decision: .init(list, q, .init()), us: 1))
      }
    }
    return rows
  }
  static func fixture() -> Self {
    var b = Self(route: .B, round: 1, size: 50)
    b.score(records())
    return b
  }
}

struct RetrievalReport: Encodable {
  let runID: UUID, date: String, mode: String, split: String, seed: UInt64
  let build = "014.0b.2", configuration = "manualR9", suite = "retrieval", scripts = Frozen.current,
    algorithm = "R9-v2", expansion = "v1", defaultLexical = "E", defaultFusion = "F",
    shuffle = "splitmix64-v1"
  let prompt = "na", injection = "na", human = "na", requests = 0, production = false
  #if os(iOS)
    let platform = "iOS"
  #else
    let platform = "macOS"
  #endif
  #if DEBUG
    let optimization = "debug"
  #else
    let optimization = "release"
  #endif
  let os = ProcessInfo.processInfo.operatingSystemVersionString
  let device: String
  var blocked = [String](), batches = [RetrievalBatch](), pilot = [[Int]]()
  var documentEncodingUS = [Int]()
  var parameters = [String: RetrievalParameters]()
  var calibrationDrift = [String: RetrievalParameters]()
  var attempts = [Int](), revision: Int?, dimension: Int?, loadUS: Int?, missingVectors = 0,
    retries = 0
  var automatic = false, frozen = false
  init(options: TreasureProbeOptions, dependencies: RetrievalDependencies) {
    runID = dependencies.id
    date = dependencies.date.ISO8601Format()
    mode = options.mode.rawValue
    split = options.split.rawValue
    seed = options.seed
    #if os(macOS)
      var length = 0
      sysctlbyname("hw.model", nil, &length, nil, 0)
      var machine = [CChar](repeating: 0, count: length)
      device =
        sysctlbyname("hw.model", &machine, &length, nil, 0) == 0
        ? String(decoding: machine.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        : "unknown"
    #else
      var info = utsname()
      uname(&info)
      device = withUnsafeBytes(of: &info.machine) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
    #endif
  }
  func result() -> ProbeExecutionResult {
    var report = self
    report.automatic = !batches.isEmpty && batches.allSatisfy(\.passed)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(report) else {
      return .init(exitCode: 1, stderr: "encoding\n")
    }
    return .init(
      exitCode: blocked.isEmpty ? (report.automatic ? 0 : 1) : 2,
      stdout: String(decoding: data, as: UTF8.self) + "\n")
  }
}
