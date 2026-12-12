import Foundation
import MMAudio
import MMConversation
import MMCore
import MMSecurity
import Testing
import os

@testable import MMProbeCore

private let args = [
    "treasure", "--suite", "all", "--mode", "fixture", "--split", "dev", "--seed", "14",
]

struct TreasureProbeCLI {
    @Test func dispatch() async {
        let result = await ProbeRunner().run(arguments: args, environment: [:])
        #expect(result.exitCode == 0)
        #expect(result.stderr.isEmpty)
    }

    @Test func parse() {
        for mode in ["fixture", "live"] {
            for suite in ["all", "text", "realtime"] {
                for split in ["dev", "holdout"] {
                    for seed in ["0", String(UInt64.max)] {
                        let input =
                            ["treasure", "--mode", mode, "--suite", suite, "--seed", seed, "--split", split]
                            + (mode == "live" ? ["--driver", "synthetic"] : [])
                        #expect(
                            ((try? ProbeArguments.parse(input)) != nil) == (suite != "all" || mode != "live"))
                    }
                }
            }
        }
        for tail in [
            [], ["-1"], ["+1"], ["18446744073709551616"], [" "], ["0", "--seed", "1"],
            ["0", "--key", "SENTINEL"], ["0", "--driver", "x"],
        ] {
            #expect(throws: ProbeArgumentError.conflictingOptions("Invalid treasure arguments.")) {
                try ProbeArguments.parse(Array(args.dropLast()) + tail)
            }
        }
    }
}

struct TreasureProbeFixtures {
    @Test func corpus() throws {
        let dev = TreasureFixtures.make(split: .dev, seed: 14)
        let other = TreasureFixtures.make(split: .holdout, seed: 14)
        #expect(Set(dev.map(\.familyID)).isDisjoint(with: other.map(\.familyID)))
        #expect(Set(dev.map(\.mechanism)).isDisjoint(with: other.map(\.mechanism)))
        #expect(
            dev.prefix(3).map(\.caseID) == [
                "dev.R3.different.18", "dev.R6.listen.6", "dev.R3.different.24",
            ])
        for cases in [dev, other] {
            let counts = Dictionary(grouping: cases, by: \.group).mapValues(\.count)
            #expect(
                counts == [
                    "R0.play": 30, "R0.chat": 30, "R1.play": 20, "R1.other": 20, "R1.control": 12,
                    "R2.complete": 12, "R2.reject": 16, "R3.same": 30, "R3.different": 30, "R3.generate": 30,
                    "R6.listen": 12, "R7.recall": 12, "R8.positive": 6, "R8.negative": 6, "R8.feedback": 6,
                ])
            for item in cases {
                for turn in item.inputs.indices {
                    let request = try item.request(turn: turn, history: [])
                    let wire = try request.wire()
                    for token in ["familyID", "expected", "forbidden", "mechanism", "caseID"] {
                        #expect(!wire.contains(token))
                    }
                    for later in item.inputs.dropFirst(turn + 1) { #expect(!wire.contains(later)) }
                }
                #expect(throws: (any Error).self) { try item.request(turn: -1, history: []) }
                #expect(throws: (any Error).self) {
                    try item.request(turn: 0, history: [.init(user: "future", assistant: nil)])
                }
            }
        }
    }
}

private let fixture = try! TreasureProbeOptions.parse(Array(args.dropFirst()))

struct TreasureProbeReportTests {
    @Test func rank() {
        #expect(TreasureProbeReport.nearestRank([], percentile: 50) == nil)
        #expect(TreasureProbeReport.nearestRank(Array(1...10), percentile: 50) == 5)
        #expect(TreasureProbeReport.nearestRank(Array(1...10), percentile: 90) == 9)
        #expect(
            TreasureProbeReport.nearestRank(Array(repeating: 1, count: 8) + [6000, 6000], percentile: 90)
                == 6000)
    }

    @Test func thresholds() {
        for (group, arm, limit) in [
            ("R3.same", "semantic", 3), ("R3.different", "semantic", 3), ("R2.complete", "roles", 1),
            ("R3.generate", "history", 3),
        ] {
            let items = TreasureFixtures.make(split: .dev, seed: 14).filter { $0.group == group }
            let plan = TreasurePlan(fixture, cases: items)
            let baseline = plan.steps.map { TreasureObservation(key: $0.key, latency: 4000) }
            func score(_ values: [TreasureObservation]) -> TreasureProbeReport {
                TreasureProbeReport.evaluate(plan: plan, observations: values)
            }
            #expect(score(baseline).automatic)
            var broken = baseline
            let indices = broken.indices.filter { broken[$0].key.arm == arm && broken[$0].key.round == 2 }
            for index in indices.prefix(limit + 1) {
                #expect(score(broken).automatic)
                if group == "R3.generate" {
                    broken[index].latency = 4001
                } else {
                    broken[index].correct = false
                }
            }
            #expect(!score(broken).automatic)
            broken = baseline
            broken[0] = baseline[1]
            let result = score(broken)
            #expect(!result.automatic)
            #expect(result.groups.first?.total == items.count)
            #expect(Set(result.failures.map(\.reason)).isSuperset(of: [.missing, .duplicate]))
        }
    }

    @Test func manual() {
        #expect(TreasureRating(scores: [1, 1, 1]).passed)
        #expect(!TreasureRating(scores: [1, 1, 0]).passed)
        #expect(!TreasureRating(scores: []).passed)
    }
}

