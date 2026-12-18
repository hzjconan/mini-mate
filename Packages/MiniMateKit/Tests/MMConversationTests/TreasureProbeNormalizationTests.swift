import Foundation
import MMCore
import Testing
@testable import MMProbeCore

struct TreasureProbeNormalizationTests {
    private typealias N = TreasureKQNormalization
    private typealias P = TreasureKQPilot
    private let args = ["treasure", "--suite", "kq-normalization", "--mode", "fixture", "--split", "dev", "--seed", "14"]

    @Test func phase5cReplayAcceptedFields() throws {
        // Recreate the sanitized, explicitly accepted synthetic run offline.
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent(
            "specs/014-treasure-box/experiments/kq-normalization-results.json"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let arms = try #require(json["fields"] as? [String: [String: [String: Any]]])
        let rows = try #require(arms["normalized"])
        let entries = try N.works.map { work -> TreasureLookup.Entry in
            let row = try #require(rows[work.id])
            let kind = try #require((row["kind"] as? String).flatMap(TreasureKind.init(rawValue:)))
            // Replay archived categories independently of the current subject-only response.
            let input = try JSONSerialization.data(withJSONObject: row.filter { $0.key == "subject" })
            let subject = try #require(TreasureLookup.subject(input))
            return .init(kind: kind, subject: subject, date: try #require(work.date))
        }
        var misses: [String] = []
        for (i, question) in N.questions.enumerated() {
            let row = try #require(rows[question.id])
            let fields = Dictionary(uniqueKeysWithValues: ["kind","time","subject"].map { ($0, row[$0] ?? NSNull()) })
            let data = try JSONSerialization.data(withJSONObject: ["query": row["status"] as? String == "skip"
                ? NSNull() as Any : fields as Any])
            let q = TreasureLookup.query(data)
            let result = q?.matches(entries, now: P.now, calendar: P.calendar).map { N.works[$0].id } ?? ["skip"]
            if result != N.expected[i] {
                #expect(result.isEmpty)
                misses.append(question.id)
            }
        }
        #expect(misses == ["Q8","Q11","Q14"])
    }

    @Test func phase5cHistoricalKeyContract() throws {
        let old = N.prompt(.normalized, query: false)
        #expect(old.contains("kind："))
        let subjectOnly = old.split(separator: "\n").filter { !$0.hasPrefix("kind：") }.joined(separator: "\n")
        #expect(TreasureLookup.subjectPrompt == subjectOnly)
        let schema = try #require(JSONSerialization.jsonObject(with: P.keySchema.schemaJSONData) as? [String: Any])
        #expect(P.keySchema.name == "kq_key_v1" && P.keySchema.strict)
        #expect(schema["required"] as? [String] == ["kind", "subject"])
        #expect(N.decode(Data(#"{"subject":"企鹅"}"#.utf8), for: N.works[0]) == .invalid)
    }

    @Test func fixtureIsBoundedAndOffline() async throws {
        let runner = ProbeRunner()
        let lookup: @Sendable (String) -> String? = { _ in
            Issue.record("Fixture accessed a credential")
            return nil
        }
        for bad in [args + ["--arms", "unknown"], args + ["--driver", "unexpected"],
                    args.map { $0 == "dev" ? "holdout" : $0 }, args.map { $0 == "14" ? "3" : $0 },
                    args.map { $0 == "fixture" ? "local" : $0 }, args.map { $0 == "kq-normalization" ? "kq-pilot" : $0 } + ["--arms", "paired"]] {
            #expect(await runner.runTreasure(arguments: bad, lookup: lookup).exitCode == 2)
        }
        for (arm, count) in [("paired", 60), ("normalized", 30)] {
            let result = await runner.runTreasure(arguments: args + ["--arms", arm], lookup: lookup)
            try #require(result.exitCode == 0)
            let report = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            #expect(report["requests"] as? Int == 0)
            #expect(report["executed"] as? Int == count)
            #expect(report["planned"] as? Int == count)
        }
    }

    @Test func representationAndOverMerging() {
        var predictions = N.gold
        let gold = N.score(predictions)
        #expect(gold.hits == 18 && gold.kExact == 12 && gold.qExact == 18)
        #expect(gold.merged.isEmpty && gold.split.isEmpty)
        predictions["A"] = .fields(.init("story", "小企鹅"))
        predictions["C"] = .fields(.init("story", "熊猫"))
        let errors = N.score(predictions)
        #expect(errors.split == ["A/B"])
        #expect(errors.merged == ["C/D"])
        #expect(errors.wrongUnique == ["Q2": "B", "Q16": "C"])
        #expect(errors.missed == ["Q1", "Q2", "Q4", "Q5", "Q16"])
        predictions["C"] = .invalid
        #expect(N.score(predictions).hits == 1)
        #expect(N.score(predictions).wrongUnique.isEmpty)
    }

    @Test func subjectMayBeAbsentFromInputButNeverCopiedToTheOriginalPilot() throws {
        let work = try #require(N.works.first { $0.id == "K" })
        let data = Data(#"{"kind":"joke","subject":"番茄"}"#.utf8)
        #expect(P.decode(data, for: work) == .invalid)
        #expect(N.decode(data, for: work) == .fields(.init("joke", "番茄")))
        let unsafe = Data(#"{"kind":"joke","subject":"SENTINEL"}"#.utf8)
        #expect(N.decode(unsafe, for: work) == .invalid)
        #expect(N.decode(Data(#"{"kind":"joke","subject":"一二三四五六七八九十一二三四五六七"}"#.utf8), for: work) == .invalid)
        #expect(N.decode(Data(#"{"query":null,"query":null}"#.utf8), for: N.questions[0]) == .invalid)
        for sample in N.works + N.questions {
            for arm in N.Arm.allCases {
                let prompt = N.prompt(arm, query: sample.date == nil)
                #expect(!prompt.contains(sample.input))
                for subject in ["企鹅", "小熊猫", "小米", "狗", "海马", "番茄", "海豚"] {
                    #expect(!prompt.contains(subject))
                }
            }
        }
    }

    @Test func controlledSubjectChangesWithFixedTypeAndDate() throws {
        // 手工改动字段的离线敏感性测试，不用它模拟或评判任一模型的真实能力。
        func changed(_ substitutions: [String: String]) throws -> N.Score {
            var fields = N.gold
            for (id, subject) in substitutions {
                let before = try #require(fields[id])
                guard case .fields(let old) = before else { throw P.Stop.invariant }
                fields[id] = .fields(.init(old.kind, subject, old.time))
            }
            return N.score(fields)
        }
        let differentNames = try changed(["F": "汪星人", "Q9": "汪星人", "K": "西红柿"])
        #expect(differentNames.hits == 15)
        #expect(differentNames.missed == ["Q8", "Q9", "Q14"])
        #expect(differentNames.wrongUnique == ["Q9": "F"])
        #expect(differentNames.split == ["E/F"])

        let sameWrongName = try changed(["C": "熊猫", "Q5": "熊猫", "G": "米", "Q10": "米"])
        #expect(sameWrongName.hits == 14)
        #expect(sameWrongName.merged == ["C/D", "G/H"])
        #expect(sameWrongName.missed == ["Q5", "Q10", "Q11", "Q16"])
        #expect(sameWrongName.wrongUnique == ["Q16": "C"])

        let sameSynonym = try changed(["K": "西红柿", "Q14": "西红柿"])
        #expect(sameSynonym.kExact == 11 && sameSynonym.qExact == 17)
        #expect(sameSynonym.hits == 18)
    }

    private actor Mock: TextLLMProvider {
        let timeoutAt: Int?
        var sent = [String]()
        init(timeoutAt: Int?) { self.timeoutAt = timeoutAt }
        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            Issue.record("Missing schema")
            throw TextLLMError.invalidResponse
        }
        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?,
                          timeout: Duration) async throws -> Data {
            let samples = N.works + N.questions
            let sample = try #require(samples.first { $0.input == user })
            let index = sent.count
            let query = sample.date == nil
            #expect(responseSchema == (query ? P.querySchema : P.keySchema))
            let originalFirst = (index / 2).isMultiple(of: 2)
            let original = originalFirst == index.isMultiple(of: 2)
            #expect(system == N.prompt(original ? .original : .normalized, query: query))
            sent.append(user)
            if timeoutAt == sent.count { throw TextLLMError.timedOut }
            return Data((query ? #"{"query":null}"# : #"{"kind":"joke","subject":"合成"}"#).utf8)
        }
    }

    @Test func oneRequestPerInputAndArm() async throws {
        let live = args.map { $0 == "fixture" ? "live" : $0 } + ["--arms", "paired", "--driver", "mock"]
        let options = try TreasureProbeOptions.parse(Array(live.dropFirst()))
        for stop in [Int?.none, 4] {
            let mock = Mock(timeoutAt: stop)
            let result = await N.run(options: options, dependencies: .init(text: { mock }))
            let sent = await mock.sent
            let expected = (N.works + N.questions).flatMap { [$0.input, $0.input] }
            #expect(sent == Array(expected.prefix(stop ?? 60)))
            #expect(result.exitCode == (stop == nil ? 0 : 2))
            #expect(!sent.contains { result.stdout.contains($0) })
            #expect(result.stdout.contains("合成"))
            let report = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            #expect(report["requests"] as? Int == sent.count)
            #expect(report["executed"] as? Int == (stop == nil ? 60 : 3))
            if stop != nil { #expect(report["stop"] as? String == "timeout") }
        }
    }
}
