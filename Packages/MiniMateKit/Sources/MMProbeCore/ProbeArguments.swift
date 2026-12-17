import Foundation
import MMCore
import MMSecurity

public enum ProbeArgumentError: Error, Sendable, Equatable, CustomStringConvertible {
    case missingSubcommand
    case unknownSubcommand(String)
    case missingValue(String)
    case missingRequiredOption(String)
    case invalidValue(option: String, value: String, reason: String)
    case unknownOption(String)
    case conflictingOptions(String)

    public var description: String {
        switch self {
        case .missingSubcommand:
            "Missing subcommand. Run `mm-probe --help` for usage."
        case .unknownSubcommand(let name):
            "Unknown subcommand '\(name)'. Run `mm-probe --help` for usage."
        case .missingValue(let option):
            "Missing value for option '\(option)'."
        case .missingRequiredOption(let option):
            "Missing required option '\(option)'."
        case .invalidValue(let option, let value, let reason):
            "Invalid value '\(value)' for option '\(option)': \(reason)"
        case .unknownOption(let option):
            "Unknown option '\(option)'."
        case .conflictingOptions(let message):
            message
        }
    }
}

public struct RealtimeProbeOptions: Sendable, Equatable {
    public let driverID: String
    public let inputPath: String
    public let endpoint: String?
    public let model: String?
    public let keyEnv: String
    public let secondaryEnv: String?
    public let chunkMs: Int
    public let silenceMs: Int
    public let pace: Double
    public let timeoutSeconds: Double
}

public struct ToneSuiteOptions: Sendable, Equatable {
    public let driverID: String
    public let samplesDir: String?
    public let endpoint: String?
    public let model: String?
    public let keyEnv: String
    public let secondaryEnv: String?
    public let chunkMs: Int
    public let silenceMs: Int
    public let pace: Double
    public let timeoutSeconds: Double
    public let allowPartial: Bool
}

public struct TTSProbeOptions: Sendable, Equatable {
    public let driverID: String
    public let text: String
    public let emotions: [EmotionTag]
    public let outputDir: String
    public let voice: String?
    public let endpoint: String?
    public let model: String?
    public let mappingPath: String?
    public let keyEnv: String
    public let secondaryEnv: String?
}

public struct RecordFixtureOptions: Sendable, Equatable {
    public let driverID: String
    public let inputPath: String
    public let outputPath: String
    public let endpoint: String?
    public let model: String?
    public let keyEnv: String
    public let secondaryEnv: String?
    public let chunkMs: Int
    public let silenceMs: Int
    public let pace: Double
    public let timeoutSeconds: Double
}

public enum MemoryTextThinkingMode: String, Sendable, Equatable {
    case providerDefault = "default"
    case off
}

public enum MemoryTextPromptVariant: String, CaseIterable, Sendable, Equatable {
    case production
    case mergeAware = "merge-aware"
    case mergeAwareStrict = "merge-aware-strict"
    case mergeAwareStrictV2 = "merge-aware-strict-v2"
    case mergeAwareStrictExample = "merge-aware-strict-example"
    case compactContract = "compact-contract"
    case compactContractV2 = "compact-contract-v2"
    case compactContractV3 = "compact-contract-v3"
    case compactContractV4 = "compact-contract-v4"
    case compactContractV5 = "compact-contract-v5"
    case compactContractV6 = "compact-contract-v6"
    case compactContractV7 = "compact-contract-v7"
    case compactContractV8 = "compact-contract-v8"
    case compactContractV9 = "compact-contract-v9"
    case compactContractV10 = "compact-contract-v10"
    case compactContractV11 = "compact-contract-v11"
    case compactContractV12 = "compact-contract-v12"
}

public struct MemoryTextProbeOptions: Sendable, Equatable {
    public let baseURL: String
    public let model: String
    public let keyEnv: String
    public let maxCalls: Int
    public let timeoutSeconds: Double
    public let onlyProbeIDs: [MemoryTextProbeID]
    public let thinkingMode: MemoryTextThinkingMode
    public let promptVariant: MemoryTextPromptVariant

    public init(
        baseURL: String,
        model: String,
        keyEnv: String,
        maxCalls: Int,
        timeoutSeconds: Double,
        onlyProbeIDs: [MemoryTextProbeID],
        thinkingMode: MemoryTextThinkingMode = .providerDefault,
        promptVariant: MemoryTextPromptVariant = .production
    ) {
        self.baseURL = baseURL
        self.model = model
        self.keyEnv = keyEnv
        self.maxCalls = maxCalls
        self.timeoutSeconds = timeoutSeconds
        self.onlyProbeIDs = onlyProbeIDs
        self.thinkingMode = thinkingMode
        self.promptVariant = promptVariant
    }
}

public enum SingProbeRoute: String, Sendable, Equatable, CaseIterable {
    case a
    case b
    case c
    case volcMusic = "volc-music"
}

public enum SingProbeVariant: String, Sendable, Equatable, CaseIterable {
    case a1
    case a2
}