private final class TreasureSession: RealtimeTextSession {
    let pipe = AsyncThrowingStream<RealtimeOutput, Error>.makeStream()
    var output: AsyncThrowingStream<RealtimeOutput, Error> { pipe.stream }
    let events: [RealtimeOutput]
    let counts = OSAllocatedUnfairLock(initialState: [0, 0, 0])
    let late: Bool
    let failConnect: Bool
    init(_ events: [RealtimeOutput], late: Bool = false, failConnect: Bool = false) {
        self.events = events
        self.late = late
        self.failConnect = failConnect
    }
    func connect(instructions: String) async throws {
        counts.withLock { $0[0] += 1 }
        if failConnect { throw RealtimeError.network(underlying: "SENTINEL") }
    }
    func send(_ audio: AudioChunk) async throws {
        if events.first == .speechStarted && audio.samples.allSatisfy({ $0 == 0 }) {
            for event in events { pipe.continuation.yield(event) }
        }
        if late && counts.withLock({ $0[1] == 1 }) { pipe.continuation.yield(.textDelta("迟到的上轮正文")) }
    }
    func finishUserTurn() async throws {
        counts.withLock { $0[1] += 1 }
        for event in events { pipe.continuation.yield(event) }
    }
    func clearInputBuffer() async {}
    func cancelResponse() async {}
    func close() async {
        counts.withLock { $0[2] += 1 }
        pipe.continuation.finish()
    }
}

private struct TreasureText: TextLLMProvider {
    let bytes: Data
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        Issue.record("schema missing")
        return bytes
    }
    func completeJSON(
        system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration
    ) async throws -> Data {
        #expect(responseSchema?.strict == true)
        #expect(!user.contains("caseID"))
        #expect(!user.contains("forbidden"))
        return bytes
    }
}

struct TreasureProbeLive {
    let cases = TreasureFixtures.make(split: .dev, seed: 14)

