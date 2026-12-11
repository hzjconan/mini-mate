import Foundation
import MMCore
import MMConversation

public struct RealtimeTurnResult: Sendable, Equatable {
    public let sampleName: String
    public let groupName: String?
    public let rawText: String
    public let cleanText: String
    public let userEmotion: UserEmotion?
    public let assistantEmotions: [EmotionTag]
    public let actions: [ActionTag]
    public let commands: [AssistantCommand]
    public let userTranscript: String?
    public let firstTextLatencyMs: Double?
    public let unexpectedAudioCount: Int

    public init(
        sampleName: String,
        groupName: String? = nil,
        rawText: String,
        cleanText: String,
        userEmotion: UserEmotion?,
        assistantEmotions: [EmotionTag],
        actions: [ActionTag],
        commands: [AssistantCommand],
        userTranscript: String?,
        firstTextLatencyMs: Double?,
        unexpectedAudioCount: Int
    ) {
        self.sampleName = sampleName
        self.groupName = groupName
        self.rawText = rawText
        self.cleanText = cleanText
        self.userEmotion = userEmotion
        self.assistantEmotions = assistantEmotions
        self.actions = actions
        self.commands = commands
        self.userTranscript = userTranscript
        self.firstTextLatencyMs = firstTextLatencyMs
        self.unexpectedAudioCount = unexpectedAudioCount
    }
}

public struct TTSEmotionResult: Sendable, Equatable {
    public let emotion: EmotionTag
    public let outputPath: String
    public let ttfbMs: Double?
    public let durationSeconds: Double
    public let chunkCount: Int
    public let markCount: Int
}

public struct SingSampleResult: Sendable, Equatable {
    public let samplePrefix: String
    public let songIndex: Int
    public let durationSeconds: Double
    public let generationMs: Double
    public let outputPath: String
}

