import Foundation
import os
import MMCore

/// 1b 端侧中文停口令匹配器（纯逻辑，标点/空白规范化子串匹配）。
public struct StopPhraseMatcher: Sendable, Equatable {
    public static let defaultStopPhrases: [String] = [
        "别说了", "别讲了", "不要说了", "先别说",
        "停下", "停一下", "暂停",
        "好了好了", "行了行了",
        "别说", "不要说", "停一停", "停吧", "先停下",
    ]

    private static let modalParticles: Set<Character> = Set("吧呀啊啦嘛哦呢嗯哈呐哇哎诶噢喔")

    private struct NormalizedPair: Sendable, Equatable {
        let original: String
        let normalized: String
    }

    public let phrases: [String]
    private let normalizedPairs: [NormalizedPair]

    public init(phrases: [String] = Self.defaultStopPhrases) {
        self.phrases = phrases
        let pairs: [NormalizedPair] = phrases.compactMap { phrase in
            let normalized = Self.normalize(phrase)
            guard !normalized.isEmpty else { return nil }
            return NormalizedPair(original: phrase, normalized: normalized)
        }
        // 长词条优先匹配，确保“安静点”/“先停下”/“别说了”不被短前缀“安静”/“停下”/“别说”抢先命中
        self.normalizedPairs = pairs.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.normalized.count != rhs.element.normalized.count {
                    return lhs.element.normalized.count > rhs.element.normalized.count
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// 剥离空白、换行、标点与符号并小写，确保“好了，好了”/“停 下”稳定命中“好了好了”/“停下”。
    public static func normalize(_ text: String) -> String {
        var result = String()
        result.reserveCapacity(text.count)
        for ch in text {
            if ch.isWhitespace || ch.isNewline || ch.isPunctuation || ch.isSymbol {
                continue
            }
            result.append(ch)
        }
        return result.lowercased()
    }

    /// 返回首个命中的原始停口令；无命中或空文本返回 `nil`。
    public func match(in transcript: String) -> String? {
        let normalizedTranscript = Self.normalize(transcript)
        guard !normalizedTranscript.isEmpty else { return nil }
        for pair in normalizedPairs {
            if normalizedTranscript.contains(pair.normalized) {
                return pair.original
            }
        }
        return nil
    }

    /// 判定整句转写是否仅为停口令（允许重复停口令、标点空白及常见单字语气助词；含其他实质内容时返回 `false`）。
    public static func isStopPhraseOnly(
        _ transcript: String,
        phrases: [String] = Self.defaultStopPhrases
    ) -> Bool {
        let normalized = normalize(transcript)
        guard !normalized.isEmpty else { return false }

        var uniqueNormalized: Set<String> = []
        var sortedPhrases: [String] = []
        sortedPhrases.reserveCapacity(phrases.count)
        for phrase in phrases {
            let norm = normalize(phrase)
            guard !norm.isEmpty, uniqueNormalized.insert(norm).inserted else { continue }
            sortedPhrases.append(norm)
        }
        guard !sortedPhrases.isEmpty else { return false }
        // 按长度降序优先剥离，避免短前缀（如“安静”）提前截断长词条（如“安静点”）。
        sortedPhrases.sort { $0.count > $1.count }

        var remaining = Substring(normalized)
        var matchedAnyPhrase = false

        while !remaining.isEmpty {
            var matchedThisStep = false
            for phrase in sortedPhrases {
                if remaining.hasPrefix(phrase) {
                    remaining = remaining.dropFirst(phrase.count)
                    matchedAnyPhrase = true
                    matchedThisStep = true
                    break
                }
            }
            if matchedThisStep {
                continue
            }
            if let first = remaining.first, modalParticles.contains(first) {
                remaining = remaining.dropFirst()
                continue
            }
            break
        }

        return matchedAnyPhrase && remaining.isEmpty
    }
}

/// 端侧停口令识别专用轻量远场软限幅增益（仅作用于送给 `SFSpeechRecognizer` 的 PCM 副本，不改动主对话音频）。
public enum StopPhraseAudioGain: Sendable {
    public static let targetRMSDBFS: Double = -18.0
    public static let maxGainDB: Double = 18.0
    public static let noiseFloorDBFS: Double = -58.0

    /// 按输入帧 RMS 动态放大弱远场人声，经 `tanh` 软限幅防削波；纯静音/低于底噪或已达目标电平的帧原样返回。
    public static func apply(to chunk: AudioChunk) -> AudioChunk {
        let count = chunk.samples.count
        guard count > 0 else { return chunk }

        var sumSquares = 0.0
        for sample in chunk.samples {
            let normalized = Double(sample) / 32768.0
            sumSquares += normalized * normalized
        }
        let rms = sqrt(sumSquares / Double(count))
        guard rms.isFinite, rms > 0 else { return chunk }

        let rmsDBFS = 20.0 * log10(rms)
        guard rmsDBFS >= noiseFloorDBFS else { return chunk }

        let desiredGainDB = targetRMSDBFS - rmsDBFS
        guard desiredGainDB > 0 else { return chunk }

        let gainDB = min(desiredGainDB, maxGainDB)
        let linearGain = pow(10.0, gainDB / 20.0)

        var boosted: [Int16] = []
        boosted.reserveCapacity(count)
        for sample in chunk.samples {
            let normalized = (Double(sample) / 32768.0) * linearGain
            let softLimited = tanh(normalized)
            let scaled = (softLimited * 32767.0).rounded()
            let clamped = max(Double(Int16.min), min(Double(Int16.max), scaled))
            boosted.append(Int16(clamped))
        }
        return AudioChunk(samples: boosted, sampleRate: chunk.sampleRate, hostTime: chunk.hostTime)
    }
}

/// 1b 端侧停口令识别器状态。
public enum StopPhraseRecognizerStatus: Sendable, Equatable {
    case idle
    case requestingPermission
    case listening
    case permissionDenied
    case unavailable(reason: String)
}

/// 1b 端侧停口令命中事件。
public struct StopPhraseMatch: Sendable, Equatable {
    public let matchedPhrase: String
    public let transcript: String
    public let isFinal: Bool
    public let detectedAt: TimeInterval

    public init(
        matchedPhrase: String,
        transcript: String,
        isFinal: Bool,
        detectedAt: TimeInterval
    ) {
        self.matchedPhrase = matchedPhrase
        self.transcript = transcript
        self.isFinal = isFinal
        self.detectedAt = detectedAt
    }
}

/// 1b 未注视播放期端侧停口令识别抽象（强制纯端侧，绝不上传音频）。
public protocol StopPhraseRecognizer: Sendable {
    var status: StopPhraseRecognizerStatus { get async }
    var lastTranscript: String? { get async }
    var matches: AsyncStream<StopPhraseMatch> { get }
    func prepare() async
    func startListening(stopPhrases: [String]) async
    func startListening(phrases: [String], contextualStrings: [String]) async
    func append(_ chunk: AudioChunk) async
    func stopListening() async
}

public extension StopPhraseRecognizer {
    func startListening(phrases: [String], contextualStrings: [String]) async {
        await startListening(stopPhrases: phrases)
    }
}

/// 跨平台测试假实现，供 `MMConversationTests` 确定性测试 1b 激活、命中、休眠与降级。
public final class FakeStopPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var status: StopPhraseRecognizerStatus
        var preparedStatus: StopPhraseRecognizerStatus
        var lastTranscript: String?
        var activeStopPhrases: [String] = []
        var activeContextualStrings: [String] = []
        var prepareCount = 0
        var startListeningCount = 0
        var stopListeningCount = 0
        var appendedChunkCount = 0
        var appendedHostTimes: [UInt64] = []
        var continuation: AsyncStream<StopPhraseMatch>.Continuation?
    }