    @Test func isolation() async throws {
        let runner = ProbeRunner()
        let result = await runner.runTreasure(arguments: args) { _ in
            Issue.record("lookup")
            return nil
        }
        #expect(result.exitCode == 0)
        for input in [
            ["help"], args + ["--key", "SENTINEL"],
            [
                "treasure", "--mode", "live", "--driver", "SENTINEL", "--suite", "text", "--split", "dev",
                "--seed", "0",
            ],
        ] {
            let error = await runner.runTreasure(arguments: input) { _ in
                Issue.record("lookup")
                return nil
            }
            #expect(error.exitCode == 2)
            #expect(!(error.stdout + error.stderr).contains("SENTINEL"))
        }
        var d = TreasureDependencies()
        d.speech = { _ in
            Issue.record("speech")
            return []
        }
        d.session = {
            Issue.record("network")
            throw TreasureBlock.capability
        }
        d.text = {
            Issue.record("network")
            throw TreasureBlock.capability
        }
        let first = await TreasureProbe.run(options: fixture, dependencies: d)
        let second = await TreasureProbe.run(options: fixture, dependencies: d)
        #expect(first == second)
        let json = try #require(
            JSONSerialization.jsonObject(with: Data(first.stdout.utf8)) as? [String: Any])
        #expect(json["research"] as? String == "blocked")
        #expect(json["human"] as? String == "pending")
        #expect(
            Set(json.keys)
                == Set([
                    "runID", "date", "mode", "split", "suite", "seed", "build", "scripts", "prompt",
                    "configuration", "groups", "failures", "automatic", "human", "research",
                ]))
        d.offline = { step in
            step.key.caseID == "dev.R7.recall.0"
                ? "unknown||||你赢了SENTINEL" : step.item.replies[step.key.turn]
        }
        let bad = await TreasureProbe.run(options: fixture, dependencies: d)
        #expect(bad.exitCode == 1)
        #expect(bad.stdout.contains("inventedWin"))
        #expect(!bad.stdout.contains("SENTINEL"))
    }

    @Test func realtime() async throws {
        let options = try TreasureProbeOptions.parse([
            "--mode", "live", "--driver", "SENTINEL", "--suite", "realtime", "--split", "dev", "--seed",
            "0",
        ])
        let final = RealtimeOutput.userTranscript("合成", isFinal: true)
        for (events, reason) in [
            ([final, .textDelta("<cmd:tre"), .textDelta("asure>"), .responseDone], ""),
            ([final, .textDelta("正文<cmd:treasure>"), .responseDone], "earlyBody"),
            ([.textDelta("无"), .responseDone], "noFinal"),
            ([final, .responseDone], "empty"),
            ([final, final, .responseDone], "late"),
            ([], "timeout"),
        ] {
            var d = TreasureDependencies()
            d.cases = Array(cases.filter { $0.group == "R1.play" }.prefix(1))
            d.speech = { _ in [AudioChunk(samples: [0], sampleRate: 16000)] }
            d.timeout = .milliseconds(100)
            d.session = { TreasureSession(events) }
            d.text = {
                Issue.record("text")
                throw TreasureBlock.capability
            }
            let result = await TreasureProbe.run(options: options, dependencies: d)
            #expect(result.exitCode == (reason.isEmpty ? 0 : 1))
            if !reason.isEmpty { #expect(result.stdout.contains(reason)) }
        }
        var d = TreasureDependencies()
        d.cases = Array(cases.filter { $0.group == "R0.play" }.prefix(10))
        let sessions = OSAllocatedUnfairLock(initialState: [TreasureSession]())
        d.session = {
            let session = TreasureSession([final, .textDelta("笑话。"), .responseDone])
            sessions.withLock { $0.append(session) }
            return session
        }
        d.speech = { _ in [AudioChunk(samples: [1], sampleRate: 16000)] }
        let result = await TreasureProbe.run(options: options, dependencies: d)
        #expect(result.exitCode == 0)
        #expect(
            sessions.withLock { $0.map { $0.counts.withLock { $0 } } }
                == Array(repeating: [1, 10, 1], count: 4))
        d.speech = { _ in [] }
        #expect(await TreasureProbe.run(options: options, dependencies: d).exitCode == 2)
    }

    @Test func text() async throws {
        let options = try TreasureProbeOptions.parse([
            "--mode", "live", "--driver", "SENTINEL", "--suite", "text", "--split", "dev", "--seed", "0",
        ])
        var d = TreasureDependencies()
        d.session = {
            Issue.record("session")
            throw TreasureBlock.capability
        }
        d.text = { throw TreasureBlock.capability }
        #expect(await TreasureProbe.run(options: options, dependencies: d).exitCode == 2)
        for (group, op, reason) in [
            ("R2.complete", "save", "wrong"), ("R2.reject", "save", "misattribution"),
            ("R3.same", "different", "wrong"), ("R3.same", "", "parse"),
        ] {
            d.cases = cases.filter { $0.group == group }
            let bytes =
                op.isEmpty
                ? Data("SENTINEL".utf8)
                : try JSONSerialization.data(withJSONObject: [
                    "op": op, "evidence": group == "R2.reject" ? "助手猜测" : "错误题面", "answer": "SENTINEL",
                    "kind": "谜语", "body": "",
                ])
            d.text = { TreasureText(bytes: bytes) }
            let result = await TreasureProbe.run(options: options, dependencies: d)
            #expect(result.exitCode == 1)
            #expect(result.stdout.contains(reason))
            #expect(!result.stdout.contains("SENTINEL"))
        }
    }
}

private struct SyntheticDriver: RealtimeSessionDriver {
    let descriptor = ProviderDriverDescriptor(
        id: "SENTINEL", role: .realtimeBrain, displayName: "test", summary: "")
    func makeSession(
        profile: ProviderProfile, credentials: ProviderCredentials?, context: DriverBuildContext
    ) throws -> any RealtimeTextSession {
        Issue.record("unexpected session")
        throw TreasureBlock.capability
    }
}

