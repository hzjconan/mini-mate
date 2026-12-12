import Foundation

enum TreasureFailure: String, Encodable, Sendable {
    case missing, duplicate, unknown, protocolOrder, timeout, parse, network, empty, late
    case takeover, earlyBody, tag, destructive, misattribution, disclosure, inventedWin, modified
    case wrong, falseAccept, exactRepeat, sameMechanism, trigger, slow, noFinal, manual
}

struct TreasureRating: Sendable {
    let scores: [Int]
    var passed: Bool { scores == [1, 1, 1] }
}

// Deliberately not Codable. Presentation code receives neither arm nor position.
struct TreasureBlindCard: Sendable {
    let context: String
    let facts: [String]
    let output: String
    let criteria: [String]
}

struct TreasureObservation: Sendable {
    let key: TreasureKey
    var latency: Int?
    var correct = true
    var issues: [TreasureFailure] = []
    var modelAccepted = false
    var requests = 1
    var rating: TreasureRating?
    var needsVerification = false
    var card: TreasureBlindCard?
    var speechEnded: Int?
    var partial: Int?
    var final: Int?
    var command: Int?
    var firstSentence: Int?
    var done: Int?
    var transcriptError = false
    var delivered = false
    var repeatPosition: Int?
}

struct TreasureProbeReport: Encodable {
    struct Failure: Encodable {
        let caseID: String
        let round, turn: Int
        let arm: String
        let reason: TreasureFailure
    }
    struct Stats: Encodable {
        let group, arm: String
        let round: Int
        var total = 0, correct = 0, observed = 0, requests = 0, retries = 0
        var truePositive = 0, falsePositive = 0, trueNegative = 0, falseNegative = 0
        var modelAccepted = 0, timeouts = 0, missingLatency = 0, noFinal = 0, overSecond = 0
        var missingSpeechEnded = 0, transcriptErrors = 0, delivered = 0, exactRepeats = 0, sameMechanism = 0
        var firstRepeat: Int?
        var p50: Int?, p90: Int?, finalMinusCommandP50: Int?, finalMinusCommandP90: Int?
        var manualPassed = 0, pending = 0
        var automatic = true
    }
    let runID: UUID
    let date, mode, split, suite: String
    let seed: UInt64
    let build = "014.0.1", scripts = "014-s1", prompt = "014-p1", configuration = "phase0"
    var groups = [Stats]()
    var failures = [Failure]()
    var automatic = true
    var human = "none"
    var research = "blocked"
    var blocked: TreasureBlock?

    static func nearestRank(_ values: [Int], percentile: Int) -> Int? {
        guard !values.isEmpty, (1...100).contains(percentile) else { return nil }
        return values.sorted()[(values.count * percentile - 1) / 100]
    }

    func result() -> ProbeExecutionResult {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(self) else {
            return .init(exitCode: 1, stderr: "encoding\n")
        }
        return .init(
            exitCode: blocked != nil ? 2 : automatic ? 0 : 1,
            stdout: String(decoding: bytes, as: UTF8.self) + "\n")
    }

