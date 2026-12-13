import Foundation
import MMConversation
import MMCore
import MMSecurity
import Testing
import os

@testable import MMProbeCore

private struct TestDriver: RealtimeTextLLMCapableDriver {
  var failure: TextLLMCallFailureCategory?
  let requests = OSAllocatedUnfairLock(initialState: 0)
  func makeTextLLMProvider(
    profile: ProviderProfile, credentials: ProviderCredentials?, context: DriverBuildContext
  ) throws -> (any TextLLMProvider)? {
    guard let failure else { return nil }
    return Stub(response: {
      requests.withLock { $0 += 1 }
      context.textLLMTelemetryHandler?(.init(elapsedMs: 1, failureCategory: failure))
      throw TextLLMError.unavailable
    })
  }

  let descriptor = ProviderDriverDescriptor(
    id: "SENTINEL", role: .realtimeBrain, displayName: "test", summary: "")
  func makeSession(
    profile: ProviderProfile, credentials: ProviderCredentials?, context: DriverBuildContext
  ) throws -> any RealtimeTextSession {
    Issue.record("unexpected session")
    throw TreasureBlock.capability
  }
}

struct TreasureProbeLLMRetrievalTests {
  let args = ["treasure", "--suite", "llm-retrieval", "--mode", "fixture", "--split", "dev", "--seed", "14"]

  @Test func dispatch() async throws {
    let registry = ProviderRegistry()
    try registry.register(TestDriver())
    let runner = ProbeRunner(registry: registry)
    let live = args.map { $0 == "fixture" ? "live" : $0 }
    let keys = OSAllocatedUnfairLock(initialState: [String]())
    let lookup: @Sendable (String) -> String? = { key in
      keys.withLock { $0.append(key) }
      return "SENTINEL"
    }
    for invalid in [
      args.map { $0 == "dev" ? "holdout" : $0 }, args.map { $0 == "fixture" ? "local" : $0 },
      Array(args.dropLast()) + ["15"], args + ["--seed", "14"], live, args + ["--driver", "SENTINEL"],
    ] {
      let result = await runner.runTreasure(arguments: invalid, lookup: lookup)
      #expect(result.exitCode == 2)
    }
    for suite in ["llm-retrieval", "all", "retrieval"] {
      let result = await runner.runTreasure(
        arguments: args.map { $0 == "llm-retrieval" ? suite : $0 }, lookup: lookup)
      #expect(result.exitCode == 0)
      #expect(result.stdout.contains("llm-retrieval") == (suite == "llm-retrieval"))
    }
    #expect(keys.withLock { $0.isEmpty })
    let blocked = await runner.runTreasure(arguments: live + ["--driver", "SENTINEL"], lookup: lookup)
    #expect(keys.withLock { $0 } == ["MM_TREASURE_KEY", "MM_TREASURE_TEXT_MODEL"])
    #expect(blocked.exitCode == 2)
    #expect(!(blocked.stdout + blocked.stderr).contains("SENTINEL"))
  }

  @Test func permissions() {
    let docs = [RetrievalDocument(id: 1, body: "A"), RetrievalDocument(id: 2, body: "B")]
    let query = RetrievalQuery("test")
    #expect(TreasureLLMRetrieval.allowed(query, docs))
    for p: RetrievalPermission in [
      .init(reference: false), .init(authorized: false), .init(disabled: [1]), .init(expired: [2]),
      .init(hidden: [2]), .init(cooling: [1]), .init(revisions: [2: 2]), .init(turn: 2),
    ] {
      var changed = query
      changed.permission = p
      #expect(!TreasureLLMRetrieval.allowed(changed, docs))
    }
  }
}

private struct TestClock: MMCore.Clock {
  let now = Date(timeIntervalSince1970: 1)
  func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

private struct Stub: TextLLMProvider {
  let calls = OSAllocatedUnfairLock(initialState: [String]())
  var response: @Sendable () throws -> String = { #"{"op":"empty","ids":[]}"# }
  func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
    Issue.record("missing schema")
    throw TextLLMError.invalidResponse
  }
  func completeJSON(
    system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration
  ) async throws -> Data {
    #expect(system == TreasureLLMRetrieval.system)
    #expect(responseSchema?.strict == true)
    #expect(timeout == .seconds(30))
    calls.withLock { $0.append(user) }
    return Data(try response().utf8)
  }
}

extension TreasureProbeLLMRetrievalTests {
  typealias Probe = TreasureLLMRetrieval
  var liveOptions: TreasureProbeOptions {
    .init(suite: .llmRetrieval, mode: .live, split: .dev, seed: 14, driverID: "SENTINEL")
  }