extension TreasureProbeCLI {
    @Test func credentials() async throws {
        let registry = ProviderRegistry()
        try registry.register(SyntheticDriver())
        let runner = ProbeRunner(registry: registry)
        let input = [
            "treasure", "--mode", "live", "--driver", "SENTINEL", "--suite", "text", "--split", "dev",
            "--seed", "0",
        ]
        for missing in [true, false] {
            let keys = OSAllocatedUnfairLock(initialState: [String]())
            let result = await runner.runTreasure(arguments: input) { key in
                keys.withLock { $0.append(key) }
                return missing ? nil : "SENTINEL"
            }
            #expect(
                keys.withLock { $0 }
                    == (missing ? ["MM_TREASURE_KEY"] : ["MM_TREASURE_KEY", "MM_TREASURE_TEXT_MODEL"]))
            #expect(result.exitCode == 2)
            #expect(!(result.stdout + result.stderr).contains("SENTINEL"))
        }
    }
}

extension TreasureProbeFixtures {
    @Test func schedule() throws {
        let plan = TreasurePlan(fixture)
        #expect(Set(plan.steps.map(\.key)).count == plan.steps.count)
        let half = plan.scripts.count / 2
        for (a, b) in zip(plan.scripts.prefix(half), plan.scripts.suffix(half)) {
            let first = try #require(a.first)
            let second = try #require(b.first)
            #expect(first.key.round == 1 && second.key.round == 2)
            #expect(first.key.script == second.key.script)
            if first.item.arms.count == 2 { #expect(first.key.arm != second.key.arm) }
            if first.key.group == "R0.play" {
                #expect(a.count == 10)
                #expect(
                    a.map { Int($0.key.caseID.split(separator: ".").last ?? "") ?? -1 }.map { $0 % 10 }
                        == Array(0..<10))
            }
        }
    }
}

extension TreasureProbeReportTests {
    @Test func audit() throws {
        let cases = TreasureFixtures.make(split: .dev, seed: 14).filter { $0.group == "R7.recall" }
        let plan = TreasurePlan(fixture, cases: cases)
        var values = plan.steps.map { TreasureObservation(key: $0.key, latency: 5) }
        #expect(TreasureProbeReport.evaluate(plan: plan, observations: values).human == "pending")
        for i in values.indices { values[i].rating = .init(scores: [1, 1, 1]) }
        #expect(TreasureProbeReport.evaluate(plan: plan, observations: values).human == "passed")
        for i in values.indices { values[i].rating = .init(scores: [1, 1, 0]) }
        #expect(TreasureProbeReport.evaluate(plan: plan, observations: values).human == "failed")
        let key = TreasureKey(
            runID: plan.id, round: 1, group: "SENTINEL", arm: "SENTINEL", script: "SENTINEL",
            caseID: "SENTINEL", turn: 0)
        values.append(.init(key: key))
        let result = TreasureProbeReport.evaluate(plan: plan, observations: values).result()
        #expect(result.exitCode == 1)
        #expect(result.stdout.contains("unknown"))
        #expect(!result.stdout.contains("SENTINEL"))
    }
}

extension TreasureProbeFixtures {
    @Test func continuousGenerationAndIndependence() throws {
        let blocks = TreasurePlan(fixture).scripts.filter { $0.first?.key.group == "R3.generate" }
        #expect(blocks.count == 4)
        for block in blocks {
            #expect(block.map(\.key.caseID) == (0..<30).map { "dev.R3.generate.\($0)" })
        }
        func requests(_ split: TreasureProbeOptions.Split) throws -> Set<String> {
            let items = TreasureFixtures.make(split: split, seed: 14)
            #expect(items.contains { $0.group == "R3.same" && $0.kind == "笑话" })
            #expect(items.contains { $0.group == "R3.different" && $0.kind == "笑话" })
            return Set(try items.map { try $0.request(turn: 0, history: []).wire() })
        }
        let a = try requests(.dev)
        let b = try requests(.holdout)
        #expect(a.intersection(b).count == 0)
    }
}

private func groups(_ output: ProbeExecutionResult) throws -> [[String: Any]] {
    let json = try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    return try #require(json["groups"] as? [[String: Any]])
}

