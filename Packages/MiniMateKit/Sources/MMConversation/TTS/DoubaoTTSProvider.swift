import Foundation
import MMAudio
import MMCore
import MMSecurity
import os

/// Decoded word-alignment payload. `segmentText` is retained in addition to the word marks
/// because Doubao may split one flushed batch into several alignment segments; the live
/// provider concatenates those segments to decide when the batch's alignment coverage is complete.
public struct DoubaoTTSAlignmentPayload: Sendable, Equatable {
    public let segmentText: String
    public let marks: [AudioTimeMark]

    public init(segmentText: String, marks: [AudioTimeMark]) {
        self.segmentText = segmentText
        self.marks = marks
    }
}

/// Decoded representation of one Doubao Seed-TTS 3.0 bidirectional-streaming event.
/// The pure decoder intentionally drops unknown event payloads instead of logging them.
public enum DoubaoTTSInboundMessage: Sendable, Equatable {
    case ready(sessionID: String?)
    case audio(Data)
    case alignment(DoubaoTTSAlignmentPayload)
    case final(reason: String)
    case serverError(code: String?, message: String, param: String?, requestID: String?)
    case ignored(type: String)
    case malformed(reason: String)
}

/// Aggregate result of replaying sanitized Doubao TTS fixture frames through the pure decoder.
public struct DoubaoTTSReplayResult: Sendable, Equatable {
    public let events: [DoubaoTTSInboundMessage]
    public let audioFrameCount: Int
    public let audioByteCount: Int
    public let timeMarks: [AudioTimeMark]
    public let finalReasons: [String]
    public let serverErrorCount: Int
    public let ignoredTypes: [String]
    public let malformedCount: Int

    public init(
        events: [DoubaoTTSInboundMessage],
        audioFrameCount: Int,
        audioByteCount: Int,
        timeMarks: [AudioTimeMark],
        finalReasons: [String],
        serverErrorCount: Int,
        ignoredTypes: [String],
        malformedCount: Int
    ) {
        self.events = events
        self.audioFrameCount = audioFrameCount
        self.audioByteCount = audioByteCount
        self.timeMarks = timeMarks
        self.finalReasons = finalReasons
        self.serverErrorCount = serverErrorCount
        self.ignoredTypes = ignoredTypes
        self.malformedCount = malformedCount
    }
}

/// Doubao-specific voice controls parsed from the generic `EmotionParameterSet` bag.
/// `instruction` is serialized as the one-element official `voice_settings.instructions` array.
/// `inlineTag` is the legacy single-tag form; `inlinePrefix` is the canonical bracketed
/// multi-tag control prefix and takes precedence when present. `pauseStyle` names a
/// provider-local spoken-text pacing transform (currently only `hesitantEllipses`).
public struct DoubaoTTSVoiceControl: Sendable, Equatable {
    public let inlineTag: String?
    public let speed: Double?
    public let volume: Double?
    public let pitch: Int?
    public let instruction: String?
    public let inlinePrefix: String?
    public let pauseStyle: String?

    public init(
        inlineTag: String? = nil,
        speed: Double? = nil,
        volume: Double? = nil,
        pitch: Int? = nil,
        instruction: String? = nil,
        inlinePrefix: String? = nil,
        pauseStyle: String? = nil
    ) {
        self.inlineTag = inlineTag
        self.speed = speed
        self.volume = volume
        self.pitch = pitch
        self.instruction = instruction
        self.inlinePrefix = inlinePrefix
        self.pauseStyle = pauseStyle
    }

    /// Canonical bracketed inline control prefix to prepend on the wire. The explicit
    /// multi-tag prefix wins over the legacy single-tag spelling.
    public var resolvedInlinePrefix: String? {
        if let inlinePrefix, !inlinePrefix.isEmpty {
            return inlinePrefix
        }
        guard let inlineTag = inlineTag?.trimmingCharacters(in: .whitespacesAndNewlines),
              !inlineTag.isEmpty
        else {
            return nil
        }
        if inlineTag.hasPrefix("["), inlineTag.hasSuffix("]") {
            return inlineTag
        }
        return "[\(inlineTag)]"
    }
}

/// Pure protocol helpers for the 火山 Seed-TTS 3.0 bidirectional streaming WebSocket API.
///
/// Wire shape summary (official v3 streaming-input protocol):
/// - client: `init`, `text`, `flush`, `interrupt`, `close` JSON text events;
/// - server: `ready`, `audio` (base64), `alignment`, `final`, `error` JSON text events.
///
/// Keeping URL construction, frame encoding, and frame decoding here makes the live
/// provider small and allows deterministic offline tests without a network connection.
public enum DoubaoTTSProtocol {
    public static let streamingInputPathPrefix = "/api/v3/text-to-speech"
    public static let streamingInputPathSuffix = "streaming-input"
    public static let pcmSampleRate = 24_000
    public static let flushedFinalReason = "TTS_STREAM_FINAL_REASON_FLUSHED"
    public static let closedFinalReason = "TTS_STREAM_FINAL_REASON_CLOSED"

    /// Currently verified closed-set entries for the bidirectional streaming interface.
    /// Tags outside this conservative allowlist are ignored rather than emitted as
    /// ineffective text control; networked listening calibration can amend the list.
    public static let supportedInlineTags: Set<String> = [
        "happy", "excited", "sad", "angry", "nervous", "fearful", "panicked",
        "surprised", "disgusted", "desperate", "frustrated", "sarcastic",
        "stammering", "whispering", "shouting", "muttering", "tired", "crying",
        "trembling", "laughs", "chuckles", "giggles", "sobs", "scoffs",
        "inhales deeply", "gasps", "exhales sharply", "sighs", "pants", "wheezing",
        "clears throat", "coughs", "groans", "sniffs", "sneezes", "yawns",
    ]

    /// Builds the complete WebSocket URL from a user-provided bare `wss` service base URL.
    ///
    /// `serviceBase` must not contain a protocol path (other than `/`), query, fragment,
    /// or userinfo. `voiceID` is encoded as exactly one RFC 3986 path segment.
    public static func makeWebSocketURL(serviceBase: String, voiceID: String) throws -> URL {
        let trimmedBase = serviceBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            throw TTSError.invalidConfiguration("doubao-tts requires profile.customEndpoint as a wss service base URL")
        }
        let trimmedVoice = voiceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVoice.isEmpty else {
            throw TTSError.invalidConfiguration("doubao-tts requires a non-empty profile.voiceID")
        }
        guard !trimmedBase.contains("?"), !trimmedBase.contains("#") else {
            throw TTSError.invalidConfiguration("doubao-tts endpoint must be a service base URL without query or fragment")
        }
        guard var components = URLComponents(string: trimmedBase),
              components.scheme?.lowercased() == "wss",
              let host = components.host,
              !host.isEmpty
        else {
            throw TTSError.invalidConfiguration("doubao-tts endpoint must be a valid wss service base URL")
        }
        guard components.user == nil, components.password == nil else {
            throw TTSError.invalidConfiguration("doubao-tts endpoint must not contain userinfo")
        }
        guard components.query == nil, components.fragment == nil else {
            throw TTSError.invalidConfiguration("doubao-tts endpoint must not contain query or fragment")
        }
        guard components.path.isEmpty || components.path == "/" else {
            throw TTSError.invalidConfiguration("doubao-tts endpoint must not contain a protocol path")
        }

