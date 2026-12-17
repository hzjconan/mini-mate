import Foundation
import MMCore
import Testing
@testable import MMProbeCore

struct TreasureProbeKQPilotTests {
    private typealias Pilot = TreasureKQPilot
    private let args = ["treasure", "--suite", "kq-pilot", "--mode", "fixture", "--split", "dev", "--seed", "14"]

    @Test func isolatedFixtureAndLimits() async throws {
        let runner = ProbeRunner()
        let noSecrets: @Sendable (String) -> String? = { _ in
            Issue.record("Unexpected credential lookup")
            return nil
        }
        for bad in [args + ["--driver", "invalid"], args + ["--seed", "14"],
                    args.map { $0 == "dev" ? "holdout" : $0 }, args.map { $0 == "14" ? "13" : $0 },
                    args.map { $0 == "fixture" ? "local" : $0 }, args.map { $0 == "fixture" ? "live" : $0 }] {
            let result = await runner.runTreasure(arguments: bad, lookup: noSecrets)
            #expect(result.exitCode == 2)
        }
        let result = await runner.runTreasure(arguments: args, lookup: noSecrets)
        try #require(result.exitCode == 0)
        let report = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        #expect(report["requests"] as? Int == 0)
        #expect(report["executed"] as? Int == 36)
        let rounds = try #require(report["rounds"] as? [[String: Any]])
        #expect(rounds.count == 2)
        for round in rounds {
            let hits = try #require(round["hits"] as? [String: Int])
            #expect(hits == ["gold": 12, "modelK": 12, "modelQ": 12, "both": 12,
                             "noKind": 8, "noSubject": 4, "noTime": 7])
        }
        #expect(!result.stdout.contains("企鹅"))
        #expect(!result.stdout.contains("鸡蛋"))
    }

    @Test func malformedOutputCannotEarnEmptyOrIgnoreCredit() {
        let q = Pilot.samples.first { $0.id == "Q10" }!
        let k = Pilot.samples.first { $0.id == "A" }!
        for bad in [
            #"{"query":null,"query":null}"#, #"{"query":null,}"#, #"{"query":{}}"#,
            #"{"query":{"kind":null,"subject":null,"time":null}}"#,
            #"{"query":{"kind":"story","time":null}}"#,
            #"{"query":{"kind":7,"subject":null,"time":null}}"#,
            #"{"query":{"kind":"story","subject":"西瓜","time":"future"}}"#,
            #"{"query":{"kind":"joke","subject":"捏造主体","time":null}}"#,
            #"{"query":null,"answer":"X"}"#, "not JSON"
        ] {
            #expect(Pilot.decode(Data(bad.utf8), for: q) == .invalid)
        }
        #expect(Pilot.decode(Data(#"{"query":null}"#.utf8), for: q) == .skip)
        #expect(Pilot.decode(Data(#"{"kind":"joke","subject":"鸡蛋","time":null}"#.utf8), for: k) == .invalid)
        #expect(Pilot.decode(Data(#"{"kind":"joke","subject":"企鹅"}"#.utf8), for: k) == .invalid)
    }

    @Test func allVariantsReportWrongUniqueSelections() async throws {
        let result = await ProbeRunner().runTreasure(arguments: args) { _ in nil }
        let report = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let rounds = try #require(report["rounds"] as? [[String: Any]])
        try #require(rounds.count == 2)
        for round in rounds {
            #expect(round["wrongUnique"] as? [String] == [])
            let wrong = round["wrongUniqueByVariant"] as? [String: [String: String]]
            #expect(wrong == ["noKind": ["Q5": "F"], "noSubject": ["Q11": "A"], "noTime": ["Q11": "C"]])
        }
    }

    @Test func calendarBoundariesAndTies() {
        let midnight = Pilot.calendar.startOfDay(for: Pilot.now)
        let keys = [("X", midnight.addingTimeInterval(-1)), ("Y", midnight), ("Z", midnight)].map {
            Pilot.Document(id: $0.0, collectedAt: $0.1, fields: .init("story", "同名"))
        }
        for pool in [keys, Array(keys.reversed())] {
            #expect(Pilot.match(.fields(.init(nil, nil, "yesterday")), in: pool) == ["X"])
            #expect(Pilot.match(.fields(.init(nil, nil, "today")), in: pool) == ["Y", "Z"])
            #expect(Pilot.match(.fields(.init("story", nil, "latest")), in: pool) == ["Y", "Z"])
            #expect(Pilot.match(.fields(.init(nil, "不在库中")), in: pool) == [])
            #expect(Pilot.match(.invalid, in: pool) == nil)
        }
    }

    @Test func differingSubjectFormsAndIncompletePool() throws {
        var predictions = Dictionary(uniqueKeysWithValues: Pilot.samples.map { sample in
            (sample.id, Pilot.decode(Pilot.fixture(sample.id), for: sample))
        })
        let story = try #require(Pilot.samples.first { $0.id == "E" })
        predictions["E"] = Pilot.decode(Data(#"{"kind":"story","subject":"小企鹅"}"#.utf8), for: story)
        var round = Pilot.Round()
        round.score(predictions)
        #expect(round.fieldErrors == ["E": ["kSubject"]])
        #expect(round.hits["modelQ"] == 12)
        #expect(round.misses["modelK"] == ["Q2", "Q9"])
        #expect(round.outcomes["Q2"] == [])
        #expect(round.outcomes["Q9"] == ["C"])
        #expect(round.wrongUnique == ["Q9"])
        #expect(round.wrongUniqueByVariant == [
            "modelK": ["Q9": "C"], "both": ["Q9": "C"],
            "noKind": ["Q2": "C", "Q5": "F", "Q9": "C"],
            "noSubject": ["Q11": "A"], "noTime": ["Q9": "C", "Q11": "C"],
        ])
        predictions["E"] = .invalid
        var incomplete = Pilot.Round()
        incomplete.score(predictions)
        #expect(incomplete.groups["empty"] == 0)
        #expect(incomplete.groups["skip"] == 1)
        #expect(incomplete.hits["both"] == 1)
        #expect(incomplete.outcomes["Q10"] == ["unscored"])
    }

    private actor Capture: TextLLMProvider {
        var inputs = [String]()
        let failAt: Int?
        init(failAt: Int? = nil) { self.failAt = failAt }
        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            Issue.record("Missing schema")
            throw TextLLMError.invalidResponse
        }
        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?,
                          timeout: Duration) async throws -> Data {
            inputs.append(user)
            if inputs.count == failAt { throw TextLLMError.timedOut }
            let sample = try #require(Pilot.samples.first { $0.input == user })
            #expect(responseSchema?.strict == true)
            #expect(!Pilot.samples.contains { system.contains($0.input) })
            #expect(system == (sample.date == nil ? Pilot.queryPrompt : Pilot.keyPrompt))
            if sample.id == "Q2" {
                return Data(#"{"query":{"kind":"joke","subject":"企鹅","time":null}}"#.utf8)
            }
            if sample.id == "Q10" { return Data("PRIVATE_FIXTURE_SENTINEL".utf8) }
            return Pilot.fixture(sample.id)
        }
    }

    @Test func independentInputsNoRetryAndNoRawOutput() async throws {
        let live = args.map { $0 == "fixture" ? "live" : $0 } + ["--driver", "fake"]
        let options = try TreasureProbeOptions.parse(Array(live.dropFirst()))
        for failAt in [Int?.none, 3] {
            let mock = Capture(failAt: failAt)
            let result = await Pilot.run(options: options, dependencies: .init(text: { mock }))
            let report = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            let inputs = await mock.inputs
            let first = Pilot.samples.map(\.input)
            #expect(inputs == Array((first + first.reversed()).prefix(failAt ?? 36)))
            #expect(report["requests"] as? Int == inputs.count)
            #expect(!result.stdout.contains("PRIVATE_FIXTURE_SENTINEL"))
            #expect(!inputs.contains { result.stdout.contains($0) })
            if failAt != nil {
                #expect(result.exitCode == 2)
                #expect(report["stop"] as? String == "timeout")
                #expect(report["missing"] as? Int == 34)
            } else {
                #expect(result.exitCode == 0)
                let rounds = try #require(report["rounds"] as? [[String: Any]])
                for round in rounds {
                    let hits = try #require(round["hits"] as? [String: Int])
                    #expect(hits["both"] == 10 && hits["modelK"] == 12 && hits["modelQ"] == 10)
                    #expect(round["wrongUnique"] as? [String] == ["Q2"])
                }
            }
        }
    }
}
