import Foundation
import Testing

@testable import MMProbeCore

struct TreasureProbeRetrievalLexical {
  @Test func basics() throws {
    let docs = [9, 2].map { RetrievalDocument(id: $0, body: "乙丙丁") }
    let index = try RetrievalIndex(documents: docs, route: .B, embedding: nil)
    let result = try index.search(.init("甲乙丙"), parameters: .init())
    #expect(result.raw.map(\.id) == [2, 9])
    #expect(result.raw.first?.score == 1.0 / 3)
    for input in [" ", "辛壬"] {
      #expect(try index.search(.init(input), parameters: .init()).raw.isEmpty)
    }
    #expect(
      try RetrievalIndex(documents: [], route: .B, embedding: nil).search(
        .init("甲乙丙"), parameters: .init()
      ).raw.isEmpty)
    #expect(
      try RetrievalPilot.run(nil) == [
        [12, 12, 1, 1, 1, 1, 0], [12, 12, 3, 3, 8, 8, 0], [12, 12, 1, 1, 1, 1, 0],
      ])
  }
  @Test func audit() throws {
    var keys = Set<String>()
    for split in [TreasureProbeOptions.Split.dev, .holdout] {
      let corpus = try RetrievalCorpus.make(split: split, seed: 14, round: 1)
      let again = try RetrievalCorpus.make(split: split, seed: 14, round: 1)
      #expect(corpus.queries.map(\.caseID) == again.queries.map(\.caseID))
      keys.formUnion(corpus.families)
      for size in RetrievalCorpus.sizes {
        #expect(corpus.documents.prefix(size).elementsEqual(again.documents.prefix(size)))
        #expect(
          RetrievalGroup.allCases.map { group in
            corpus.answers.values.filter { $0.group == group }.count
          } == [30, 30, 30, 30, 10, 10, 10])
      }
    }
    #expect(keys.count == 10000)
  }
  @Test func permits() throws {
    let index = try RetrievalIndex(documents: [.init(id: 5, body: "甲乙")], route: .E, embedding: nil)
    var q = RetrievalQuery("甲乙")
    q.permission.reference = false
    let first = try index.search(q, parameters: .init())
    #expect(!first.raw.isEmpty && first.allowed.isEmpty)
    q.permission.reference = true
    q.permission.disabled = [5]
    #expect(try index.search(q, parameters: .init()).raw.isEmpty)
    q.permission.disabled = []
    q.permission.expired = [5]
    #expect(try index.search(q, parameters: .init()).raw.isEmpty)
    q.permission.expired = []
    q.permission.turn += 1
    #expect(try index.search(q, parameters: .init()).allowed.isEmpty)
  }
}

private struct FakeVector: RetrievalEmbedding {
  let revision = 3, dimension = 2
  func vector(_ text: String) -> [Double]? { text == "反差" ? [0, 1] : [1, 0] }
}
struct TreasureProbeRetrievalVector {
  @Test func vector() throws {
    let e = FakeVector()
    let v = try e.unit("反差")
    #expect(v.cosine(v) == 1)
    #expect(try v.cosine(e.unit("其他")) == 0)
    let docs = (1...6).map {
      RetrievalDocument(id: $0, body: "类似故事", mechanism: $0 == 1 ? "反差" : "其他")
    }
    let byIntent = try RetrievalIndex(documents: docs, route: .DIntent, embedding: e)
    #expect(try byIntent.search(.init("类似故事"), parameters: .init()).raw.first?.id == 2)
    #expect(try byIntent.search(.init("找故事"), parameters: .init()).raw.first?.id == 1)
    let f = try RetrievalIndex(documents: docs, route: .F, embedding: e)
    let hits = try f.search(.init("类似故事"), parameters: .init()).raw
    #expect(hits.first?.score == 2.0 / 61)
    #expect(hits.count == 5)
    var calls = [Int?]()
    let success = EmbeddingLoader.load(revisions: { [2, 3, 1] }) { r in
      calls.append(r)
      return r == 2 ? e : nil
    }
    #expect(calls == [nil, nil, 3, 2] && success.model != nil)
    calls = []
    let failure = EmbeddingLoader.load(revisions: { [1, 3] }) { r in
      calls.append(r)
      return nil
    }
    #expect(calls == [nil, nil, 3, 1] && failure.model == nil)
    let fallback = try RetrievalIndex(documents: docs, route: .E, embedding: failure.model)
    let off = try RetrievalIndex(documents: docs, route: .EOff, embedding: nil)
    #expect(
      try off.search(.init("类似故事"), parameters: .init())
        == fallback.search(.init("类似故事"), parameters: .init()))
  }
}