        let encodedVoice = percentEncodePathSegment(trimmedVoice)
        components.percentEncodedPath = "\(streamingInputPathPrefix)/\(encodedVoice)/\(streamingInputPathSuffix)"
        components.query = nil
        components.percentEncodedQuery = nil
        components.fragment = nil
        guard let url = components.url else {
            throw TTSError.invalidConfiguration("doubao-tts endpoint could not be constructed")
        }
        return url
    }

    /// RFC 3986 unreserved-character encoding for one path segment. In particular `/`,
    /// `?`, `#`, and `%` are always percent-encoded instead of becoming URL structure.
    public static func percentEncodePathSegment(_ value: String) -> String {
        var encoded = ""
        encoded.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            let isUppercaseLetter = byte >= 65 && byte <= 90
            let isLowercaseLetter = byte >= 97 && byte <= 122
            let isDigit = byte >= 48 && byte <= 57
            let isUnreservedPunctuation = byte == 45 || byte == 46 || byte == 95 || byte == 126
            if isUppercaseLetter || isLowercaseLetter || isDigit || isUnreservedPunctuation {
                encoded.append(String(decoding: [byte], as: UTF8.self))
            } else {
                encoded.append("%")
                let hex = String(byte, radix: 16, uppercase: true)
                if hex.count == 1 {
                    encoded.append("0")
                }
                encoded.append(hex)
            }
        }
        return encoded
    }

    /// Parses generic emotion mapping parameters into official voice settings plus
    /// closed-set inline controls. Numeric values are clamped to documented ranges.
    /// A non-empty `inlinePrefix` takes precedence over legacy `inlineTag`; if that
    /// prefix is malformed or contains any unknown tag, no inline prefix is used at all.
    public static func voiceControl(from parameters: EmotionParameterSet) -> DoubaoTTSVoiceControl {
        let rawPrefix = parameters.string("inlinePrefix") ?? parameters.string("inline_prefix")
        let trimmedPrefix = rawPrefix?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitInlinePrefix = trimmedPrefix?.isEmpty == false
        let inlinePrefix: String? = hasExplicitInlinePrefix ? normalizeInlinePrefix(trimmedPrefix) : nil

        let rawTag = parameters.string("inlineTag") ?? parameters.string("inline_tag")
        let inlineTag = normalizeInlineTag(rawTag)
        let pauseStyle = normalizePauseStyle(parameters.string("pauseStyle") ?? parameters.string("pause_style"))

        let speed = clampedFinite(parameters.number("speed"), lowerBound: 0.5, upperBound: 2.0)
        let volume = clampedFinite(parameters.number("volume"), lowerBound: 0.5, upperBound: 2.0)
        let pitch: Int?
        if let rawPitch = parameters.number("pitch"), rawPitch.isFinite {
            let clampedPitch = min(12.0, max(-12.0, rawPitch.rounded()))
            pitch = Int(clampedPitch)
        } else {
            pitch = nil
        }

        let rawInstruction = parameters.string("instructions") ?? parameters.string("instruction")
        let trimmedInstruction = rawInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instruction: String?
        if let trimmedInstruction, !trimmedInstruction.isEmpty {
            instruction = trimmedInstruction
        } else {
            instruction = nil
        }

        return DoubaoTTSVoiceControl(
            inlineTag: inlineTag,
            speed: speed,
            volume: volume,
            pitch: pitch,
            instruction: instruction,
            inlinePrefix: inlinePrefix,
            pauseStyle: pauseStyle
        )
    }

    /// Prepends a supported inline tag without changing the user-visible sentence.
    /// Seed-TTS inline tags are control markup; the service does not read them as 正文.
    public static func textByApplyingInlineTag(_ sentence: String, inlineTag: String?) -> String {
        guard let normalized = normalizeInlineTag(inlineTag) else {
            return sentence
        }
        return textByApplyingInlinePrefix(sentence, inlinePrefix: "[\(normalized)]")
    }

    /// Prepends a strictly validated bracketed inline control prefix. Adjacent control tags are
    /// emitted exactly as a user-calibrated sequence rather than being reordered or dropped.
    /// This matters because the vendor documents control tags as applying forward until the
    /// next control tag, so whether adjacent tags truly stack is a vendor behavior risk; when
    /// listening calibration selects a precise sequence, preserving that wire input is safer
    /// than making a local semantic assumption.
    public static func textByApplyingInlinePrefix(_ sentence: String, inlinePrefix: String?) -> String {
        guard let normalizedPrefix = normalizeInlinePrefix(inlinePrefix) else {
            return sentence
        }
        return "\(normalizedPrefix) \(sentence)"
    }

    /// Applies the configured spoken-text pacing style. Unknown values are ignored.
    static func spokenText(for sentence: String, pauseStyle: String?) -> String {
        guard normalizePauseStyle(pauseStyle) == "hesitantEllipses" else {
            return sentence
        }
        return textByApplyingHesitantEllipses(sentence)
    }

    /// shy 的口吻/节奏变换：只作用于送入 TTS 的 spoken text，不修改 UI 或对话文本。
    /// 句中停顿标点被逐个替换为省略号，以形成迟疑节奏；文字内容不变，句尾标点不变。
    /// 这是一一对应的一字符换一字符转换（不插入/删除字符），因此转换后字符串的
    /// Character 索引可以继续作为原句的 charOffset 透传。
    public static func textByApplyingHesitantEllipses(_ sentence: String) -> String {
        let replaceablePunctuation: Set<Character> = ["，", ",", "？", "?", "！", "!"]
        var characters = Array(sentence)
        guard let lastNonWhitespaceIndex = characters.lastIndex(where: { !$0.isWhitespace }) else {
            return sentence
        }

        // Treat a contiguous run of supported punctuation at the end as one terminal
        // punctuation cluster. For example, both characters in "？！" are sentence-final
        // punctuation and must remain untouched, while earlier clause punctuation is replaced.
        var terminalPunctuationStart = lastNonWhitespaceIndex
        if replaceablePunctuation.contains(characters[lastNonWhitespaceIndex]) {
            while terminalPunctuationStart > characters.startIndex {
                let previous = characters.index(before: terminalPunctuationStart)
                guard replaceablePunctuation.contains(characters[previous]) else {
                    break
                }
                terminalPunctuationStart = previous
            }
        }

        for index in characters.indices {
            guard index < terminalPunctuationStart,
                  replaceablePunctuation.contains(characters[index])
            else {
                continue
            }
            characters[index] = "…"
        }
        return String(characters)
    }

    /// Whitespace-insensitive key used only for alignment-coverage comparison. The service
    /// may segment or normalize whitespace/newlines differently from the caller's sentence;
    /// those differences must not prevent completion. Punctuation and non-whitespace text
    /// still have to match exactly and in order.
    static func alignmentCoverageKey(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    /// Encodes the initial configuration frame. PCM/24 kHz mono and subtitles are explicit;
    /// `model_id` is always supplied by user configuration rather than relying on a server default.
    public static func makeInitFrame(modelID: String, control: DoubaoTTSVoiceControl) -> String {
        var object: [String: Any] = [
            "event": "init",
            "model_id": modelID,
            "language_code": "auto",
            "output_format": [
                "format": "pcm",
                "sample_rate": pcmSampleRate,
            ],
            "enable_subtitle": true,
        ]

        var voiceSettings: [String: Any] = [:]
        if let speed = control.speed {
            voiceSettings["speed"] = speed
        }
        if let volume = control.volume {
            voiceSettings["volume"] = volume
        }
        if let pitch = control.pitch {
            voiceSettings["pitch"] = pitch
        }
        if let instruction = control.instruction, !instruction.isEmpty {
            voiceSettings["instructions"] = [instruction]
        }
        if !voiceSettings.isEmpty {
            object["voice_settings"] = voiceSettings
        }

        return serializeJSONObject(object)
    }

    public static func makeTextFrame(content: String) -> String {
        serializeJSONObject([
            "event": "text",
            "content": content,
        ])
    }

    public static func makeFlushFrame() -> String {
        #"{"event":"flush"}"#
    }

    public static func makeInterruptFrame() -> String {
        #"{"event":"interrupt"}"#
    }

    public static func makeCloseFrame() -> String {
        #"{"event":"close"}"#
    }

    /// Decodes one inbound JSON text frame. Error text is redacted here and again at the
    /// provider boundary, so upstream echoes cannot leak the API key into thrown errors.
    public static func decodeInboundFrame(
        _ text: String,
        secrets: [String] = [],
        stripInlineTagPrefix inlineTagToStrip: String? = nil,
        stripInlinePrefix inlinePrefixToStrip: String? = nil
    ) -> DoubaoTTSInboundMessage {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = object["event"] as? String,
              !event.isEmpty
        else {
            return .malformed(reason: "missing event field")
        }

        switch event {
        case "ready":
            return .ready(sessionID: object["session_id"] as? String)

        case "audio":
            guard let base64 = object["audio"] as? String,
                  let audioData = Data(base64Encoded: base64)
            else {
                return .malformed(reason: "invalid audio payload")
            }
            return .audio(audioData)

        case "alignment":
            var segmentText = object["text"] as? String ?? ""
            let explicitPrefix = normalizeInlinePrefix(inlinePrefixToStrip)
                ?? normalizeInlinePrefix(inlineTagToStrip)
            let legacyPrefix = normalizeInlineTag(inlineTagToStrip).map { "[\($0)]" }
            if let controlPrefix = explicitPrefix ?? legacyPrefix {
                let spacedPrefix = "\(controlPrefix) "
                if segmentText.hasPrefix(spacedPrefix) {
                    segmentText.removeFirst(spacedPrefix.count)
                } else if segmentText.hasPrefix(controlPrefix) {
                    segmentText.removeFirst(controlPrefix.count)
                }
            }
            let wordObjects = (object["words"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            return .alignment(DoubaoTTSAlignmentPayload(
                segmentText: segmentText,
                marks: makeTimeMarks(segmentText: segmentText, wordObjects: wordObjects)
            ))

        case "final":
            return .final(reason: object["reason"] as? String ?? "")

        case "error":
            let errorObject = object["error"] as? [String: Any]
            let rawCode = firstString(
                jsonValue("code", in: errorObject),
                jsonValue("type", in: errorObject),
                object["code"]
            )
            let rawMessage = firstString(
                jsonValue("message", in: errorObject),
                object["message"]
            ) ?? "unknown upstream error"
            let rawParam = firstString(jsonValue("param", in: errorObject))
            let rawRequestID = firstString(
                jsonValue("request_id", in: errorObject),
                object["request_id"]
            )
            return .serverError(
                code: rawCode.map { SecretRedactor.redact($0, secrets: secrets) },
                message: SecretRedactor.redact(rawMessage, secrets: secrets),
                param: rawParam.map { SecretRedactor.redact($0, secrets: secrets) },
                requestID: rawRequestID.map { SecretRedactor.redact($0, secrets: secrets) }
            )

        default:
            return .ignored(type: event)
        }
    }

    /// Replays inbound frames from a sanitized fixture without performing network I/O.
    /// Binary frames are classified as ignored because the documented v3 server events are JSON text.
    public static func replayFixture(_ records: [FixtureFrameRecord], secrets: [String] = []) -> DoubaoTTSReplayResult {
        var events: [DoubaoTTSInboundMessage] = []
        var audioFrameCount = 0
        var audioByteCount = 0
        var timeMarks: [AudioTimeMark] = []
        var finalReasons: [String] = []
        var serverErrorCount = 0
        var ignoredTypes: [String] = []
        var malformedCount = 0

        for record in records where record.direction == .inbound {
            let message: DoubaoTTSInboundMessage
            switch record.kind {
            case .text:
                guard let text = record.text else { continue }
                message = decodeInboundFrame(text, secrets: secrets)
            case .binary:
                message = .ignored(type: "binary")
            }

            events.append(message)
            switch message {
            case .audio(let data):
                audioFrameCount += 1
                audioByteCount += data.count
            case .alignment(let alignment):
                timeMarks.append(contentsOf: alignment.marks)
            case .final(let reason):
                finalReasons.append(reason)
            case .serverError:
                serverErrorCount += 1
            case .ignored(let type):
                ignoredTypes.append(type)
            case .malformed:
                malformedCount += 1
            case .ready:
                break
            }
        }

        return DoubaoTTSReplayResult(
            events: events,
            audioFrameCount: audioFrameCount,
            audioByteCount: audioByteCount,
            timeMarks: timeMarks,
            finalReasons: finalReasons,
            serverErrorCount: serverErrorCount,
            ignoredTypes: ignoredTypes,
            malformedCount: malformedCount
        )
    }

    /// Strictly parses a sequence like `[trembling] [stammering]`. Every tag must be
    /// bracketed, balanced, non-empty, and present in `supportedInlineTags`; whitespace
    /// outside tags is ignored, while any other non-tag text invalidates the whole prefix.
    /// The return value is canonicalized to single spaces between bracketed tags.
    private static func normalizeInlinePrefix(_ rawValue: String?) -> String? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }

        var tags: [String] = []
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            guard trimmed[index] == "[" else {
                return nil
            }
            let tagStart = trimmed.index(after: index)
            guard let tagEnd = trimmed[tagStart...].firstIndex(of: "]") else {
                return nil
            }
            let tag = String(trimmed[tagStart..<tagEnd])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard supportedInlineTags.contains(tag) else {
                return nil
            }
            tags.append(tag)

            index = trimmed.index(after: tagEnd)
            while index < trimmed.endIndex, trimmed[index].isWhitespace {
                index = trimmed.index(after: index)
            }
        }

        guard !tags.isEmpty else {
            return nil
        }
        return tags.map { "[\($0)]" }.joined(separator: " ")
    }

    private static func normalizeInlineTag(_ rawValue: String?) -> String? {
        guard var tag = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty
        else {
            return nil
        }
        if tag.hasPrefix("["), tag.hasSuffix("]"), tag.count > 2 {
            tag = String(tag.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return supportedInlineTags.contains(tag) ? tag : nil
    }

    private static func normalizePauseStyle(_ rawValue: String?) -> String? {
        guard let style = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              style == "hesitantEllipses"
        else {
            return nil
        }
        return style
    }

    private static func clampedFinite(_ value: Double?, lowerBound: Double, upperBound: Double) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(upperBound, max(lowerBound, value))
    }

    private static func makeTimeMarks(segmentText: String, wordObjects: [[String: Any]]) -> [AudioTimeMark] {
        var marks: [AudioTimeMark] = []
        marks.reserveCapacity(wordObjects.count)
        var searchStart = segmentText.startIndex

        for wordObject in wordObjects {
            guard let word = firstString(wordObject["word"]), !word.isEmpty else {
                continue
            }
            let startTime = jsonDouble(wordObject["startTime"])
                ?? jsonDouble(wordObject["start_time"])
                ?? jsonDouble(wordObject["endTime"])
                ?? jsonDouble(wordObject["end_time"])
                ?? 0

            var charOffset: Int?
            if !segmentText.isEmpty,
               let range = segmentText.range(
                   of: word,
                   options: [],
                   range: searchStart..<segmentText.endIndex
               )
            {
                charOffset = segmentText.distance(from: segmentText.startIndex, to: range.lowerBound)
                searchStart = range.upperBound
            }

            marks.append(AudioTimeMark(
                text: word,
                offsetSeconds: startTime,
                charOffset: charOffset
            ))
        }
        return marks
    }

    private static func jsonValue(_ key: String, in dictionary: [String: Any]?) -> Any? {
        guard let dictionary else { return nil }
        return dictionary[key]
    }

    private static func firstString(_ values: Any?...) -> String? {
        for value in values {
            if let string = value as? String, !string.isEmpty {
                return string
            }
        }
        return nil
    }

    private static func jsonDouble(_ value: Any?) -> Double? {
        if let double = value as? Double, double.isFinite {
            return double
        }
        if let number = value as? NSNumber {
            let double = number.doubleValue
            return double.isFinite ? double : nil
        }
        if let string = value as? String, let double = Double(string), double.isFinite {
            return double
        }
        return nil
    }

    private static func serializeJSONObject(_ object: [String: Any]) -> String {
        // All values constructed here are JSON-safe strings, numbers, arrays, and dictionaries.
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Driver descriptor/factory for the user-configured 火山 Doubao Seed-TTS 3.0 cloud driver.
public struct DoubaoTTSDriver: TTSProviderDriver {
    public static let driverID = "doubao-tts"

    public let descriptor: ProviderDriverDescriptor

    /// Conservative built-in fallback used only when neither an override nor the bundled
    /// resource can be loaded. It deliberately contains no voice field: runtime voice is
    /// always and exclusively `ProviderProfile.voiceID`.
    public static let fallbackEmotionMapping = TTSEmotionMapping(
        driverID: DoubaoTTSDriver.driverID,
        map: [
            .happy: EmotionParameterSet([
                "inlineTag": .string("happy"),
            ]),
            .gentle: EmotionParameterSet([
                "inlineTag": .string("whispering"),
            ]),
            .sad: EmotionParameterSet([
                "inlineTag": .string("sad"),
            ]),
            .surprised: EmotionParameterSet([
                "inlineTag": .string("gasps"),
            ]),
            .shy: EmotionParameterSet([
                // User-calibrated exact input. Even though adjacent control tags may not
                // truly stack under the vendor's forward-scoping rule, both are official
                // closed-set tags and the confirmed wire sequence is preserved as-is.
                "inlinePrefix": .string("[trembling] [stammering]"),
                "pauseStyle": .string("hesitantEllipses"),
            ]),
            .playful: EmotionParameterSet([
                "inlineTag": .string("excited"),
            ]),
            .concerned: EmotionParameterSet([
                "inlineTag": .string("tired"),
            ]),
            .neutral: EmotionParameterSet([
                "instructions": .string("情绪表达鲜明自然，语气有感染力"),
            ]),
        ]
    )

    public init() {
        self.descriptor = ProviderDriverDescriptor(
            id: DoubaoTTSDriver.driverID,
            role: .emotionalTTS,
            displayName: "火山豆包语音合成 3.0",
            summary: "连接用户配置的火山 Seed-TTS 双向流式服务基址，输出 24 kHz PCM，并透传字词级时间戳。",
            requiresPrimarySecret: true,
            supportsSecondarySecret: false,
            isBuiltInMock: false
        )
    }

    public func makeProvider(
        profile: ProviderProfile,
        credentials: ProviderCredentials?,
        context: DriverBuildContext
    ) throws -> any TTSProvider {
        let endpoint = try DoubaoTTSProtocol.makeWebSocketURL(
            serviceBase: profile.customEndpoint ?? "",
            voiceID: profile.voiceID ?? ""
        )
        guard let modelID = profile.modelName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !modelID.isEmpty
        else {
            throw TTSError.invalidConfiguration("doubao-tts requires a non-empty profile.modelName for model_id")
        }
        guard let primarySecret = credentials?.primarySecret.trimmingCharacters(in: .whitespacesAndNewlines),
              !primarySecret.isEmpty
        else {
            throw TTSError.invalidConfiguration("doubao-tts requires a primary API key")
        }

        let bundledMapping = try? TTSEmotionMapping.loadBundled(for: DoubaoTTSDriver.driverID)
        let emotionMapping = context.emotionMappingOverride
            ?? bundledMapping
            ?? DoubaoTTSDriver.fallbackEmotionMapping

        return DoubaoTTSProvider(
            endpoint: endpoint,
            modelID: modelID,
            primarySecret: primarySecret,
            transport: context.webSocketTransport,
            emotionMapping: emotionMapping
        )
    }
}

private struct ActiveDoubaoTTSStream {
    var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation
    var task: Task<Void, Never>?
}

/// Lock-protected registry of active TTS streams. This object intentionally does not
/// retain `DoubaoTTSProvider`, so producer tasks cannot keep the provider alive and deinit
/// can linearize cancellation in the same way as `FakeTTSProvider`.
private final class DoubaoTTSStreamRegistry: @unchecked Sendable {
    private struct State {
        var activeStreams: [UUID: ActiveDoubaoTTSStream] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func insert(id: UUID, continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation) {
        state.withLock { s in
            s.activeStreams[id] = ActiveDoubaoTTSStream(continuation: continuation, task: nil)
        }
    }

    @discardableResult
    func attachTask(id: UUID, task: Task<Void, Never>) -> Bool {
        state.withLock { s in
            guard s.activeStreams[id] != nil else { return false }
            s.activeStreams[id]?.task = task
            return true
        }
    }

    func isActive(id: UUID) -> Bool {
        state.withLock { $0.activeStreams[id] != nil }
    }

    /// TTS-5 linearization is owned by remove/finish, not by yielding under the registry lock.
    /// `AsyncThrowingStream.Continuation.yield` may resume a consumer task that is concurrently
    /// being cancelled; doing that while holding this unfair lock can invert lock order with the
    /// stream termination handler. A yield that loses the race with finish is dropped by the stream.
    @discardableResult
    func yield(id: UUID, chunk: AudioChunk) -> Bool {
        let continuation = state.withLock { s -> AsyncThrowingStream<AudioChunk, Error>.Continuation? in
            guard !Task.isCancelled, let entry = s.activeStreams[id] else {
                return nil
            }
            return entry.continuation
        }
        guard let continuation else { return false }
        continuation.yield(chunk)
        return true
    }

    @discardableResult
    func remove(id: UUID) -> ActiveDoubaoTTSStream? {
        state.withLock { $0.activeStreams.removeValue(forKey: id) }
    }

    func removeAll() -> [ActiveDoubaoTTSStream] {
        state.withLock { s in
            let entries = Array(s.activeStreams.values)
            s.activeStreams.removeAll()
            return entries
        }
    }

    func finish(id: UUID, throwing error: (any Error)? = nil) {
        guard let entry = remove(id: id) else { return }
        if let error {
            entry.continuation.finish(throwing: error)
        } else {
            entry.continuation.finish()
        }
    }
}

private struct QueuedDoubaoTTSJob: Sendable {
    let id: UUID
    let sentence: String
    let control: DoubaoTTSVoiceControl
}

/// Mutable runtime flags for one batch. The lock makes the object safe to capture in a
/// watchdog task even though all meaningful transitions are driven back onto the coordinator actor.
private final class DoubaoBatchRuntimeState: @unchecked Sendable {
    private struct Flags {
        var batchBarrierSatisfied = false
        var alignmentGraceExpired = false
        var responseTimeoutExpired = false
    }

    private let state = OSAllocatedUnfairLock(initialState: Flags())

    var batchBarrierSatisfied: Bool {
        get { state.withLock { $0.batchBarrierSatisfied } }
        set { state.withLock { $0.batchBarrierSatisfied = newValue } }
    }

    var alignmentGraceExpired: Bool {
        get { state.withLock { $0.alignmentGraceExpired } }
        set { state.withLock { $0.alignmentGraceExpired = newValue } }
    }

    var responseTimeoutExpired: Bool {
        get { state.withLock { $0.responseTimeoutExpired } }
        set { state.withLock { $0.responseTimeoutExpired = newValue } }
    }
}

/// Actor-owned long-lived Doubao session. Jobs are explicitly dequeued one at a time
/// because the bidirectional-streaming protocol does not support interleaving multiple
/// text batches on one connection.
///
/// Session-level voice settings are fixed at `init` time. Doubao cannot vary
/// `speed`/`volume`/`pitch`/`instructions` inside an already-initialized long-lived
/// session, so non-neutral emotion entries intentionally contribute only their
/// per-sentence inline controls and spoken-text pacing style; session defaults come
/// solely from the neutral mapping.
private actor DoubaoTTSSessionCoordinator {
    private let endpoint: URL
    private let modelID: String
    private let primarySecret: String
    private let transport: any WebSocketTransport
    private let registry: DoubaoTTSStreamRegistry
    private let sessionControl: DoubaoTTSVoiceControl
    private let alignmentGrace: Duration
    private let responseTimeout: Duration

    private var queuedJobs: [QueuedDoubaoTTSJob] = []
    private var isProcessing = false
    private var currentJobID: UUID?
    private var workerTask: Task<Void, Never>?
    private var workerGeneration = 0
    private var connection: (any WebSocketConnection)?
    private var sessionReady = false
    private var connectionEpoch = 0
    // Watchdog slots are owned by the job that armed them. Cancellation invalidates the
    // current worker before a replacement job starts, but the obsolete worker's asynchronous
    // receive/catch cleanup may still run afterwards. Ownership checks prevent that late
    // cleanup from cancelling or overwriting the replacement job's watchdog.
    private var alignmentWatchdogTask: (jobID: UUID, task: Task<Void, Never>)?
    private var responseWatchdogTask: (jobID: UUID, task: Task<Void, Never>)?

    init(
        endpoint: URL,
        modelID: String,
        primarySecret: String,
        transport: any WebSocketTransport,
        emotionMapping: TTSEmotionMapping,
        registry: DoubaoTTSStreamRegistry,
        alignmentGrace: Duration,
        responseTimeout: Duration
    ) {
        self.endpoint = endpoint
        self.modelID = modelID
        self.primarySecret = primarySecret
        self.transport = transport
        self.registry = registry
        self.alignmentGrace = alignmentGrace
        self.responseTimeout = responseTimeout
        self.sessionControl = DoubaoTTSProtocol.voiceControl(from: emotionMapping.params(for: .neutral))
    }

    func enqueue(_ job: QueuedDoubaoTTSJob) {
        queuedJobs.append(job)
        startProcessingIfNeeded()
    }

    /// Cancels either a still-queued job or the currently running batch. Per-batch
    /// cancellation is deliberately conservative: because final/audio frames already in
    /// flight cannot be reliably attributed after an interrupt, the connection is reset
    /// and the next queued synthesis will establish a fresh session.
    func cancelStream(id: UUID) async {
        queuedJobs.removeAll { $0.id == id }
        guard currentJobID == id else { return }
        invalidateWorker()
        await resetConnection(reason: "stream cancelled")
        startProcessingIfNeeded()
    }

    /// Clears all queued work and tears down the underlying socket. The coordinator
    /// itself remains reusable; a later job performs connect+init again.
    func cancelAll() async {
        queuedJobs.removeAll()
        invalidateWorker()
        await resetConnection(reason: "cancelAll")
    }

    private func startProcessingIfNeeded() {
        guard !isProcessing, !queuedJobs.isEmpty else { return }
        isProcessing = true
        let generation = workerGeneration
        workerTask = Task<Void, Never> { await self.processQueue(generation: generation) }
    }

    /// Marks the current worker as obsolete and cancels it. Cancellation is especially
    /// important while `connect()` is still in flight; the generation check then prevents
    /// a late completion from being treated as the reusable session.
    private func invalidateWorker() {
        workerGeneration += 1
        workerTask?.cancel()
        workerTask = nil
        alignmentWatchdogTask?.task.cancel()
        alignmentWatchdogTask = nil
        responseWatchdogTask?.task.cancel()
        responseWatchdogTask = nil
        isProcessing = false
        currentJobID = nil
    }

    private func processQueue(generation: Int) async {
        while generation == workerGeneration, !queuedJobs.isEmpty {
            let job = queuedJobs.removeFirst()
            guard registry.isActive(id: job.id) else { continue }
            currentJobID = job.id
            await perform(job)
            guard generation == workerGeneration else { return }
            currentJobID = nil
        }
        if generation == workerGeneration {
            isProcessing = false
            workerTask = nil
        }
    }

    /// Returns the already-ready long-lived session, or establishes and initializes one.
    /// The init handshake waits for `ready` before any text batch is sent.
    private func ensureReadyConnection(
        jobID: UUID,
        runtimeState: DoubaoBatchRuntimeState
    ) async throws -> any WebSocketConnection {
        if let connection, sessionReady {
            return connection
        }

        // This should not happen in normal operation, but closing a half-initialized
        // stale socket is safer than attempting to reuse unknown protocol state.
        if let staleConnection = connection {
            connection = nil
            sessionReady = false
            await staleConnection.close(code: 1000, reason: "stale session reset")
        }
        guard registry.isActive(id: jobID) else {
            throw TTSError.cancelled
        }

        let epoch = connectionEpoch
        let openedConnection = try await transport.connect(
            url: endpoint,
            headers: ["X-Api-Key": primarySecret]
        )
        guard connectionEpoch == epoch else {
            // resetConnection may run while connect() is suspended. Do not leak a socket
            // that was established after cancellation had already won the race.
            await openedConnection.close(code: 1000, reason: "connect cancelled")
            throw TTSError.cancelled
        }
        connection = openedConnection
        sessionReady = false

        try await openedConnection.send(.text(DoubaoTTSProtocol.makeInitFrame(
            modelID: modelID,
            control: sessionControl
        )))

        let secrets = [primarySecret]
        while true {
            let incoming = try await openedConnection.receive()
            refreshResponseWatchdog(jobID: jobID, epoch: epoch, runtimeState: runtimeState)
            guard connectionEpoch == epoch else {
                throw TTSError.cancelled
            }
            guard case .text(let rawText) = incoming else {
                // The documented v3 server protocol uses JSON text messages.
                continue
            }

            switch DoubaoTTSProtocol.decodeInboundFrame(rawText, secrets: secrets) {
            case .ready:
                sessionReady = true
                return openedConnection

            case .serverError(let code, let message, let param, let requestID):
                throw TTSError.synthesisFailed(DoubaoTTSProvider.formatServerError(
                    code: code,
                    message: message,
                    param: param,
                    requestID: requestID,
                    secrets: secrets
                ))

            case .malformed(let reason):
                throw TTSError.synthesisFailed("doubao-tts malformed server frame during init: \(reason)")

            case .final:
                throw TTSError.synthesisFailed("doubao-tts session finalized before ready")

            case .audio, .alignment:
                throw TTSError.synthesisFailed("doubao-tts server sent media before ready")

            case .ignored:
                continue
            }
        }
    }

    /// Starts or refreshes the batch response watchdog. This is intentionally independent
    /// of the alignment grace: the alignment grace only covers the known-good case where
    /// flushed finals arrived but trailing subtitle metadata is missing. If the server never
    /// answers init/text at all, closing the socket is the only transport-level way to unblock
    /// `receive()`; the job then fails instead of head-of-line blocking the FIFO forever.
    private func refreshResponseWatchdog(
        jobID: UUID,
        epoch: Int,
        runtimeState: DoubaoBatchRuntimeState
    ) {
        if let existing = responseWatchdogTask,
           existing.jobID != jobID,
           currentJobID != jobID
        {
            // An obsolete worker may still receive a late frame after cancellation. It must
            // not replace the watchdog owned by the replacement job.
            return
        }
        responseWatchdogTask?.task.cancel()
        let task = Task {
            try? await Task.sleep(for: responseTimeout)
            guard !Task.isCancelled else { return }
            await self.responseWatchdogDidFire(jobID: jobID, epoch: epoch, runtimeState: runtimeState)
        }
        responseWatchdogTask = (jobID: jobID, task: task)
    }

    private func responseWatchdogDidFire(
        jobID: UUID,
        epoch: Int,
        runtimeState: DoubaoBatchRuntimeState
    ) async {
        guard currentJobID == jobID,
              connectionEpoch == epoch,
              !runtimeState.responseTimeoutExpired
        else {
            return
        }
        runtimeState.responseTimeoutExpired = true
        await resetConnection(reason: "response timeout")
    }

    private func stopResponseWatchdog(jobID: UUID) {
        guard responseWatchdogTask?.jobID == jobID else { return }
        responseWatchdogTask?.task.cancel()
        responseWatchdogTask = nil
    }

    /// Starts the conservative post-final barrier watchdog. Doubao normally emits the two
    /// flushed finals first and then the subtitle/alignment segments a few hundred ms later.
    /// If that trailing metadata never arrives, closing the socket is the only transport-level
    /// way to unblock `receive()`; the batch is then finished with any partial marks already
    /// collected and the session is not reused, so a late straggler cannot contaminate the next batch.
    private func startAlignmentWatchdog(
        jobID: UUID,
        epoch: Int,
        runtimeState: DoubaoBatchRuntimeState
    ) {
        if let existing = alignmentWatchdogTask,
           existing.jobID != jobID,
           currentJobID != jobID
        {
            return
        }
        alignmentWatchdogTask?.task.cancel()
        runtimeState.alignmentGraceExpired = false
        let task = Task {
            try? await Task.sleep(for: alignmentGrace)
            guard !Task.isCancelled else { return }
            await self.alignmentWatchdogDidFire(jobID: jobID, epoch: epoch, runtimeState: runtimeState)
        }
        alignmentWatchdogTask = (jobID: jobID, task: task)
    }

    private func alignmentWatchdogDidFire(
        jobID: UUID,
        epoch: Int,
        runtimeState: DoubaoBatchRuntimeState
    ) async {
        guard currentJobID == jobID,
              connectionEpoch == epoch,
              !runtimeState.batchBarrierSatisfied,
              !runtimeState.alignmentGraceExpired
        else {
            return
        }
        runtimeState.alignmentGraceExpired = true
        await resetConnection(reason: "alignment grace expired")
    }

    private func stopAlignmentWatchdog(jobID: UUID) {
        guard alignmentWatchdogTask?.jobID == jobID else { return }
        alignmentWatchdogTask?.task.cancel()
        alignmentWatchdogTask = nil
    }

    private func perform(_ job: QueuedDoubaoTTSJob) async {
        await perform(job, retryCount: 0)
    }

    /// Performs one FIFO job. A transport-level half-dead connection may be retried once,
    /// but only before any audio samples have been yielded to the user-visible stream.
    private func perform(_ job: QueuedDoubaoTTSJob, retryCount: Int) async {
        guard registry.isActive(id: job.id) else { return }

        let performEpoch = connectionEpoch
        let runtimeState = DoubaoBatchRuntimeState()
        refreshResponseWatchdog(jobID: job.id, epoch: performEpoch, runtimeState: runtimeState)
        let secrets = [primarySecret]
        var byteAligner = PCMByteAligner()
        var pendingMarks: [AudioTimeMark] = []
        var emittedAudioSeconds = 0.0
        var didEmitAudioSamples = false
        var flushedFinalCount = 0
        var accumulatedAlignmentText = ""
        var alignmentCoverageComplete = false
        var reachedCompleteBarrier = false
        var fallbackAlignmentCharacterOffset = 0
        // `spokenSentence` is the provider-local text actually sent after the optional
        // hesitantEllipses pacing transform. The transform is length-preserving, so every
        // Character offset found in it is also the same Character offset in `job.sentence`.
        let spokenSentence = DoubaoTTSProtocol.spokenText(
            for: job.sentence,
            pauseStyle: job.control.pauseStyle
        )
        var targetMarkSearchStart = spokenSentence.startIndex
        let alignmentTargetKey = DoubaoTTSProtocol.alignmentCoverageKey(spokenSentence)

        stopAlignmentWatchdog(jobID: job.id)
        defer {
            stopAlignmentWatchdog(jobID: job.id)
        }

        let startedWithReusedConnection = (connection != nil && sessionReady)
        do {
            let activeConnection = try await ensureReadyConnection(jobID: job.id, runtimeState: runtimeState)
            guard registry.isActive(id: job.id) else { throw TTSError.cancelled }

            let protocolText = DoubaoTTSProtocol.textByApplyingInlinePrefix(
                spokenSentence,
                inlinePrefix: job.control.resolvedInlinePrefix
            )
            try await activeConnection.send(.text(DoubaoTTSProtocol.makeTextFrame(content: protocolText)))
            guard registry.isActive(id: job.id) else { throw TTSError.cancelled }
            try await activeConnection.send(.text(DoubaoTTSProtocol.makeFlushFrame()))
            // Real-protocol probing showed that a single flush can leave word alignment
            // pending until a later batch/close. The second empty flush is intentionally
            // sent up front as an alignment barrier: the service answers with a second
            // FLUSHED final and then reliably emits this batch's alignment segments.
            try await activeConnection.send(.text(DoubaoTTSProtocol.makeFlushFrame()))

            receiveLoop: while registry.isActive(id: job.id) {
                let incoming = try await activeConnection.receive()
                refreshResponseWatchdog(jobID: job.id, epoch: performEpoch, runtimeState: runtimeState)
                guard registry.isActive(id: job.id) else {
                    break receiveLoop
                }
                guard case .text(let rawText) = incoming else {
                    // Binary frames are outside the documented JSON-text server protocol.
                    continue
                }

                switch DoubaoTTSProtocol.decodeInboundFrame(
                    rawText,
                    secrets: secrets,
                    stripInlinePrefix: job.control.resolvedInlinePrefix
                ) {
                case .ready:
                    // A long-lived session sends ready once during init. If an implementation
                    // repeats it, it carries no media and does not affect the current batch.
                    continue

                case .audio(let audioBytes):
                    let alignedBytes = byteAligner.append(audioBytes)
                    guard !alignedBytes.isEmpty else { continue }

                    // Alignment may arrive independently from audio. Attach buffered marks whose
                    // start timestamps fall inside this PCM block; later marks stay pending for
                    // subsequent blocks. Any remainder is emitted as a trailing metadata-only chunk
                    // after the flushed final event so no word timestamps are dropped.
                    let sampleCount = alignedBytes.count / MemoryLayout<Int16>.size
                    let chunkEndSeconds = emittedAudioSeconds + Double(sampleCount) / Double(DoubaoTTSProtocol.pcmSampleRate)
                    emittedAudioSeconds = chunkEndSeconds

                    var marks: [AudioTimeMark] = []
                    if !pendingMarks.isEmpty {
                        var remainingMarks: [AudioTimeMark] = []
                        remainingMarks.reserveCapacity(pendingMarks.count)
                        for mark in pendingMarks {
                            if mark.offsetSeconds < chunkEndSeconds {
                                marks.append(mark)
                            } else {
                                remainingMarks.append(mark)
                            }
                        }
                        pendingMarks = remainingMarks
                    }

                    let chunk = AudioChunk(
                        pcmData: alignedBytes,
                        sampleRate: DoubaoTTSProtocol.pcmSampleRate,
                        hostTime: 0,
                        marks: marks
                    )
                    if !registry.yield(id: job.id, chunk: chunk) {
                        break receiveLoop
                    }
                    didEmitAudioSamples = true

                case .alignment(let alignment):
                    // Doubao can split one batch into several alignment segments. Decoder-provided
                    // offsets are segment-local, so remap ordered words onto the spoken sentence
                    // whenever possible. Because hesitantEllipses is length-preserving, those
                    // spoken-sentence offsets are also valid charOffset values in the original
                    // user-visible sentence. The cumulative segment offset remains as a fallback
                    // for vendor words that cannot be found verbatim (for example inserted whitespace).
                    var segmentMarks: [AudioTimeMark] = []
                    segmentMarks.reserveCapacity(alignment.marks.count)
                    for mark in alignment.marks {
                        var charOffset = mark.charOffset.map { $0 + fallbackAlignmentCharacterOffset }
                        if targetMarkSearchStart < spokenSentence.endIndex,
                           let range = spokenSentence.range(
                               of: mark.text,
                               options: [],
                               range: targetMarkSearchStart..<spokenSentence.endIndex
                           )
                        {
                            charOffset = spokenSentence.distance(from: spokenSentence.startIndex, to: range.lowerBound)
                            targetMarkSearchStart = range.upperBound
                        }
                        segmentMarks.append(AudioTimeMark(
                            text: mark.text,
                            offsetSeconds: mark.offsetSeconds,
                            charOffset: charOffset
                        ))
                    }
                    fallbackAlignmentCharacterOffset += alignment.segmentText.count
                    pendingMarks.append(contentsOf: segmentMarks)

                    accumulatedAlignmentText += alignment.segmentText
                    if !alignmentCoverageComplete,
                       DoubaoTTSProtocol.alignmentCoverageKey(accumulatedAlignmentText) == alignmentTargetKey
                    {
                        alignmentCoverageComplete = true
                    }
                    if alignmentCoverageComplete && flushedFinalCount >= 2 {
                        reachedCompleteBarrier = true
                        runtimeState.batchBarrierSatisfied = true
                        break receiveLoop
                    }

                case .final(let reason):
                    if reason == DoubaoTTSProtocol.flushedFinalReason {
                        flushedFinalCount += 1
                        if flushedFinalCount == 1 {
                            startAlignmentWatchdog(jobID: job.id, epoch: performEpoch, runtimeState: runtimeState)
                        }
                        // Neither the first nor the second FLUSHED final ends the user-visible
                        // stream by itself. They only delimit audio; alignment metadata is still
                        // allowed to arrive afterwards. Requiring both finals also consumes the
                        // empty-flush barrier response before this long-lived session is reused.
                        if alignmentCoverageComplete && flushedFinalCount >= 2 {
                            reachedCompleteBarrier = true
                            runtimeState.batchBarrierSatisfied = true
                            break receiveLoop
                        }
                        continue
                    }
                    if reason == DoubaoTTSProtocol.closedFinalReason {
                        throw TTSError.synthesisFailed("doubao-tts session closed before flush completion")
                    }
                    let cleanReason = SecretRedactor.redact(reason, secrets: secrets)
                    throw TTSError.synthesisFailed("doubao-tts unexpected final reason before flush completion: \(cleanReason)")

                case .serverError(let code, let message, let param, let requestID):
                    throw TTSError.synthesisFailed(DoubaoTTSProvider.formatServerError(
                        code: code,
                        message: message,
                        param: param,
                        requestID: requestID,
                        secrets: secrets
                    ))

                case .ignored:
                    continue

                case .malformed(let reason):
                    throw TTSError.synthesisFailed("doubao-tts malformed server frame: \(reason)")
                }
            }

            // Leaving after text/flush but before the complete two-final + alignment barrier
            // means the session may have an in-flight or partially consumed batch. Treat that as
            // cancellation and reset below rather than letting the next sentence consume trailing frames.
            if !reachedCompleteBarrier {
                throw TTSError.cancelled
            }
        } catch {
            if runtimeState.responseTimeoutExpired {
                if retryCount == 0,
                   registry.isActive(id: job.id),
                   startedWithReusedConnection,
                   !didEmitAudioSamples
                {
                    await prepareForRetry(
                        jobID: job.id,
                        performEpoch: performEpoch,
                        reason: "retry after response timeout"
                    )
                    await perform(job, retryCount: retryCount + 1)
                    return
                }

                if registry.isActive(id: job.id) {
                    registry.finish(id: job.id, throwing: TTSError.synthesisFailed(
                        SecretRedactor.redact("doubao-tts response timeout before batch completion", secrets: secrets)
                    ))
                } else {
                    registry.finish(id: job.id)
                }
                stopResponseWatchdog(jobID: job.id)
                return
            }

            guard runtimeState.alignmentGraceExpired, registry.isActive(id: job.id) else {
                if retryCount == 0,
                   registry.isActive(id: job.id),
                   !didEmitAudioSamples,
                   isRetryableTransportError(error)
                {
                    await prepareForRetry(
                        jobID: job.id,
                        performEpoch: performEpoch,
                        reason: "retry after transport failure"
                    )
                    await perform(job, retryCount: retryCount + 1)
                    return
                }

                if registry.isActive(id: job.id) {
                    registry.finish(id: job.id, throwing: DoubaoTTSProvider.mapStreamingError(error, secrets: secrets))
                } else {
                    // Cancellation/termination paths already removed and finished the stream.
                    registry.finish(id: job.id)
                }
                // Any upstream/protocol/transport failure leaves the session state unknown.
                // Reset conservatively; the next queued job can establish a clean connection.
                // If cancellation already reset the session, this obsolete worker must not close
                // a replacement connection that a newer worker may have established meanwhile.
                if performEpoch == connectionEpoch {
                    await resetConnection(reason: "synthesis failure")
                }
                stopResponseWatchdog(jobID: job.id)
                return
            }

            // The watchdog expired while the batch was otherwise active. It has already closed
            // and invalidated the socket, so the receive error above is expected rather than a
            // user-visible synthesis failure. Finish normally below with whatever partial marks
            // were collected; because the session is not reused, a late alignment straggler cannot
            // be misattributed to the next queued sentence.
        }

        if !pendingMarks.isEmpty {
            let metadataChunk = AudioChunk(
                samples: [],
                sampleRate: DoubaoTTSProtocol.pcmSampleRate,
                hostTime: 0,
                marks: pendingMarks
            )
            _ = registry.yield(id: job.id, chunk: metadataChunk)
        }
        stopResponseWatchdog(jobID: job.id)
        registry.finish(id: job.id)
    }

    /// Retry is limited to errors that mean the current socket/connect attempt cannot be trusted.
    /// HTTP rejections, explicit server errors, malformed protocol frames, cancellation, and
    /// alignment-grace completion deliberately stay non-retryable.
    private func isRetryableTransportError(_ error: any Error) -> Bool {
        guard let transportError = error as? WebSocketTransportError else { return false }
        switch transportError {
        case .transportFailure, .connectionClosed:
            return true
        case .httpRejected:
            return false
        }
    }

    /// Stops this attempt's watchdogs and conservatively disposes the socket it used. If a
    /// watchdog/cancellation already advanced `connectionEpoch`, the reset has happened (or
    /// cancellation owns the stream) and this obsolete attempt must not close a replacement.
    private func prepareForRetry(jobID: UUID, performEpoch: Int, reason: String) async {
        stopResponseWatchdog(jobID: jobID)
        stopAlignmentWatchdog(jobID: jobID)
        if performEpoch == connectionEpoch {
            await resetConnection(reason: reason)
        }
    }

    /// Resets the transport immediately. Intentional teardown uses WebSocket close rather
    /// than a protocol `close` event because cancellation is abortive; normal synthesis
    /// batches never send `close` and finish after the double-flush finals plus complete
    /// alignment coverage (or after the conservative alignment grace has invalidated the socket).
    private func resetConnection(reason: String) async {
        connectionEpoch += 1
        sessionReady = false
        guard let connection else { return }
        self.connection = nil
        await connection.close(code: 1000, reason: reason)
    }
}

/// Chains the small producer tasks that enqueue synthesis jobs. `synthesize` itself is
/// synchronous, so without this tail chain two jobs created back-to-back could reach the
/// coordinator actor in scheduler-dependent order. The chain defines FIFO order by lock
/// acquisition while keeping the network worker strictly serial.
private final class DoubaoTTSEnqueueSerializer: @unchecked Sendable {
    private struct State {
        var tail: Task<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func enqueue(
        job: QueuedDoubaoTTSJob,
        coordinator: DoubaoTTSSessionCoordinator
    ) -> Task<Void, Never> {
        state.withLock { s in
            let previous = s.tail
            let task = Task<Void, Never> {
                if let previous {
                    await previous.value
                }
                guard !Task.isCancelled else { return }
                await coordinator.enqueue(job)
            }
            s.tail = task
            return task
        }
    }
}

/// Live Doubao Seed-TTS provider. Every network frame goes through the injected
/// `WebSocketTransport`; no `URLSession` is constructed here.
public final class DoubaoTTSProvider: TTSProvider, @unchecked Sendable {
    public let outputFormat: AudioFormatDescription = .pcm24kMono

    private let emotionMapping: TTSEmotionMapping
    private let registry: DoubaoTTSStreamRegistry
    private let coordinator: DoubaoTTSSessionCoordinator
    private let enqueueSerializer = DoubaoTTSEnqueueSerializer()

    init(
        endpoint: URL,
        modelID: String,
        primarySecret: String,
        transport: any WebSocketTransport,
        emotionMapping: TTSEmotionMapping,
        alignmentGrace: Duration = .seconds(1),
        responseTimeout: Duration = .seconds(10)
    ) {
        let registry = DoubaoTTSStreamRegistry()
        self.emotionMapping = emotionMapping
        self.registry = registry
        self.coordinator = DoubaoTTSSessionCoordinator(
            endpoint: endpoint,
            modelID: modelID,
            primarySecret: primarySecret,
            transport: transport,
            emotionMapping: emotionMapping,
            registry: registry,
            alignmentGrace: alignmentGrace,
            responseTimeout: responseTimeout
        )
    }

    deinit {
        let active = registry.removeAll()
        for entry in active {
            entry.task?.cancel()
            entry.continuation.finish()
        }
        let coordinator = self.coordinator
        Task { await coordinator.cancelAll() }
    }

    public func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        guard !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }

        let streamID = UUID()
        let registry = self.registry
        let coordinator = self.coordinator
        let enqueueSerializer = self.enqueueSerializer

        // Only inline controls and spoken-text pacing are per-sentence controls in a
        // long-lived initialized session. Init-level controls (speed/volume/pitch/
        // instructions) on non-neutral emotion entries are intentionally not applied
        // per sentence; the session uses the neutral/default voice settings fixed by
        // the coordinator at connection init.
        let mappedControl = DoubaoTTSProtocol.voiceControl(from: emotionMapping.params(for: emotion))
        let jobControl = DoubaoTTSVoiceControl(
            inlineTag: mappedControl.inlineTag,
            speed: nil,
            volume: nil,
            pitch: nil,
            instruction: nil,
            inlinePrefix: mappedControl.inlinePrefix,
            pauseStyle: mappedControl.pauseStyle
        )

        return AsyncThrowingStream { continuation in
            registry.insert(id: streamID, continuation: continuation)

            continuation.onTermination = { [weak registry] termination in
                guard let registry else { return }
                guard let entry = registry.remove(id: streamID) else { return }
                entry.task?.cancel()
                if case .cancelled = termination {
                    Task { await coordinator.cancelStream(id: streamID) }
                }
            }

            let producer = enqueueSerializer.enqueue(
                job: QueuedDoubaoTTSJob(
                    id: streamID,
                    sentence: sentence,
                    control: jobControl
                ),
                coordinator: coordinator
            )

            if !registry.attachTask(id: streamID, task: producer) {
                producer.cancel()
            }
        }
    }

    public func cancelAll() async {
        let active = registry.removeAll()
        for entry in active {
            entry.task?.cancel()
            entry.continuation.finish()
        }
        await coordinator.cancelAll()
    }

    fileprivate static func formatServerError(
        code: String?,
        message: String,
        param: String?,
        requestID: String?,
        secrets: [String]
    ) -> String {
        var text = "doubao-tts upstream error"
        if let code, !code.isEmpty {
            text += " [\(code)]"
        }
        if !message.isEmpty {
            text += ": \(message)"
        }
        if let param, !param.isEmpty {
            text += " (param: \(param))"
        }
        if let requestID, !requestID.isEmpty {
            text += " (request_id: \(requestID))"
        }
        return SecretRedactor.redact(text, secrets: secrets)
    }

    fileprivate static func mapStreamingError(_ error: any Error, secrets: [String]) -> TTSError {
        if let ttsError = error as? TTSError {
            switch ttsError {
            case .synthesisFailed(let message):
                return .synthesisFailed(SecretRedactor.redact(message, secrets: secrets))
            case .invalidConfiguration(let message):
                return .invalidConfiguration(SecretRedactor.redact(message, secrets: secrets))
            case .cancelled:
                return .cancelled
            }
        }

        if error is CancellationError {
            return .cancelled
        }

        if let transportError = error as? WebSocketTransportError {
            switch transportError {
            case .httpRejected(let statusCode, let message):
                let cleanMessage = SecretRedactor.redact(message, secrets: secrets)
                if statusCode == 401 || statusCode == 403 {
                    return .invalidConfiguration("doubao-tts authentication failed (HTTP \(statusCode)): \(cleanMessage)")
                }
                if statusCode == 429 {
                    return .synthesisFailed("doubao-tts rate limited (HTTP 429): \(cleanMessage)")
                }
                return .synthesisFailed("doubao-tts WebSocket handshake failed (HTTP \(statusCode)): \(cleanMessage)")

            case .connectionClosed(let code, let reason):
                let cleanReason = SecretRedactor.redact(reason, secrets: secrets)
                return .synthesisFailed("doubao-tts WebSocket closed before flush final event (code \(code)): \(cleanReason)")

            case .transportFailure(let message):
                return .synthesisFailed("doubao-tts transport failure: \(SecretRedactor.redact(message, secrets: secrets))")
            }
        }

        return .synthesisFailed(SecretRedactor.sanitizedErrorMessage(error, secrets: secrets))
    }
}
