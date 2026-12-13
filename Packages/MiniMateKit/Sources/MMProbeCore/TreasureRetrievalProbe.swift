import Darwin
import Foundation

struct RetrievalDependencies {
  var id = UUID(), date = Date()
  var now: () -> Int = { Int(DispatchTime.now().uptimeNanoseconds / 1000) }
  var resident: () -> Int? = {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let status = withUnsafeMutablePointer(to: &info) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    return status == KERN_SUCCESS ? Int(info.resident_size) : nil
  }
  var load: () -> EmbeddingLoader = EmbeddingLoader.system
  var progress: (String) -> Void = { stage in
    #if os(macOS)
      FileHandle.standardError.write(Data(("R9 " + stage + "\n").utf8))
    #endif
  }
  var forceOff = false
  var calibrate: ([ObservationR9], Bool) -> RetrievalParameters = Calibration.choose
  static var system: Self { Self() }
}

enum TreasureRetrievalProbe {
  static func run(options: TreasureProbeOptions, dependencies d: RetrievalDependencies = .system)
    async -> ProbeExecutionResult
  {
    var report = RetrievalReport(options: options, dependencies: d)
    if options.mode == .fixture {
      report.batches = [.fixture()]
      return report.result()
    }
    report.frozen = Frozen.matches(options.seed)
    if options.split == .holdout && !report.frozen {
      report.blocked = ["freeze"]
      return report.result()
    }
    do {
      let corpora = try (1...2).map {
        try RetrievalCorpus.make(split: options.split, seed: options.seed, round: $0)
      }
      var model: (any RetrievalEmbedding)?
      var prepared = [DocumentVectors?](repeating: nil, count: corpora.count)
      for route in RetrievalRoute.allCases where !d.forceOff || route == .EOff {
        d.progress(route.rawValue)
        if route == .D {
          let start = d.now()
          let loader = d.load()
          report.loadUS = d.now() - start
          report.attempts = loader.attempts
          report.retries = max(0, loader.attempts.count - 1)
          model = loader.model
          report.revision = model?.revision
          report.dimension = model?.dimension
          if report.frozen
            && (model?.revision != Frozen.revision || model?.dimension != Frozen.dimension)
          {
            report.blocked.append("revision")
            model = nil
          }
        }
        if route == .D, let model {
          for i in corpora.indices {
            d.progress("encode-\(i+1)")
            let start = d.now()
            // A bad field must not block an unrelated route. In that case,
            // let individual routes attempt only their required fields.
            do { prepared[i] = try DocumentVectors(corpora[i].documents, model) } catch {
              report.missingVectors += 1
              report.blocked.append("document")
            }
            report.documentEncodingUS.append(d.now() - start)
          }
        }
        if route.vector && model == nil {
          report.missingVectors += 1
          report.blocked.append(route.rawValue)
          continue
        }
        measure(route, corpora, model, prepared, d, options.split == .dev, &report)
      }
      if options.split == .dev {
        do { report.pilot = try RetrievalPilot.run(model) } catch {
          report.pilot = try RetrievalPilot.run(nil)
          report.blocked.append("pilot")
        }
      }
    } catch { report.blocked.append("corpus") }
    return report.result()
  }