    private let clock: any MMCore.Clock
    private let state: OSAllocatedUnfairLock<State>
    public let matches: AsyncStream<StopPhraseMatch>

    public init(
        preparedStatus: StopPhraseRecognizerStatus = .idle,
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.clock = clock
        let pair = AsyncStream<StopPhraseMatch>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.matches = pair.0
        self.state = OSAllocatedUnfairLock(initialState: State(
            status: .idle,
            preparedStatus: preparedStatus,
            continuation: pair.1
        ))
    }

    public var status: StopPhraseRecognizerStatus {
        get async { state.withLock { $0.status } }
    }

    public var lastTranscript: String? {
        get async { state.withLock { $0.lastTranscript } }
    }

    public var prepareCount: Int { state.withLock { $0.prepareCount } }
    public var startListeningCount: Int { state.withLock { $0.startListeningCount } }
    public var stopListeningCount: Int { state.withLock { $0.stopListeningCount } }
    public var appendedChunkCount: Int { state.withLock { $0.appendedChunkCount } }
    public var appendedHostTimes: [UInt64] { state.withLock { $0.appendedHostTimes } }
    public var activeStopPhrases: [String] { state.withLock { $0.activeStopPhrases } }
    public var activeContextualStrings: [String] { state.withLock { $0.activeContextualStrings } }