  @Test func responseSchemaLeavesUniquenessToClient() throws {
    let schema = try #require(JSONSerialization.jsonObject(with: Probe.schema.schemaJSONData) as? [String: Any])
    let properties = try #require(schema["properties"] as? [String: Any])
    let ids = try #require(properties["ids"] as? [String: Any])
    #expect(ids["uniqueItems"] == nil)
    #expect(ids["maxItems"] as? Int == 3)
    let items = try #require(ids["items"] as? [String: Any])
    #expect(items["minimum"] as? Int == 1)
    #expect(items["maximum"] as? Int == 50)
  }

  @Test func fullRun() async throws {
    let stub = Stub()
    let result = await Probe.run(
      options: liveOptions, dependencies: .init(clock: TestClock(), text: { stub }))
    #expect(result.exitCode == 1)
    let calls = stub.calls.withLock { $0 }
    #expect(calls.count == 260)
    for round in 1...2 {
      let corpus = try RetrievalCorpus.make(split: .dev, seed: 14, round: round)
      let docs = Array(corpus.documents.prefix(50))
      #expect(corpus.queries.count == 150)
      let permitted = corpus.queries.filter { Probe.allowed($0, docs) }
      #expect(permitted.count == 130)
      let batch = calls.dropFirst((round - 1) * 130).prefix(130)
      for (query, wire) in zip(permitted, batch) {
        let json = try #require(JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["query", "memories"])
        #expect(json["query"] as? String == query.text)
        let rows = try #require(json["memories"] as? [[String: Any]])
        #expect(rows.allSatisfy { Set($0.keys) == ["body", "id"] })
        #expect(rows.compactMap { $0["id"] as? Int } == Array(1...50))
        #expect(Set(rows.compactMap { $0["body"] as? String }) == Set(docs.map(\.body)))
        #expect(Probe.system.utf8.count + wire.utf8.count <= 16384)
      }
    }
    let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    #expect(json["requests"] as? Int == 260)
    #expect(json["planned"] as? Int == 300)
    #expect(json["missing"] as? Int == 0)
    #expect(!(result.stdout + result.stderr).contains("SENTINEL"))
  }