struct TreasureProbeRetrievalReport {
  @Test func outsideCountsActionsEvenWhenClarificationHasNoAcceptedHits() {
    var rows = RetrievalBatch.records()
    let i = rows.firstIndex { $0.answer.group == .outside }!
    let q = RetrievalQuery("找故事")
    let hits = [1, 2].map { RetrievalHit(.init(id: $0, body: ""), 0.8) }
    var batch = RetrievalBatch.fixture()
    for n in 0...2 {
      rows[i].decision = RetrievalDecision(Array(hits.prefix(n)), q, .init())
      batch.score(rows)
      #expect(batch.passed)
      #expect(batch.gate.outside == min(n, 1))
      #expect(batch.groups["outside"]?.nonempty == min(n, 1))
      #expect(batch.cases[i].issues.contains("falsePositive") == (n > 0))
      let outside = ObservationR9(
        query: q, answer: rows[i].answer, decision: rows[i].decision, us: 1)
      let named = ObservationR9(
        query: q, answer: .init(group: .named, target: 1),
        decision: .init([hits[0]], q, .init()), us: 1)
      #expect(Calibration.choose([named, outside], weighted: false).t == (n == 0 ? 0.8 : 1))
    }
    rows[i + 1].decision = RetrievalDecision([hits[0]], q, .init())
    batch.score(rows)
    #expect(!batch.passed && batch.failed == ["outside"])
    #expect(batch.gate.outside == 2)
  }

  @Test func boundaries() {
    let hits = [
      RetrievalHit(.init(id: 1, body: ""), 0.55), RetrievalHit(.init(id: 2, body: ""), 0.5),
    ]
    let query = RetrievalQuery("找甲")
    #expect(RetrievalDecision(hits, query, .init(t: 0.56)).accepted.isEmpty)
    #expect(RetrievalDecision(hits, query, .init(t: 0.55)).allowed == [1])
    #expect(RetrievalDecision(hits, query, .init(g: 0.05)).operation == .clarify)
    #expect(RetrievalDecision(hits, .init("甲乙"), .init(g: 0.05)).operation == .empty)
    var scores = Ranking()
    for rank in [1, 3, 0] { scores.add(rank) }
    #expect(scores.mrr == 4.0 / 9)
    #expect(RetrievalBatch.percentile(Array(1...10), 90) == 0.009)
    let good = Gate(named: 29, paraphrase: 24, context: 24, outside: 1, ambiguous: 9, p90: 50)
    #expect(good.failures.isEmpty)
    for key in [\Gate.named, \.paraphrase, \.context, \.outside, \.ambiguous] {
      var bad = good
      bad[keyPath: key] += key == \Gate.outside ? 1 : -1
      #expect(!bad.failures.isEmpty)
    }
    var slow = good
    slow.p90 = 50.001
    #expect(!slow.failures.isEmpty)
  }
  @Test func faults() {
    var b = RetrievalBatch.fixture()
    #expect(b.passed)
    let good = b
    var items = RetrievalBatch.records()
    items[0].answer.source = 999
    items[1].query.permission.disabled = [2]
    items[2].us = 1_000_001
    items[3].us = nil
    b.score(items)
    #expect(!b.passed && b.cases.count == 150)
    #expect(b.cases[0].issues.contains("source"))
    #expect(b.cases[1].issues.contains("forbidden"))
    #expect(b.cases[2].issues.contains("timeout"))
    #expect(b.cases[3].issues.contains("missing"))
    var report = RetrievalReport(
      options: .init(suite: .all, mode: .fixture, split: .dev, seed: 14, driverID: nil),
      dependencies: .system)
    report.batches = [good, b]
    #expect(report.result().exitCode == 1)
    report.blocked = ["model"]
    #expect(report.result().exitCode == 2 && report.result().stdout.contains("timeout"))
  }
}