  static func measure(
    _ route: RetrievalRoute, _ corpora: [RetrievalCorpus], _ model: (any RetrievalEmbedding)?,
    _ prepared: [DocumentVectors?], _ d: RetrievalDependencies, _ dev: Bool,
    _ report: inout RetrievalReport
  ) {
    var batches = [(RetrievalBatch, [ObservationR9])]()
    for (i, corpus) in corpora.enumerated() {
      for size in RetrievalCorpus.sizes {
        var batch = RetrievalBatch(route: route, round: i + 1, size: size)
        let rows: [ObservationR9]
        do {
          rows = try autoreleasepool {
            try benchmark(
              corpus, route, size, model, prepared[i], d,
              report.frozen ? Frozen.parameters : [:], &batch.resources)
          }
          if route.vector {
            let failures = rows.reduce(0) {
              $0 + ($1.us == nil ? 1 : 0) + ($1.warmupFailed ? 1 : 0)
            }
            if failures > 0 {
              report.missingVectors += failures
              report.blocked.append(route.rawValue + "-query")
            }
          }
        } catch {
          // Isolate a build/load failure to this cell. Its denominator remains intact.
          if case RetrievalError.vector = error {
            report.missingVectors += 1
            report.blocked.append(route.rawValue + "-vector")
          } else {
            report.blocked.append(route.rawValue + "-index")
          }
          rows = corpus.queries.map {
            ObservationR9(query: $0, answer: corpus.answers[$0.caseID]!, decision: .init(), us: nil)
          }
        }
        let res = batch.resources
        if res.baseline == nil || res.loaded == nil || res.hot == nil {
          report.blocked.append(route.rawValue + "-resident")
        }
        if [res.baseline, res.loaded, res.hot].compactMap({ $0 }).contains(where: {
          $0 >= 1_500_000_000
        }) {
          report.blocked.append(route.rawValue + "-budget")
        }
        batches.append((batch, rows))
      }
    }
    for intent in RetrievalIntent.allCases {
      let key = Calibration.key(route, intent)
      // A standalone EOff run has no preceding E batch to supply shared parameters.
      let standaloneEOff = route == .EOff && !report.frozen && report.parameters[key] == nil
      if dev && (route == route.base || standaloneEOff) {
        let rows = batches.flatMap { $0.1 }.filter { $0.query.intent == intent }
        let p = d.calibrate(rows, route.weighted)
        // Audit changes against the original freeze without silently replacing its values.
        report.parameters[key] = report.frozen ? Frozen.parameters[key] : p
        if report.frozen && p != Frozen.parameters[key] {
          report.calibrationDrift[key] = p
          report.blocked.append(key + "-drift")
        }
      } else if report.parameters[key] == nil && report.frozen {
        report.parameters[key] = Frozen.parameters[key]
      }
    }
    for (var batch, rows) in batches {
      batch.score(
        rows.map { row in
          var x = row
          let p =
            report.parameters[Calibration.key(route, row.query.intent)] ?? RetrievalParameters()
          let hits =
            route.weighted ? RetrievalIndex.weight(row.decision.raw, p.w) : row.decision.raw
          x.decision = RetrievalDecision(hits, x.query, p)
          return x
        })
      if route == .F,
        let e = report.batches.first(where: {
          $0.route == .E && $0.round == batch.round && $0.size == batch.size
        })
      {
        batch.vectorGain = batch.passed && batch.gate.improves(e.gate)
      }
      report.batches.append(batch)
    }
  }

  private static func benchmark(
    _ corpus: RetrievalCorpus, _ route: RetrievalRoute, _ size: Int,
    _ model: (any RetrievalEmbedding)?, _ prepared: DocumentVectors?, _ d: RetrievalDependencies,
    _ parameters: [String: RetrievalParameters], _ r: inout Resources
  ) throws -> [ObservationR9] {
    let docs = Array(corpus.documents.prefix(size))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("index")
    r.baseline = d.resident()
    var start = d.now()
    do {
      var index = try RetrievalIndex(
        documents: docs, route: route, embedding: model, prepared: prepared)
      r.buildUS = d.now() - start
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      let data = try encoder.encode(index.storage)
      r.indexBytes = data.count
      try data.write(to: file)
      var extra = RetrievalDocument(id: 5001, body: "车站改签", name: "候车")
      start = d.now()
      try index.upsert(extra)
      r.addUS = d.now() - start
      extra.revision += 1
      extra.body = "车站退票"
      start = d.now()
      try index.upsert(extra)
      r.correctUS = d.now() - start
      start = d.now()
      let rebuilt = try RetrievalIndex(
        documents: docs + [extra], route: route, embedding: model, prepared: prepared)
      r.rebuildUS = d.now() - start
      guard rebuilt.storage == index.storage else { throw RetrievalError.inconsistent }
    }
    start = d.now()
    var index = try RetrievalIndex(documents: [], route: route, embedding: model)
    index.storage = try PropertyListDecoder().decode(
      RetrievalIndex.Storage.self, from: Data(contentsOf: file))
    r.readUS = d.now() - start
    r.loaded = d.resident()
    if let a = r.baseline, let b = r.loaded { r.loadDelta = b - a }
    var warmupFailures = Set<Int>()
    for (i, q) in corpus.queries.enumerated() {
      start = d.now()
      do {
        _ = try index.search(
          q, parameters: parameters[Calibration.key(route, q.intent)] ?? .init())
      } catch {
        warmupFailures.insert(q.caseID)
      }
      if i == 0 { r.firstUS = d.now() - start }
    }
    var records = [ObservationR9]()
    for q in corpus.queries {
      start = d.now()
      let decision = try? index.search(
        q, parameters: parameters[Calibration.key(route, q.intent)] ?? .init())
      let elapsed = d.now() - start
      records.append(
        .init(
          query: q, answer: corpus.answers[q.caseID]!, decision: decision ?? .init(),
          us: decision == nil ? nil : elapsed, warmupFailed: warmupFailures.contains(q.caseID)))
    }
    r.hot = d.resident()
    if let a = r.baseline, let b = r.hot { r.hotDelta = b - a }
    return records
  }
}