public enum ProbeReport {
    /// Nearest-rank percentile (e.g. `percentile = 0.50` for p50).
    public static func nearestRankPercentile(_ values: [Double], percentile: Double) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return nil }
        let clamped = min(max(percentile, 0), 1)
        let rank = Int(ceil(clamped * Double(sorted.count)))
        let index = max(0, min(sorted.count - 1, rank - 1))
        return sorted[index]
    }

    public static func renderDriversTable(_ descriptors: [ProviderDriverDescriptor]) -> String {
        var lines: [String] = [
            "| Driver ID | Role | Name | Secret Required | Mock | Summary |",
            "| :--- | :--- | :--- | :--- | :--- | :--- |",
        ]
        for d in descriptors {
            lines.append(
                "| `\(d.id)` | `\(d.role.rawValue)` | \(d.displayName) | \(d.requiresPrimarySecret ? "yes" : "no") | \(d.isBuiltInMock ? "yes" : "no") | \(d.summary) |"
            )
        }
        return lines.joined(separator: "\n")
    }

    public static func renderRealtimeReport(driverID: String, result: RealtimeTurnResult) -> String {
        let v4Status = result.unexpectedAudioCount == 0 ? "PASS" : "FAIL (\(result.unexpectedAudioCount) audio events)"
        let latencyText = result.firstTextLatencyMs.map { String(format: "%.1f ms", $0) } ?? "N/A"
        let emotionsText = result.assistantEmotions.map(\.rawValue).joined(separator: ", ")
        let actionsText = result.actions.map(\.rawValue).joined(separator: ", ")
        let commandsText = result.commands.map(\.rawValue).joined(separator: ", ")

        return """
        ### Realtime Probe (`\(driverID)`)
        - **Sample**: `\(result.sampleName)`
        - **V4 Text-Only Audit**: \(v4Status)
        - **V7 User Transcript**: \(result.userTranscript ?? "(none)")
        - **speech_end -> first_text**: \(latencyText)
        - **`<user>`**: \(result.userEmotion?.rawValue ?? "(none)")
        - **`<emo>`**: \(emotionsText.isEmpty ? "(none)" : emotionsText)
        - **`<act>`**: \(actionsText.isEmpty ? "(none)" : actionsText)
        - **`<cmd>`**: \(commandsText.isEmpty ? "(none)" : commandsText)
        - **Clean Text**: \(result.cleanText)
        - **Raw Text**: \(result.rawText)
        """
    }

    public static func renderToneSuiteReport(driverID: String, results: [RealtimeTurnResult]) -> String {
        var lines: [String] = [
            "### Tone Suite Report (`\(driverID)`)",
            "",
            "| Group | Sample | `<user>` | `<emo>` | First Text (ms) | V7 Transcript | V4 Audio | Reply |",
            "| :--- | :--- | :--- | :--- | ---: | :--- | ---: | :--- |",
        ]

        for r in results {
            let latency = r.firstTextLatencyMs.map { String(format: "%.1f", $0) } ?? "N/A"
            let emo = r.assistantEmotions.first?.rawValue ?? "-"
            let transcript = r.userTranscript.map { $0.isEmpty ? "-" : "yes" } ?? "-"
            let reply = r.cleanText.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
            lines.append(
                "| \(r.groupName ?? "-") | `\(r.sampleName)` | \(r.userEmotion?.rawValue ?? "-") | \(emo) | \(latency) | \(transcript) | \(r.unexpectedAudioCount) | \(reply) |"
            )
        }

        let totalUnexpectedAudio = results.reduce(0) { $0 + $1.unexpectedAudioCount }
        let v4Summary = totalUnexpectedAudio == 0 ? "PASS (0 audio events)" : "FAIL (\(totalUnexpectedAudio) audio events)"
        let latencies = results.compactMap(\.firstTextLatencyMs)
        let p50Text = nearestRankPercentile(latencies, percentile: 0.50).map { String(format: "%.1f ms", $0) } ?? "N/A"
        let transcriptHits = results.filter { ($0.userTranscript?.isEmpty == false) }.count

        let groups = ["fine", "ok", "done"]
        var distinguishableGroups = 0
        for group in groups {
            let groupResults = results.filter { $0.groupName == group }
            let distinctUserEmotions = Set(groupResults.compactMap(\.userEmotion))
            let distinctReplies = Set(groupResults.map(\.cleanText).filter { !$0.isEmpty })
            if distinctUserEmotions.count >= 2 && distinctReplies.count >= 2 {
                distinguishableGroups += 1
            }
        }

        lines.append("")
        lines.append("#### Summary")
        lines.append("- **V4 Text-Only Audit**: \(v4Summary)")
        lines.append("- **V5 / SC-002 Distinguishable Tone Groups**: \(distinguishableGroups)/3")
        lines.append("- **First Text Latency p50**: \(p50Text)")
        lines.append("- **V7 User Transcript Hits**: \(transcriptHits)/\(results.count)")

        return lines.joined(separator: "\n")
    }

    public static func renderTTSReport(driverID: String, results: [TTSEmotionResult]) -> String {
        var lines: [String] = [
            "### TTS Probe (`\(driverID)`)",
            "",
            "| Emotion | TTFB (ms) | Duration (s) | Chunks | Marks | Output |",
            "| :--- | ---: | ---: | ---: | ---: | :--- |",
        ]
        for r in results {
            let ttfb = r.ttfbMs.map { String(format: "%.1f", $0) } ?? "N/A"
            lines.append(
                String(
                    format: "| `%@` | %@ | %.2f | %d | %d | `%@` |",
                    r.emotion.rawValue,
                    ttfb,
                    r.durationSeconds,
                    r.chunkCount,
                    r.markCount,
                    r.outputPath
                )
            )
        }
        let ttfbs = results.compactMap(\.ttfbMs)
        let p50Text = nearestRankPercentile(ttfbs, percentile: 0.50).map { String(format: "%.1f ms", $0) } ?? "N/A"
        lines.append("")
        lines.append("- **V6 TTFB p50**: \(p50Text)")
        return lines.joined(separator: "\n")
    }

    public static func renderSingReport(
        results: [SingSampleResult],
        failures: [(sample: String, message: String)]
    ) -> String {
        var lines: [String] = [
            "### Sing Probe",
            "",
            "| Sample | Song | Duration (s) | Gen (ms) | Output |",
            "| :--- | ---: | ---: | ---: | :--- |",
        ]
        for r in results {
            lines.append(
                String(
                    format: "| `%@` | %d | %.2f | %.1f | `%@` |",
                    r.samplePrefix,
                    r.songIndex,
                    r.durationSeconds,
                    r.generationMs,
                    r.outputPath
                )
            )
        }

        var orderedPrefixes: [String] = []
        func appendPrefix(_ prefix: String) {
            if !orderedPrefixes.contains(prefix) {
                orderedPrefixes.append(prefix)
            }
        }
        for r in results {
            appendPrefix(r.samplePrefix)
        }
        for failure in failures {
            if let range = failure.sample.range(of: "-song") {
                appendPrefix(String(failure.sample[..<range.lowerBound]))
            }
        }

        lines.append("")
        for prefix in orderedPrefixes {
            let durations = results.filter { $0.samplePrefix == prefix }.map(\.generationMs)
            let p50Text = nearestRankPercentile(durations, percentile: 0.50)
                .map { String(format: "%.1f ms", $0) } ?? "N/A"
            lines.append("- **\(prefix) gen p50**: \(p50Text)")
        }
        lines.append("- **Failures**: \(failures.count)")
        return lines.joined(separator: "\n")
    }

    public static func renderMemoryTextReport(_ report: MemoryTextProbeRunReport) -> String {
        func escapeCell(_ value: String) -> String {
            value.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        func optionalInt(_ value: Int?) -> String {
            value.map(String.init) ?? "-"
        }
        func usageText(_ usage: MemoryTextProbeUsage) -> String {
            "\(optionalInt(usage.promptTokens))/\(optionalInt(usage.completionTokens))/\(optionalInt(usage.totalTokens))"
        }
        func protocolErrorClass(_ result: MemoryTextProbeCallResult) -> MemoryTextProbeErrorClass? {
            result.envelopeErrorClass ?? (result.errorClass == .unexpectedSuccess ? nil : result.errorClass)
        }
        func jsonText(_ result: MemoryTextProbeCallResult) -> String {
            let protocolError = protocolErrorClass(result)
            if result.httpStatus != 200 || protocolError == .invalidHTTPResponse { return "-" }
            if protocolError == .noContent || !result.output.contentPresent { return "no-content" }
            return result.output.jsonValid ? "pass" : "fail"
        }
        func schemaText(_ result: MemoryTextProbeCallResult) -> String {
            guard result.output.contentPresent else { return "-" }
            return result.output.schemaViolationCodes.isEmpty ? "pass" : result.output.schemaViolationCodes.joined(separator: ",")
        }
        func semanticText(_ result: MemoryTextProbeCallResult) -> String {
            switch result.semantic.status {
            case .pass: "pass"
            case .fail: "fail"
            case .inconclusive: "inconclusive"
            case .notApplicable: "n/a"
            }
        }
        func semanticDiagnosticsText(_ result: MemoryTextProbeCallResult) -> String {
            let semantic = result.semantic
            guard semantic.status != .notApplicable else { return "-" }
            var text = "k=\(semantic.expectedKeyHits)/\(semantic.expectedKeyTotal);o=\(semantic.expectedObsoleteHits)/\(semantic.expectedObsoleteTotal);f=\(semantic.forbiddenEvidenceHits)"
            if !semantic.diagnosticCodes.isEmpty {
                text += ";flags=\(semantic.diagnosticCodes.joined(separator: ","))"
            }
            return text
        }
        func mergeText(_ result: MemoryTextProbeCallResult) -> String {
            switch result.semantic.productionMergeStatus {
            case .pass: "pass"
            case .fail: "fail"
            case .inconclusive: "inconclusive"
            case .notApplicable: "n/a"
            }
        }
        func mergeDiagnosticsText(_ result: MemoryTextProbeCallResult) -> String {
            let codes = result.semantic.productionMergeDiagnosticCodes
            guard result.semantic.productionMergeStatus != .notApplicable, !codes.isEmpty else { return "-" }
            return codes.joined(separator: ",")
        }

        let thinkingControl: String
        switch report.thinkingMode {
        case .providerDefault:
            thinkingControl = "default (enable_thinking omitted)"
        case .off:
            thinkingControl = "off (enable_thinking=false)"
        }

        var lines: [String] = [
            "### Memory Text Probe (`\(report.model)`)",
            "",
            "- **Model**: `\(escapeCell(report.model))`",
            "- **Base URL**: `\(escapeCell(report.baseURL))`",
            "- **Endpoint**: `\(escapeCell(report.endpointURL))`",
            "- **Key Env**: `\(escapeCell(report.keyEnv))`",
            "- **Thinking Control**: `\(thinkingControl)`",
            "- **Prompt Variant**: `\(report.promptVariant.rawValue)`",
            "- **Semantic Rules**: `\(report.semanticRuleVersion)`",
            "- **Network Calls**: planned \(report.plannedNetworkCallCount), executed \(report.executedNetworkCallCount), max-calls \(report.maxCalls)",
            "- **Stop Reason**: \(report.stopReason ?? "(none)")",
            "",
            "| Probe | Sample | Purpose | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | Merge | sem diag | merge diag | summary chars | facts | obsolete | markdown | reasoning | reasoning content | reasoning tokens | L | L-T | Error |",
            "| :--- | :--- | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | :--- | :--- | ---: | ---: | ---: | :--- | :--- | :--- | ---: | ---: | ---: | :--- |",
        ]

        for result in report.results {
            let sample = "\(result.sampleID) sha256:\(result.promptSHA256Prefix) s=\(result.systemCharacterCount) u=\(result.userCharacterCount)"
            let delta = result.usage.promptTokens.map { String(result.localEstimatedTokens - $0) } ?? "-"
            let markdown = result.output.contentPresent ? (result.output.containsMarkdown ? "yes" : "no") : "-"
            let reasoning = result.httpStatus == 200 && protocolErrorClass(result) != .invalidHTTPResponse
                ? (result.output.hasReasoningField ? "yes" : "no")
                : "-"
            let reasoningContent = result.httpStatus == 200 && protocolErrorClass(result) != .invalidHTTPResponse
                ? (result.output.hasReasoningContent ? "yes" : "no")
                : "-"
            lines.append(
                "| \(result.probeID.rawValue) | \(escapeCell(sample)) | \(escapeCell(result.purpose)) | \(optionalInt(result.httpStatus)) | \(String(format: "%.1f", result.elapsedMs)) | \(usageText(result.usage)) | \(jsonText(result)) | \(schemaText(result)) | \(semanticText(result)) | \(mergeText(result)) | \(semanticDiagnosticsText(result)) | \(mergeDiagnosticsText(result)) | \(optionalInt(result.output.summaryCharacterCount)) | \(optionalInt(result.output.factCount)) | \(optionalInt(result.output.obsoleteCount)) | \(markdown) | \(reasoning) | \(reasoningContent) | \(optionalInt(result.usage.reasoningTokens)) | \(result.localEstimatedTokens) | \(delta) | \(result.errorClass?.rawValue ?? "-") |"
            )
        }

        lines.append("")
        lines.append("#### Derived Checks")
        lines.append("| Probe | Status | Summary |")
        lines.append("| :--- | :--- | :--- |")
        for id in [MemoryTextProbeID.p8, MemoryTextProbeID.p11] {
            let check = report.derivedChecks.first(where: { $0.probeID == id })
                ?? MemoryTextProbeDerivedCheck(probeID: id, status: .notRun, summary: "not computed")
            lines.append("| \(id.rawValue) | \(check.status.rawValue) | \(escapeCell(check.summary)) |")
        }

        let perCallUsage = report.results.map { "\($0.probeID.rawValue):\(usageText($0.usage))" }.joined(separator: ", ")
        let usageComplete = report.missingUsageCount == 0
        var httpCounts: [Int: Int] = [:]
        var errorCounts: [String: Int] = [:]
        for result in report.results {
            if let status = result.httpStatus { httpCounts[status, default: 0] += 1 }
            if let error = result.errorClass { errorCounts[error.rawValue, default: 0] += 1 }
        }
        let httpSummary = httpCounts.keys.sorted().map { "\($0):\(httpCounts[$0] ?? 0)" }.joined(separator: ", ")
        let errorSummary = errorCounts.keys.sorted().map { "\($0):\(errorCounts[$0] ?? 0)" }.joined(separator: ", ")
        let responseModels = Array(Set(report.results.compactMap(\.responseModel))).sorted()
        let elapsed = report.results.map(\.elapsedMs)
        let median = nearestRankPercentile(elapsed, percentile: 0.50)
        let slowest = elapsed.max()

        lines.append("")
        lines.append("#### Summary")
        lines.append("- **Per-call usage p/c/t**: \(perCallUsage.isEmpty ? "(none)" : perCallUsage)")
        lines.append("- **Summed usage p/c/t**: \(report.summedPromptTokens)/\(report.summedCompletionTokens)/\(report.summedTotalTokens)\(usageComplete ? "" : " (partial; missing usage in \(report.missingUsageCount) call(s))")")
        lines.append("- **HTTP status counts**: \(httpSummary.isEmpty ? "(none)" : httpSummary)")
        lines.append("- **Error class counts**: \(errorSummary.isEmpty ? "(none)" : errorSummary)")
        lines.append("- **Response model metadata**: \(responseModels.isEmpty ? "(none)" : responseModels.map { "`\($0)`" }.joined(separator: ", "))")
        lines.append("- **Elapsed ms median / slowest**: \(median.map { String(format: "%.1f", $0) } ?? "-") / \(slowest.map { String(format: "%.1f", $0) } ?? "-")")
        lines.append("")
        lines.append("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted.")
        return lines.joined(separator: "\n")
    }

    public static func renderSongComposeReport(_ report: SongComposeProbeReport) -> String {
        func escapeCell(_ value: String) -> String {
            value.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        func pct(_ num: Int, _ den: Int) -> String {
            guard den > 0 else { return "N/A" }
            let ratio = (Double(num) / Double(den)) * 100.0
            return String(format: "%d/%d (%.1f%%)", num, den, ratio)
        }

        var lines: [String] = [
            "### Song Compose Probe (`\(escapeCell(report.model))`)",
            "",
            "- **Model**: `\(escapeCell(report.model))`",
            "- **Base URL**: `\(escapeCell(report.baseURL))`",
            "- **Endpoint**: `\(escapeCell(report.endpointURL))`",
            "- **Key Env**: `\(escapeCell(report.keyEnv))`",
            "- **Cases**: planned \(report.plannedCount), executed \(report.executedCount)",
            "",
            "| Case | Label | Required | Actual | Pass | Lines | Title Chars | Detail | Elapsed (ms) | Error |",
            "| :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: | :--- |",
        ]

        for r in report.results {
            let actual = r.actualSource?.rawValue ?? "-"
            let passText = r.passed ? "pass" : "fail"
            let linesText = r.lineCount.map(String.init) ?? "-"
            let titleText = r.titleCharacterCount.map(String.init) ?? "-"
            let detailText = r.detailApplicable ? (r.detailHit ? "hit" : "miss") : "n/a"
            let errText = r.errorSummary.map(escapeCell) ?? "-"
            lines.append(
                "| \(r.caseID) | `\(escapeCell(r.label))` | `\(r.requiredSource.rawValue)` | `\(actual)` | \(passText) | \(linesText) | \(titleText) | \(detailText) | \(String(format: "%.1f", r.elapsedMs)) | \(errText) |"
            )
        }

        let p50Text = report.latencyP50Ms.map { String(format: "%.1f ms", $0) } ?? "N/A"
        lines.append("")
        lines.append("#### Summary")
        lines.append("- **Compliance Rate**: \(pct(report.passedCount, report.executedCount))")
        lines.append("- **Required Source Match**: \(pct(report.requiredSourceHitCount, report.passedCount))")
        lines.append("- **Detail Weaving Hit Rate**: \(pct(report.detailHitCount, report.detailApplicableCount))")
        lines.append("- **Latency p50**: \(p50Text)")
        lines.append("")
        lines.append("Raw lyrics, memory contents, Authorization headers, and key material are intentionally omitted.")
        return lines.joined(separator: "\n")
    }
}