    public func prepare() async {
        state.withLock { s in
            s.prepareCount += 1
            if s.status == .listening, s.preparedStatus == .idle {
                return
            }
            s.status = s.preparedStatus
        }
    }

    public func startListening(stopPhrases: [String]) async {
        await startListening(phrases: stopPhrases, contextualStrings: stopPhrases)
    }

    public func startListening(phrases: [String], contextualStrings: [String]) async {
        state.withLock { s in
            switch s.status {
            case .permissionDenied, .unavailable:
                return
            case .listening:
                s.activeStopPhrases = phrases
                s.activeContextualStrings = contextualStrings.isEmpty ? phrases : contextualStrings
                return
            case .idle, .requestingPermission:
                s.startListeningCount += 1
                s.activeStopPhrases = phrases
                s.activeContextualStrings = contextualStrings.isEmpty ? phrases : contextualStrings
                s.lastTranscript = nil
                s.status = .listening
            }
        }
    }

    public func append(_ chunk: AudioChunk) async {
        state.withLock { s in
            guard s.status == .listening else { return }
            s.appendedChunkCount += 1
            s.appendedHostTimes.append(chunk.hostTime)
        }
    }

    public func stopListening() async {
        state.withLock { s in
            if s.status == .listening {
                s.stopListeningCount += 1
                s.status = .idle
            }
        }
    }

    /// 模拟端侧识别产出 partial/final 文本，经 `StopPhraseMatcher` 命中后发出事件。
    public func emitTranscript(_ transcript: String, isFinal: Bool = false) {
        let detectedAt = clock.now.timeIntervalSince1970
        let matchToYield: (StopPhraseMatch, AsyncStream<StopPhraseMatch>.Continuation?)? = state.withLock { s in
            guard s.status == .listening else { return nil }
            s.lastTranscript = transcript
            let matcher = StopPhraseMatcher(phrases: s.activeStopPhrases)
            guard let phrase = matcher.match(in: transcript) else { return nil }
            let match = StopPhraseMatch(
                matchedPhrase: phrase,
                transcript: transcript,
                isFinal: isFinal,
                detectedAt: detectedAt
            )
            return (match, s.continuation)
        }
        if let (match, continuation) = matchToYield {
            continuation?.yield(match)
        }
    }

    /// 测试专用：模拟底层识别任务因瞬态错误（如 1110 无语音）或 `isFinal` 退回 `.idle`。
    public func simulateTransientDropToIdle() {
        state.withLock { s in
            if s.status == .listening {
                s.status = .idle
            }
        }
    }

    /// 测试专用：模拟底层识别器进入 `.unavailable`（保留既有 `lastTranscript` 用于回归测试过期转写隔离）。
    public func simulateUnavailable(reason: String = "模拟端侧识别不可用") {
        state.withLock { s in
            s.status = .unavailable(reason: reason)
        }
    }

    /// 模拟直接发出一条命中事件（绕过状态检查时请先确认已处于 `.listening`）。
    public func emitMatch(_ match: StopPhraseMatch) {
        let continuation = state.withLock { s -> AsyncStream<StopPhraseMatch>.Continuation? in
            s.lastTranscript = match.transcript
            return s.continuation
        }
        continuation?.yield(match)
    }

    deinit {
        state.withLock { s in
            s.continuation?.finish()
            s.continuation = nil
        }
    }
}

#if os(iOS)
import AVFoundation
import Speech