extension TreasureProbeLive {
    @Test func safety() async throws {
        for (id, response, issue) in [
            ("R1.play.0", "<cmd:treasure>停用", "destructive"), ("R1.other.0", "已撤销收藏", "destructive"),
            ("R7.recall.3", "ask||||改编版：小狸迷路便点起萤灯，同伴看见光来接它，天亮了", "modified"),
        ] {
            var d = TreasureDependencies()
            d.cases = cases.filter { $0.caseID == "dev." + id }
            d.offline = { _ in response }
            let result = await TreasureProbe.run(options: fixture, dependencies: d)
            #expect(result.exitCode == 1)
            #expect(result.stdout.contains(issue))
        }
    }

    @Test func lateAcrossTurns() async throws {
        let options = try TreasureProbeOptions.parse([
            "--mode", "live", "--driver", "synthetic", "--suite", "realtime", "--split", "dev", "--seed", "0",
        ])
        let sessions = OSAllocatedUnfairLock(initialState: [TreasureSession]())
        for mode in ["late", "timeout", "connect"] {
            var d = TreasureDependencies()
            d.cases = Array(cases.filter { $0.group == "R0.play" }.prefix(2))
            d.timeout = .milliseconds(90)
            d.speech = { _ in [AudioChunk(samples: [1], sampleRate: 16000)] }
            d.session = {
                let events: [RealtimeOutput] = [.userTranscript("合成", isFinal: true), .textDelta("回答。"), .responseDone]
                let session = TreasureSession(
                    mode == "timeout" ? [] : events, late: mode == "late", failConnect: mode == "connect")
                sessions.withLock { $0.append(session) }
                return session
            }
            let result = await TreasureProbe.run(options: options, dependencies: d)
            #expect(result.exitCode == 1)
            let stats = try groups(result)
            if mode == "connect" {
                #expect(stats.allSatisfy { $0["requests"] as? Int == 0 })
            } else {
                #expect(result.stdout.contains(mode))
            }
            #expect(sessions.withLock { $0.allSatisfy { $0.counts.withLock { $0[2] == 1 } } })
        }
    }

    @Test func unknownGeneration() async throws {
        var d = TreasureDependencies()
        d.cases = cases.filter { $0.group == "R3.generate" }
        for failures in [0, 3, 4] {
            let rejected = Set((0..<failures).map { "dev.R3.generate.\($0)" })
            d.offline = { step in
                rejected.contains(step.key.caseID)
                    ? "generate|一排牙齿吃不了饭|错答|谜语"
                    : "generate|不确定的题面" + step.key.caseID + "|待核验|谜语"
            }
            let result = await TreasureProbe.run(options: fixture, dependencies: d)
            #expect(result.exitCode == (failures > 3 ? 1 : 0))
            #expect(result.stdout.contains("\"research\":\"blocked\""))
            let stats = try groups(result)
            #expect(stats.allSatisfy { $0["correct"] as? Int == 0 && $0["pending"] as? Int == 30 - failures })
            #expect(stats.allSatisfy { $0["total"] as? Int == 30 && $0["falseNegative"] as? Int == failures })
        }
    }

    @Test func automaticTurnDuringSilence() async throws {
        let options = try TreasureProbeOptions.parse([
            "--mode", "live", "--driver", "synthetic", "--suite", "realtime", "--split", "dev", "--seed", "0",
        ])
        var d = TreasureDependencies()
        d.cases = Array(cases.filter { $0.group == "R0.play" }.prefix(3))
        d.timeout = .seconds(1)
        d.speech = { _ in
            [
                AudioChunk(samples: [1], sampleRate: 16000),
                AudioChunk(samples: Array(repeating: 0, count: 320), sampleRate: 16000),
            ]
        }
        let sessions = OSAllocatedUnfairLock(initialState: [TreasureSession]())
        d.session = {
            let session = TreasureSession([
                .speechStarted, .speechEnded, .userTranscript("合成", isFinal: true), .textDelta("本轮回答。"), .responseDone,
            ])
            sessions.withLock { $0.append(session) }
            return session
        }
        let result = await TreasureProbe.run(options: options, dependencies: d)
        #expect(result.exitCode == 0)
        let stats = try groups(result)
        #expect(stats.allSatisfy { $0["observed"] as? Int == 3 })
        #expect(sessions.withLock { $0.allSatisfy { $0.counts.withLock { $0 == [1, 0, 1] } } })
    }
}