public struct SingProbeOptions: Sendable, Equatable {
    public let route: SingProbeRoute
    public let outputDir: String
    public let songIndices: [Int]
    public let driverID: String?
    public let voice: String?
    public let endpoint: String?
    public let model: String?
    public let keyEnv: String
    public let secondaryEnv: String?
    public let variants: [SingProbeVariant]
    public let bpm: Int
    public let seed: UInt64
    public let speaker: String?
    public let resourceID: String
    public let singMode: String
    public let akEnv: String
    public let skEnv: String
    public let billing: VolcMusicBillingMode
    public let modelVersion: String
    public let durationSeconds: Int
    public let lang: String
    public let prompt: String?
    public let gender: String?
    public let timbre: String?
    public let genre: String?
    public let genreExtra: String?
    public let mood: String?
    public let instrument: String?
    public let scene: String?
    public let key: String?
    public let kmode: String?
    public let tempo: String?
    public let pollIntervalSeconds: Double
    public let timeoutSeconds: Double
}

public struct SingBlindOptions: Sendable, Equatable {
    public let inputDir: String
    public let outputDir: String
    public let seed: UInt64
}

public enum ProbeCommand: Sendable, Equatable {
    case help
    case treasure(TreasureProbeOptions)
    case listDrivers(role: ProviderRole?)
    case realtime(RealtimeProbeOptions)
    case toneSuite(ToneSuiteOptions)
    case tts(TTSProbeOptions)
    case recordFixture(RecordFixtureOptions)
    case memoryText(MemoryTextProbeOptions)
    case sing(SingProbeOptions)
    case singBlind(SingBlindOptions)
    case songCompose(SongComposeProbeOptions)
}

public enum ProbeArguments {
    public static let usageText: String = """
    Usage:
      mm-probe --help | -h
      mm-probe treasure --suite all|realtime|text --mode fixture|live --split dev|holdout --seed <uint64> [--driver <id> (live only)]
      mm-probe treasure --suite retrieval --mode local|fixture --split dev|holdout --seed <uint64>
      mm-probe treasure --suite llm-retrieval --mode fixture|live --split dev --seed 14 [--driver <id> (live only)]
      mm-probe treasure --suite kq-pilot --mode fixture|live --split dev --seed 14 [--driver <id> (live only)]
      mm-probe treasure --suite kq-normalization --arms paired|normalized --mode fixture|live --split dev --seed 14 [--driver <id> (live only)]
      mm-probe list-drivers [--role <realtime|tts>]
      mm-probe realtime --driver <id> --input <path.wav> [--endpoint <url>] [--model <id>] [--key-env <VAR>] [--secondary-env <VAR>] [--chunk-ms <100>] [--silence-ms <1200>] [--pace <1.0>] [--timeout-s <30>]
      mm-probe tone-suite --driver <id> [--samples-dir <dir>] [--endpoint <url>] [--model <id>] [--key-env <VAR>] [--secondary-env <VAR>] [--chunk-ms <100>] [--silence-ms <1200>] [--pace <1.0>] [--timeout-s <30>] [--allow-partial]
      mm-probe tts --driver <id> --text <string> (--all-emotions | --emotion <tag>) --out <dir> [--voice <id>] [--endpoint <url>] [--model <id>] [--mapping <json>] [--key-env <VAR>] [--secondary-env <VAR>]
      mm-probe record-fixture --driver <id> --input <path.wav> --out <path.jsonl> [--endpoint <url>] [--model <id>] [--key-env <VAR>] [--secondary-env <VAR>] [--chunk-ms <100>] [--silence-ms <1200>] [--pace <1.0>] [--timeout-s <30>]
      mm-probe memory-text [--base-url <url>] [--model <id>] [--key-env <VAR>]
                           [--max-calls <n>] [--timeout-s <seconds>] [--only <P1[,P2,...]>]
                           [--thinking <default|off>] [--prompt-variant <production|merge-aware|merge-aware-strict|merge-aware-strict-v2|merge-aware-strict-example|compact-contract|compact-contract-v2|compact-contract-v3|compact-contract-v4|compact-contract-v5|compact-contract-v6|compact-contract-v7|compact-contract-v8|compact-contract-v9|compact-contract-v10|compact-contract-v11|compact-contract-v12>]
      mm-probe sing --route <a|b|c|volc-music> --out <dir> [--songs <1,2,3,4,5>]
                    [--driver <tts-id>] [--voice <id>] [--endpoint <url>] [--model <id>]
                    [--key-env <VAR>] [--secondary-env <VAR>]
                    [--variant <a1|a2|all>]            # route a only, default all
                    [--bpm <40-200>] [--seed <uint64>] # route c (bpm/seed) and route b (bpm only)
                    [--speaker <id>] [--resource-id <id>] [--sing-mode <auto>]   # route b only
                    [--ak-env <VAR>] [--sk-env <VAR>] [--billing <postpaid|prepaid>]
                    [--model-version <v4.0|v4.3|v5.0>] [--duration <30-240>] [--lang <Chinese|English|Cantonese>] [--prompt <text>]
                    [--gender <Female|Male|"">] [--timbre <csv>] [--genre <csv>] [--genre-extra <csv>]
                    [--mood <csv>] [--instrument <csv>] [--scene <csv>] [--music-key <A..G>] [--kmode <Major|Minor|"">] [--tempo <name>]
                    [--poll-interval-s <3>] [--timeout-s <120>]  # route volc-music only
      mm-probe sing-blind --in <dir> --out <dir> [--seed <uint64>]
      mm-probe song-compose [--base-url <url>] [--model <id>] [--key-env <VAR>]
                            [--max-calls <1-20>] [--timeout-s <seconds>] [--only <SC01[,SC02,...]>]

    Default credential environment variables:
      Realtime / tone-suite / record-fixture: MM_REALTIME_KEY (optional: MM_REALTIME_SECONDARY_SECRET)
      TTS:                                    MM_TTS_KEY      (optional: MM_TTS_SECONDARY_SECRET)
      Memory text / song-compose:             MM_MEMORY_TEXT_KEY
      Sing route b:                           MM_SING_KEY
      Sing route volc-music:                  MM_VOLC_MUSIC_AK / MM_VOLC_MUSIC_SK
    """