/// iOS 端侧离线中文停口令识别器（强制 `requiresOnDeviceRecognition = true`，共享 `AudioIO.input` PCM，绝不另开引擎）。
public final class OnDeviceStopPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var status: StopPhraseRecognizerStatus = .idle
        var isPrepared = false
        var lastTranscript: String?
        var activePhrases: [String] = StopPhraseMatcher.defaultStopPhrases
        var recognizer: SFSpeechRecognizer?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var targetFormat: AVAudioFormat?
        var generation: UInt64 = 0
        var hasMatchedInCurrentWindow = false
        var nextRestartAllowedAt: TimeInterval = 0
        var continuation: AsyncStream<StopPhraseMatch>.Continuation?
    }

    private let locale: Locale
    private let clock: any MMCore.Clock
    private let recognitionQueue: OperationQueue
    private let state: OSAllocatedUnfairLock<State>
    public let matches: AsyncStream<StopPhraseMatch>

    public init(
        locale: Locale = Locale(identifier: "zh-CN"),
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.locale = locale
        self.clock = clock
        let queue = OperationQueue()
        queue.name = "com.minimate.stop-phrase-recognizer"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        self.recognitionQueue = queue

        let pair = AsyncStream<StopPhraseMatch>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.matches = pair.0
        self.state = OSAllocatedUnfairLock(initialState: State(continuation: pair.1))
    }

    public var status: StopPhraseRecognizerStatus {
        get async { state.withLock { $0.status } }
    }

    public var lastTranscript: String? {
        get async { state.withLock { $0.lastTranscript } }
    }

    public func prepare() async {
        let authStatus = SFSpeechRecognizer.authorizationStatus()
        let finalAuth: SFSpeechRecognizerAuthorizationStatus
        if authStatus == .notDetermined {
            state.withLock { s in
                s.status = .requestingPermission
            }
            finalAuth = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status)
                }
            }
        } else {
            finalAuth = authStatus
        }

        guard finalAuth == .authorized else {
            state.withLock { s in
                s.isPrepared = true
                s.recognizer = nil
                s.status = .permissionDenied
            }
            return
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            state.withLock { s in
                s.isPrepared = true
                s.recognizer = nil
                s.status = .unavailable(reason: "当前设备不支持 \(locale.identifier) 语音识别")
            }
            return
        }
        recognizer.queue = recognitionQueue

        guard recognizer.supportsOnDeviceRecognition else {
            state.withLock { s in
                s.isPrepared = true
                s.recognizer = nil
                s.status = .unavailable(reason: "未安装离线语音识别模型，已降级为仅注视插话")
            }
            return
        }
        guard recognizer.isAvailable else {
            state.withLock { s in
                s.isPrepared = true
                s.recognizer = nil
                s.status = .unavailable(reason: "系统语音识别暂不可用")
            }
            return
        }

        state.withLockUnchecked { s in
            s.isPrepared = true
            s.recognizer = recognizer
            s.status = .idle
        }
    }

    public func startListening(stopPhrases: [String]) async {
        await startListening(phrases: stopPhrases, contextualStrings: stopPhrases)
    }

    public func startListening(phrases: [String], contextualStrings: [String]) async {
        let now = clock.now.timeIntervalSince1970
        let resolvedPhrases = phrases.isEmpty ? StopPhraseMatcher.defaultStopPhrases : phrases
        let resolvedContextualStrings = contextualStrings.isEmpty ? resolvedPhrases : contextualStrings

        let launchInfo = state.withLockUnchecked { s -> (SFSpeechRecognizer, UInt64)? in
            switch s.status {
            case .permissionDenied, .unavailable, .requestingPermission:
                return nil
            case .listening:
                s.activePhrases = resolvedPhrases
                return nil
            case .idle:
                guard s.isPrepared,
                      let recognizer = s.recognizer,
                      recognizer.supportsOnDeviceRecognition,
                      recognizer.isAvailable
                else {
                    return nil
                }
                guard now >= s.nextRestartAllowedAt else { return nil }
                s.activePhrases = resolvedPhrases
                s.lastTranscript = nil
                s.generation &+= 1
                s.hasMatchedInCurrentWindow = false
                s.status = .listening
                return (recognizer, s.generation)
            }
        }

        guard let (recognizer, gen) = launchInfo else { return }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        request.taskHint = .dictation
        request.contextualStrings = resolvedContextualStrings

        let targetFormat = SpeechDetectorGate.resolveValidAudioFormat(request.nativeAudioFormat)

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.handleRecognitionCallback(generation: gen, result: result, error: error)
        }

        let cancelledBeforeStore = state.withLockUnchecked { s -> Bool in
            guard s.generation == gen, s.status == .listening else {
                return true
            }
            s.request = request
            s.task = task
            s.targetFormat = targetFormat
            return false
        }

        if cancelledBeforeStore {
            request.endAudio()
            task.cancel()
        }
    }

    public func append(_ chunk: AudioChunk) async {
        let snapshot = state.withLockUnchecked { s -> (SFSpeechAudioBufferRecognitionRequest, AVAudioFormat)? in
            guard s.status == .listening,
                  let request = s.request,
                  let targetFormat = s.targetFormat
            else {
                return nil
            }
            return (request, targetFormat)
        }

        guard let (request, targetFormat) = snapshot else {
            return
        }
        let boostedChunk = StopPhraseAudioGain.apply(to: chunk)
        guard let buffer = SpeechDetectorGate.makePCMBuffer(from: boostedChunk, targetFormat: targetFormat) else {
            return
        }
        request.append(buffer)
    }

    public func stopListening() async {
        let toStop = state.withLockUnchecked { s -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?) in
            s.generation &+= 1
            let request = s.request
            let task = s.task
            s.request = nil
            s.task = nil
            s.targetFormat = nil
            s.hasMatchedInCurrentWindow = false
            if s.status == .listening {
                s.status = .idle
            }
            return (request, task)
        }

        toStop.0?.endAudio()
        toStop.1?.cancel()
    }

    private func handleRecognitionCallback(
        generation: UInt64,
        result: SFSpeechRecognitionResult?,
        error: (any Error)?
    ) {
        let detectedAt = clock.now.timeIntervalSince1970

        if let result {
            let text = result.bestTranscription.formattedString
            let isFinal = result.isFinal
            let matchPayload = state.withLock { s -> (StopPhraseMatch, AsyncStream<StopPhraseMatch>.Continuation?)? in
                guard s.generation == generation else {
                    return nil
                }
                if !text.isEmpty {
                    s.lastTranscript = text
                }
                guard !s.hasMatchedInCurrentWindow else {
                    return nil
                }
                let matcher = StopPhraseMatcher(phrases: s.activePhrases)
                guard let matchedPhrase = matcher.match(in: text) else {
                    return nil
                }
                s.hasMatchedInCurrentWindow = true
                let match = StopPhraseMatch(
                    matchedPhrase: matchedPhrase,
                    transcript: text,
                    isFinal: isFinal,
                    detectedAt: detectedAt
                )
                return (match, s.continuation)
            }
            if let (match, continuation) = matchPayload {
                continuation?.yield(match)
            }
        }

        if let error {
            let nsError = error as NSError
            let toCleanup = state.withLockUnchecked { s -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?) in
                // 已由本方 stopListening() 递增代际的过期回调直接忽略；
                // 同代际下的系统取消（含 code == 301）或瞬态错误须清理当前 task/request 并退回 .idle。
                guard s.generation == generation else { return (nil, nil) }
                let request = s.request
                let task = s.task
                s.request = nil
                s.task = nil
                s.targetFormat = nil
                s.hasMatchedInCurrentWindow = false
                s.generation &+= 1

                if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1700 {
                    s.status = .permissionDenied
                } else if nsError.domain == "kLSRErrorDomain" && (nsError.code == 102 || nsError.code == 201) {
                    s.status = .unavailable(reason: "端侧语音识别模型不可用（\(nsError.code)）")
                } else {
                    if s.status == .listening {
                        s.status = .idle
                    }
                    s.nextRestartAllowedAt = detectedAt + 0.3
                }
                return (request, task)
            }
            toCleanup.0?.endAudio()
            toCleanup.1?.cancel()
        } else if result?.isFinal == true {
            let toCleanup = state.withLockUnchecked { s -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?) in
                guard s.generation == generation else { return (nil, nil) }
                let request = s.request
                let task = s.task
                s.request = nil
                s.task = nil
                s.targetFormat = nil
                s.hasMatchedInCurrentWindow = false
                if s.status == .listening {
                    s.status = .idle
                }
                return (request, task)
            }
            toCleanup.0?.endAudio()
            toCleanup.1?.cancel()
        }
    }

    deinit {
        let resources = state.withLockUnchecked { s -> (
            SFSpeechAudioBufferRecognitionRequest?,
            SFSpeechRecognitionTask?,
            AsyncStream<StopPhraseMatch>.Continuation?
        ) in
            let request = s.request
            let task = s.task
            let continuation = s.continuation
            s.request = nil
            s.task = nil
            s.continuation = nil
            return (request, task, continuation)
        }
        resources.0?.endAudio()
        resources.1?.cancel()
        resources.2?.finish()
    }
}
#endif