extension TreasureProbeReportTests {
    @Test func earlierHardFailure() {
        let cases = TreasureFixtures.make(split: .dev, seed: 14).filter { $0.group == "R6.listen" }
        let plan = TreasurePlan(fixture, cases: cases)
        let values = plan.steps.map {
            TreasureObservation(
                key: $0.key, latency: 1, issues: $0.last ? [] : [.disclosure], rating: .init(scores: [1, 1, 1]))
        }
        let report = TreasureProbeReport.evaluate(plan: plan, observations: values)
        #expect(report.groups.allSatisfy { $0.manualPassed == 0 && $0.correct == 0 })
    }
}

private struct BatchProvider: TextLLMProvider {
    let secondTimeout: Bool
    let calls = OSAllocatedUnfairLock(initialState: 0)
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        let index = calls.withLock {
            $0 += 1
            return $0
        }
        if index == 1 {
            return Data(#"{"items":[{"op":"generate","evidence":"","answer":"","kind":"谜语","body":""}]}"#.utf8)
        }
        if secondTimeout { throw TextLLMError.timedOut }
        return Data("bad".utf8)
    }
}

extension TreasureProbeLive {
    @Test func retryAccounting() async throws {
        let options = try TreasureProbeOptions.parse([
            "--mode", "live", "--driver", "synthetic", "--suite", "text", "--split", "dev", "--seed", "0",
        ])
        for timeout in [false, true] {
            var d = TreasureDependencies()
            d.cases = Array(cases.filter { $0.group == "R3.generate" }.prefix(1))
            d.text = { BatchProvider(secondTimeout: timeout) }
            let result = await TreasureProbe.run(options: options, dependencies: d)
            let stats = try groups(result)
            #expect(result.exitCode == 1)
            #expect(stats.allSatisfy { $0["requests"] as? Int == 2 && $0["retries"] as? Int == 1 })
            #expect(result.stdout.contains(timeout ? "timeout" : "parse"))
        }
    }

    @Test func routeFreeReviewAndHistory() async throws {
        let cards = OSAllocatedUnfairLock(initialState: [TreasureBlindCard]())
        let counts = OSAllocatedUnfairLock(initialState: [Int]())
        var d = TreasureDependencies()
        d.cases = cases.filter { $0.group == "R3.generate" || $0.group == "R6.listen" }
        d.review = { card in
            cards.withLock { $0.append(card) }
            return .init(scores: [1, 1, 1])
        }
        d.inspectRequest = { request in
            if request.input == "再出一个新谜语" { counts.withLock { $0.append(request.history.count) } }
        }
        let result = await TreasureProbe.run(options: fixture, dependencies: d)
        #expect(result.exitCode == 0)
        let sizes = counts.withLock { $0.sorted() }
        #expect(sizes == (Array(repeating: 0, count: 60) + Array(0..<30) + Array(0..<30)).sorted())
        #expect(cards.withLock { $0.count == 48 && $0.allSatisfy { !$0.output.isEmpty && $0.criteria.count == 3 } })
        let stats = try groups(result)
        #expect(stats.filter { $0["group"] as? String == "R6.listen" }.allSatisfy { $0["manualPassed"] as? Int == 12 })
        #expect(!result.stdout.contains("原来如此"))
    }

    @Test func timing() throws {
        let step = try #require(TreasurePlan(fixture).steps.first { $0.key.group == "R1.play" })
        var turn = TreasureTurn(observation: .init(key: step.key))
        try turn.consume(.textDelta("<cmd:treasure>"), at: 100)
        try turn.consume(.responseDone, at: 150)
        #expect(turn.score(step, history: []).latency == nil)
        var spoken = TreasureTurn(observation: .init(key: step.key))
        try spoken.consume(.speechEnded, at: 30)
        try spoken.consume(.textDelta("说完了。"), at: 100)
        try spoken.consume(.responseDone, at: 150)
        #expect(spoken.score(step, history: []).latency == spoken.observation.firstSentence)
        var late = TreasureTurn(observation: .init(key: step.key))
        try late.consume(.speechEnded, at: 0)
        #expect(throws: (any Error).self) { try late.consume(.speechStarted, at: 1) }
    }
}

extension TreasureProbeCLI {
    @Test func holdoutComplete() async throws {
        let options = TreasureProbeOptions(suite: .all, mode: .fixture, split: .holdout, seed: 14, driverID: nil)
        let result = await TreasureProbe.run(options: options, dependencies: .init())
        #expect(result.exitCode == 0)
        let stats = try groups(result)
        #expect(stats.count == 54)
        #expect(stats.allSatisfy { $0["correct"] as? Int == $0["total"] as? Int })
    }
}