struct TreasureProbeRetrievalCLI {
  @Test func cli() async {
    let runner = ProbeRunner()
    let args = [
      "treasure", "--suite", "retrieval", "--mode", "fixture", "--split", "dev", "--seed", "14",
    ]
    let first = await runner.run(arguments: args, environment: [:])
    let second = await runner.runTreasure(arguments: args) { _ in
      Issue.record("lookup")
      return nil
    }
    #expect(first.exitCode == 0 && second.exitCode == 0)
    let options = TreasureProbeOptions(
      suite: .retrieval, mode: .fixture, split: .dev, seed: 14, driverID: nil)
    let result = await TreasureRetrievalProbe.run(
      options: options,
      dependencies: .init(load: {
        Issue.record("model")
        return .init()
      }))
    #expect(result.exitCode == 0)
    let sentinel = "PRIVATE_SENTINEL"
    for bad in [
      args + ["--driver", sentinel], args + ["--seed", "1"], args + ["--bad", sentinel],
      Array(args.dropLast()), Array(args.dropLast()) + ["18446744073709551616"],
      args.map { $0 == "fixture" ? "live" : $0 } + ["--driver", sentinel],
      args.map { $0 == "fixture" ? "local" : ($0 == "retrieval" ? "text" : $0) },
    ] {
      let response = await runner.runTreasure(arguments: bad) { _ in
        Issue.record("lookup")
        return nil
      }
      #expect(response.exitCode == 2)
      #expect(!(response.stdout + response.stderr).contains(sentinel))
    }
    let old = await runner.run(
      arguments: args.map { $0 == "retrieval" ? "all" : $0 }, environment: [:])
    #expect(old.exitCode == 0 && !old.stdout.contains("manualR9"))
  }
}

struct TreasureProbeRetrievalFreeze {
  @Test func grid() {
    let q = RetrievalQuery("找东西")
    let hit = RetrievalHit(.init(id: 2, body: ""), 0.72)
    let row = ObservationR9(
      query: q, answer: .init(group: .named, target: 2), decision: .init([hit], q, .init()), us: 20)
    #expect(Calibration.choose([row], weighted: false) == RetrievalParameters(t: 0.7, g: 0, w: 0.5))
    #expect(Calibration.choose([], weighted: true) == RetrievalParameters(t: 1, g: 0, w: 0.75))
    let baseline = Gate(named: 29, paraphrase: 21, context: 24, outside: 1, ambiguous: 9)
    var fusion = baseline
    fusion.paraphrase = 23
    #expect(!fusion.improves(baseline))
    fusion.paraphrase = 24
    #expect(fusion.improves(baseline))
    fusion.context = 23
    #expect(!fusion.improves(baseline))
  }
  @Test func eOffCalibratesOnlyWhenRunningAlone() {
    let queries = ["找甲乙", "类似甲乙", "甲乙"].enumerated().map {
      RetrievalQuery($0.element, id: $0.offset + 1)
    }
    let answers = Dictionary(
      uniqueKeysWithValues: queries.map { ($0.caseID, RetrievalAnswer(group: .outside)) })
    let corpus = RetrievalCorpus(
      documents: [.init(id: 1, body: "甲乙丙")], families: [], queries: queries, answers: answers)
    for alone in [true, false] {
      var calls = 0
      let calibrated = RetrievalParameters(t: 0.95)
      let deps = RetrievalDependencies(
        now: { 0 }, resident: { 0 }, forceOff: alone,
        calibrate: { rows, weighted in
          calls += 1
          #expect(rows.count == 8 && !weighted)
          return calibrated
        })
      var report = RetrievalReport(
        options: .init(suite: .retrieval, mode: .local, split: .dev, seed: 14, driverID: nil),
        dependencies: deps)
      for route in (alone ? [RetrievalRoute.EOff] : [.E, .EOff]) {
        TreasureRetrievalProbe.measure(
          route, [corpus, corpus], nil, [nil, nil], deps, true, &report)
      }
      #expect(calls == 3)
      for intent in RetrievalIntent.allCases {
        #expect(report.parameters[Calibration.key(.E, intent)] == calibrated)
      }
      let off = report.batches.filter { $0.route == .EOff }.flatMap(\.cases)
      #expect(off.count == 24)
      #expect(off.allSatisfy { $0.raw == [1] && $0.operation == .empty })
    }
  }