    public static func parse(_ arguments: [String]) throws -> ProbeCommand {
        guard let first = arguments.first else {
            throw ProbeArgumentError.missingSubcommand
        }
        if first == "--help" || first == "-h" {
            return .help
        }

        let rest = Array(arguments.dropFirst())

        switch first {
        case "treasure": return .treasure(try TreasureProbeOptions.parse(rest))
        case "list-drivers":
            return try parseListDrivers(rest)
        case "realtime":
            return try parseRealtime(rest)
        case "tone-suite":
            return try parseToneSuite(rest)
        case "tts":
            return try parseTTS(rest)
        case "record-fixture":
            return try parseRecordFixture(rest)
        case "memory-text":
            return try parseMemoryText(rest)
        case "sing":
            return try parseSing(rest)
        case "sing-blind":
            return try parseSingBlind(rest)
        case "song-compose":
            return try parseSongCompose(rest)
        default:
            throw ProbeArgumentError.unknownSubcommand(first)
        }
    }

    // MARK: - Subcommand Parsers

    private static func parseListDrivers(_ args: [String]) throws -> ProbeCommand {
        var role: ProviderRole?
        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--role":
                let value = try nextValue(for: token, in: args, index: &index)
                switch value.lowercased() {
                case "realtime", "realtime_brain":
                    role = .realtimeBrain
                case "tts", "emotional_tts":
                    role = .emotionalTTS
                default:
                    throw ProbeArgumentError.invalidValue(option: token, value: value, reason: "expected 'realtime' or 'tts'")
                }
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }
        return .listDrivers(role: role)
    }

    private static func parseRealtime(_ args: [String]) throws -> ProbeCommand {
        var driverID: String?
        var inputPath: String?
        var endpoint: String?
        var model: String?
        var keyEnv = "MM_REALTIME_KEY"
        var secondaryEnv: String? = "MM_REALTIME_SECONDARY_SECRET"
        var chunkMs = 100
        var silenceMs = 1200
        var pace = 1.0
        var timeoutSeconds = 30.0

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--driver":
                driverID = try nextValue(for: token, in: args, index: &index)
            case "--input":
                inputPath = try nextValue(for: token, in: args, index: &index)
            case "--endpoint":
                endpoint = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
            case "--secondary-env":
                secondaryEnv = try nextValue(for: token, in: args, index: &index)
            case "--chunk-ms":
                chunkMs = try parsePositiveInt(for: token, in: args, index: &index)
            case "--silence-ms":
                silenceMs = try parseNonNegativeInt(for: token, in: args, index: &index)
            case "--pace":
                pace = try parseNonNegativeDouble(for: token, in: args, index: &index)
            case "--timeout-s":
                timeoutSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let driverID, !driverID.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--driver")
        }
        guard let inputPath, !inputPath.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--input")
        }

        return .realtime(RealtimeProbeOptions(
            driverID: driverID,
            inputPath: inputPath,
            endpoint: endpoint,
            model: model,
            keyEnv: keyEnv,
            secondaryEnv: secondaryEnv,
            chunkMs: chunkMs,
            silenceMs: silenceMs,
            pace: pace,
            timeoutSeconds: timeoutSeconds
        ))
    }

    private static func parseToneSuite(_ args: [String]) throws -> ProbeCommand {
        var driverID: String?
        var samplesDir: String?
        var endpoint: String?
        var model: String?
        var keyEnv = "MM_REALTIME_KEY"
        var secondaryEnv: String? = "MM_REALTIME_SECONDARY_SECRET"
        var chunkMs = 100
        var silenceMs = 1200
        var pace = 1.0
        var timeoutSeconds = 30.0
        var allowPartial = false

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--driver":
                driverID = try nextValue(for: token, in: args, index: &index)
            case "--samples-dir":
                samplesDir = try nextValue(for: token, in: args, index: &index)
            case "--endpoint":
                endpoint = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
            case "--secondary-env":
                secondaryEnv = try nextValue(for: token, in: args, index: &index)
            case "--chunk-ms":
                chunkMs = try parsePositiveInt(for: token, in: args, index: &index)
            case "--silence-ms":
                silenceMs = try parseNonNegativeInt(for: token, in: args, index: &index)
            case "--pace":
                pace = try parseNonNegativeDouble(for: token, in: args, index: &index)
            case "--timeout-s":
                timeoutSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
            case "--allow-partial":
                allowPartial = true
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let driverID, !driverID.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--driver")
        }

        return .toneSuite(ToneSuiteOptions(
            driverID: driverID,
            samplesDir: samplesDir,
            endpoint: endpoint,
            model: model,
            keyEnv: keyEnv,
            secondaryEnv: secondaryEnv,
            chunkMs: chunkMs,
            silenceMs: silenceMs,
            pace: pace,
            timeoutSeconds: timeoutSeconds,
            allowPartial: allowPartial
        ))
    }

    private static func parseTTS(_ args: [String]) throws -> ProbeCommand {
        var driverID: String?
        var text: String?
        var allEmotions = false
        var singleEmotion: EmotionTag?
        var outputDir: String?
        var voice: String?
        var endpoint: String?
        var model: String?
        var mappingPath: String?
        var keyEnv = "MM_TTS_KEY"
        var secondaryEnv: String? = "MM_TTS_SECONDARY_SECRET"

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--driver":
                driverID = try nextValue(for: token, in: args, index: &index)
            case "--text":
                text = try nextValue(for: token, in: args, index: &index)
            case "--all-emotions":
                allEmotions = true
            case "--emotion":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let parsed = EmotionTag(rawValue: raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected one of \(EmotionTag.allCases.map(\.rawValue).joined(separator: ", "))"
                    )
                }
                singleEmotion = parsed
            case "--out":
                outputDir = try nextValue(for: token, in: args, index: &index)
            case "--voice":
                voice = try nextValue(for: token, in: args, index: &index)
            case "--endpoint":
                endpoint = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
            case "--mapping":
                mappingPath = try nextValue(for: token, in: args, index: &index)
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
            case "--secondary-env":
                secondaryEnv = try nextValue(for: token, in: args, index: &index)
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let driverID, !driverID.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--driver")
        }
        guard let text, !text.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--text")
        }
        guard let outputDir, !outputDir.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--out")
        }
        if allEmotions && singleEmotion != nil {
            throw ProbeArgumentError.conflictingOptions("Cannot pass both --all-emotions and --emotion.")
        }
        let emotions: [EmotionTag]
        if allEmotions {
            emotions = EmotionTag.allCases
        } else if let singleEmotion {
            emotions = [singleEmotion]
        } else {
            throw ProbeArgumentError.missingRequiredOption("--all-emotions or --emotion")
        }

        return .tts(TTSProbeOptions(
            driverID: driverID,
            text: text,
            emotions: emotions,
            outputDir: outputDir,
            voice: voice,
            endpoint: endpoint,
            model: model,
            mappingPath: mappingPath,
            keyEnv: keyEnv,
            secondaryEnv: secondaryEnv
        ))
    }

    private static func parseRecordFixture(_ args: [String]) throws -> ProbeCommand {
        var driverID: String?
        var inputPath: String?
        var outputPath: String?
        var endpoint: String?
        var model: String?
        var keyEnv = "MM_REALTIME_KEY"
        var secondaryEnv: String? = "MM_REALTIME_SECONDARY_SECRET"
        var chunkMs = 100
        var silenceMs = 1200
        var pace = 1.0
        var timeoutSeconds = 30.0

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--driver":
                driverID = try nextValue(for: token, in: args, index: &index)
            case "--input":
                inputPath = try nextValue(for: token, in: args, index: &index)
            case "--out":
                outputPath = try nextValue(for: token, in: args, index: &index)
            case "--endpoint":
                endpoint = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
            case "--secondary-env":
                secondaryEnv = try nextValue(for: token, in: args, index: &index)
            case "--chunk-ms":
                chunkMs = try parsePositiveInt(for: token, in: args, index: &index)
            case "--silence-ms":
                silenceMs = try parseNonNegativeInt(for: token, in: args, index: &index)
            case "--pace":
                pace = try parseNonNegativeDouble(for: token, in: args, index: &index)
            case "--timeout-s":
                timeoutSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let driverID, !driverID.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--driver")
        }
        guard let inputPath, !inputPath.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--input")
        }
        guard let outputPath, !outputPath.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--out")
        }

        return .recordFixture(RecordFixtureOptions(
            driverID: driverID,
            inputPath: inputPath,
            outputPath: outputPath,
            endpoint: endpoint,
            model: model,
            keyEnv: keyEnv,
            secondaryEnv: secondaryEnv,
            chunkMs: chunkMs,
            silenceMs: silenceMs,
            pace: pace,
            timeoutSeconds: timeoutSeconds
        ))
    }

    private static func parseMemoryText(_ args: [String]) throws -> ProbeCommand {
        var baseURL = MemoryTextProbePlan.defaultBaseURL
        var model = MemoryTextProbePlan.defaultModel
        var keyEnv = "MM_MEMORY_TEXT_KEY"
        var maxCalls = 25
        var timeoutSeconds = 30.0
        var selectedProbeIDs = Set<MemoryTextProbeID>()
        var thinkingMode: MemoryTextThinkingMode = .providerDefault
        var promptVariant: MemoryTextPromptVariant = .production

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--base-url":
                baseURL = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
            case "--max-calls":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let parsed = Int(raw), (1...25).contains(parsed) else {
                    throw ProbeArgumentError.invalidValue(option: token, value: raw, reason: "expected integer in 1...25")
                }
                maxCalls = parsed
            case "--timeout-s":
                timeoutSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
            case "--only":
                let raw = try nextValue(for: token, in: args, index: &index)
                for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                    let text = String(part)
                    guard !text.isEmpty, let id = MemoryTextProbeID(rawValue: text.uppercased()) else {
                        throw ProbeArgumentError.invalidValue(option: token, value: raw, reason: "expected probe IDs P1...P25")
                    }
                    guard MemoryTextProbePlan.networkProbeIDs.contains(id) else {
                        throw ProbeArgumentError.invalidValue(option: token, value: raw, reason: "\(id.rawValue) is a derived check, not a network call")
                    }
                    selectedProbeIDs.insert(id)
                }
            case "--thinking":
                let raw = try nextValue(for: token, in: args, index: &index)
                switch raw.lowercased() {
                case "default":
                    thinkingMode = .providerDefault
                case "off":
                    thinkingMode = .off
                default:
                    throw ProbeArgumentError.invalidValue(option: token, value: raw, reason: "expected 'default' or 'off'")
                }
            case "--prompt-variant":
                let raw = try nextValue(for: token, in: args, index: &index)
                switch raw.lowercased() {
                case "production":
                    promptVariant = .production
                case "merge-aware":
                    promptVariant = .mergeAware
                case "merge-aware-strict":
                    promptVariant = .mergeAwareStrict
                case "merge-aware-strict-v2":
                    promptVariant = .mergeAwareStrictV2
                case "merge-aware-strict-example":
                    promptVariant = .mergeAwareStrictExample
                case "compact-contract":
                    promptVariant = .compactContract
                case "compact-contract-v2":
                    promptVariant = .compactContractV2
                case "compact-contract-v3":
                    promptVariant = .compactContractV3
                case "compact-contract-v4":
                    promptVariant = .compactContractV4
                case "compact-contract-v5":
                    promptVariant = .compactContractV5
                case "compact-contract-v6":
                    promptVariant = .compactContractV6
                case "compact-contract-v7":
                    promptVariant = .compactContractV7
                case "compact-contract-v8":
                    promptVariant = .compactContractV8
                case "compact-contract-v9":
                    promptVariant = .compactContractV9
                case "compact-contract-v10":
                    promptVariant = .compactContractV10
                case "compact-contract-v11":
                    promptVariant = .compactContractV11
                case "compact-contract-v12":
                    promptVariant = .compactContractV12
                default:
                    throw ProbeArgumentError.invalidValue(option: token, value: raw, reason: "expected 'production', 'merge-aware', 'merge-aware-strict', 'merge-aware-strict-v2', 'merge-aware-strict-example', 'compact-contract', 'compact-contract-v2', 'compact-contract-v3', 'compact-contract-v4', 'compact-contract-v5', 'compact-contract-v6', 'compact-contract-v7', 'compact-contract-v8', 'compact-contract-v9', 'compact-contract-v10', 'compact-contract-v11', or 'compact-contract-v12'")
                }
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let normalizedBaseURL = MemoryTextProbeConfigurationValidator.normalizedBaseURL(baseURL) else {
            throw ProbeArgumentError.invalidValue(option: "--base-url", value: baseURL, reason: "expected an https base URL without credentials, query, fragment, whitespace, or /chat/completions suffix")
        }
        guard let normalizedModel = MemoryTextProbeConfigurationValidator.normalizedModel(model) else {
            throw ProbeArgumentError.invalidValue(option: "--model", value: model, reason: "expected a non-empty model ID without whitespace or control characters")
        }
        guard let normalizedKeyEnv = MemoryTextProbeConfigurationValidator.normalizedKeyEnvironmentVariableName(keyEnv) else {
            throw ProbeArgumentError.invalidValue(option: "--key-env", value: keyEnv, reason: "expected a non-empty environment variable name")
        }
        let orderedOnly = MemoryTextProbePlan.networkProbeIDs.filter { selectedProbeIDs.contains($0) }
        return .memoryText(MemoryTextProbeOptions(
            baseURL: normalizedBaseURL,
            model: normalizedModel,
            keyEnv: normalizedKeyEnv,
            maxCalls: maxCalls,
            timeoutSeconds: timeoutSeconds,
            onlyProbeIDs: orderedOnly,
            thinkingMode: thinkingMode,
            promptVariant: promptVariant
        ))
    }

    private static func parseSing(_ args: [String]) throws -> ProbeCommand {
        var route: SingProbeRoute?
        var outputDir: String?
        var songIndices = Array(1...SingProbeLyrics.default.count)
        var driverID: String?
        var voice: String?
        var endpoint: String?
        var model: String?
        var keyEnv: String?
        var secondaryEnv: String?
        var parsedVariants: [SingProbeVariant]?
        var bpm = 96
        var seed: UInt64 = 11
        var speaker: String?
        var resourceID = "seed-tts-2.0"
        var singMode = "auto"
        var akEnv = "MM_VOLC_MUSIC_AK"
        var skEnv = "MM_VOLC_MUSIC_SK"
        var billing: VolcMusicBillingMode = .postpaid
        var modelVersion = "v5.0"
        var durationSeconds = 30
        var lang = "Chinese"
        var prompt: String? = "音色：小女孩，可爱，中国戏腔，治愈的；曲风：轻柔慢唱；伴奏：极简原声钢琴伴奏"
        var gender: String? = "Female"
        var timbre: String? = "Warm,Gentle,Soothing"
        var genre: String? = "Folk Pop"
        var genreExtra: String?
        var mood: String? = "Warm/Kind"
        var instrument: String? = "Acoustic_Guitar"
        var scene: String?
        var key: String?
        var kmode: String?
        var tempo: String?
        var pollIntervalSeconds = 3.0
        var timeoutSeconds = 120.0

        var hasVariant = false
        var hasSeed = false
        var hasBPM = false
        var hasSpeaker = false
        var hasResourceID = false
        var hasSingMode = false
        var hasDriver = false
        var hasVoice = false
        var hasModel = false
        var hasKeyEnv = false
        var hasSecondaryEnv = false
        var volcMusicOnlyFlag: String?

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--route":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let parsed = SingProbeRoute(rawValue: raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected one of a, b, c, volc-music"
                    )
                }
                route = parsed
            case "--out":
                outputDir = try nextValue(for: token, in: args, index: &index)
            case "--songs":
                let raw = try nextValue(for: token, in: args, index: &index)
                var selected = Set<Int>()
                let maxSong = SingProbeLyrics.default.count
                for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                    guard let value = Int(part), (1...maxSong).contains(value) else {
                        throw ProbeArgumentError.invalidValue(
                            option: token,
                            value: raw,
                            reason: "expected comma-separated song numbers in 1...\(maxSong)"
                        )
                    }
                    selected.insert(value)
                }
                songIndices = selected.sorted()
            case "--driver":
                driverID = try nextValue(for: token, in: args, index: &index)
                hasDriver = true
            case "--voice":
                voice = try nextValue(for: token, in: args, index: &index)
                hasVoice = true
            case "--endpoint":
                endpoint = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
                hasModel = true
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
                hasKeyEnv = true
            case "--secondary-env":
                secondaryEnv = try nextValue(for: token, in: args, index: &index)
                hasSecondaryEnv = true
            case "--variant":
                let raw = try nextValue(for: token, in: args, index: &index)
                switch raw {
                case "a1":
                    parsedVariants = [.a1]
                case "a2":
                    parsedVariants = [.a2]
                case "all":
                    parsedVariants = [.a1, .a2]
                default:
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected a1, a2 or all"
                    )
                }
                hasVariant = true
            case "--bpm":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let value = Int(raw), (40...200).contains(value) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected an integer in 40...200"
                    )
                }
                bpm = value
                hasBPM = true
            case "--seed":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let value = UInt64(raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected an unsigned 64-bit integer"
                    )
                }
                seed = value
                hasSeed = true
            case "--speaker":
                speaker = try nextValue(for: token, in: args, index: &index)
                hasSpeaker = true
            case "--resource-id":
                resourceID = try nextValue(for: token, in: args, index: &index)
                hasResourceID = true
            case "--sing-mode":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard raw == "auto" else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "only auto is supported by this probe"
                    )
                }
                singMode = raw
                hasSingMode = true
            case "--ak-env":
                akEnv = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--sk-env":
                skEnv = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--billing":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let parsed = VolcMusicBillingMode(rawValue: raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected postpaid or prepaid"
                    )
                }
                billing = parsed
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--model-version":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard ["v4.0", "v4.3", "v5.0"].contains(raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected one of v4.0, v4.3, v5.0"
                    )
                }
                modelVersion = raw
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--duration":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let value = Int(raw), (30...240).contains(value) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected an integer in 30...240"
                    )
                }
                durationSeconds = value
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--lang":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard ["Chinese", "English", "Cantonese"].contains(raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected one of Chinese, English, Cantonese"
                    )
                }
                lang = raw
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--prompt":
                prompt = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--gender":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard raw.isEmpty || raw == "Female" || raw == "Male" else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected Female, Male, or empty string"
                    )
                }
                gender = raw.isEmpty ? nil : raw
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--timbre":
                timbre = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--genre":
                genre = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--genre-extra":
                genreExtra = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--mood":
                mood = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--instrument":
                instrument = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--scene":
                scene = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--music-key":
                key = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--kmode":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard raw.isEmpty || raw == "Major" || raw == "Minor" else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected Major, Minor, or empty string"
                    )
                }
                kmode = raw.isEmpty ? nil : raw
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--tempo":
                tempo = try nextValue(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--poll-interval-s":
                pollIntervalSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            case "--timeout-s":
                timeoutSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
                volcMusicOnlyFlag = volcMusicOnlyFlag ?? token
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let route else {
            throw ProbeArgumentError.missingRequiredOption("--route")
        }
        guard let outputDir, !outputDir.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--out")
        }

        if hasVariant && route != .a {
            throw ProbeArgumentError.conflictingOptions("--variant is only valid with --route a.")
        }
        if hasSeed && route != .c {
            throw ProbeArgumentError.conflictingOptions("--seed is only valid with --route c.")
        }
        if hasBPM && (route == .a || route == .volcMusic) {
            throw ProbeArgumentError.conflictingOptions("--bpm is only valid with --route b or c.")
        }
        if route != .b {
            if hasSpeaker {
                throw ProbeArgumentError.conflictingOptions("--speaker is only valid with --route b.")
            }
            if hasResourceID {
                throw ProbeArgumentError.conflictingOptions("--resource-id is only valid with --route b.")
            }
            if hasSingMode {
                throw ProbeArgumentError.conflictingOptions("--sing-mode is only valid with --route b.")
            }
        } else {
            if hasDriver {
                throw ProbeArgumentError.conflictingOptions("--driver is not valid with --route b.")
            }
            if hasVoice {
                throw ProbeArgumentError.conflictingOptions("--voice is not valid with --route b.")
            }
            if hasModel {
                throw ProbeArgumentError.conflictingOptions("--model is not valid with --route b.")
            }
            if hasSecondaryEnv {
                throw ProbeArgumentError.conflictingOptions("--secondary-env is not valid with --route b.")
            }
        }
        if route != .volcMusic, let flag = volcMusicOnlyFlag {
            throw ProbeArgumentError.conflictingOptions("\(flag) is only valid with --route volc-music.")
        }
        if route == .volcMusic {
            if hasDriver {
                throw ProbeArgumentError.conflictingOptions("--driver is not valid with --route volc-music.")
            }
            if hasVoice {
                throw ProbeArgumentError.conflictingOptions("--voice is not valid with --route volc-music.")
            }
            if hasModel {
                throw ProbeArgumentError.conflictingOptions("--model is not valid with --route volc-music.")
            }
            if hasKeyEnv {
                throw ProbeArgumentError.conflictingOptions("--key-env is not valid with --route volc-music.")
            }
            if hasSecondaryEnv {
                throw ProbeArgumentError.conflictingOptions("--secondary-env is not valid with --route volc-music.")
            }
        }

        var resolvedEndpoint = endpoint
        switch route {
        case .a, .c:
            guard let driverID, !driverID.isEmpty else {
                throw ProbeArgumentError.missingRequiredOption("--driver")
            }
        case .b:
            guard let endpoint, !endpoint.isEmpty else {
                throw ProbeArgumentError.missingRequiredOption("--endpoint")
            }
            guard let url = URL(string: endpoint),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty
            else {
                throw ProbeArgumentError.invalidValue(
                    option: "--endpoint",
                    value: endpoint,
                    reason: "route b requires an https URL"
                )
            }
            guard let speaker, !speaker.isEmpty else {
                throw ProbeArgumentError.missingRequiredOption("--speaker")
            }
        case .volcMusic:
            let candidate = (endpoint?.isEmpty == false) ? endpoint! : VolcMusicProbe.defaultEndpoint
            guard let url = URL(string: candidate),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty
            else {
                throw ProbeArgumentError.invalidValue(
                    option: "--endpoint",
                    value: candidate,
                    reason: "route volc-music requires an https URL"
                )
            }
            resolvedEndpoint = candidate
        }

        let resolvedKeyEnv = keyEnv ?? (route == .b ? "MM_SING_KEY" : "MM_TTS_KEY")
        let resolvedSecondaryEnv: String? = (route == .b || route == .volcMusic) ? nil : (secondaryEnv ?? "MM_TTS_SECONDARY_SECRET")
        let resolvedVariants: [SingProbeVariant] = (route == .a) ? (parsedVariants ?? [.a1, .a2]) : []

        return .sing(SingProbeOptions(
            route: route,
            outputDir: outputDir,
            songIndices: songIndices,
            driverID: driverID,
            voice: voice,
            endpoint: resolvedEndpoint,
            model: model,
            keyEnv: resolvedKeyEnv,
            secondaryEnv: resolvedSecondaryEnv,
            variants: resolvedVariants,
            bpm: bpm,
            seed: seed,
            speaker: speaker,
            resourceID: resourceID,
            singMode: singMode,
            akEnv: akEnv,
            skEnv: skEnv,
            billing: billing,
            modelVersion: modelVersion,
            durationSeconds: durationSeconds,
            lang: lang,
            prompt: route == .volcMusic ? prompt : nil,
            gender: route == .volcMusic ? gender : nil,
            timbre: route == .volcMusic ? timbre : nil,
            genre: route == .volcMusic ? genre : nil,
            genreExtra: route == .volcMusic ? genreExtra : nil,
            mood: route == .volcMusic ? mood : nil,
            instrument: route == .volcMusic ? instrument : nil,
            scene: route == .volcMusic ? scene : nil,
            key: route == .volcMusic ? key : nil,
            kmode: route == .volcMusic ? kmode : nil,
            tempo: route == .volcMusic ? tempo : nil,
            pollIntervalSeconds: pollIntervalSeconds,
            timeoutSeconds: timeoutSeconds
        ))
    }

    private static func parseSingBlind(_ args: [String]) throws -> ProbeCommand {
        var inputDir: String?
        var outputDir: String?
        var seed: UInt64 = 2026

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--in":
                inputDir = try nextValue(for: token, in: args, index: &index)
            case "--out":
                outputDir = try nextValue(for: token, in: args, index: &index)
            case "--seed":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let value = UInt64(raw) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected an unsigned 64-bit integer"
                    )
                }
                seed = value
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let inputDir, !inputDir.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--in")
        }
        guard let outputDir, !outputDir.isEmpty else {
            throw ProbeArgumentError.missingRequiredOption("--out")
        }

        return .singBlind(SingBlindOptions(
            inputDir: inputDir,
            outputDir: outputDir,
            seed: seed
        ))
    }

    private static func parseSongCompose(_ args: [String]) throws -> ProbeCommand {
        var baseURL = MemoryTextProbePlan.defaultBaseURL
        var model = MemoryTextProbePlan.defaultModel
        var keyEnv = "MM_MEMORY_TEXT_KEY"
        var maxCalls = SongComposeProbeFixtures.allCases.count
        var timeoutSeconds = 20.0
        var selectedIDs = Set<String>()

        let validIDs = Set(SongComposeProbeFixtures.allCases.map(\.id))
        let maxAllowed = SongComposeProbeFixtures.allCases.count

        var index = 0
        while index < args.count {
            let token = args[index]
            switch token {
            case "--help", "-h":
                return .help
            case "--base-url":
                baseURL = try nextValue(for: token, in: args, index: &index)
            case "--model":
                model = try nextValue(for: token, in: args, index: &index)
            case "--key-env":
                keyEnv = try nextValue(for: token, in: args, index: &index)
            case "--max-calls":
                let raw = try nextValue(for: token, in: args, index: &index)
                guard let parsed = Int(raw), (1...maxAllowed).contains(parsed) else {
                    throw ProbeArgumentError.invalidValue(
                        option: token,
                        value: raw,
                        reason: "expected integer in 1...\(maxAllowed)"
                    )
                }
                maxCalls = parsed
            case "--timeout-s":
                timeoutSeconds = try parsePositiveDouble(for: token, in: args, index: &index)
            case "--only":
                let raw = try nextValue(for: token, in: args, index: &index)
                for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                    let id = String(part).uppercased()
                    guard !id.isEmpty, validIDs.contains(id) else {
                        throw ProbeArgumentError.invalidValue(
                            option: token,
                            value: raw,
                            reason: "expected case IDs SC01...SC20"
                        )
                    }
                    selectedIDs.insert(id)
                }
            default:
                throw ProbeArgumentError.unknownOption(token)
            }
            index += 1
        }

        guard let normalizedBaseURL = MemoryTextProbeConfigurationValidator.normalizedBaseURL(baseURL) else {
            throw ProbeArgumentError.invalidValue(
                option: "--base-url",
                value: baseURL,
                reason: "expected an https base URL without credentials, query, fragment, whitespace, or /chat/completions suffix"
            )
        }
        guard let normalizedModel = MemoryTextProbeConfigurationValidator.normalizedModel(model) else {
            throw ProbeArgumentError.invalidValue(
                option: "--model",
                value: model,
                reason: "expected a non-empty model ID without whitespace or control characters"
            )
        }
        guard let normalizedKeyEnv = MemoryTextProbeConfigurationValidator.normalizedKeyEnvironmentVariableName(keyEnv) else {
            throw ProbeArgumentError.invalidValue(
                option: "--key-env",
                value: keyEnv,
                reason: "expected a non-empty environment variable name"
            )
        }

        let orderedOnly = SongComposeProbeFixtures.allCases
            .map(\.id)
            .filter { selectedIDs.contains($0) }

        return .songCompose(SongComposeProbeOptions(
            baseURL: normalizedBaseURL,
            model: normalizedModel,
            keyEnv: normalizedKeyEnv,
            maxCalls: maxCalls,
            timeoutSeconds: timeoutSeconds,
            onlyCaseIDs: orderedOnly
        ))
    }

    // MARK: - Primitive Parsers

    private static func nextValue(for option: String, in args: [String], index: inout Int) throws -> String {
        let nextIndex = index + 1
        guard nextIndex < args.count else {
            throw ProbeArgumentError.missingValue(option)
        }
        index = nextIndex
        return args[nextIndex]
    }

    private static func parsePositiveInt(for option: String, in args: [String], index: inout Int) throws -> Int {
        let raw = try nextValue(for: option, in: args, index: &index)
        guard let value = Int(raw), value > 0 else {
            throw ProbeArgumentError.invalidValue(option: option, value: raw, reason: "expected integer > 0")
        }
        return value
    }

    private static func parseNonNegativeInt(for option: String, in args: [String], index: inout Int) throws -> Int {
        let raw = try nextValue(for: option, in: args, index: &index)
        guard let value = Int(raw), value >= 0 else {
            throw ProbeArgumentError.invalidValue(option: option, value: raw, reason: "expected integer >= 0")
        }
        return value
    }

    private static func parseNonNegativeDouble(for option: String, in args: [String], index: inout Int) throws -> Double {
        let raw = try nextValue(for: option, in: args, index: &index)
        guard let value = Double(raw), value.isFinite, value >= 0 else {
            throw ProbeArgumentError.invalidValue(option: option, value: raw, reason: "expected number >= 0")
        }
        return value
    }

    private static func parsePositiveDouble(for option: String, in args: [String], index: inout Int) throws -> Double {
        let raw = try nextValue(for: option, in: args, index: &index)
        guard let value = Double(raw), value.isFinite, value > 0 else {
            throw ProbeArgumentError.invalidValue(option: option, value: raw, reason: "expected number > 0")
        }
        return value
    }
}