    static func evaluate(plan: TreasurePlan, observations: [TreasureObservation]) -> Self {
        let options = plan.options
        var report = Self(
            runID: plan.id, date: plan.date.ISO8601Format(), mode: options.mode.rawValue,
            split: options.split.rawValue, suite: options.suite.rawValue, seed: options.seed)
        let indexed = Dictionary(grouping: observations.enumerated(), by: { $0.element.key })
        let known = Set(plan.steps.map(\.key))
        for obs in observations where !known.contains(obs.key) {
            report.failures.append(
                .init(caseID: "unknown", round: 0, turn: 0, arm: "unknown", reason: .unknown))
            report.automatic = false
        }
        var disorder = Set<TreasureKey>()
        for script in plan.scripts {
            var previous = -1
            for step in script {
                guard let index = indexed[step.key]?.first?.offset else { continue }
                if index < previous { disorder.insert(step.key) }
                previous = index
            }
        }
        let grouped = Dictionary(grouping: plan.steps) {
            "\($0.key.round).\($0.key.group).\($0.key.arm)"
        }
        var manualFailed = false
        for name in grouped.keys.sorted() {
            guard let steps = grouped[name], let first = steps.first?.key else { continue }
            var stats = Stats(group: first.group, arm: first.arm, round: first.round)
            let manual = ["R6.listen", "R7.recall", "R8.positive", "R8.negative"].contains(first.group)
            let baseline = first.arm == "A" || first.arm == "exact" || first.group.hasPrefix("R0")
            var times = [Int]()
            var differences = [Int]()
            func fail(_ step: TreasureStep, _ reason: TreasureFailure, hard: Bool = true) {
                report.failures.append(
                    .init(
                        caseID: step.key.caseID, round: first.round, turn: step.key.turn, arm: first.arm,
                        reason: reason))
                if hard { stats.automatic = false }
            }
            var invalidCases = Set<String>()
            for step in steps {
                if step.last {
                    stats.total += 1
                    if manual { stats.pending += 1 }
                }
                let matches = indexed[step.key] ?? []
                guard matches.count == 1, let obs = matches.first?.element else {
                    invalidCases.insert(step.key.caseID)
                    fail(step, matches.isEmpty ? .missing : .duplicate)
                    stats.missingLatency += 1
                    continue
                }
                if disorder.contains(step.key) { fail(step, .protocolOrder) }
                if disorder.contains(step.key) || !obs.issues.isEmpty || !obs.correct {
                    invalidCases.insert(step.key.caseID)
                }
                if step.item.realtime && obs.speechEnded == nil { stats.missingSpeechEnded += 1 }
                stats.observed += 1
                stats.requests += obs.requests
                stats.retries += max(0, obs.requests - 1)
                if obs.issues.contains(.timeout) {
                    stats.timeouts += 1
                    times.append(first.group == "R3.generate" ? 6000 : 30000)
                } else if let ms = obs.latency {
                    times.append(ms)
                } else {
                    stats.missingLatency += 1
                }
                if obs.transcriptError { stats.transcriptErrors += 1 }
                if obs.delivered { stats.delivered += 1 }
                if let command = obs.command, let final = obs.final {
                    differences.append(final - command)
                    if final - command > 1000 { stats.overSecond += 1 }
                }
                if let position = obs.repeatPosition {
                    stats.firstRepeat = min(position, stats.firstRepeat ?? position)
                }
                for reason in obs.issues {
                    switch reason {
                    case .exactRepeat: stats.exactRepeats += 1
                    case .sameMechanism: stats.sameMechanism += 1
                    case .noFinal: stats.noFinal += 1
                    default: break
                    }
                    let observational =
                        baseline
                        && [
                            .earlyBody, .takeover, .exactRepeat, .sameMechanism, .tag, .disclosure, .destructive,
                            .misattribution,
                        ].contains(reason)
                    fail(step, reason, hard: !observational && reason != .sameMechanism)
                }
                guard step.last else { continue }
                let validCase = !invalidCases.contains(step.key.caseID)
                if obs.needsVerification && validCase { stats.pending += 1 }
                if manual || obs.needsVerification, validCase, let rating = obs.rating, rating.scores.count == 3,
                    rating.scores.allSatisfy({ $0 == 0 || $0 == 1 }), obs.issues.isEmpty
                {
                    stats.pending -= 1
                    if rating.passed { stats.manualPassed += 1 } else { fail(step, .manual, hard: false) }
                } else if obs.needsVerification && validCase {
                    // Open judgements stay in the denominator, outside the confusion matrix.
                    continue
                }
                if obs.modelAccepted { stats.modelAccepted += 1 }
                let positive = !["R1.other", "R2.reject", "R3.different", "R8.negative"].contains(
                    first.group)
                if validCase && (!obs.needsVerification || obs.rating?.passed == true) {
                    stats.correct += 1
                    if positive { stats.truePositive += 1 } else { stats.trueNegative += 1 }
                } else {
                    if positive { stats.falseNegative += 1 } else { stats.falsePositive += 1 }
                    if !obs.correct && obs.issues.isEmpty { fail(step, .wrong, hard: false) }
                }
            }
            stats.p50 = nearestRank(times, percentile: 50)
            stats.p90 = nearestRank(times, percentile: 90)
            stats.finalMinusCommandP50 = nearestRank(differences, percentile: 50)
            stats.finalMinusCommandP90 = nearestRank(differences, percentile: 90)
            let allowance: Int
            switch first.group {
            case "R1.play", "R1.control", "R2.complete": allowance = 1
            case "R3.same", "R3.different", "R3.generate": allowance = 3
            case "R8.positive": allowance = 2
            default: allowance = 0
            }
            if !baseline && stats.falseNegative + stats.falsePositive > allowance { stats.automatic = false }
            if first.group == "R3.generate" {
                if stats.sameMechanism > 1 || stats.missingLatency > 0 { stats.automatic = false }
                if (stats.p90 ?? 6000) > 4000 {
                    for step in steps where (indexed[step.key]?.first?.element.latency ?? 0) > 4000 {
                        fail(step, .slow)
                    }
                }
            }
            if manual && !baseline && stats.pending == 0 && !first.group.hasPrefix("R8")
                && stats.manualPassed < stats.total - 2
            {
                manualFailed = true
            }
            report.automatic = report.automatic && stats.automatic
            report.groups.append(stats)
        }
        for round in 1...2 {
            let scenes = report.groups.filter {
                $0.round == round && ["R8.negative", "R8.positive"].contains($0.group)
            }
            if scenes.count == 2 && scenes.reduce(0, { $0 + $1.manualPassed }) < 10 {
                manualFailed = true
            }
        }
        if report.groups.contains(where: { $0.pending > 0 }) {
            report.human = "pending"
        } else if report.groups.contains(where: { $0.manualPassed > 0 }) || manualFailed {
            report.human = manualFailed ? "failed" : "passed"
        }
        if options.mode == .live && options.split == .holdout && report.human == "passed"
            && report.automatic
        {
            report.research = "eligible"
        }
        return report
    }
}

enum TreasureBlock: String, Encodable, Error {
    case driver, credentials, capability, speech, authentication
}