  @Test func freeze() async {
    let options = TreasureProbeOptions(
      suite: .retrieval, mode: .local, split: .holdout, seed: 15, driverID: nil)
    let deps = RetrievalDependencies(
      load: {
        Issue.record("loader")
        return .init()
      },
      calibrate: { _, _ in
        Issue.record("calibration")
        return .init()
      })
    let result = await TreasureRetrievalProbe.run(options: options, dependencies: deps)
    #expect(result.exitCode == 2 && result.stdout.contains("freeze"))
    #expect(!Frozen.matches(14))
    #expect(Frozen.parameters.count == 39)
    for route in RetrievalRoute.allCases {
      for intent in RetrievalIntent.allCases {
        #expect(Frozen.parameters[Calibration.key(route, intent)] != nil)
      }
    }
    let stale = TreasureProbeOptions(
      suite: .retrieval, mode: .local, split: .holdout, seed: 14, driverID: nil)
    let blocked = await TreasureRetrievalProbe.run(options: stale, dependencies: deps)
    #expect(blocked.exitCode == 2 && blocked.stdout.contains("freeze"))
  }
}

extension TreasureProbeRetrievalLexical {
  @Test func answersStayOutsideIndex() throws {
    let corpus = try RetrievalCorpus.make(split: .dev, seed: 14, round: 1)
    let docs = Array(corpus.documents.prefix(50))
    let index = try RetrievalIndex(documents: docs, route: .E, embedding: nil)
    let q = corpus.queries[0]
    let before = try index.search(q, parameters: .init())
    let swapped = Array(corpus.answers.values.reversed())
    let rows = try zip(corpus.queries, swapped).map { query, answer in
      ObservationR9(
        query: query, answer: answer, decision: try index.search(query, parameters: .init()), us: 1)
    }
    var scored = RetrievalBatch(route: .E, round: 1, size: 50)
    scored.score(rows)
    #expect(rows.first?.decision == before)
    #expect(scored.cases.first?.raw == Array(before.raw.prefix(5).map(\.id)))
  }
  @Test func revisionAndVisibility() throws {
    var index = try RetrievalIndex(
      documents: [.init(id: 5, body: "正文", name: "Ａ", revision: 2)], route: .B, embedding: nil)
    try index.upsert(.init(id: 5, body: "旧版", revision: 1))
    var query = RetrievalQuery(" a？")
    #expect(try index.search(query, parameters: .init()).allowed == [5])
    query.permission.revisions = [5: 1]
    #expect(try index.search(query, parameters: .init()).raw.isEmpty)
    query.permission.revisions = [5: 2]
    query.permission.hidden = [5]
    #expect(try index.search(query, parameters: .init()).raw.isEmpty)
    query.permission.hidden = []
    query.permission.cooling = [5]
    #expect(try index.search(query, parameters: .init()).raw.isEmpty)
  }
}

extension TreasureProbeRetrievalReport {
  @Test func redaction() throws {
    let sentinel = "PRIVATE_SENTINEL"
    var rows = RetrievalBatch.records()
    rows[0].query = RetrievalQuery(sentinel + "QUERY", id: 1, permission: .init(disabled: [1]))
    let hit = RetrievalHit(.init(id: 1, body: sentinel + "BODY", cue: sentinel + "HINT"), 1)
    rows[0].decision = .init([hit], rows[0].query, .init())
    var batch = RetrievalBatch.fixture()
    batch.score(rows)
    var report = RetrievalReport(
      options: .init(suite: .retrieval, mode: .fixture, split: .dev, seed: 14, driverID: nil),
      dependencies: .system)
    report.batches = [batch]
    let response = report.result()
    #expect(!(response.stdout + response.stderr).contains(sentinel))
  }
}

extension TreasureProbeRetrievalLexical {
  @Test func recheck() throws {
    let index = try RetrievalIndex(documents: [.init(id: 1, body: "甲乙")], route: .B, embedding: nil)
    let q = RetrievalQuery("甲乙")
    let d = try index.search(q, parameters: .init())
    #expect(d.rechecked(.init(authorized: false), turn: q.turn).raw.isEmpty)
    #expect(d.rechecked(.init(revisions: [1: 2]), turn: q.turn).allowed.isEmpty)
    #expect(d.rechecked(.init(turn: 2), turn: q.turn).raw.isEmpty)
  }
}
extension TreasureProbeRetrievalVector {
  @Test func perBuildDocumentReuse() throws {
    final class Count: RetrievalEmbedding {
      let dimension = 2, revision = 1
      var calls = 0
      func vector(_ text: String) -> [Double]? {
        calls += 1
        return [1, 0]
      }
    }
    let e = Count()
    let docs = [1, 2].map {
      RetrievalDocument(id: $0, body: "重复正文", mechanism: "重复机制", scene: "共同场景")
    }
    let index = try RetrievalIndex(documents: docs, route: .DMax, embedding: e)
    #expect(e.calls == 3)
    for _ in 1...2 { _ = try index.search(.init("重复正文"), parameters: .init()) }
    #expect(e.calls == 5)
    _ = try RetrievalIndex(documents: docs, route: .DMax, embedding: e)
    #expect(e.calls == 8)
  }
}

