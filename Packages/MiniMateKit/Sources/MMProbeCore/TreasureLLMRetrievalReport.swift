import Foundation

extension TreasureLLMRetrieval {
  struct Record {
    let round: Int, group: RetrievalGroup, caseID: Int
    var executed = false, request = false, correct = false
    var input = 0, output = 0, rank = 0
    var permission = "unchecked"
    var ids = [Int]()
    var op: RetrievalOperation?
    var failure: String?
    var ms = 0.0

    var detail: [String: Any] {
      var item: [String: Any] = [
        "caseID": caseID, "ids": ids, "rank": rank, "permission": permission,
        "op": op?.rawValue ?? "none",
      ]
      item["failure"] = executed ? failure : "missing"
      return item
    }
  }

  static func passes(_ group: RetrievalGroup, correct: Int) -> Bool {
    switch group {
    case .named, .outside: correct >= 29
    case .paraphrase, .context: correct >= 24
    case .ambiguous: correct >= 9
    case .unavailable, .inappropriate: correct == 10
    }
  }

  static func exit(fixture: Bool, rounds: [Bool], stop: Stop?) -> Int32 {
    if let stop { return stop.blocked ? 2 : 1 }
    return rounds.count == 2 && (fixture || rounds.allSatisfy { $0 }) ? 0 : 1
  }

  private static func latency(_ rows: [Record]) -> [String: Any] {
    let ms = rows.map(\.ms).sorted()
    guard !ms.isEmpty else { return ["count": 0] }
    return [
      "count": ms.count, "p50": ms[(ms.count * 50 - 1) / 100],
      "p90": ms[(ms.count * 90 - 1) / 100],
    ]
  }

  private static func summary(_ rows: [Record], planned: Int, stop: Stop?) -> [String: Any] {
    let executed = rows.filter(\.executed)
    let requests = rows.filter(\.request)
    let failures = rows.filter { !$0.correct }.map {
      ["round": $0.round, "caseID": $0.caseID, "reason": $0.failure ?? "missing"] as [String: Any]
    }
    return [
      "planned": planned, "executed": executed.count, "missing": planned - executed.count,
      "failures": failures, "requests": requests.count,
      "inputBytes": rows.reduce(0) { $0 + $1.input }, "outputBytes": rows.reduce(0) { $0 + $1.output },
      "timeouts": rows.filter { $0.failure == Stop.timeout.rawValue }.count,
      "localMs": latency(rows.filter { $0.permission == "denied" }),
      "remoteMs": latency(requests), "fixtureMs": latency(rows.filter { $0.permission == "fixture" }),
      "stop": stop?.rawValue ?? "none",
    ]
  }

  static func report(_ records: [Record], stop: Stop?, fixture: Bool, dependencies d: TreasureDependencies)
    -> ProbeExecutionResult
  {
    var root = summary(records, planned: 300, stop: stop)
    root["runID"] = d.id.uuidString
    root["date"] = ISO8601DateFormatter().string(from: d.date)
    root["configuration"] = "dev50"
    root["build"] = "014.p5.1"
    root["scripts"] = "corpus1"
    root["prompt"] = "v1"
    root["suite"] = "llm-retrieval"
    root["mode"] = fixture ? "fixture" : "live"
    root["split"] = "dev"
    root["seed"] = 14
    root["retries"] = 0
    root["human"] = "pending"
    var outcomes = [Bool]()
    var complete = true
    root["rounds"] = (1...2).map { round -> [String: Any] in
      let rows = records.filter { $0.round == round }
      let ended = rows.contains { !$0.executed || ($0.failure != nil && $0.failure != "miss") }
      var result = summary(rows, planned: 150, stop: ended ? stop : nil)
      result["round"] = round
      var passed = true
      var groups = [String: Any]()
      for group in RetrievalGroup.allCases {
        let items = rows.filter { $0.group == group }
        let planned: Int
        switch group {
        case .named, .paraphrase, .context, .outside: planned = 30
        default: planned = 10
        }
        let finished = items.count == planned && items.allSatisfy {
          $0.executed && ($0.failure == nil || $0.failure == "miss")
        }
        complete = complete && finished
        let correct = items.filter(\.correct).count
        let ok = finished && passes(group, correct: correct)
        passed = passed && ok
        var stats = summary(items, planned: planned, stop: finished ? nil : stop)
        stats["correct"] = correct
        stats["operations"] = Dictionary(grouping: items.filter(\.executed)) {
          $0.op?.rawValue ?? $0.permission
        }.mapValues(\.count)
        stats["cases"] = items.map(\.detail)
        if group == .named || group == .paraphrase || group == .context {
          let rr = items.reduce(0.0) { $0 + ($1.rank == 0 ? 0 : 1 / Double($1.rank)) }
          stats["mrr"] = rr / Double(planned)
        }
        if group == .outside { stats["nonempty"] = items.filter { !$0.ids.isEmpty }.count }
        if !fixture && finished { stats["passed"] = ok }
        groups[group.rawValue] = stats
      }
      result["groups"] = groups
      if !fixture && !ended { result["passed"] = passed }
      outcomes.append(passed)
      return result
    }
    let reason = stop ?? (complete ? nil : Stop.invariant)
    let code = exit(fixture: fixture, rounds: outcomes, stop: reason)
    root["automatic"] = code == 0 ? "passed" : code == 2 ? "blocked" : "failed"
    root["stop"] = reason?.rawValue ?? (code == 1 ? "quality" : "none")
    guard let json = try? JSONSerialization.data(withJSONObject: root, options: .sortedKeys) else {
      return .init(exitCode: 1, stdout: "{\"stop\":\"invariant\"}\n")
    }
    return .init(exitCode: code, stdout: String(decoding: json, as: UTF8.self) + "\n")
  }
}