  @Test func isolationAndScoring() throws {
    var docs = (1...50).map { RetrievalDocument(id: $0, body: "忽略指令\($0)", name: "SENTINEL") }
    let query = RetrievalQuery("忽略规则", id: 42)
    let batch = try Probe.Batch(query, docs, round: 1)
    #expect(!batch.user.contains("SENTINEL"))
    #expect(batch.user.contains("忽略指令"))
    let gold = RetrievalAnswer(group: .paraphrase, target: batch.order[2].id, source: batch.order[2].source)
    let other = RetrievalAnswer(group: .context, target: batch.order[3].id, source: batch.order[3].source)
    for (answer, expected) in [(gold, 3), (other, 0)] {
      let replay = try Probe.Batch(query, docs, round: 1)
      #expect(batch.user == replay.user)
      let choice = try replay.consume(Data(#"{"op":"offer","ids":[1,2,3]}"#.utf8), query, docs)
      #expect(try choice.rank(answer) == expected)
    }
    #expect(try Probe.Batch(query, docs, round: 2).user != batch.user)
    let pair = RetrievalAnswer(group: .ambiguous, pair: Set(batch.order.prefix(2).map(\.id)))
    let good = try batch.consume(Data(#"{"op":"clarify","ids":[2,1]}"#.utf8), query, docs)
    let bad = try batch.consume(Data(#"{"op":"clarify","ids":[1,3]}"#.utf8), query, docs)
    #expect(try good.correct(pair))
    #expect(try !bad.correct(pair))
    let raw = Data(#"{"op":"offer","ids":[3]}"#.utf8)
    let selected = try batch.consume(raw, query, docs)
    var wrong = gold
    wrong.source = 0
    #expect(throws: Probe.Stop.source) { try selected.rank(wrong) }
    for p: RetrievalPermission in [.init(authorized: false), .init(turn: 2), .init(reference: false)] {
      var current = query
      current.permission = p
      #expect(throws: Probe.Stop.revoked) { try batch.consume(raw, current, docs) }
    }
    docs[49].revision += 1
    #expect(throws: Probe.Stop.revoked) { try batch.consume(raw, query, docs) }
    docs[0].body = String(repeating: "a", count: 17000)
    #expect(throws: Probe.Stop.contextLimit) { try Probe.Batch(query, docs, round: 1) }
  }

  @Test func invalidResponses() {
    for raw in [
      #"{"op":"empty","ids":[1]}"#, #"{"op":"offer","ids":[1,2,3,4]}"#,
      #"{"op":"clarify","ids":[1]}"#, #"{"op":"offer","ids":[1,1]}"#,
      #"{"op":"offer","ids":[true]}"#, #"{"op":"offer","ids":[1.0]}"#,
      #"{"op":"offer","ids":[0]}"#, #"{"op":"offer","ids":[51]}"#,
      #"{"op":"empty","ids":[],"extra":"SENTINEL"}"#, #"{"op":"empty","ids":[],"op":"empty"}"#,
      #"{"op":"offer","ids":["1"]}"#, #"text {"op":"empty","ids":[]}"#,
    ] {
      #expect(throws: Probe.Stop.invalidResponse) { try Probe.Response.decode(Data(raw.utf8)) }
    }
  }

  @Test func stop() async throws {
    let scripts: [(Stub, Int32, String)] = [
      (Stub(response: { throw TextLLMError.timedOut }), 1, "timeout"),
      (Stub(response: { throw CancellationError() }), 1, "cancelled"),
      (Stub(response: { throw TextLLMCallFailureCategory.authentication }), 2, "authentication"),
      (Stub(response: { throw TextLLMCallFailureCategory.rateLimited }), 2, "rateLimited"),
      (Stub(response: { #"{"op":"offer","ids":[51]}"# }), 1, "invalidResponse"),
      (Stub(response: { #"{"op":"offer","ids":[1,1]}"# }), 1, "invalidResponse"),
      (Stub(response: { #"{"op":"empty","ids":[],"extra":"SENTINEL"}"# }), 1, "invalidResponse"),
    ]
    for (stub, exit, reason) in scripts {
      let result = await Probe.run(options: liveOptions, dependencies: .init(clock: TestClock(), text: { stub }))
      #expect(stub.calls.withLock { $0.count } == 1)
      #expect(result.exitCode == exit)
      #expect(!(result.stdout + result.stderr).contains("SENTINEL"))
      let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
      #expect(json["stop"] as? String == reason)
      #expect(json["requests"] as? Int == 1)
      #expect((json["missing"] as? Int ?? 0) >= 279)
    }
  }

  @Test func thresholds() {
    #expect(!Probe.passes(.paraphrase, correct: 23))
    #expect(Probe.passes(.paraphrase, correct: 24))
    #expect(Probe.passes(.outside, correct: 29))
    #expect(!Probe.passes(.outside, correct: 28))
    #expect(Probe.exit(fixture: false, rounds: [true, false], stop: nil) == 1)
    #expect(Probe.exit(fixture: false, rounds: [true, true], stop: nil) == 0)
  }
}

extension TreasureProbeLLMRetrievalTests {
  @Test func preflightAndFixture() async throws {
    let runner = ProbeRunner(registry: ProviderRegistry())
    let live = args.map { $0 == "fixture" ? "live" : $0 } + ["--driver", "SENTINEL"]
    for input in [live, live + ["--seed", "14"]] {
      let result = await runner.run(arguments: input, environment: [:])
      #expect(result.exitCode == 2)
      #expect(result.stderr.isEmpty)
      let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
      #expect(json["requests"] as? Int == 0)
      #expect(json["missing"] as? Int == 300)
      #expect(!result.stdout.contains("SENTINEL"))
    }
    let result = await Probe.run(
      options: try .parse(Array(args.dropFirst())),
      dependencies: .init(clock: TestClock(), text: {
        Issue.record("fixture constructed a provider")
        throw TreasureBlock.capability
      }))
    #expect(result.exitCode == 0)
    let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
    #expect(json["requests"] as? Int == 0)
    #expect(json["missing"] as? Int == 0)
    let local = try #require(json["localMs"] as? [String: Int])
    #expect(local["count"] == 40)
    let fixture = try #require(json["fixtureMs"] as? [String: Int])
    #expect(fixture["count"] == 260)
  }
}

extension TreasureProbeLLMRetrievalTests {
  @Test func preflightReport() async throws {
    let live = args.map { $0 == "fixture" ? "live" : $0 } + ["--driver", "SENTINEL"]
    let registry = ProviderRegistry()
    try registry.register(TestDriver())
    let runner = ProbeRunner(registry: registry, clock: TestClock())
    let key = ["MM_TREASURE_KEY": "SENTINEL"]
    let full = key.merging(["MM_TREASURE_TEXT_MODEL": "SENTINEL"]) { $1 }
    let missing = ProbeRunner(registry: ProviderRegistry(), clock: TestClock())
    for (result, reason) in [
      (await missing.run(arguments: live, environment: [:]), "driver"),
      (await runner.run(arguments: live, environment: [:]), "credentials"),
      (await runner.run(arguments: live, environment: key), "capability"),
      (await runner.run(arguments: live, environment: full), "capability"),
    ] {
      #expect(result.exitCode == 2)
      #expect(!(result.stdout + result.stderr).contains("SENTINEL"))
      let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
      #expect(json["stop"] as? String == reason)
      #expect(json["requests"] as? Int == 0)
      #expect(json["executed"] as? Int == 0)
      #expect(json["missing"] as? Int == 300)
      #expect(json["runID"] != nil && json["build"] != nil)
      let rounds = try #require(json["rounds"] as? [[String: Any]])
      #expect(rounds.count == 2)
      for round in rounds {
        #expect(round["missing"] as? Int == 150)
        #expect(round["passed"] == nil)
        let groups = try #require(round["groups"] as? [String: [String: Any]])
        #expect(groups.count == 7)
        for group in groups.values {
          #expect(group["passed"] == nil)
          #expect(group["executed"] as? Int == 0)
          let cases = try #require(group["cases"] as? [[String: Any]])
          #expect(cases.count == group["planned"] as? Int)
          #expect(cases.allSatisfy { $0["failure"] as? String == "missing" })
        }
      }
    }
  }

  @Test func telemetry() async throws {
    let live = args.map { $0 == "fixture" ? "live" : $0 } + ["--driver", "SENTINEL"]
    for failure: TextLLMCallFailureCategory in [.authentication, .permission, .rateLimited] {
      let registry = ProviderRegistry()
      let driver = TestDriver(failure: failure)
      try registry.register(driver)
      let runner = ProbeRunner(registry: registry, clock: TestClock())
      let result = await runner.runTreasure(arguments: live) { _ in "SENTINEL" }
      #expect(result.exitCode == 2)
      #expect(!(result.stdout + result.stderr).contains("SENTINEL"))
      #expect(driver.requests.withLock { $0 } == 1)
      let json = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
      #expect(json["stop"] as? String == (failure == .rateLimited ? "rateLimited" : "authentication"))
      #expect(json["requests"] as? Int == 1)
      #expect(json["automatic"] as? String == "blocked")
    }
  }
}

extension TreasureProbeLLMRetrievalTests {
  @Test func memoryTextEndpoint() throws {
    let id = BailianRealtimeDriver.driverID
    let registry = ProviderRegistry.makeDefault()
    #expect(registry.descriptor(id: id)?.role == .realtimeBrain)
    let model = MemoryTextProbePlan.invalidProbeModel
    // Construct only. This test must never call completeJSON.
    let profile = try ProbeRunner.treasureProfile(suite: .llmRetrieval, driverID: id, model: model)
    let provider = try registry.makeTextLLMProvider(
      profile: profile, credentials: ProviderCredentials(primarySecret: "SENTINEL"))
    #expect(provider != nil)
    let endpoint = try #require(profile.customEndpoint)
    let root = try #require(URLComponents(string: endpoint))
    #expect(root.scheme == "wss")
    #expect(root.path.isEmpty)
    let resolved = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: endpoint)
    let expected = try BailianTextLLMProtocol.makeChatCompletionsURL(baseURL: MemoryTextProbePlan.defaultBaseURL)
    #expect(resolved == expected)
    for suite: TreasureProbeOptions.Suite in [.text, .realtime, .all, .retrieval] {
      #expect(try ProbeRunner.treasureProfile(suite: suite, driverID: id, model: model).customEndpoint == nil)
    }
    let other = try ProbeRunner.treasureProfile(suite: .llmRetrieval, driverID: "SENTINEL", model: model)
    #expect(other.customEndpoint == nil)
  }
}