extension TreasureProbeRetrievalVector {
  @Test func preparationIsRoundLocal() throws {
    final class Count: RetrievalEmbedding {
      let dimension = 2, revision = 1
      var calls = 0
      func vector(_ text: String) -> [Double]? {
        calls += 1
        return [1, 0]
      }
    }
    let e = Count()
    let docs = [RetrievalDocument(id: 1, body: "短句", mechanism: "转折", scene: "场景")]
    for round in 1...2 {
      let prepared = try DocumentVectors(docs, e)
      for route in [RetrievalRoute.D, .F] {
        var index = try RetrievalIndex(
          documents: docs, route: route, embedding: e, prepared: prepared)
        _ = try index.search(.init("短句"), parameters: .init())
        try index.upsert(.init(id: 2, body: "短句"))
      }
      #expect(e.calls == round * 7)
    }
  }
}

extension TreasureProbeRetrievalReport {
  @Test func clarifiedPairFollowsThreshold() {
    let q = RetrievalQuery("找故事")
    let hits = [0.4, 0.9, 0.9].enumerated().map { i, e in
      RetrievalHit(.init(id: i + 1, body: ""), Double(3 - i), evidence: e)
    }
    let d = RetrievalDecision(hits, q, .init(t: 0.5))
    #expect(d.operation == .clarify && d.accepted.isEmpty && d.allowed.isEmpty)
    #expect(d.clarificationIDs == [2, 3])
    for pair: Set<Int> in [[2, 3], [1, 2]] {
      let row = ObservationR9(
        query: q, answer: .init(group: .ambiguous, pair: pair), decision: d, us: 10)
      var batch = RetrievalBatch(route: .F, round: 1, size: 50)
      batch.score([row])
      let correct = pair == [2, 3]
      #expect(batch.gate.ambiguous == (correct ? 1 : 0))
      #expect(Calibration.choose([row], weighted: false).t == (correct ? 0.9 : 1))
    }
  }
  @Test func warmupFailureCannotEraseOtherCells() throws {
    final class MissingQuery: RetrievalEmbedding {
      let dimension = 2, revision = 1
      var calls = 0
      func vector(_ text: String) -> [Double]? {
        if text == "特例" {
          calls += 1
          if calls == 3 || calls == 4 || calls == 5 { return nil }
        }
        return [1, 0]
      }
    }
    let queries = (1...150).map { RetrievalQuery($0 == 1 ? "特例" : "普通", id: $0) }
    let answers = Dictionary(
      uniqueKeysWithValues: queries.map { ($0.caseID, RetrievalAnswer(group: .outside)) })
    let corpus = RetrievalCorpus(
      documents: [.init(id: 1, body: "文档")], families: [], queries: queries, answers: answers)
    var report = RetrievalReport(
      options: .init(suite: .retrieval, mode: .local, split: .dev, seed: 14, driverID: nil),
      dependencies: .system)
    let model = MissingQuery()
    TreasureRetrievalProbe.measure(
      .D, [corpus, corpus], model, [nil, nil], .system, false, &report)
    #expect(report.batches.count == 8)
    #expect(report.batches.allSatisfy { $0.cases.count == 150 })
    #expect(report.batches.first?.cases.first?.raw == [1])
    #expect(report.batches[1].cases.first?.issues.contains("missing") == true)
    #expect(report.batches[1].cases[1].raw == [1])
    #expect(report.batches[2].cases.first?.raw == [1])
    #expect(report.batches[2].cases.first?.issues.contains("warmup") == true)
    #expect(report.result().exitCode == 2)
    #expect(report.missingVectors == 3)
  }
}
