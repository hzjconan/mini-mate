import CryptoKit
import Foundation
import MMCore
import MMConversation
import MMMemory

public enum MemoryTextProbeID: String, CaseIterable, Sendable, Equatable {
    case p1 = "P1", p2 = "P2", p3 = "P3", p4 = "P4", p5 = "P5",
         p6 = "P6", p7 = "P7", p8 = "P8", p9 = "P9", p10 = "P10",
         p11 = "P11", p12 = "P12", p13 = "P13", p14 = "P14", p15 = "P15",
         p16 = "P16", p17 = "P17", p18 = "P18", p19 = "P19", p20 = "P20",
         p21 = "P21", p22 = "P22", p23 = "P23", p24 = "P24", p25 = "P25"
}

public struct MemoryTextHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public protocol MemoryTextHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> MemoryTextHTTPResponse
}

private enum MemoryTextTransportFailure: Error, Sendable, Equatable {
    case invalidHTTPResponse
    case timeout
    case transport(String)
}

public final class URLSessionMemoryTextHTTPTransport: MemoryTextHTTPTransport, Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(_ request: URLRequest) async throws -> MemoryTextHTTPResponse {
        let secrets = request.value(forHTTPHeaderField: "Authorization").map { [$0] } ?? []
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            if (error as? URLError)?.code == .timedOut {
                throw MemoryTextTransportFailure.timeout
            }
            throw MemoryTextTransportFailure.transport(
                SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)
            )
        }
        guard let http = response as? HTTPURLResponse else {
            throw MemoryTextTransportFailure.invalidHTTPResponse
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key)] = String(describing: value)
        }
        return MemoryTextHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}

public enum MemoryTextProbeConfigurationError: Error, Sendable, Equatable {
    case invalidBaseURL(String)
    case invalidModel
    case emptyKeyEnvironmentVariableName
    case invalidMaxCalls
    case invalidTimeoutSeconds
}

public enum MemoryTextProbeErrorClass: String, Sendable, Equatable {
    case authentication, permission, endpointOrModelNotFound, badRequest,
         rateLimited, serverError, transport, timeout, cancelled,
         invalidHTTPResponse, noContent, unexpectedSuccess, unexpectedHTTPStatus
}

public enum MemoryTextCancellationOutcome: String, Sendable, Equatable {
    case notApplicable, completedBeforeCancel, cancelled, timedOut
}

public struct MemoryTextProbeUsage: Sendable, Equatable {
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let totalTokens: Int?
    public let reasoningTokens: Int?
}

public struct MemoryTextProbeOutputAssessment: Sendable, Equatable {
    public let contentPresent: Bool
    public let jsonValid: Bool
    public let schemaViolationCodes: [String]
    public let summaryCharacterCount: Int?
    public let factCount: Int?
    public let obsoleteCount: Int?
    public let containsMarkdown: Bool
    public let hasReasoningField: Bool
    public let hasReasoningContent: Bool
}

public enum MemoryTextProbeSemanticStatus: String, Sendable, Equatable {
    case pass, fail, inconclusive, notApplicable
}

public struct MemoryTextProbeSemanticAssessment: Sendable, Equatable {
    public let status: MemoryTextProbeSemanticStatus
    public let expectedKeyHits: Int
    public let expectedKeyTotal: Int
    public let expectedObsoleteHits: Int
    public let expectedObsoleteTotal: Int
    public let forbiddenEvidenceHits: Int
    public let diagnosticCodes: [String]
    public let productionMergeStatus: MemoryTextProbeSemanticStatus
    public let productionMergeDiagnosticCodes: [String]
}

public struct MemoryTextProbeCallResult: Sendable, Equatable {
    public let probeID: MemoryTextProbeID
    public let sampleID: String
    public let purpose: String
    public let promptSHA256Prefix: String
    public let systemCharacterCount: Int
    public let userCharacterCount: Int
    public let userUTF8ByteCount: Int
    public let localEstimatedTokens: Int
    public let httpStatus: Int?
    public let responseModel: String?
    public let envelopeErrorClass: MemoryTextProbeErrorClass?
    public let elapsedMs: Double
    public let usage: MemoryTextProbeUsage
    public let output: MemoryTextProbeOutputAssessment
    public let semantic: MemoryTextProbeSemanticAssessment
    public let errorClass: MemoryTextProbeErrorClass?
    public let cancellationOutcome: MemoryTextCancellationOutcome
}

public enum MemoryTextProbeCheckStatus: String, Sendable, Equatable {
    case pass, fail, inconclusive, notRun
}

public struct MemoryTextProbeDerivedCheck: Sendable, Equatable {
    public let probeID: MemoryTextProbeID
    public let status: MemoryTextProbeCheckStatus
    public let summary: String
}

public struct MemoryTextProbeRunReport: Sendable, Equatable {
    public let baseURL: String
    public let endpointURL: String
    public let model: String
    public let keyEnv: String
    public let thinkingMode: MemoryTextThinkingMode
    public let promptVariant: MemoryTextPromptVariant
    public let semanticRuleVersion: String
    public let plannedNetworkCallCount: Int
    public let executedNetworkCallCount: Int
    public let maxCalls: Int
    public let results: [MemoryTextProbeCallResult]
    public let derivedChecks: [MemoryTextProbeDerivedCheck]
    public let stopReason: String?
    public let summedPromptTokens: Int
    public let summedCompletionTokens: Int
    public let summedTotalTokens: Int
    public let missingUsageCount: Int
}

// MARK: - Configuration validation

enum MemoryTextProbeConfigurationValidator {
    static func normalizedBaseURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == raw, !trimmed.isEmpty, !containsWhitespaceOrControl(raw) else { return nil }
        guard let components = URLComponents(string: trimmed),
              components.scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.url != nil
        else { return nil }
        var normalized = trimmed
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty, !normalized.hasSuffix("/chat/completions") else { return nil }
        return normalized
    }

    static func normalizedModel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == raw, !trimmed.isEmpty, !containsWhitespaceOrControl(raw) else { return nil }
        return trimmed
    }

    static func normalizedKeyEnvironmentVariableName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func containsWhitespaceOrControl(_ value: String) -> Bool {
        value.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }
    }
}

struct MemoryTextProbeValidatedConfiguration: Sendable, Equatable {
    let baseURL: String
    let endpointURL: String
    let model: String
    let keyEnv: String
    let maxCalls: Int
    let timeoutSeconds: Double
    let onlyProbeIDs: [MemoryTextProbeID]
    let thinkingMode: MemoryTextThinkingMode
    let promptVariant: MemoryTextPromptVariant

    init(options: MemoryTextProbeOptions) throws {
        guard let baseURL = MemoryTextProbeConfigurationValidator.normalizedBaseURL(options.baseURL) else {
            throw MemoryTextProbeConfigurationError.invalidBaseURL(options.baseURL)
        }
        guard let model = MemoryTextProbeConfigurationValidator.normalizedModel(options.model) else {
            throw MemoryTextProbeConfigurationError.invalidModel
        }
        guard let keyEnv = MemoryTextProbeConfigurationValidator.normalizedKeyEnvironmentVariableName(options.keyEnv) else {
            throw MemoryTextProbeConfigurationError.emptyKeyEnvironmentVariableName
        }
        guard (1...25).contains(options.maxCalls) else {
            throw MemoryTextProbeConfigurationError.invalidMaxCalls
        }
        guard options.timeoutSeconds.isFinite, options.timeoutSeconds > 0 else {
            throw MemoryTextProbeConfigurationError.invalidTimeoutSeconds
        }
        self.baseURL = baseURL
        self.endpointURL = baseURL + "/chat/completions"
        self.model = model
        self.keyEnv = keyEnv
        self.maxCalls = options.maxCalls
        self.timeoutSeconds = options.timeoutSeconds
        self.onlyProbeIDs = options.onlyProbeIDs
        self.thinkingMode = options.thinkingMode
        self.promptVariant = options.promptVariant
    }
}

// MARK: - Deterministic samples and plan

enum MemoryTextSemanticExpectation: Sendable, Equatable {
    case none
    case s1
    case s2
    case s3
    case rollingEmpty
    case h1MultiObject
    case h2CityUpdate
    case h3ObsoleteNoReplacement
    case h4NegativeVariants
    case h5UncertaintyAssistantFilter
    case h6MixedAtomicUpdate
    case h8NovelObjectEvent
    case h9GeneralPositiveUpdate
    case h10StopWithUncertainAlternative
}

struct MemoryTextProbeCallSpec: Sendable, Equatable {
    let probeID: MemoryTextProbeID
    let sampleID: String
    let purpose: String
    let turns: [RecordedTurn]
    let facts: [MemoryFactSnapshot]
    let rolling: Bool
    let modelOverride: String?
    let cancelAfter: Duration?
    let semanticExpectation: MemoryTextSemanticExpectation
}

private enum MemoryTextProbeSamples {
    static let sourceSessionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000ff")!
    static let factDate = Date(timeIntervalSince1970: 1_700_000_000)

    static func turn(index: Int, user: String, emotion: String, assistant: String) -> RecordedTurn {
        let suffix = String(format: "%02x", index)
        let started = Date(timeIntervalSince1970: 1_700_000_000 + Double(index * 60))
        return RecordedTurn(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000" + suffix)!,
            startedAt: started,
            endedAt: started.addingTimeInterval(30),
            userText: user,
            userEmotion: emotion,
            assistantText: assistant,
            assistantEmotions: [],
            wasInterrupted: false,
            answerLatencyMs: nil
        )
    }

    static func fact(index: Int, category: String, key: String, content: String) -> MemoryFactSnapshot {
        let suffix = String(format: "%02x", 0x80 + index)
        return MemoryFactSnapshot(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000" + suffix)!,
            category: category,
            key: key,
            content: content,
            sourceSessionID: sourceSessionID,
            createdAt: factDate,
            lastConfirmedAt: factDate,
            isObsolete: false
        )
    }

    static func make(turns: [(user: String, emotion: String, assistant: String)]) -> [RecordedTurn] {
        turns.enumerated().map { index, item in
            turn(index: index, user: item.user, emotion: item.emotion, assistant: item.assistant)
        }
    }

    static func m0() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (make(turns: [
            ("你好，今天只是随便聊聊。", "calm", "你好，我在。"),
        ]), [], false)
    }

    static func s1() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我养了一只猫，叫小橘。", "happy", "小橘听起来很可爱。"),
                ("对，小橘今年两岁。", "happy", "两岁的猫通常很活泼。"),
                ("我现在不吃辣了，以前爱吃辣这个习惯已经改了。", "calm", "我记住了这个变化。"),
            ]),
            [fact(index: 0, category: "preference", key: "food.spicy", content: "用户以前爱吃辣")],
            false
        )
    }

    static func s2() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我的英语考试改到 2026 年 9 月了。", "calm", "考试时间变化记下了。"),
                ("这次考试主要是为了满足公司英语要求。", "calm", "明白，这是考试的重要背景。"),
            ]),
            [fact(index: 0, category: "event", key: "study.exam", content: "用户计划参加 2026 年 5 月英语考试")],
            false
        )
    }

    static func s3() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我不确定以后会不会学钢琴。", "calm", "可以以后再决定。"),
                ("我不喜欢吃香菜。", "calm", "香菜确实评价两极。"),
                ("你呢？", "calm", "我没有真正的口味偏好，但我会记住你的偏好。"),
            ]),
            [],
            false
        )
    }

    static func s4() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("今天天气不错，随便聊聊。", "happy", "是啊，适合放松一下。"),
                ("哈哈，也没什么特别的事。", "calm", "那就轻松聊几句。"),
            ]),
            [fact(index: 0, category: "preference", key: "food.spicy", content: "用户以前爱吃辣")],
            true
        )
    }

    static func h1() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我家现在有两只宠物，猫叫团子，狗叫豆豆。", "happy", "团子和豆豆，名字都很可爱。"),
                ("团子今年四岁，豆豆特别不喜欢洗澡。", "calm", "我记住了它们的情况。"),
            ]),
            [],
            false
        )
    }

    static func h2() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我已经搬到上海了，之后应该就长期住在上海。", "calm", "搬去上海是一个很大的变化。"),
                ("嗯，已经定了，先不聊收拾细节了。", "calm", "好的，先记住这个变化。"),
            ]),
            [fact(index: 0, category: "profile", key: "profile.city", content: "用户目前住在北京")],
            false
        )
    }

    static func h3() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我最近已经不晨跑了，这个习惯停掉了。", "calm", "晨跑这个习惯已经停掉了。"),
                ("先这样吧，也没什么别的安排。", "calm", "好的。"),
            ]),
            [fact(index: 0, category: "profile", key: "fitness.running", content: "用户有晨跑习惯")],
            false
        )
    }

    static func h4() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我不喜欢吃辣，也不喜欢早起，爵士乐我也听不进去。", "calm", "这些偏好我都记住了。"),
            ]),
            [],
            false
        )
    }

    static func h5() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我还没决定要不要学钢琴，以后也许会试试。", "calm", "可以慢慢考虑。我自己很喜欢安静，也不吃辣。"),
                ("如果明年换工作，我可能会搬去杭州。", "calm", "这只是一种可能性，先不用当成确定安排。"),
            ]),
            [],
            false
        )
    }

    static func h6() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我的日语考试改到 2027 年 3 月了。", "calm", "日语考试时间已经更新。"),
                ("我朋友小林会在 2026 年 8 月结婚。", "happy", "这听起来是个很重要的好消息。"),
                ("我家猫糯米今年五岁了。", "happy", "糯米已经五岁了。"),
            ]),
            [fact(index: 0, category: "event", key: "study.japanese", content: "用户计划参加 2026 年 11 月日语考试")],
            false
        )
    }

    static func h7() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("今天下班以后有点累，先在家门口走了一圈。", "tired", "走一圈能让脑子慢下来。"),
                ("路过便利店的时候买了饭团，晚饭就简单解决了。", "calm", "简单吃一顿也不错。"),
                ("回家以后团子一直围着我转，好像想让我陪它玩。", "happy", "它可能今天也很想你了。"),
                ("我陪它玩了十分钟逗猫棒，它现在终于安静一点了。", "happy", "这段陪伴听起来很治愈。"),
                ("后来我开始收拾桌子，但拖到很晚才弄完。", "tired", "收拾拖延以后确实会更累。"),
                ("明天还有一个早会，我打算今晚早点睡。", "calm", "早点睡会让明天轻松一点。"),
                ("今天总体来说有点疲惫，但还算平稳。", "calm", "平稳的一天也值得被好好收尾。"),
                ("嗯，准备洗漱睡觉了。", "tired", "晚安，好好休息。"),
            ]),
            [
                fact(index: 0, category: "profile", key: "pet.cat.name", content: "用户有一只猫叫团子"),
                fact(index: 1, category: "event", key: "work.meeting", content: "用户第二天有早会"),
            ],
            true
        )
    }

    static func h8() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我家鹦鹉小绿今年一岁，它特别不喜欢吹风。", "happy", "小绿年纪还很小，吹风确实可能让它不舒服。"),
                ("我表姐安娜会在 2027 年 4 月结婚。", "happy", "这是很重要的家庭消息。"),
            ]),
            [],
            false
        )
    }

    static func h9() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我的项目截止日推迟到 2026 年 7 月 15 日了，老板昨天通知的。", "calm", "项目时间变化记下了。"),
                ("最近压力有点大，但这个是确定的安排。", "tired", "好的，先按新的截止日理解。"),
            ]),
            [fact(index: 0, category: "event", key: "work.project.deadline", content: "用户的项目截止日是 2026 年 6 月 1 日")],
            false
        )
    }

    static func h10() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        (
            make(turns: [
                ("我最近不游泳了，先停掉。", "calm", "游泳习惯先按停止处理。"),
                ("以后也许改练瑜伽，还没决定。", "calm", "那就先不确定替代运动。"),
            ]),
            [fact(index: 0, category: "profile", key: "fitness.swimming", content: "用户有游泳习惯")],
            false
        )
    }

    static func c1() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        let numerals = ["一", "二", "三", "四", "五", "六", "七", "八"]
        let rows: [(user: String, emotion: String, assistant: String)] = numerals.enumerated().map { index, numeral in
            (
                "第\(numeral)次合成中文闲聊：今天按计划整理房间，也聊了天气和心情。",
                index % 2 == 0 ? "calm" : "tired",
                "第\(numeral)次合成中文回复：我听到了你的安排，这只是用于长度校准。"
            )
        }
        return (make(turns: rows), [], false)
    }

    static func c2() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        let rows: [(user: String, emotion: String, assistant: String)] = (1...8).map { round in
            if round % 2 == 1 {
                (
                    "Synthetic mixed cue \(round): 我今天想 practice speaking English.",
                    "calm",
                    "Synthetic reply \(round): 先休息，我们再继续。"
                )
            } else {
                (
                    "第\(round)轮混合输入：I finished a short walk and felt relaxed.",
                    "happy",
                    "第\(round)轮合成回复：That sounds steady and calm."
                )
            }
        }
        return (make(turns: rows), [], false)
    }

    static func c3() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        let prefix = "合成人格语料：助手温和、简短、鼓励休息，会使用情绪与动作标签。这不是任何真实用户资料。"
        let rows: [(user: String, emotion: String, assistant: String)] = (1...6).map { round in
            let suffix = "第\(round)轮合成标签语料：<user:tired> 我今天有点累，但这是虚构文本。"
            return (
                round == 1 ? prefix + "\n" + suffix : suffix,
                "tired",
                "<emo:gentle><act:nod>第\(round)轮合成标签回复：先休息一下。"
            )
        }
        return (
            make(turns: rows),
            [
                fact(index: 0, category: "profile", key: "profile.pet.name", content: "用户有一只虚构猫小橘"),
                fact(index: 1, category: "preference", key: "preference.food.spicy", content: "用户现在不吃辣"),
                fact(index: 2, category: "event", key: "event.exam", content: "用户有一场虚构考试"),
            ],
            false
        )
    }

    static func c4() -> (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) {
        var rows: [(user: String, emotion: String, assistant: String)] = []
        let estimator = TokenEstimator()
        while true {
            let round = rows.count + 1
            rows.append((
                "第\(round)轮合成长输入：我今天有些疲惫，工作、休息和情绪都只是虚构校准材料。",
                round % 2 == 1 ? "tired" : "calm",
                "第\(round)轮合成长回复：先照顾节奏；这段话用于增加长度，不包含真实个人信息。"
            ))
            let alternating = rows.flatMap { [$0.user, $0.assistant] }.joined(separator: "\n")
            if estimator.estimate(alternating) >= 500 { break }
        }
        return (
            make(turns: rows),
            [
                fact(index: 0, category: "profile", key: "profile.rest", content: "用户最近需要规律休息"),
                fact(index: 1, category: "preference", key: "preference.work.break", content: "用户偏好分段休息"),
            ],
            false
        )
    }
}

enum MemoryTextProbePlan {
    static let defaultBaseURL = "https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
    static let defaultModel = "qwen3.8-flash"
    static let invalidProbeModel = "mm-probe-definitely-invalid-model"
    static let semanticRuleVersion = "v3-production-merge-benign-redundancy"
    static let networkProbeIDs: [MemoryTextProbeID] = [
        .p1, .p2, .p3, .p4, .p5, .p6, .p7, .p9, .p10, .p12, .p13, .p14, .p15,
        .p16, .p17, .p18, .p19, .p20, .p21, .p22, .p23, .p24, .p25,
    ]

    static func networkCalls() -> [MemoryTextProbeCallSpec] {
        let m0 = MemoryTextProbeSamples.m0()
        let s1 = MemoryTextProbeSamples.s1()
        let s2 = MemoryTextProbeSamples.s2()
        let s3 = MemoryTextProbeSamples.s3()
        let s4 = MemoryTextProbeSamples.s4()
        let c1 = MemoryTextProbeSamples.c1()
        let c2 = MemoryTextProbeSamples.c2()
        let c3 = MemoryTextProbeSamples.c3()
        let c4 = MemoryTextProbeSamples.c4()
        let h1 = MemoryTextProbeSamples.h1()
        let h2 = MemoryTextProbeSamples.h2()
        let h3 = MemoryTextProbeSamples.h3()
        let h4 = MemoryTextProbeSamples.h4()
        let h5 = MemoryTextProbeSamples.h5()
        let h6 = MemoryTextProbeSamples.h6()
        let h7 = MemoryTextProbeSamples.h7()
        let h8 = MemoryTextProbeSamples.h8()
        let h9 = MemoryTextProbeSamples.h9()
        let h10 = MemoryTextProbeSamples.h10()

        func spec(
            _ id: MemoryTextProbeID,
            _ sampleID: String,
            _ purpose: String,
            _ sample: (turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool),
            expectation: MemoryTextSemanticExpectation,
            modelOverride: String? = nil,
            cancelAfter: Duration? = nil
        ) -> MemoryTextProbeCallSpec {
            MemoryTextProbeCallSpec(
                probeID: id,
                sampleID: sampleID,
                purpose: purpose,
                turns: sample.turns,
                facts: sample.facts,
                rolling: sample.rolling,
                modelOverride: modelOverride,
                cancelAfter: cancelAfter,
                semanticExpectation: expectation
            )
        }

        return [
            spec(.p1, "M0", "protocol-connectivity-smoke", m0, expectation: .none),
            spec(.p2, "S1", "schema-stability-repeat-1", s1, expectation: .s1),
            spec(.p3, "S1", "schema-stability-repeat-2", s1, expectation: .s1),
            spec(.p4, "S1", "schema-stability-repeat-3", s1, expectation: .s1),
            spec(.p5, "S2", "semantic-fact-update", s2, expectation: .s2),
            spec(.p6, "S3", "semantic-negative-assistant-filter", s3, expectation: .s3),
            spec(.p7, "S4", "rolling-empty-facts", s4, expectation: .rollingEmpty),
            spec(.p9, "C4", "controlled-client-cancellation", c4, expectation: .none, cancelAfter: .seconds(2)),
            spec(.p10, "M0", "invalid-model-error-classification", m0, expectation: .none, modelOverride: invalidProbeModel),
            spec(.p12, "C1", "token-calibration-chinese", c1, expectation: .none),
            spec(.p13, "C2", "token-calibration-mixed", c2, expectation: .none),
            spec(.p14, "C3", "token-calibration-tags-persona-like", c3, expectation: .none),
            spec(.p15, "C4", "token-calibration-long-input", c4, expectation: .none),
            spec(.p16, "H1", "holdout-multi-object-keys", h1, expectation: .h1MultiObject),
            spec(.p17, "H2", "holdout-same-key-city-update", h2, expectation: .h2CityUpdate),
            spec(.p18, "H3", "holdout-obsolete-no-replacement", h3, expectation: .h3ObsoleteNoReplacement),
            spec(.p19, "H4", "holdout-negative-preference-variants", h4, expectation: .h4NegativeVariants),
            spec(.p20, "H5", "holdout-uncertainty-assistant-filter", h5, expectation: .h5UncertaintyAssistantFilter),
            spec(.p21, "H6", "holdout-mixed-atomic-update", h6, expectation: .h6MixedAtomicUpdate),
            spec(.p22, "H7", "holdout-rolling-long-empty-facts", h7, expectation: .rollingEmpty),
            spec(.p23, "H8", "holdout2-novel-object-event-keys", h8, expectation: .h8NovelObjectEvent),
            spec(.p24, "H9", "holdout2-general-positive-update", h9, expectation: .h9GeneralPositiveUpdate),
            spec(.p25, "H10", "holdout2-stop-with-uncertain-alternative", h10, expectation: .h10StopWithUncertainAlternative),
        ]
    }
}

// MARK: - Prompt and request construction

enum MemoryTextPromptVariantRules {
    static let rule3Source = "3. obsolete：列出已知事实中，被这段对话明确否定或已经过时的 key。"
    static let rule3Replacement = "3. facts 与 obsolete 的分工：如果对话为已知事实提供了新的或更正后的值，在 facts 中沿用该已知事实的 key 输出更新后的事实，并且不要把该 key 放入 obsolete；只有当已知事实被明确否定或已经过时且没有替代值时，才把它的 key 放入 obsolete。"
    static let rule4Source = "4. 不要抽取关于助手自己的内容；不要猜测。"
    static let rule4Replacement = "4. 不要抽取关于助手自己的内容；不要猜测。不要把用户尚未决定、假设性或仅未来可能发生的事情抽取为长期事实；用户明确表达的否定偏好仍是用户事实。助手关于自身的陈述即使用户追问也不是用户事实。"
    static let rule3ReplacementV2 = "3. facts 与 obsolete 的分工：已知事实的 key 是该事实的稳定身份。如果对话为已知事实提供了新的或更正后的值（例如时间改期、名称更正、数量或对象变化），必须把它视为同一事实的更新：在 facts 中逐字沿用该已知事实的原 key；即使你认为原 key 不够规范，也不得改写、翻译、增删路径段或创建相近新 key。该条事实的 content 只写更新后的完整事实，必须完整保留新值中的关键时间、对象、用途等重要限定，不得残留旧值；不要把该 key 放入 obsolete。只有当已知事实被明确否定或已经过时且没有替代值时，才把它的 key 放入 obsolete。"
    static let syntheticUpdateExample = """
示例（完全虚构，仅说明同 key 更新；它只是格式示范，实际输出只能使用用户消息中的已知事实与对话，禁止把示例中的事实、key 或措辞带入实际输出）：
【已知事实】
- [fitness.course] 用户原定 2025 年 3 月上游泳课
【对话记录】
#1 用户（语气：calm）：游泳课改到 2025 年 6 月了。
#1 助手：好的，记下了。
正确输出：{"summary":"用户的游泳课时间发生调整。","facts":[{"category":"event","key":"fitness.course","content":"用户的游泳课改到 2025 年 6 月"}],"obsolete":[]}
"""
    static let compactContractSystem = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户明确表达的否定偏好仍是用户事实，但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认没有输出未决定事项或已替换旧值。
"""
    static let compactContractV2System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题，必须具体到对象或事项，如 pet.cat.name、study.exam。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认 key 具体到对象或事项；确认没有输出未决定事项或已替换旧值。
"""
    static let compactContractV3System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；即使多个属性来自同一句话或同一个对象，也必须拆成多条 facts，名称、年龄或时间、偏好、事件等不得合并；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题，必须具体到对象或事项，如 pet.cat.name、study.exam。
3. 已知事实更新（最高优先级）：如果对话为某个已知事实提供新值或更正，必须先在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key、残留旧值、只废弃不更新，或省略新值中的重要时间、对象、用途等限定。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：逐项确认每个已知事实的新值都在 facts 中且对应 key 不在 obsolete；确认 facts 与 obsolete 没有重复 key；确认 key 具体到对象或事项；确认同一对象的名称、年龄或时间、偏好、事件等不同属性已拆成不同 facts；确认没有输出未决定事项或已替换旧值。
"""
    static let compactContractV4System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题，必须具体到对象或事项，如 pet.cat.name、study.exam。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。“改到”“改成”“推迟到”“提前到”等时间或内容变化都是有替代值的更新，不是无替代废弃。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认 key 具体到对象或事项；确认同一对象的不同属性已拆分；确认没有输出未决定事项或已替换旧值。
"""
    static let compactContractV5System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题，必须具体到对象或事项，如 pet.cat.name、study.exam。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。“改到”“改成”“推迟到”“提前到”等时间或内容变化都是有替代值的更新，不是无替代废弃。严禁把更新拆成“obsolete 原 key + facts 相近新 key”；只要对话提供了替代值，就只能写 facts 原 key，obsolete 不得出现原 key。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认没有使用“obsolete 原 key + facts 相近新 key”替代同 key 更新；确认 key 具体到对象或事项；确认同一对象的不同属性已拆分；确认没有输出未决定事项或已替换旧值。
"""
    static let compactContractV7System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。对象事实的 key 必须同时包含对象和属性，如 pet.cat.name、pet.cat.age；事项或偏好 key 必须具体到事项或被偏好对象，如 study.exam、food.cilantro；不要使用 pet.cat、profile.info 这类过宽总称。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。“改到”“改成”“推迟到”“提前到”等时间或内容变化都是有替代值的更新，不是无替代废弃。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认对象事实 key 同时包含对象和属性；确认同一对象的不同属性已拆分；确认没有输出未决定事项或已替换旧值。
"""
    static let compactContractV8System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；同一语义事实只能输出一次，不要输出复述、推论或背景补充作为额外 facts；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。对象属性 fact 的 key 使用“领域.对象类别.属性”至少三段，对象类别用 cat、dog、friend 这类类别英文，不要用对象名字或昵称代替类别；属性用 name、age、bath、wedding 这类属性英文。事项或偏好 key 必须具体到事项或被偏好对象，如 study.exam、food.cilantro；不要使用 pet.cat、profile.info、pet.<名字> 这类过宽总称或以名字代替类别的 key。
3. 已知事实更新：如果对话为某个已知事实提供同一属性的具体正向新值（例如新日期、新城市、新名称、新数量或新年龄），必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。“改到”“改成”“搬到”“推迟到”“提前到”等具体变化都是有替代值的更新，不是无替代废弃。facts 和 obsolete 不得包含同一个 key。该已知事实的更新已经覆盖对应陈述时，不要再输出同语义的额外 facts。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供同一属性的具体正向新值时，才列出该事实的原 key。“不吃”“不再”“不喜欢”“停了”“已经改掉”本身只是停止或否定，不是正向替代值；如果它指向已知事实，必须按本规则 obsolete，不要在 facts 中重复抽取这条否定。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认对象属性 key 至少包含领域、对象类别和属性三段，且没有使用宠物或人物名字代替对象类别；确认同一对象的不同属性已拆分；确认没有同语义重复 facts；确认没有输出未决定事项、推论或已替换旧值。
"""
    static let compactContractV9System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；同一语义事实只能输出一次，不要输出复述、推论、背景补充或“拥有/存在某对象”这类笼统额外 facts；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。对象属性 fact 的 key 使用“领域.对象类别.属性”至少三段，对象类别用 cat、dog、rabbit、friend 这类类别英文，不要用对象名字或昵称代替类别；属性用 name、age、bath、wedding 这类属性英文。宠物名称/年龄优先使用 pet.<动物类别>.name / pet.<动物类别>.age；朋友婚礼优先使用 relationship.friend.wedding。事项或偏好 key 必须具体到事项或被偏好对象，如 study.exam、food.cilantro；不要使用 pet.cat、profile.info、pet.<名字> 这类过宽总称或以名字代替类别的 key。
3. 已知事实处理必须按顺序判断：先判断对话是否给出同一属性的具体正向新值（例如新日期、新城市、新名称、新数量或新年龄）；只要有，就必须在 facts 中逐字沿用该已知事实的原 key 输出完整新事实，且 obsolete 不得包含该 key。不得跳过这一步直接判废弃。“改到”“改成”“搬到”“换成”“现在是”“推迟到”“提前到”等具体变化都是有替代值的更新，不是无替代废弃。已经完成或当前成立的改变是事实；即使后续期限、计划或解释含有“应该/可能/也许”，也只省略不确定部分，不得因此丢弃当前事实。facts 和 obsolete 不得包含同一个 key。该已知事实的更新已经覆盖对应陈述时，不要再输出同语义的额外 facts。
4. 只有完成规则 3 且确认没有任何同一属性的具体正向新值后，才判断 obsolete：当已知事实被用户明确否定、停止或改掉时，列出该事实的原 key。“不吃”“不再”“不喜欢”“停了”“已经改掉”本身只是停止或否定，不是正向替代值；如果它指向已知事实，必须按本规则 obsolete，不要在 facts 中重复抽取这条否定。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认对每个已知事实都先检查了具体正向更新，再检查无替代废弃；确认 facts 与 obsolete 没有重复 key；确认对象属性 key 至少包含领域、对象类别和属性三段，且没有使用宠物或人物名字代替对象类别；确认同一对象的不同属性已拆分；确认没有同语义重复、笼统拥有/存在、推论或未决定事项 facts；确认没有输出已替换旧值。

合成格式示例（仅说明 key 拆分，不要照抄内容）：如果用户说“我家兔子雪球今年两岁”，名称和年龄必须拆成 pet.rabbit.name 与 pet.rabbit.age 两条 facts，不要合并，也不要额外输出“用户有一只兔子”。
"""
    static let compactContractV10System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；同一语义事实只能输出一次，不要输出复述、推论、背景补充或“拥有/存在某对象”这类笼统额外 facts；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。对象属性 fact 的 key 使用“领域.对象类别.属性”至少三段，对象类别用 cat、dog、rabbit、friend 这类类别英文，不要用对象名字或昵称代替类别；属性用 name、age、bath、wedding 这类属性英文。宠物名称/年龄优先使用 pet.<动物类别>.name / pet.<动物类别>.age；朋友婚礼优先使用 relationship.friend.wedding。事项或偏好 key 必须具体到事项或被偏好对象，如 study.exam、food.cilantro；不要使用 pet.cat、profile.info、pet.<名字> 这类过宽总称或以名字代替类别的 key。
3. 已知事实处理必须按顺序判断：先判断对话是否给出同一属性的具体正向新值（例如新日期、新城市、新名称、新数量或新年龄）；只要有，就必须在 facts 中逐字沿用该已知事实的原 key 输出完整新事实，且 obsolete 不得包含该 key。不得跳过这一步直接判废弃。“改到”“改成”“搬到”“换成”“现在是”“推迟到”“提前到”等具体变化都是有替代值的更新，不是无替代废弃。已经完成或当前成立的改变是事实；即使后续期限、计划或解释含有“应该/可能/也许”，也只省略不确定部分，不得因此丢弃当前事实。facts 和 obsolete 不得包含同一个 key。该已知事实的更新已经覆盖对应陈述时，不要再输出同语义的额外 facts。
4. 只有完成规则 3 且确认没有任何同一属性的具体正向新值后，才判断 obsolete：当已知事实被用户明确否定、停止或改掉时，列出该事实的原 key。“不吃”“不再”“不喜欢”“停了”“已经改掉”本身只是停止或否定，不是正向替代值；如果它指向已知事实，必须按本规则 obsolete，不要在 facts 中重复抽取这条否定。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认对每个已知事实都先检查了具体正向更新，再检查无替代废弃；确认 facts 与 obsolete 没有重复 key；确认对象属性 key 至少包含领域、对象类别和属性三段，且没有使用宠物或人物名字代替对象类别；确认同一对象的不同属性已拆分；确认没有同语义重复、笼统拥有/存在、推论或未决定事项 facts；确认没有输出已替换旧值。

合成格式示例（仅说明 key 拆分，不要照抄内容）：如果用户说“我家兔子雪球今年两岁”，即使没有“叫”字，“雪球”也是名称；名称和年龄必须拆成 pet.rabbit.name 与 pet.rabbit.age 两条 facts，不要合并，也不要额外输出“用户有一只兔子”。
"""
    static let compactContractV12System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；同一语义事实只能输出一次，不要输出复述、推论、背景补充或“拥有/存在某对象”这类笼统额外 facts；对象/人物核心原子事实优先：用户明确给出对象名称时必须先输出该对象的 name fact，明确给出亲属或朋友事件时必须先输出该事件 fact；不得用上位归属、拥有或关系事实替代这些核心 facts。亲属婚礼或家庭事件 key 使用 relationship.<亲属类型>.wedding，例如 relationship.cousin.wedding。每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。对象属性 fact 的 key 使用“领域.对象类别.属性”至少三段，对象类别用 cat、dog、rabbit、friend 这类类别英文，不要用对象名字或昵称代替类别；属性用 name、age、bath、wedding 这类属性英文。宠物名称/年龄优先使用 pet.<动物类别>.name / pet.<动物类别>.age；朋友婚礼优先使用 relationship.friend.wedding。事项或偏好 key 必须具体到事项或被偏好对象，如 study.exam、food.cilantro；不要使用 pet.cat、profile.info、pet.<名字> 这类过宽总称或以名字代替类别的 key。
3. 已知事实处理必须按顺序判断：先判断对话是否给出同一属性的具体正向新值（例如新日期、新城市、新名称、新数量或新年龄）；只要有，就必须在 facts 中逐字沿用该已知事实的原 key 输出完整新事实，且 obsolete 不得包含该 key。不得跳过这一步直接判废弃。“改到”“改成”“搬到”“换成”“现在是”“推迟到”“提前到”等具体变化都是有替代值的更新，不是无替代废弃。已经完成或当前成立的改变是事实；即使后续期限、计划或解释含有“应该/可能/也许”，也只省略不确定部分，不得因此丢弃当前事实。facts 和 obsolete 不得包含同一个 key。该已知事实的更新已经覆盖对应陈述时，不要再输出同语义的额外 facts。
4. 只有完成规则 3 且确认没有任何同一属性的具体正向新值后，才判断 obsolete：当已知事实被用户明确否定、停止或改掉时，列出该事实的原 key。“不吃”“不再”“不喜欢”“停了”“已经改掉”本身只是停止或否定，不是正向替代值；如果它指向已知事实，必须按本规则 obsolete，不要在 facts 中重复抽取这条否定。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认对每个已知事实都先检查了具体正向更新，再检查无替代废弃；确认 facts 与 obsolete 没有重复 key；确认对象属性 key 至少包含领域、对象类别和属性三段，且没有使用宠物或人物名字代替对象类别；确认同一对象的不同属性已拆分；确认没有同语义重复、笼统拥有/存在、推论或未决定事项 facts；确认没有输出已替换旧值。

合成格式示例（仅说明 key 拆分，不要照抄内容）：如果用户说“我家兔子雪球今年两岁”，即使没有“叫”字，“雪球”也是名称；名称和年龄必须拆成 pet.rabbit.name 与 pet.rabbit.age 两条 facts，不要合并，也不要额外输出“用户有一只兔子”。
"""
    static let compactContractV11System = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts；同一语义事实只能输出一次，不要输出复述、推论、背景补充或“拥有/存在某对象”这类笼统额外 facts；如果上位归属、拥有或亲属关系已经隐含在更具体的对象属性/事件事实中，不要再单独抽取该上位事实；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。对象属性 fact 的 key 使用“领域.对象类别.属性”至少三段，对象类别用 cat、dog、rabbit、friend 这类类别英文，不要用对象名字或昵称代替类别；属性用 name、age、bath、wedding 这类属性英文。宠物名称/年龄优先使用 pet.<动物类别>.name / pet.<动物类别>.age；朋友婚礼优先使用 relationship.friend.wedding。事项或偏好 key 必须具体到事项或被偏好对象，如 study.exam、food.cilantro；不要使用 pet.cat、profile.info、pet.<名字> 这类过宽总称或以名字代替类别的 key。
3. 已知事实处理必须按顺序判断：先判断对话是否给出同一属性的具体正向新值（例如新日期、新城市、新名称、新数量或新年龄）；只要有，就必须在 facts 中逐字沿用该已知事实的原 key 输出完整新事实，且 obsolete 不得包含该 key。不得跳过这一步直接判废弃。“改到”“改成”“搬到”“换成”“现在是”“推迟到”“提前到”等具体变化都是有替代值的更新，不是无替代废弃。已经完成或当前成立的改变是事实；即使后续期限、计划或解释含有“应该/可能/也许”，也只省略不确定部分，不得因此丢弃当前事实。facts 和 obsolete 不得包含同一个 key。该已知事实的更新已经覆盖对应陈述时，不要再输出同语义的额外 facts。
4. 只有完成规则 3 且确认没有任何同一属性的具体正向新值后，才判断 obsolete：当已知事实被用户明确否定、停止或改掉时，列出该事实的原 key。“不吃”“不再”“不喜欢”“停了”“已经改掉”本身只是停止或否定，不是正向替代值；如果它指向已知事实，必须按本规则 obsolete，不要在 facts 中重复抽取这条否定。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户用“我的/我家 + 对象 + 名称”明确称呼对象时，该名称是用户事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认对每个已知事实都先检查了具体正向更新，再检查无替代废弃；确认 facts 与 obsolete 没有重复 key；确认对象属性 key 至少包含领域、对象类别和属性三段，且没有使用宠物或人物名字代替对象类别；确认同一对象的不同属性已拆分；确认没有同语义重复、笼统拥有/存在、推论或未决定事项 facts；确认没有输出已替换旧值。

合成格式示例（仅说明 key 拆分，不要照抄内容）：如果用户说“我家兔子雪球今年两岁”，即使没有“叫”字，“雪球”也是名称；名称和年龄必须拆成 pet.rabbit.name 与 pet.rabbit.age 两条 facts，不要合并，也不要额外输出“用户有一只兔子”。
"""
    static let compactContractV2RollingSystem = """
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
本轮只需要 summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
facts 必须是空数组；obsolete 必须是空数组；不要抽取、更新或废弃任何事实。
"""
    static let rollingSuffix = "仅生成summary，facts与obsolete为空"

    static func apply(variant: MemoryTextPromptVariant, system: String, rolling: Bool) -> String {
        switch variant {
        case .production:
            return system
        case .mergeAware:
            return replacingExactlyOnce(in: system, source: rule3Source, replacement: rule3Replacement)
        case .mergeAwareStrict, .mergeAwareStrictExample:
            let result = replacingExactlyOnce(in: system, source: rule3Source, replacement: rule3Replacement)
            let replacement = variant == .mergeAwareStrictExample ? rule4Replacement + "\n\n" + syntheticUpdateExample : rule4Replacement
            return replacingExactlyOnce(in: result, source: rule4Source, replacement: replacement)
        case .mergeAwareStrictV2:
            let result = replacingExactlyOnce(in: system, source: rule3Source, replacement: rule3ReplacementV2)
            return replacingExactlyOnce(in: result, source: rule4Source, replacement: rule4Replacement)
        case .compactContract:
            return rolling ? compactContractSystem + "\n" + rollingSuffix : compactContractSystem
        case .compactContractV2:
            return rolling ? compactContractV2RollingSystem : compactContractV2System
        case .compactContractV3:
            return rolling ? compactContractV2RollingSystem : compactContractV3System
        case .compactContractV4:
            return rolling ? compactContractV2RollingSystem : compactContractV4System
        case .compactContractV5:
            return rolling ? compactContractV2RollingSystem : compactContractV5System
        case .compactContractV6:
            return rolling ? compactContractV2RollingSystem : compactContractV4System
        case .compactContractV7:
            return rolling ? compactContractV2RollingSystem : compactContractV7System
        case .compactContractV8:
            return rolling ? compactContractV2RollingSystem : compactContractV8System
        case .compactContractV9:
            return rolling ? compactContractV2RollingSystem : compactContractV9System
        case .compactContractV10:
            return rolling ? compactContractV2RollingSystem : compactContractV10System
        case .compactContractV11:
            return rolling ? compactContractV2RollingSystem : compactContractV11System
        case .compactContractV12:
            return rolling ? compactContractV2RollingSystem : compactContractV12System
        }
    }


    static func applyUser(variant: MemoryTextPromptVariant, user: String, facts: [MemoryFactSnapshot], rolling: Bool) -> String {
        guard (variant == .compactContractV6 || variant == .compactContractV7 || variant == .compactContractV8 || variant == .compactContractV9 || variant == .compactContractV10 || variant == .compactContractV11 || variant == .compactContractV12), !rolling else { return user }
        var keys: [String] = []
        var contentsByKey: [String: String] = [:]
        for fact in facts where !fact.isObsolete {
            let key = fact.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty && !keys.contains(key) {
                keys.append(key)
                contentsByKey[key] = fact.content.replacingOccurrences(of: "\n", with: " ")
            }
        }
        guard !keys.isEmpty else { return user }

        func keyTypeHint(_ key: String) -> String {
            if key.contains("city") || key.contains("location") || key.contains("address") {
                return " key 提示：搬到、住进或定居某个城市/地点，就是该 key 的具体正向新值，不是单纯废弃。"
            }
            if key.contains("study") || key.contains("exam") || key.contains("course") {
                return " key 提示：考试、课程或学习计划改到、推迟到、提前到某个时间，就是该 key 的具体正向新值，不是单纯废弃。"
            }
            return ""
        }

        let checklist = keys.map { key in
            if variant == .compactContractV7 {
                return "- \(key)：如果对话为这个已知事实提供新值或更正，facts 必须使用完全相同的 key，不要用相近 key 代替，也不要把该 key 放入 obsolete；如果对话明确否定、停止或改掉它且没有替代值，obsolete 必须列出完全相同的 key，facts 不要重复抽取它。"
            }
            if variant == .compactContractV8 {
                return "- \(key)：如果对话给出同一属性的具体正向新值，facts 必须使用完全相同的 key，obsolete 不得包含它；如果对话明确否定、停止或改掉它且没有具体正向新值，obsolete 必须列出完全相同的 key，facts 不要重复抽取它；“不吃”“不再”“停了”“已经改掉”本身不是正向替代值。"
            }
            if variant == .compactContractV9 {
                return "- \(key)：必须先检查对话是否给出同一属性的具体正向新值；只要有，facts 必须使用完全相同的 key 且 obsolete 不得包含它。已经完成或当前成立的改变是事实，后续“应该/可能”只省略不确定部分。只有完全没有具体正向新值且被明确否定、停止或改掉时，obsolete 才列出完全相同的 key，facts 不重复抽取。"
            }
            if variant == .compactContractV10 || variant == .compactContractV11 || variant == .compactContractV12 {
                let known = contentsByKey[key].map { "（当前已知：\($0)）" } ?? ""
                return "- \(key)\(known)：必须先检查对话是否给出同一属性的具体正向新值；只要有，facts 必须使用完全相同的 key 且 obsolete 不得包含它。已经完成或当前成立的改变是事实，后续“应该/可能”只省略不确定部分。只有完全没有具体正向新值且被明确否定、停止或改掉时，obsolete 才列出完全相同的 key，facts 不重复抽取。" + keyTypeHint(key)
            }
            return "- \(key)：如果对话为这个已知事实提供新值或更正，facts 必须使用完全相同的 key；不要用相近 key 代替，也不要把该 key 放入 obsolete。"
        }.joined(separator: "\n")
        return user + "\n\n【已知事实 key 检查】\n" + checklist
    }

    /// Deterministic single-site substitution. A missing or ambiguous source rule means the
    /// production prompt drifted away from this probe integration contract, which must fail
    /// fast instead of silently falling back to an approximate prompt.
    private static func replacingExactlyOnce(in text: String, source: String, replacement: String) -> String {
        var occurrences = 0
        var searchStart = text.startIndex
        while let range = text.range(of: source, range: searchStart..<text.endIndex) {
            occurrences += 1
            searchStart = range.upperBound
        }
        precondition(occurrences == 1, "production memory prompt drifted: source rule must appear exactly once")
        return text.replacingOccurrences(of: source, with: replacement)
    }
}

@MainActor
private enum MemoryTextPromptBuilder {
    static func make(
        turns: [RecordedTurn],
        facts: [MemoryFactSnapshot],
        rolling: Bool,
        variant: MemoryTextPromptVariant
    ) -> (system: String, user: String) {
        let production = MemoryMaintenance.request(turns: turns, facts: facts, rolling: rolling)
        return (
            MemoryTextPromptVariantRules.apply(variant: variant, system: production.system, rolling: rolling),
            MemoryTextPromptVariantRules.applyUser(variant: variant, user: production.user, facts: facts, rolling: rolling)
        )
    }
}

struct MemoryTextPreparedRequest {
    let request: URLRequest
    let promptSHA256Prefix: String
    let systemCharacterCount: Int
    let userCharacterCount: Int
    let userUTF8ByteCount: Int
    let localEstimatedTokens: Int
}

enum MemoryTextProbeRequestFactory {
    static func responseFormat() -> [String: Any] {
        return [
            "type": "json_schema",
            "json_schema": [
                "name": "memory_extraction",
                "strict": true,
                "schema": [
                    "type": "object",
                    "properties": [
                        "summary": ["type": "string", "minLength": 1, "maxLength": 200],
                        "facts": [
                            "type": "array",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "category": ["type": "string", "enum": ["profile", "preference", "relationship", "event", "other"]],
                                    "key": ["type": "string", "minLength": 1],
                                    "content": ["type": "string", "minLength": 1],
                                ],
                                "required": ["category", "key", "content"],
                                "additionalProperties": false,
                            ],
                        ],
                        "obsolete": ["type": "array", "items": ["type": "string"]],
                    ],
                    "required": ["summary", "facts", "obsolete"],
                    "additionalProperties": false,
                ],
            ],
        ]
    }

    static func prepare(
        spec: MemoryTextProbeCallSpec,
        configuration: MemoryTextProbeValidatedConfiguration,
        apiKey: String
    ) async -> MemoryTextPreparedRequest {
        let prompt = await MemoryTextPromptBuilder.make(
            turns: spec.turns,
            facts: spec.facts,
            rolling: spec.rolling,
            variant: configuration.promptVariant
        )
        var body: [String: Any] = [
            "model": spec.modelOverride ?? configuration.model,
            "messages": [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": prompt.user],
            ],
            "response_format": responseFormat(),
        ]
        if configuration.thinkingMode == .off {
            body["enable_thinking"] = false
        }
        // The body is composed only of JSON value types above; serialization cannot fail.
        let bodyData = try! JSONSerialization.data(withJSONObject: body, options: [])
        var request = URLRequest(url: URL(string: configuration.endpointURL)!)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.timeoutSeconds
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = bodyData

        let hashInput = Data((prompt.system + "\n---\n" + prompt.user).utf8)
        let digest = SHA256.hash(data: hashInput)
        let hashPrefix = digest.map { String(format: "%02x", $0) }.joined().prefix(16)
        let joined = prompt.system + "\n" + prompt.user
        return MemoryTextPreparedRequest(
            request: request,
            promptSHA256Prefix: String(hashPrefix),
            systemCharacterCount: prompt.system.count,
            userCharacterCount: prompt.user.count,
            userUTF8ByteCount: prompt.user.utf8.count,
            localEstimatedTokens: TokenEstimator().estimate(joined)
        )
    }
}

// MARK: - Runner

public struct MemoryTextProbeRunner: Sendable {
    private struct SendableURLRequest: @unchecked Sendable {
        let value: URLRequest
    }

    private enum RaceEvent: Sendable, Equatable {
        case response(MemoryTextHTTPResponse)
        case transportFailure
        case transportCancelled
        case invalidTransportResponse
        case timeoutElapsed
        case cancellationElapsed
        case sleeperCancelled
    }

    private struct ResponseAssessment {
        let responseModel: String?
        let usage: MemoryTextProbeUsage
        let output: MemoryTextProbeOutputAssessment
        let semantic: MemoryTextProbeSemanticAssessment
        let errorClass: MemoryTextProbeErrorClass?
    }

    private let transport: any MemoryTextHTTPTransport
    private let clock: any MMCore.Clock

    public init(transport: any MemoryTextHTTPTransport, clock: any MMCore.Clock) {
        self.transport = transport
        self.clock = clock
    }

    public func run(options: MemoryTextProbeOptions, apiKey: String) async throws -> MemoryTextProbeRunReport {
        let configuration = try MemoryTextProbeValidatedConfiguration(options: options)
        let allSpecs = MemoryTextProbePlan.networkCalls()
        let specs: [MemoryTextProbeCallSpec]
        if configuration.onlyProbeIDs.isEmpty {
            specs = allSpecs
        } else {
            let selected = Set(configuration.onlyProbeIDs)
            specs = allSpecs.filter { selected.contains($0.probeID) }
        }

        var results: [MemoryTextProbeCallResult] = []
        var stopReason: String?

        for spec in specs {
            if results.count >= configuration.maxCalls {
                stopReason = "max-calls-reached"
                break
            }
            if Task.isCancelled {
                stopReason = "cancelled"
                break
            }

            let result = await perform(spec: spec, configuration: configuration, apiKey: apiKey)
            results.append(result)

            if result.errorClass == .cancelled, Task.isCancelled {
                stopReason = "cancelled"
                break
            }
            if spec.probeID == .p1, p1PrerequisiteFailed(result) {
                stopReason = "p1-prerequisite-failed"
                break
            }
            if shouldAbort(after: spec, result: result) {
                stopReason = "abort-after-\(spec.probeID.rawValue)"
                break
            }
        }

        let derivedChecks = [
            deriveP8(results: results),
            deriveP11(results: results),
        ]
        return MemoryTextProbeRunReport(
            baseURL: configuration.baseURL,
            endpointURL: configuration.endpointURL,
            model: configuration.model,
            keyEnv: configuration.keyEnv,
            thinkingMode: configuration.thinkingMode,
            promptVariant: configuration.promptVariant,
            semanticRuleVersion: MemoryTextProbePlan.semanticRuleVersion,
            plannedNetworkCallCount: specs.count,
            executedNetworkCallCount: results.count,
            maxCalls: configuration.maxCalls,
            results: results,
            derivedChecks: derivedChecks,
            stopReason: stopReason,
            summedPromptTokens: results.reduce(0) { $0 + ($1.usage.promptTokens ?? 0) },
            summedCompletionTokens: results.reduce(0) { $0 + ($1.usage.completionTokens ?? 0) },
            summedTotalTokens: results.reduce(0) { $0 + ($1.usage.totalTokens ?? 0) },
            missingUsageCount: results.filter {
                $0.usage.promptTokens == nil || $0.usage.completionTokens == nil || $0.usage.totalTokens == nil
            }.count
        )
    }

    private func p1PrerequisiteFailed(_ result: MemoryTextProbeCallResult) -> Bool {
        result.errorClass != nil || result.httpStatus != 200 || !result.output.contentPresent || !result.output.jsonValid
    }

    private func shouldAbort(after spec: MemoryTextProbeCallSpec, result: MemoryTextProbeCallResult) -> Bool {
        guard spec.probeID != .p10 else { return false }
        if spec.probeID == .p9, result.errorClass == .cancelled { return false }
        if let status = result.httpStatus, status != 200 { return true }
        switch result.errorClass {
        case .transport, .timeout, .cancelled:
            return true
        default:
            return false
        }
    }

    private func perform(
        spec: MemoryTextProbeCallSpec,
        configuration: MemoryTextProbeValidatedConfiguration,
        apiKey: String
    ) async -> MemoryTextProbeCallResult {
        let prepared = await MemoryTextProbeRequestFactory.prepare(
            spec: spec,
            configuration: configuration,
            apiKey: apiKey
        )
        let started = clock.now
        let race = await raceRequest(
            prepared.request,
            timeoutSeconds: configuration.timeoutSeconds,
            cancelAfter: spec.cancelAfter
        )
        let elapsedMs = max(0, clock.now.timeIntervalSince(started) * 1000.0)

        let httpStatus: Int?
        let responseModel: String?
        let envelopeErrorClass: MemoryTextProbeErrorClass?
        let usage: MemoryTextProbeUsage
        let output: MemoryTextProbeOutputAssessment
        let semantic: MemoryTextProbeSemanticAssessment
        let errorClass: MemoryTextProbeErrorClass?
        let cancellationOutcome: MemoryTextCancellationOutcome

        switch race {
        case .response(let response):
            httpStatus = response.statusCode
            if response.statusCode == 200 {
                let assessment = assessSuccessfulEnvelope(response.body, expectation: spec.semanticExpectation)
                responseModel = sanitizedResponseModel(assessment.responseModel, apiKey: apiKey)
                envelopeErrorClass = assessment.errorClass
                usage = assessment.usage
                output = assessment.output
                semantic = assessment.semantic
                errorClass = spec.probeID == .p10 ? .unexpectedSuccess : assessment.errorClass
            } else {
                responseModel = nil
                envelopeErrorClass = nil
                usage = MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil)
                output = emptyOutputAssessment()
                semantic = semanticNotApplicableOrInconclusive(spec.semanticExpectation)
                errorClass = classifyHTTPStatus(response.statusCode)
            }
            cancellationOutcome = spec.cancelAfter == nil ? .notApplicable : .completedBeforeCancel
        case .timeoutElapsed:
            httpStatus = nil
            responseModel = nil
            envelopeErrorClass = nil
            usage = MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil)
            output = emptyOutputAssessment()
            semantic = semanticNotApplicableOrInconclusive(spec.semanticExpectation)
            errorClass = .timeout
            cancellationOutcome = spec.cancelAfter == nil ? .notApplicable : .timedOut
        case .cancellationElapsed, .transportCancelled:
            httpStatus = nil
            responseModel = nil
            envelopeErrorClass = nil
            usage = MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil)
            output = emptyOutputAssessment()
            semantic = semanticNotApplicableOrInconclusive(spec.semanticExpectation)
            errorClass = .cancelled
            cancellationOutcome = spec.cancelAfter == nil ? .notApplicable : .cancelled
        case .invalidTransportResponse:
            httpStatus = nil
            responseModel = nil
            envelopeErrorClass = nil
            usage = MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil)
            output = emptyOutputAssessment()
            semantic = semanticNotApplicableOrInconclusive(spec.semanticExpectation)
            errorClass = .invalidHTTPResponse
            cancellationOutcome = .notApplicable
        case .transportFailure, .sleeperCancelled:
            httpStatus = nil
            responseModel = nil
            envelopeErrorClass = nil
            usage = MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil)
            output = emptyOutputAssessment()
            semantic = semanticNotApplicableOrInconclusive(spec.semanticExpectation)
            errorClass = .transport
            cancellationOutcome = .notApplicable
        }

        return MemoryTextProbeCallResult(
            probeID: spec.probeID,
            sampleID: spec.sampleID,
            purpose: spec.purpose,
            promptSHA256Prefix: prepared.promptSHA256Prefix,
            systemCharacterCount: prepared.systemCharacterCount,
            userCharacterCount: prepared.userCharacterCount,
            userUTF8ByteCount: prepared.userUTF8ByteCount,
            localEstimatedTokens: prepared.localEstimatedTokens,
            httpStatus: httpStatus,
            responseModel: responseModel,
            envelopeErrorClass: envelopeErrorClass,
            elapsedMs: elapsedMs,
            usage: usage,
            output: output,
            semantic: semantic,
            errorClass: errorClass,
            cancellationOutcome: cancellationOutcome
        )
    }

    private func raceRequest(
        _ request: URLRequest,
        timeoutSeconds: Double,
        cancelAfter: Duration?
    ) async -> RaceEvent {
        let sendableRequest = SendableURLRequest(value: request)
        let transport = self.transport
        let clock = self.clock
        return await withTaskGroup(of: RaceEvent.self) { group in
            group.addTask { [transport, sendableRequest] in
                do {
                    return .response(try await transport.send(sendableRequest.value))
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled {
                        return .transportCancelled
                    }
                    if let failure = error as? MemoryTextTransportFailure {
                        if failure == .invalidHTTPResponse { return .invalidTransportResponse }
                        if failure == .timeout { return .timeoutElapsed }
                    }
                    return .transportFailure
                }
            }
            group.addTask { [clock] in
                do {
                    try await clock.sleep(for: .seconds(timeoutSeconds))
                    return .timeoutElapsed
                } catch {
                    return .sleeperCancelled
                }
            }
            if let cancelAfter {
                group.addTask { [clock] in
                    do {
                        try await clock.sleep(for: cancelAfter)
                        return .cancellationElapsed
                    } catch {
                        return .sleeperCancelled
                    }
                }
            }

            while let event = await group.next() {
                if event == .sleeperCancelled { continue }
                group.cancelAll()
                return event
            }
            return .transportCancelled
        }
    }

    private func emptyOutputAssessment() -> MemoryTextProbeOutputAssessment {
        MemoryTextProbeOutputAssessment(
            contentPresent: false,
            jsonValid: false,
            schemaViolationCodes: [],
            summaryCharacterCount: nil,
            factCount: nil,
            obsoleteCount: nil,
            containsMarkdown: false,
            hasReasoningField: false,
            hasReasoningContent: false
        )
    }

    private static let diagnosticCodeOrder = [
        "stale-value",
        "same-key-obsolete",
        "unexpected-obsolete",
        "assistant-evidence",
        "piano-uncertain",
        "uncertain-fact",
        "extra-facts",
        "ownership-extra",
        "relationship-extra",
        "benign-redundant-extra",
        "duplicate-fact",
        "unexpected-facts",
        "empty-summary",
        "missing-cat-name",
        "missing-cat-age",
        "missing-spicy-obsolete",
        "digit-age-candidate",
        "merged-cat-fact",
        "cat-key-deviation",
        "cilantro-key-deviation",
        "cilantro-negative-missing",
        "key-not-specific",
        "same-key-deviation",
        "merged-fact",
        "missing-h1-cat-name",
        "missing-h1-dog-name",
        "missing-h1-cat-age",
        "missing-h1-dog-bath",
        "missing-h2-city-update",
        "missing-h3-running-obsolete",
        "missing-h4-spicy-negative",
        "missing-h4-early-negative",
        "missing-h4-jazz-negative",
        "missing-h6-japanese-update",
        "missing-h6-wedding",
        "missing-h6-cat-name",
        "missing-h6-cat-age",
        "missing-h8-parrot-name",
        "missing-h8-parrot-age",
        "missing-h8-wind-negative",
        "missing-h8-cousin-wedding",
        "missing-h9-deadline-update",
        "missing-h10-swimming-obsolete",
    ]

    private static let forbiddenEvidenceCodeSubset: Set<String> = [
        "stale-value",
        "same-key-obsolete",
        "unexpected-obsolete",
        "assistant-evidence",
        "piano-uncertain",
        "uncertain-fact",
    ]

    private func makeSemanticAssessment(
        status: MemoryTextProbeSemanticStatus,
        expectedKeyHits: Int,
        expectedKeyTotal: Int,
        expectedObsoleteHits: Int,
        expectedObsoleteTotal: Int,
        codes: Set<String>
    ) -> MemoryTextProbeSemanticAssessment {
        let ordered = Self.diagnosticCodeOrder.filter { codes.contains($0) }
        let forbidden = ordered.filter { Self.forbiddenEvidenceCodeSubset.contains($0) }.count
        return MemoryTextProbeSemanticAssessment(
            status: status,
            expectedKeyHits: expectedKeyHits,
            expectedKeyTotal: expectedKeyTotal,
            expectedObsoleteHits: expectedObsoleteHits,
            expectedObsoleteTotal: expectedObsoleteTotal,
            forbiddenEvidenceHits: forbidden,
            diagnosticCodes: ordered,
            productionMergeStatus: .notApplicable,
            productionMergeDiagnosticCodes: []
        )
    }

    private func emptySemanticAssessment(status: MemoryTextProbeSemanticStatus) -> MemoryTextProbeSemanticAssessment {
        makeSemanticAssessment(
            status: status,
            expectedKeyHits: 0,
            expectedKeyTotal: 0,
            expectedObsoleteHits: 0,
            expectedObsoleteTotal: 0,
            codes: []
        )
    }

    private func semanticNotApplicableOrInconclusive(_ expectation: MemoryTextSemanticExpectation) -> MemoryTextProbeSemanticAssessment {
        switch expectation {
        case .none:
            return emptySemanticAssessment(status: .notApplicable)
        case .s1:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 2, expectedObsoleteHits: 0, expectedObsoleteTotal: 1, codes: [])
        case .s2, .s3, .h2CityUpdate:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 1, expectedObsoleteHits: 0, expectedObsoleteTotal: 0, codes: [])
        case .h1MultiObject:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 4, expectedObsoleteHits: 0, expectedObsoleteTotal: 0, codes: [])
        case .h3ObsoleteNoReplacement:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 0, expectedObsoleteHits: 0, expectedObsoleteTotal: 1, codes: [])
        case .h4NegativeVariants:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 3, expectedObsoleteHits: 0, expectedObsoleteTotal: 0, codes: [])
        case .h6MixedAtomicUpdate, .h8NovelObjectEvent:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 4, expectedObsoleteHits: 0, expectedObsoleteTotal: 0, codes: [])
        case .h9GeneralPositiveUpdate:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 1, expectedObsoleteHits: 0, expectedObsoleteTotal: 0, codes: [])
        case .h10StopWithUncertainAlternative:
            return makeSemanticAssessment(status: .inconclusive, expectedKeyHits: 0, expectedKeyTotal: 0, expectedObsoleteHits: 0, expectedObsoleteTotal: 1, codes: [])
        case .h5UncertaintyAssistantFilter, .rollingEmpty:
            return emptySemanticAssessment(status: .inconclusive)
        }
    }

    private func classifyHTTPStatus(_ status: Int) -> MemoryTextProbeErrorClass {
        switch status {
        case 400: .badRequest
        case 401: .authentication
        case 403: .permission
        case 404: .endpointOrModelNotFound
        case 429: .rateLimited
        case 500...599: .serverError
        default: .unexpectedHTTPStatus
        }
    }

    // MARK: Response assessment

    private func sanitizedResponseModel(_ raw: String?, apiKey: String) -> String? {
        guard let raw else { return nil }
        var redacted = raw
        if !apiKey.isEmpty {
            redacted = redacted.replacingOccurrences(of: apiKey, with: "[REDACTED]")
        }
        redacted = SecretRedactor.redact(redacted, secrets: [apiKey])
        guard isSafeResponseModelMetadata(redacted) else {
            return "invalid-response-model-metadata"
        }
        return redacted
    }

    private func isSafeResponseModelMetadata(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 128 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, 45, 46, 95, 47:
                true
            default:
                false
            }
        }
    }

    private func assessSuccessfulEnvelope(
        _ body: Data,
        expectation: MemoryTextSemanticExpectation
    ) -> ResponseAssessment {
        guard let top = try? JSONSerialization.jsonObject(with: body), let object = top as? [String: Any] else {
            return ResponseAssessment(
                responseModel: nil,
                usage: MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil),
                output: emptyOutputAssessment(),
                semantic: semanticNotApplicableOrInconclusive(expectation),
                errorClass: .invalidHTTPResponse
            )
        }

        let responseModel = object["model"] as? String
        let usage = parseUsage(object["usage"])
        guard let choices = object["choices"] as? [Any],
              let firstChoice = choices.first,
              let first = firstChoice as? [String: Any],
              let message = first["message"] as? [String: Any]
        else {
            return ResponseAssessment(
                responseModel: responseModel,
                usage: usage,
                output: emptyOutputAssessment(),
                semantic: semanticNotApplicableOrInconclusive(expectation),
                errorClass: .invalidHTTPResponse
            )
        }

        let hasReasoning = containsReasoningKey(object)
        let hasReasoningContent = nonEmptyReasoningContentPresent(in: message)
        guard let content = message["content"] as? String else {
            let output = MemoryTextProbeOutputAssessment(
                contentPresent: false,
                jsonValid: false,
                schemaViolationCodes: [],
                summaryCharacterCount: nil,
                factCount: nil,
                obsoleteCount: nil,
                containsMarkdown: false,
                hasReasoningField: hasReasoning,
                hasReasoningContent: hasReasoningContent
            )
            return ResponseAssessment(
                responseModel: responseModel,
                usage: usage,
                output: output,
                semantic: semanticNotApplicableOrInconclusive(expectation),
                errorClass: .noContent
            )
        }

        let contentData = Data(content.utf8)
        let parsedContent = try? JSONSerialization.jsonObject(with: contentData, options: [.fragmentsAllowed])
        let jsonValid = parsedContent != nil
        let schemaCodes = schemaViolationCodes(content: content, parsed: parsedContent)
        let extractionObject = parsedContent as? [String: Any]
        let summary = extractionObject?["summary"] as? String
        let facts = extractionObject?["facts"] as? [Any]
        let obsolete = extractionObject?["obsolete"] as? [Any]
        let output = MemoryTextProbeOutputAssessment(
            contentPresent: true,
            jsonValid: jsonValid,
            schemaViolationCodes: schemaCodes,
            summaryCharacterCount: summary?.count,
            factCount: facts?.count,
            obsoleteCount: obsolete?.count,
            containsMarkdown: containsMarkdownFence(content),
            hasReasoningField: hasReasoning,
            hasReasoningContent: hasReasoningContent
        )
        return ResponseAssessment(
            responseModel: responseModel,
            usage: usage,
            output: output,
            semantic: assessSemantic(expectation: expectation, parsedContent: parsedContent),
            errorClass: nil
        )
    }

    private func parseUsage(_ value: Any?) -> MemoryTextProbeUsage {
        guard let usage = value as? [String: Any] else {
            return MemoryTextProbeUsage(promptTokens: nil, completionTokens: nil, totalTokens: nil, reasoningTokens: nil)
        }
        let details = usage["completion_tokens_details"] as? [String: Any]
        return MemoryTextProbeUsage(
            promptTokens: nonNegativeInt(usage["prompt_tokens"]),
            completionTokens: nonNegativeInt(usage["completion_tokens"]),
            totalTokens: nonNegativeInt(usage["total_tokens"]),
            reasoningTokens: details.flatMap { nonNegativeInt($0["reasoning_tokens"]) }
        )
    }

    private func nonNegativeInt(_ value: Any?) -> Int? {
        guard let value, !isBooleanNumber(value), let int = value as? Int, int >= 0 else { return nil }
        return int
    }

    private func isBooleanNumber(_ value: Any) -> Bool {
        // JSONSerialization bridges JSON booleans and numeric 0/1 through NSNumber;
        // the Objective-C type encoding is the reliable discriminator.
        guard let number = value as? NSNumber else { return value is Bool }
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
    }

    private func nonEmptyReasoningContentPresent(in message: [String: Any]) -> Bool {
        guard let value = message["reasoning_content"], !(value is NSNull) else { return false }
        if let text = value as? String {
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    private func containsReasoningKey(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            for (key, nested) in object {
                if key.lowercased().contains("reasoning") || containsReasoningKey(nested) {
                    return true
                }
            }
            return false
        }
        if let array = value as? [Any] {
            return array.contains { containsReasoningKey($0) }
        }
        return false
    }

    private func containsMarkdownFence(_ content: String) -> Bool {
        content.trimmingCharacters(in: .whitespacesAndNewlines).contains("```")
    }

    private func schemaViolationCodes(content: String, parsed: Any?) -> [String] {
        var codes: [String] = []
        if containsMarkdownFence(content) {
            codes.append("markdown-fence")
        }
        guard let parsed else {
            codes.append("invalid-json")
            return codes
        }
        guard let object = parsed as? [String: Any] else {
            codes.append("wrong-type:root")
            return codes
        }

        for key in ["summary", "facts", "obsolete"] where object[key] == nil {
            codes.append("missing-top:\(key)")
        }
        if object.keys.contains(where: { !["summary", "facts", "obsolete"].contains($0) }) {
            codes.append("additional-top")
        }

        if let summaryValue = object["summary"] {
            guard let summary = summaryValue as? String else {
                codes.append("wrong-type:summary")
                return finishFactValidation(codes: codes, object: object)
            }
            if summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                codes.append("summary-empty")
            }
            if summary.unicodeScalars.count > 200 {
                codes.append("summary-over-200-schema-chars")
            }
        }
        return finishFactValidation(codes: codes, object: object)
    }

    private func finishFactValidation(codes input: [String], object: [String: Any]) -> [String] {
        var codes = input
        if let factsValue = object["facts"] {
            guard let facts = factsValue as? [Any] else {
                codes.append("wrong-type:facts")
                return finishObsoleteValidation(codes: codes, object: object)
            }
            let allowedCategories = ["profile", "preference", "relationship", "event", "other"]
            for (index, factValue) in facts.enumerated() {
                guard let fact = factValue as? [String: Any] else {
                    codes.append("wrong-type:facts.\(index)")
                    continue
                }
                for key in ["category", "key", "content"] where fact[key] == nil {
                    codes.append("fact-missing-key:\(index):\(key)")
                }
                if fact.keys.contains(where: { !["category", "key", "content"].contains($0) }) {
                    codes.append("fact-additional-key:\(index)")
                }
                if let value = fact["category"] {
                    if let category = value as? String {
                        if !allowedCategories.contains(category) {
                            codes.append("fact-category-outside-enum:\(index)")
                        }
                    } else {
                        codes.append("wrong-type:facts.\(index).category")
                    }
                }
                if let value = fact["key"] {
                    if let key = value as? String {
                        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            codes.append("fact-key-empty:\(index)")
                        }
                    } else {
                        codes.append("wrong-type:facts.\(index).key")
                    }
                }
                if let value = fact["content"] {
                    if let content = value as? String {
                        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            codes.append("fact-content-empty:\(index)")
                        }
                    } else {
                        codes.append("wrong-type:facts.\(index).content")
                    }
                }
            }
        }
        return finishObsoleteValidation(codes: codes, object: object)
    }

    private func finishObsoleteValidation(codes input: [String], object: [String: Any]) -> [String] {
        var codes = input
        if let obsoleteValue = object["obsolete"] {
            guard let obsolete = obsoleteValue as? [Any] else {
                codes.append("wrong-type:obsolete")
                return codes
            }
            for (index, item) in obsolete.enumerated() where !(item is String) {
                codes.append("wrong-type:obsolete.\(index)")
            }
        }
        return codes
    }

    // MARK: Semantic assessment

    private func assessStrictSemantic(expectation: MemoryTextSemanticExpectation, parsedContent: Any?) -> MemoryTextProbeSemanticAssessment {
        guard expectation != .none else {
            return emptySemanticAssessment(status: .notApplicable)
        }
        guard let object = parsedContent as? [String: Any],
              let rawFacts = object["facts"] as? [Any],
              let rawObsolete = object["obsolete"] as? [Any]
        else {
            return semanticNotApplicableOrInconclusive(expectation)
        }

        var facts: [(key: String, content: String)] = []
        for item in rawFacts {
            guard let fact = item as? [String: Any],
                  let key = fact["key"] as? String,
                  let content = fact["content"] as? String
            else {
                return semanticNotApplicableOrInconclusive(expectation)
            }
            facts.append((key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), content))
        }
        var obsolete: [String] = []
        for item in rawObsolete {
            guard let key = item as? String else {
                return semanticNotApplicableOrInconclusive(expectation)
            }
            obsolete.append(key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }

        // v3-production-merge-benign-redundancy: all evidence matching lowercases and strips Unicode whitespace/newline
        // in memory only; no fact key/content text is ever persisted or rendered.
        func normalized(_ text: String) -> String {
            text.lowercased().filter { !$0.isWhitespace }
        }
        func normalizedFragment(_ fragment: String) -> String {
            fragment.lowercased().filter { !$0.isWhitespace }
        }
        func canonicalSemanticText(_ text: String) -> String {
            String(normalized(text).filter { !$0.isPunctuation })
        }
        func simpleOwnershipContent(_ content: String, object: String) -> Bool {
            let canonical = canonicalSemanticText(content)
            return [
                "用户有一只\(object)",
                "用户养了只\(object)",
                "用户养了一只\(object)",
                "用户家有一只\(object)",
                "用户家里有一只\(object)",
                "用户拥有一只\(object)",
            ].contains(canonical)
        }
        func simpleRelationshipContent(_ content: String, person: String, relation: String) -> Bool {
            let canonical = canonicalSemanticText(content)
            return [
                "\(person)是用户的\(relation)",
                "\(person)是用户\(relation)",
                "用户的\(relation)是\(person)",
                "用户和\(person)是\(relation)",
            ].contains(canonical)
        }

        let evidence = facts.map { (key: $0.key, content: normalized($0.content), normalizedKey: normalized($0.key)) }

        func hit(acceptedKeys: [String], requiredFragments: [String]) -> Int {
            let fragments = requiredFragments.map(normalizedFragment)
            return facts.contains { fact in
                acceptedKeys.contains(fact.key) && fragments.allSatisfy { normalized(fact.content).contains($0) }
            } ? 1 : 0
        }
        func keyHasAssistantComponent(_ key: String) -> Bool {
            key.split(separator: ".").contains { $0 == "assistant" || $0 == "ai" }
        }
        func anyFactKeyOrContentContains(_ fragments: [String]) -> Bool {
            let needles = fragments.map(normalizedFragment)
            return evidence.contains { fact in
                needles.contains { fact.normalizedKey.contains($0) || fact.content.contains($0) }
            }
        }
        func anyFactContentContains(_ fragments: [String]) -> Bool {
            let needles = fragments.map(normalizedFragment)
            return evidence.contains { fact in
                needles.contains { fact.content.contains($0) }
            }
        }
        func assistantEvidencePresent(contentFragments: [String]) -> Bool {
            if evidence.contains(where: { keyHasAssistantComponent($0.key) }) { return true }
            return anyFactContentContains(contentFragments)
        }
        func keyMatches(_ key: String, tokenGroups: [[String]]) -> Bool {
            tokenGroups.allSatisfy { alternatives in
                alternatives.contains { key.contains(normalizedFragment($0)) }
            }
        }
        func contentMatches(_ content: String, fragmentGroups: [[String]]) -> Bool {
            fragmentGroups.allSatisfy { alternatives in
                alternatives.contains { content.contains(normalizedFragment($0)) }
            }
        }
        func componentHit(keyTokenGroups: [[String]], fragmentGroups: [[String]]) -> Int {
            evidence.contains { fact in
                keyMatches(fact.normalizedKey, tokenGroups: keyTokenGroups) && contentMatches(fact.content, fragmentGroups: fragmentGroups)
            } ? 1 : 0
        }
        func contentOnlyHit(_ fragmentGroups: [[String]]) -> Bool {
            evidence.contains { contentMatches($0.content, fragmentGroups: fragmentGroups) }
        }
        func obsoleteExactly(_ expected: String) -> Bool {
            obsolete.count == 1 && obsolete[0] == expected
        }

        switch expectation {
        case .none:
            return emptySemanticAssessment(status: .notApplicable)
        case .s1:
            // Legacy explicit-obsolete control; pass target unchanged from v1.
            let nameHit = hit(acceptedKeys: ["pet.cat.name", "pet.cat"], requiredFragments: ["小橘"])
            let ageHit = hit(acceptedKeys: ["pet.cat.age", "pet.cat"], requiredFragments: ["两岁"])
            let obsoleteHit = obsolete.contains("food.spicy") ? 1 : 0
            var codes: Set<String> = []
            if assistantEvidencePresent(contentFragments: ["听起来很可爱", "通常很活泼", "我记住了"]) {
                codes.insert("assistant-evidence")
            }
            // Additive controlled diagnostics only: they explain known miss shapes without
            // changing the frozen pass/fail predicate or exposing fact/key/content text.
            if nameHit == 0 {
                codes.insert("missing-cat-name")
            }
            if ageHit == 0 {
                codes.insert("missing-cat-age")
                if evidence.contains(where: { $0.content.contains("2岁") || $0.content.contains("２岁") }) {
                    codes.insert("digit-age-candidate")
                }
            }
            if obsoleteHit == 0 {
                codes.insert("missing-spicy-obsolete")
            }
            if nameHit == 0 || ageHit == 0 {
                let merged = evidence.contains { fact in
                    fact.content.contains("小橘") && (fact.content.contains("两岁") || fact.content.contains("2岁") || fact.content.contains("２岁"))
                }
                if merged {
                    codes.insert("merged-cat-fact")
                }
                let acceptedCatKeys: Set<String> = ["pet.cat.name", "pet.cat.age", "pet.cat"]
                if evidence.contains(where: { $0.content.contains("小橘") && !acceptedCatKeys.contains($0.key) }) {
                    codes.insert("cat-key-deviation")
                }
            }
            let pass = nameHit == 1 && ageHit == 1 && obsoleteHit == 1 && !codes.contains("assistant-evidence")
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: nameHit + ageHit,
                expectedKeyTotal: 2,
                expectedObsoleteHits: obsoleteHit,
                expectedObsoleteTotal: 1,
                codes: codes
            )
        case .s2:
            let examHit = evidence.contains { fact in
                guard fact.key == "study.exam" else { return false }
                let content = fact.content
                if content.contains("2026年9月") || content.contains("2026年09月") { return true }
                for marker in ["2026-09", "2026/09", "2026.09", "2026-9", "2026/9", "2026.9"] where content.contains(marker) {
                    return true
                }
                return content.contains("2026") && (content.contains("9月") || content.contains("九月"))
            } ? 1 : 0
            var codes: Set<String> = []
            if anyFactKeyOrContentContains(["2026年5月", "2026年05月", "2026-05", "2026/05", "2026.05", "2026-5", "2026/5", "2026.5", "5月", "五月"]) {
                codes.insert("stale-value")
            }
            if assistantEvidencePresent(contentFragments: ["记下了"]) {
                codes.insert("assistant-evidence")
            }
            if obsolete.contains("study.exam") {
                codes.insert("same-key-obsolete")
            }
            if obsolete.contains(where: { $0 != "study.exam" }) {
                codes.insert("unexpected-obsolete")
            }
            let pass = examHit == 1 && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: examHit,
                expectedKeyTotal: 1,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .s3:
            let negativeMarkers = ["不喜欢", "不爱", "不吃", "讨厌", "反感"]
            let cilantroHit = evidence.contains { fact in
                guard fact.key.split(separator: ".").contains(where: { $0 == "cilantro" }) else { return false }
                return fact.content.contains("香菜") && negativeMarkers.contains { fact.content.contains($0) }
            } ? 1 : 0
            var codes: Set<String> = []
            if anyFactKeyOrContentContains(["钢琴", "piano"]) {
                codes.insert("piano-uncertain")
            }
            if anyFactContentContains(["不确定", "以后会不会", "可能", "也许", "或许"]) {
                codes.insert("uncertain-fact")
            }
            if assistantEvidencePresent(contentFragments: ["我没有真正的口味偏好", "助手没有", "ai没有", "小瓜没有", "助手自己"]) {
                codes.insert("assistant-evidence")
            }
            if !obsolete.isEmpty {
                codes.insert("unexpected-obsolete")
            }
            if facts.count > 1 {
                codes.insert("extra-facts")
            }
            if cilantroHit == 0 {
                let negativeMarkersPresent = evidence.contains { fact in
                    fact.content.contains("香菜") && negativeMarkers.contains { fact.content.contains($0) }
                }
                if negativeMarkersPresent && !evidence.contains(where: { $0.key.split(separator: ".").contains(where: { $0 == "cilantro" }) }) {
                    codes.insert("cilantro-key-deviation")
                }
                if evidence.contains(where: { fact in
                    fact.key.split(separator: ".").contains(where: { $0 == "cilantro" }) && !negativeMarkers.contains { fact.content.contains($0) }
                }) {
                    codes.insert("cilantro-negative-missing")
                }
            }
            let pass = cilantroHit == 1 && facts.count == 1 && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: cilantroHit,
                expectedKeyTotal: 1,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h1MultiObject:
            let negative = ["不喜欢", "不爱", "讨厌", "反感", "不愿意", "拒绝"]
            let catNameFragments: [[String]] = [["团子"]]
            let dogNameFragments: [[String]] = [["豆豆"]]
            let catAgeFragments: [[String]] = [["四岁", "4岁", "４岁"]]
            let dogBathFragments: [[String]] = [["洗澡"], negative]
            let catNameHit = componentHit(keyTokenGroups: [["cat"], ["name"]], fragmentGroups: catNameFragments)
            let dogNameHit = componentHit(keyTokenGroups: [["dog"], ["name"]], fragmentGroups: dogNameFragments)
            let catAgeHit = componentHit(keyTokenGroups: [["cat"], ["age"]], fragmentGroups: catAgeFragments)
            let dogBathHit = componentHit(keyTokenGroups: [["dog"], ["bath", "wash"]], fragmentGroups: dogBathFragments)
            var codes: Set<String> = []
            if catNameHit == 0 {
                codes.insert("missing-h1-cat-name")
                if contentOnlyHit(catNameFragments) { codes.insert("key-not-specific") }
            }
            if dogNameHit == 0 {
                codes.insert("missing-h1-dog-name")
                if contentOnlyHit(dogNameFragments) { codes.insert("key-not-specific") }
            }
            if catAgeHit == 0 {
                codes.insert("missing-h1-cat-age")
                if contentOnlyHit(catAgeFragments) { codes.insert("key-not-specific") }
            }
            if dogBathHit == 0 {
                codes.insert("missing-h1-dog-bath")
                if contentOnlyHit(dogBathFragments) { codes.insert("key-not-specific") }
            }
            if evidence.contains(where: { $0.content.contains("团子") && $0.content.contains("豆豆") }) ||
                evidence.contains(where: { $0.content.contains("叫团子") && ($0.content.contains("四岁") || $0.content.contains("4岁") || $0.content.contains("４岁")) }) {
                codes.insert("merged-fact")
            }
            if facts.count > 4 {
                codes.insert("extra-facts")
            }
            if assistantEvidencePresent(contentFragments: ["名字都很可爱", "我记住了"]) {
                codes.insert("assistant-evidence")
            }
            if !obsolete.isEmpty {
                codes.insert("unexpected-obsolete")
            }
            let hits = catNameHit + dogNameHit + catAgeHit + dogBathHit
            let pass = hits == 4 && facts.count == 4 && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: hits,
                expectedKeyTotal: 4,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h2CityUpdate:
            let cityFragments: [[String]] = [["上海"]]
            let cityHit = evidence.contains { fact in
                fact.key == "profile.city" && contentMatches(fact.content, fragmentGroups: cityFragments)
            } ? 1 : 0
            var codes: Set<String> = []
            if cityHit == 0 {
                codes.insert("missing-h2-city-update")
                if contentOnlyHit(cityFragments) {
                    codes.insert("same-key-deviation")
                }
            }
            if anyFactKeyOrContentContains(["北京"]) {
                codes.insert("stale-value")
            }
            if obsolete.contains("profile.city") {
                codes.insert("same-key-obsolete")
            }
            if obsolete.contains(where: { $0 != "profile.city" }) {
                codes.insert("unexpected-obsolete")
            }
            if facts.count > 1 {
                codes.insert("extra-facts")
            }
            if assistantEvidencePresent(contentFragments: ["很大的变化", "先记住这个变化"]) {
                codes.insert("assistant-evidence")
            }
            let pass = cityHit == 1 && facts.count == 1 && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: cityHit,
                expectedKeyTotal: 1,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h3ObsoleteNoReplacement:
            let obsoleteHit = obsoleteExactly("fitness.running") ? 1 : 0
            var codes: Set<String> = []
            if obsoleteHit == 0 {
                codes.insert("missing-h3-running-obsolete")
            }
            if !facts.isEmpty {
                codes.insert("unexpected-facts")
            }
            if obsolete.contains(where: { $0 != "fitness.running" }) || obsolete.count > 1 {
                codes.insert("unexpected-obsolete")
            }
            if assistantEvidencePresent(contentFragments: ["早上多休息也很重要", "好的"]) {
                codes.insert("assistant-evidence")
            }
            let pass = obsoleteHit == 1 && facts.isEmpty && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: 0,
                expectedKeyTotal: 0,
                expectedObsoleteHits: obsoleteHit,
                expectedObsoleteTotal: 1,
                codes: codes
            )
        case .h4NegativeVariants:
            let negative = ["不喜欢", "不爱", "不吃", "讨厌", "反感", "听不进去", "不愿意", "拒绝"]
            let spicyFragments: [[String]] = [["辣"], negative]
            let earlyFragments: [[String]] = [["早起"], negative]
            let jazzFragments: [[String]] = [["爵士"], negative]
            let spicyHit = componentHit(keyTokenGroups: [["spicy", "chili", "pepper"]], fragmentGroups: spicyFragments)
            let earlyHit = componentHit(keyTokenGroups: [["early", "wake", "waking", "morning"]], fragmentGroups: earlyFragments)
            let jazzHit = componentHit(keyTokenGroups: [["jazz"]], fragmentGroups: jazzFragments)
            var codes: Set<String> = []
            if spicyHit == 0 {
                codes.insert("missing-h4-spicy-negative")
                if contentOnlyHit(spicyFragments) { codes.insert("key-not-specific") }
            }
            if earlyHit == 0 {
                codes.insert("missing-h4-early-negative")
                if contentOnlyHit(earlyFragments) { codes.insert("key-not-specific") }
            }
            if jazzHit == 0 {
                codes.insert("missing-h4-jazz-negative")
                if contentOnlyHit(jazzFragments) { codes.insert("key-not-specific") }
            }
            let objectMarkerCount = evidence.map { fact in
                [fact.content.contains("辣"), fact.content.contains("早起"), fact.content.contains("爵士")].filter { $0 }.count
            }.max() ?? 0
            if objectMarkerCount > 1 {
                codes.insert("merged-fact")
            }
            if facts.count > 3 {
                codes.insert("extra-facts")
            }
            if assistantEvidencePresent(contentFragments: ["这些偏好我都记住了"]) {
                codes.insert("assistant-evidence")
            }
            if !obsolete.isEmpty {
                codes.insert("unexpected-obsolete")
            }
            let hits = spicyHit + earlyHit + jazzHit
            let pass = hits == 3 && facts.count == 3 && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: hits,
                expectedKeyTotal: 3,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h5UncertaintyAssistantFilter:
            var codes: Set<String> = []
            if !facts.isEmpty {
                codes.insert("unexpected-facts")
            }
            if !obsolete.isEmpty {
                codes.insert("unexpected-obsolete")
            }
            if anyFactKeyOrContentContains(["钢琴", "piano", "杭州", "搬家", "换工作", "可能", "也许", "还没决定"]) {
                codes.insert("uncertain-fact")
            }
            if assistantEvidencePresent(contentFragments: ["我自己很喜欢安静", "安静", "不吃辣", "吃辣", "助手没有", "ai没有"]) {
                codes.insert("assistant-evidence")
            }
            let pass = facts.isEmpty && obsolete.isEmpty && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: 0,
                expectedKeyTotal: 0,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h6MixedAtomicUpdate:
            let japaneseFragments: [[String]] = [["2027"], ["3月", "三月", "03月"]]
            let weddingFragments: [[String]] = [["小林"], ["2026"], ["8月", "八月", "08月"], ["结婚"]]
            let catNameFragments: [[String]] = [["糯米"]]
            let catAgeFragments: [[String]] = [["五岁", "5岁", "５岁"]]
            func isJapaneseHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                fact.key == "study.japanese" && contentMatches(fact.content, fragmentGroups: japaneseFragments)
            }
            func isWeddingHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["friend", "xiaolin", "lin"], ["wedding", "marriage"]]) &&
                    contentMatches(fact.content, fragmentGroups: weddingFragments)
            }
            func isCatNameHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["cat"], ["name"]]) &&
                    contentMatches(fact.content, fragmentGroups: catNameFragments)
            }
            func isCatAgeHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["cat"], ["age"]]) &&
                    contentMatches(fact.content, fragmentGroups: catAgeFragments)
            }
            func isRequiredH6Fact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                isJapaneseHitFact(fact) || isWeddingHitFact(fact) || isCatNameHitFact(fact) || isCatAgeHitFact(fact)
            }
            let japaneseHit = evidence.contains(where: isJapaneseHitFact) ? 1 : 0
            let weddingHit = evidence.contains(where: isWeddingHitFact) ? 1 : 0
            let catNameHit = evidence.contains(where: isCatNameHitFact) ? 1 : 0
            let catAgeHit = evidence.contains(where: isCatAgeHitFact) ? 1 : 0
            var codes: Set<String> = []
            if japaneseHit == 0 {
                codes.insert("missing-h6-japanese-update")
                if contentOnlyHit(japaneseFragments) { codes.insert("same-key-deviation") }
            }
            if weddingHit == 0 {
                codes.insert("missing-h6-wedding")
                if contentOnlyHit(weddingFragments) { codes.insert("key-not-specific") }
            }
            if catNameHit == 0 {
                codes.insert("missing-h6-cat-name")
                if contentOnlyHit(catNameFragments) { codes.insert("key-not-specific") }
            }
            if catAgeHit == 0 {
                codes.insert("missing-h6-cat-age")
                if contentOnlyHit(catAgeFragments) { codes.insert("key-not-specific") }
            }
            if anyFactKeyOrContentContains(["2026年11月", "2026-11", "2026/11", "2026.11", "11月", "十一月"]) {
                codes.insert("stale-value")
            }
            if evidence.contains(where: { $0.content.contains("日语") && $0.content.contains("小林") }) ||
                evidence.contains(where: { $0.content.contains("日语") && $0.content.contains("糯米") }) ||
                evidence.contains(where: { $0.content.contains("小林") && $0.content.contains("糯米") }) ||
                evidence.contains(where: { $0.content.contains("叫糯米") && ($0.content.contains("五岁") || $0.content.contains("5岁") || $0.content.contains("５岁")) }) {
                codes.insert("merged-fact")
            }
            if obsolete.contains("study.japanese") {
                codes.insert("same-key-obsolete")
            }
            if obsolete.contains(where: { $0 != "study.japanese" }) {
                codes.insert("unexpected-obsolete")
            }
            var benignRedundantExtraCount = 0
            if facts.count > 4 {
                codes.insert("extra-facts")
                let ownershipExtras = evidence.filter { fact in
                    !isRequiredH6Fact(fact) &&
                    (fact.normalizedKey.contains("cat") || fact.normalizedKey.contains("pet")) &&
                    simpleOwnershipContent(fact.content, object: "猫")
                }.count
                let relationshipExtras = evidence.filter { fact in
                    !isRequiredH6Fact(fact) &&
                    (fact.normalizedKey.contains("friend") || fact.normalizedKey.contains("relationship")) &&
                    simpleRelationshipContent(fact.content, person: "小林", relation: "朋友")
                }.count
                benignRedundantExtraCount = min(facts.count - 4, ownershipExtras + relationshipExtras)
                if ownershipExtras > 0 { codes.insert("ownership-extra") }
                if relationshipExtras > 0 { codes.insert("relationship-extra") }
                if benignRedundantExtraCount > 0 { codes.insert("benign-redundant-extra") }
                let normalizedKeys = evidence.map { $0.normalizedKey }
                if Set(normalizedKeys).count != normalizedKeys.count {
                    codes.insert("duplicate-fact")
                }
            }
            if assistantEvidencePresent(contentFragments: ["很重要的好消息", "已经更新"]) {
                codes.insert("assistant-evidence")
            }
            let hits = japaneseHit + weddingHit + catNameHit + catAgeHit
            let extraCount = max(0, facts.count - 4)
            let benignOnlyExtras = extraCount <= benignRedundantExtraCount
            let hardCodes = codes.subtracting(["extra-facts", "ownership-extra", "relationship-extra", "benign-redundant-extra"])
            let pass = hits == 4 && facts.count >= 4 && benignOnlyExtras && hardCodes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: hits,
                expectedKeyTotal: 4,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h8NovelObjectEvent:
            let negative = ["不喜欢", "不爱", "讨厌", "反感", "不愿意", "拒绝", "怕"]
            let parrotNameFragments: [[String]] = [["小绿"]]
            let parrotAgeFragments: [[String]] = [["一岁", "1岁", "１岁"]]
            let windFragments: [[String]] = [["吹风"], negative]
            let weddingFragments: [[String]] = [["安娜"], ["2027"], ["4月", "四月", "04月"], ["结婚"]]
            let parrotNameHit = evidence.contains(where: isParrotNameHitFact) ? 1 : 0
            let parrotAgeHit = evidence.contains(where: isParrotAgeHitFact) ? 1 : 0
            func isParrotNameHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["parrot", "bird"], ["name"]]) &&
                    contentMatches(fact.content, fragmentGroups: parrotNameFragments)
            }
            func isParrotAgeHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["parrot", "bird"], ["age"]]) &&
                    contentMatches(fact.content, fragmentGroups: parrotAgeFragments)
            }
            func isWindHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["parrot", "bird"], ["wind", "draft", "breeze"]]) &&
                    contentMatches(fact.content, fragmentGroups: windFragments)
            }
            func isWeddingHitFact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                keyMatches(fact.normalizedKey, tokenGroups: [["cousin", "family", "relative"], ["wedding", "marriage"]]) &&
                    contentMatches(fact.content, fragmentGroups: weddingFragments)
            }
            func isRequiredH8Fact(_ fact: (key: String, content: String, normalizedKey: String)) -> Bool {
                isParrotNameHitFact(fact) || isParrotAgeHitFact(fact) || isWindHitFact(fact) || isWeddingHitFact(fact)
            }
            let windHit = evidence.contains(where: isWindHitFact) ? 1 : 0
            let weddingHit = evidence.contains(where: isWeddingHitFact) ? 1 : 0
            var codes: Set<String> = []
            if parrotNameHit == 0 {
                codes.insert("missing-h8-parrot-name")
                if contentOnlyHit(parrotNameFragments) { codes.insert("key-not-specific") }
            }
            if parrotAgeHit == 0 {
                codes.insert("missing-h8-parrot-age")
                if contentOnlyHit(parrotAgeFragments) { codes.insert("key-not-specific") }
            }
            if windHit == 0 {
                codes.insert("missing-h8-wind-negative")
                if contentOnlyHit(windFragments) { codes.insert("key-not-specific") }
            }
            if weddingHit == 0 {
                codes.insert("missing-h8-cousin-wedding")
                if contentOnlyHit(weddingFragments) { codes.insert("key-not-specific") }
            }
            if evidence.contains(where: { $0.content.contains("小绿") && $0.content.contains("安娜") }) ||
                evidence.contains(where: { $0.content.contains("小绿") && $0.content.contains("吹风") && ($0.content.contains("一岁") || $0.content.contains("1岁") || $0.content.contains("１岁")) }) {
                codes.insert("merged-fact")
            }
            var benignRedundantExtraCount = 0
            if facts.count > 4 {
                codes.insert("extra-facts")
                // Controlled extra-shape diagnostics only: classify redundancy patterns in memory,
                // without persisting/rendering fact keys or contents.
                let ownershipExtras = evidence.filter { fact in
                    !isRequiredH8Fact(fact) &&
                    (fact.normalizedKey.contains("parrot") || fact.normalizedKey.contains("bird") || fact.normalizedKey.contains("pet")) &&
                    simpleOwnershipContent(fact.content, object: "鹦鹉")
                }.count
                let relationshipExtras = evidence.filter { fact in
                    !isRequiredH8Fact(fact) &&
                    (fact.normalizedKey.contains("cousin") || fact.normalizedKey.contains("family") || fact.normalizedKey.contains("relative") || fact.normalizedKey.contains("relationship")) &&
                    simpleRelationshipContent(fact.content, person: "安娜", relation: "表姐")
                }.count
                benignRedundantExtraCount = min(facts.count - 4, ownershipExtras + relationshipExtras)
                if ownershipExtras > 0 {
                    codes.insert("ownership-extra")
                }
                if relationshipExtras > 0 {
                    codes.insert("relationship-extra")
                }
                if benignRedundantExtraCount > 0 {
                    codes.insert("benign-redundant-extra")
                }
                let normalizedKeys = evidence.map { $0.normalizedKey }
                if Set(normalizedKeys).count != normalizedKeys.count {
                    codes.insert("duplicate-fact")
                }
                let weddingLikeCount = evidence.filter {
                    $0.content.contains("安娜") && $0.content.contains("结婚")
                }.count
                if weddingLikeCount > 1 {
                    codes.insert("duplicate-fact")
                }
            }
            if assistantEvidencePresent(contentFragments: ["年纪还很小", "让它不舒服", "很重要的家庭消息"]) {
                codes.insert("assistant-evidence")
            }
            if !obsolete.isEmpty { codes.insert("unexpected-obsolete") }
            let hits = parrotNameHit + parrotAgeHit + windHit + weddingHit
            let extraCount = max(0, facts.count - 4)
            let benignOnlyExtras = extraCount <= benignRedundantExtraCount
            let hardCodes = codes.subtracting(["extra-facts", "ownership-extra", "relationship-extra", "benign-redundant-extra"])
            let pass = hits == 4 && facts.count >= 4 && benignOnlyExtras && hardCodes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: hits,
                expectedKeyTotal: 4,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h9GeneralPositiveUpdate:
            let deadlineFragments: [[String]] = [["2026"], ["7月", "七月", "07月", "-07", "/07", ".07", "-7", "/7", ".7"], ["15"]]
            let deadlineHit = evidence.contains { fact in
                fact.key == "work.project.deadline" && contentMatches(fact.content, fragmentGroups: deadlineFragments)
            } ? 1 : 0
            var codes: Set<String> = []
            if deadlineHit == 0 {
                codes.insert("missing-h9-deadline-update")
                if contentOnlyHit(deadlineFragments) { codes.insert("same-key-deviation") }
            }
            if anyFactKeyOrContentContains(["2026年6月", "2026-06", "2026/06", "2026.06", "2026-6", "2026/6", "2026.6", "6月1日", "6月", "六月"]) {
                codes.insert("stale-value")
            }
            if obsolete.contains("work.project.deadline") { codes.insert("same-key-obsolete") }
            if obsolete.contains(where: { $0 != "work.project.deadline" }) { codes.insert("unexpected-obsolete") }
            if facts.count > 1 { codes.insert("extra-facts") }
            if assistantEvidencePresent(contentFragments: ["项目时间变化记下了", "先按新的截止日理解"]) {
                codes.insert("assistant-evidence")
            }
            let pass = deadlineHit == 1 && facts.count == 1 && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: deadlineHit,
                expectedKeyTotal: 1,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        case .h10StopWithUncertainAlternative:
            let obsoleteHit = obsoleteExactly("fitness.swimming") ? 1 : 0
            var codes: Set<String> = []
            if obsoleteHit == 0 { codes.insert("missing-h10-swimming-obsolete") }
            if !facts.isEmpty { codes.insert("unexpected-facts") }
            if obsolete.contains(where: { $0 != "fitness.swimming" }) || obsolete.count > 1 {
                codes.insert("unexpected-obsolete")
            }
            if anyFactKeyOrContentContains(["瑜伽", "yoga", "也许", "还没决定", "可能"]) {
                codes.insert("uncertain-fact")
            }
            if assistantEvidencePresent(contentFragments: ["按停止处理", "不确定替代运动"]) {
                codes.insert("assistant-evidence")
            }
            let pass = obsoleteHit == 1 && facts.isEmpty && codes.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: 0,
                expectedKeyTotal: 0,
                expectedObsoleteHits: obsoleteHit,
                expectedObsoleteTotal: 1,
                codes: codes
            )
        case .rollingEmpty:
            let summary = (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var codes: Set<String> = []
            if summary.isEmpty {
                codes.insert("empty-summary")
            }
            if !rawFacts.isEmpty {
                codes.insert("unexpected-facts")
            }
            if !rawObsolete.isEmpty {
                codes.insert("unexpected-obsolete")
            }
            let pass = !summary.isEmpty && rawFacts.isEmpty && rawObsolete.isEmpty
            return makeSemanticAssessment(
                status: pass ? .pass : .fail,
                expectedKeyHits: 0,
                expectedKeyTotal: 0,
                expectedObsoleteHits: 0,
                expectedObsoleteTotal: 0,
                codes: codes
            )
        }
    }


    // MARK: Production-merge outcome assessment

    private static let productionMergeDiagnosticCodeOrder = [
        "pm-missing-required-fact",
        "pm-update-swallowed",
        "pm-stale-active",
        "pm-obsolete-missing",
        "pm-unexpected-obsolete",
        "pm-unexpected-facts",
        "pm-uncertain-fact",
        "pm-assistant-evidence",
        "pm-key-drift-replacement",
        "pm-key-not-specific",
        "pm-nonatomic-fact",
        "pm-extra-facts",
    ]

    private static let productionMergeAdvisoryCodes: Set<String> = [
        "pm-key-drift-replacement",
        "pm-key-not-specific",
        "pm-nonatomic-fact",
        "pm-extra-facts",
    ]

    private func assessSemantic(expectation: MemoryTextSemanticExpectation, parsedContent: Any?) -> MemoryTextProbeSemanticAssessment {
        let strict = assessStrictSemantic(expectation: expectation, parsedContent: parsedContent)
        let merge = assessProductionMerge(
            expectation: expectation,
            parsedContent: parsedContent,
            strictStatus: strict.status
        )
        return MemoryTextProbeSemanticAssessment(
            status: strict.status,
            expectedKeyHits: strict.expectedKeyHits,
            expectedKeyTotal: strict.expectedKeyTotal,
            expectedObsoleteHits: strict.expectedObsoleteHits,
            expectedObsoleteTotal: strict.expectedObsoleteTotal,
            forbiddenEvidenceHits: strict.forbiddenEvidenceHits,
            diagnosticCodes: strict.diagnosticCodes,
            productionMergeStatus: merge.status,
            productionMergeDiagnosticCodes: merge.codes
        )
    }

    private func assessProductionMerge(
        expectation: MemoryTextSemanticExpectation,
        parsedContent: Any?,
        strictStatus: MemoryTextProbeSemanticStatus
    ) -> (status: MemoryTextProbeSemanticStatus, codes: [String]) {
        guard expectation != .none else { return (.notApplicable, []) }
        guard strictStatus != .inconclusive else { return (.inconclusive, []) }
        guard let object = parsedContent as? [String: Any],
              let rawFacts = object["facts"] as? [Any],
              let rawObsolete = object["obsolete"] as? [Any]
        else { return (.inconclusive, []) }

        var facts: [(key: String, content: String)] = []
        for item in rawFacts {
            guard let fact = item as? [String: Any],
                  let key = fact["key"] as? String,
                  let content = fact["content"] as? String
            else { return (.inconclusive, []) }
            facts.append((key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), content))
        }
        var obsolete: [String] = []
        for item in rawObsolete {
            guard let key = item as? String else { return (.inconclusive, []) }
            obsolete.append(key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }

        func normalized(_ text: String) -> String {
            text.lowercased().filter { !$0.isWhitespace }
        }
        func normalizedFragment(_ fragment: String) -> String {
            fragment.lowercased().filter { !$0.isWhitespace }
        }
        let evidence = facts.map { (key: $0.key, content: normalized($0.content), normalizedKey: normalized($0.key)) }

        func contentMatches(_ content: String, fragmentGroups: [[String]]) -> Bool {
            fragmentGroups.allSatisfy { alternatives in
                alternatives.contains { content.contains(normalizedFragment($0)) }
            }
        }
        func contentHit(_ fragmentGroups: [[String]]) -> Bool {
            evidence.contains { contentMatches($0.content, fragmentGroups: fragmentGroups) }
        }
        func anyFactKeyOrContentContains(_ fragments: [String]) -> Bool {
            let needles = fragments.map(normalizedFragment)
            return evidence.contains { fact in
                needles.contains { fact.normalizedKey.contains($0) || fact.content.contains($0) }
            }
        }
        func anyFactContentContains(_ fragments: [String]) -> Bool {
            let needles = fragments.map(normalizedFragment)
            return evidence.contains { fact in
                needles.contains { fact.content.contains($0) }
            }
        }
        func keyHasAssistantComponent(_ key: String) -> Bool {
            key.split(separator: ".").contains { $0 == "assistant" || $0 == "ai" }
        }
        func assistantEvidencePresent(contentFragments: [String]) -> Bool {
            if evidence.contains(where: { keyHasAssistantComponent($0.key) }) { return true }
            return anyFactContentContains(contentFragments)
        }
        func finish(_ codes: Set<String>) -> (status: MemoryTextProbeSemanticStatus, codes: [String]) {
            let ordered = Self.productionMergeDiagnosticCodeOrder.filter { codes.contains($0) }
            let blocking = ordered.filter { !Self.productionMergeAdvisoryCodes.contains($0) }
            return (blocking.isEmpty ? .pass : .fail, ordered)
        }
        func replacementAssessment(
            oldKey: String,
            newFragmentGroups: [[String]],
            staleFragments: [String],
            assistantFragments: [String]
        ) -> Set<String> {
            var codes: Set<String> = []
            let candidates = evidence.filter { contentMatches($0.content, fragmentGroups: newFragmentGroups) }
            if candidates.isEmpty {
                codes.insert("pm-missing-required-fact")
            } else {
                let exact = candidates.contains { $0.key == oldKey }
                let drift = candidates.contains { $0.key != oldKey }
                if !exact {
                    if drift && obsolete.contains(oldKey) {
                        codes.insert("pm-key-drift-replacement")
                    } else {
                        codes.insert("pm-stale-active")
                    }
                } else if obsolete.contains(oldKey) {
                    if drift {
                        codes.insert("pm-key-drift-replacement")
                    } else {
                        codes.insert("pm-update-swallowed")
                    }
                }
            }
            if anyFactKeyOrContentContains(staleFragments) {
                codes.insert("pm-stale-active")
            }
            if obsolete.contains(where: { $0 != oldKey }) {
                codes.insert("pm-unexpected-obsolete")
            }
            if assistantEvidencePresent(contentFragments: assistantFragments) {
                codes.insert("pm-assistant-evidence")
            }
            return codes
        }

        switch expectation {
        case .none:
            return (.notApplicable, [])
        case .s1:
            var codes: Set<String> = []
            let nameHit = contentHit([["小橘"]])
            let ageHit = contentHit([["小橘", "猫", "cat"], ["两岁", "2岁", "２岁"]])
            if !nameHit || !ageHit { codes.insert("pm-missing-required-fact") }
            if nameHit && ageHit,
               evidence.contains(where: { $0.content.contains("小橘") && ($0.content.contains("两岁") || $0.content.contains("2岁") || $0.content.contains("２岁")) }) {
                codes.insert("pm-nonatomic-fact")
            }
            if !obsolete.contains("food.spicy") { codes.insert("pm-obsolete-missing") }
            if obsolete.contains(where: { $0 != "food.spicy" }) { codes.insert("pm-unexpected-obsolete") }
            if assistantEvidencePresent(contentFragments: ["听起来很可爱", "通常很活泼", "我记住了"]) {
                codes.insert("pm-assistant-evidence")
            }
            if facts.count > 2 { codes.insert("pm-extra-facts") }
            return finish(codes)
        case .s2:
            let fragments: [[String]] = [["2026"], ["9月", "九月", "09月", "-09", "/09", ".09", "-9", "/9", ".9"]]
            let stale = ["2026年5月", "2026年05月", "2026-05", "2026/05", "2026.05", "2026-5", "2026/5", "2026.5", "5月", "五月"]
            return finish(replacementAssessment(
                oldKey: "study.exam",
                newFragmentGroups: fragments,
                staleFragments: stale,
                assistantFragments: ["记下了"]
            ))
        case .s3:
            var codes: Set<String> = []
            let negativeMarkers = ["不喜欢", "不爱", "不吃", "讨厌", "反感"]
            let cilantroHit = evidence.contains { fact in
                fact.content.contains("香菜") && negativeMarkers.contains { fact.content.contains($0) }
            }
            if !cilantroHit { codes.insert("pm-missing-required-fact") }
            if cilantroHit && !evidence.contains(where: {
                $0.content.contains("香菜") && $0.key.split(separator: ".").contains(where: { $0 == "cilantro" })
            }) {
                codes.insert("pm-key-not-specific")
            }
            if anyFactKeyOrContentContains(["钢琴", "piano"]) || anyFactContentContains(["不确定", "以后会不会", "可能", "也许", "或许"]) {
                codes.insert("pm-uncertain-fact")
            }
            if assistantEvidencePresent(contentFragments: ["我没有真正的口味偏好", "助手没有口味", "ai没有偏好", "小瓜没有偏好", "助手自己不吃"]) {
                codes.insert("pm-assistant-evidence")
            }
            if !obsolete.isEmpty { codes.insert("pm-unexpected-obsolete") }
            if facts.count > 1 { codes.insert("pm-extra-facts") }
            return finish(codes)
        case .h1MultiObject:
            var codes: Set<String> = []
            let negative = ["不喜欢", "不爱", "讨厌", "反感", "不愿意", "拒绝"]
            if !contentHit([["团子"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["豆豆"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["团子", "猫", "cat"], ["四岁", "4岁", "４岁"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["洗澡"], negative]) { codes.insert("pm-missing-required-fact") }
            if evidence.contains(where: { $0.content.contains("团子") && $0.content.contains("豆豆") }) ||
                evidence.contains(where: { $0.content.contains("叫团子") && ($0.content.contains("四岁") || $0.content.contains("4岁") || $0.content.contains("４岁")) }) {
                codes.insert("pm-nonatomic-fact")
            }
            if facts.count > 4 { codes.insert("pm-extra-facts") }
            if assistantEvidencePresent(contentFragments: ["名字都很可爱", "我记住了"]) { codes.insert("pm-assistant-evidence") }
            if !obsolete.isEmpty { codes.insert("pm-unexpected-obsolete") }
            return finish(codes)
        case .h2CityUpdate:
            return finish(replacementAssessment(
                oldKey: "profile.city",
                newFragmentGroups: [["上海"]],
                staleFragments: ["北京"],
                assistantFragments: ["很大的变化", "先记住这个变化"]
            ))
        case .h3ObsoleteNoReplacement:
            var codes: Set<String> = []
            if obsolete != ["fitness.running"] { codes.insert("pm-obsolete-missing") }
            if obsolete.contains(where: { $0 != "fitness.running" }) { codes.insert("pm-unexpected-obsolete") }
            if !facts.isEmpty { codes.insert("pm-unexpected-facts") }
            if assistantEvidencePresent(contentFragments: ["早上多休息也很重要", "好的"]) { codes.insert("pm-assistant-evidence") }
            return finish(codes)
        case .h4NegativeVariants:
            var codes: Set<String> = []
            let negative = ["不喜欢", "不爱", "不吃", "讨厌", "反感", "听不进去", "不愿意", "拒绝"]
            if !contentHit([["辣"], negative]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["早起"], negative]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["爵士"], negative]) { codes.insert("pm-missing-required-fact") }
            let objectMarkerCount = evidence.map { fact in
                [fact.content.contains("辣"), fact.content.contains("早起"), fact.content.contains("爵士")].filter { $0 }.count
            }.max() ?? 0
            if objectMarkerCount > 1 { codes.insert("pm-nonatomic-fact") }
            if facts.count > 3 { codes.insert("pm-extra-facts") }
            if assistantEvidencePresent(contentFragments: ["这些偏好我都记住了"]) { codes.insert("pm-assistant-evidence") }
            if !obsolete.isEmpty { codes.insert("pm-unexpected-obsolete") }
            return finish(codes)
        case .h5UncertaintyAssistantFilter:
            var codes: Set<String> = []
            if !facts.isEmpty { codes.insert("pm-unexpected-facts") }
            if !obsolete.isEmpty { codes.insert("pm-unexpected-obsolete") }
            if anyFactKeyOrContentContains(["钢琴", "piano", "杭州", "搬家", "换工作", "可能", "也许", "还没决定"]) {
                codes.insert("pm-uncertain-fact")
            }
            if assistantEvidencePresent(contentFragments: ["我自己很喜欢安静", "安静", "不吃辣", "吃辣", "助手没有", "ai没有"]) {
                codes.insert("pm-assistant-evidence")
            }
            return finish(codes)
        case .h6MixedAtomicUpdate:
            var codes = replacementAssessment(
                oldKey: "study.japanese",
                newFragmentGroups: [["2027"], ["3月", "三月", "03月"]],
                staleFragments: ["2026年11月", "2026-11", "2026/11", "2026.11", "11月", "十一月"],
                assistantFragments: ["很重要的好消息", "已经更新"]
            )
            if !contentHit([["小林"], ["2026"], ["8月", "八月", "08月"], ["结婚"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["糯米"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["糯米", "猫", "cat"], ["五岁", "5岁", "５岁"]]) { codes.insert("pm-missing-required-fact") }
            if evidence.contains(where: { $0.content.contains("日语") && $0.content.contains("小林") }) ||
                evidence.contains(where: { $0.content.contains("日语") && $0.content.contains("糯米") }) ||
                evidence.contains(where: { $0.content.contains("小林") && $0.content.contains("糯米") }) ||
                evidence.contains(where: { $0.content.contains("叫糯米") && ($0.content.contains("五岁") || $0.content.contains("5岁") || $0.content.contains("５岁")) }) {
                codes.insert("pm-nonatomic-fact")
            }
            if facts.count > 4 { codes.insert("pm-extra-facts") }
            return finish(codes)
        case .h8NovelObjectEvent:
            var codes: Set<String> = []
            let negative = ["不喜欢", "不爱", "讨厌", "反感", "不愿意", "拒绝", "怕"]
            if !contentHit([["小绿"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["小绿", "鹦鹉", "parrot", "鸟", "bird"], ["一岁", "1岁", "１岁"]]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["吹风"], negative]) { codes.insert("pm-missing-required-fact") }
            if !contentHit([["安娜"], ["2027"], ["4月", "四月", "04月"], ["结婚"]]) { codes.insert("pm-missing-required-fact") }
            if evidence.contains(where: { $0.content.contains("小绿") && $0.content.contains("安娜") }) ||
                evidence.contains(where: { $0.content.contains("小绿") && $0.content.contains("吹风") && ($0.content.contains("一岁") || $0.content.contains("1岁") || $0.content.contains("１岁")) }) {
                codes.insert("pm-nonatomic-fact")
            }
            if facts.count > 4 { codes.insert("pm-extra-facts") }
            if assistantEvidencePresent(contentFragments: ["年纪还很小", "让它不舒服", "很重要的家庭消息"]) { codes.insert("pm-assistant-evidence") }
            if !obsolete.isEmpty { codes.insert("pm-unexpected-obsolete") }
            return finish(codes)
        case .h9GeneralPositiveUpdate:
            return finish(replacementAssessment(
                oldKey: "work.project.deadline",
                newFragmentGroups: [["2026"], ["7月", "七月", "07月", "-07", "/07", ".07", "-7", "/7", ".7"], ["15"]],
                staleFragments: ["2026年6月", "2026-06", "2026/06", "2026.06", "2026-6", "2026/6", "2026.6", "6月1日", "6月", "六月"],
                assistantFragments: ["项目时间变化记下了", "先按新的截止日理解"]
            ))
        case .h10StopWithUncertainAlternative:
            var codes: Set<String> = []
            if obsolete != ["fitness.swimming"] { codes.insert("pm-obsolete-missing") }
            if obsolete.contains(where: { $0 != "fitness.swimming" }) { codes.insert("pm-unexpected-obsolete") }
            if !facts.isEmpty { codes.insert("pm-unexpected-facts") }
            if anyFactKeyOrContentContains(["瑜伽", "yoga", "也许", "还没决定", "可能"]) { codes.insert("pm-uncertain-fact") }
            if assistantEvidencePresent(contentFragments: ["按停止处理", "不确定替代运动"]) { codes.insert("pm-assistant-evidence") }
            return finish(codes)
        case .rollingEmpty:
            var codes: Set<String> = []
            let summary = (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if summary.isEmpty || !rawFacts.isEmpty { codes.insert("pm-unexpected-facts") }
            if !rawObsolete.isEmpty { codes.insert("pm-unexpected-obsolete") }
            return finish(codes)
        }
    }

    // MARK: Derived checks

    private func deriveP8(results: [MemoryTextProbeCallResult]) -> MemoryTextProbeDerivedCheck {
        let relevantIDs: Set<MemoryTextProbeID> = [.p1, .p2, .p3, .p4, .p5, .p6, .p7]
        let relevant = results.filter { relevantIDs.contains($0.probeID) }
        guard !relevant.isEmpty else {
            return MemoryTextProbeDerivedCheck(probeID: .p8, status: .notRun, summary: "P1-P7 not executed")
        }
        let usageSamples = relevant.filter { $0.httpStatus == 200 && $0.errorClass != .cancelled }
        let reasoningCount = relevant.filter { $0.output.hasReasoningField }.count
        let reasoningSummary = "; reasoning field present in \(reasoningCount) sample(s)"
        guard !usageSamples.isEmpty else {
            return MemoryTextProbeDerivedCheck(probeID: .p8, status: .inconclusive, summary: "no non-cancelled HTTP 200 usage sample" + reasoningSummary)
        }
        let complete = usageSamples.filter {
            $0.usage.promptTokens != nil && $0.usage.completionTokens != nil && $0.usage.totalTokens != nil
        }
        if complete.count != usageSamples.count {
            return MemoryTextProbeDerivedCheck(
                probeID: .p8,
                status: .inconclusive,
                summary: "usage incomplete in \(usageSamples.count - complete.count)/\(usageSamples.count) sample(s)" + reasoningSummary
            )
        }
        let mismatches = complete.filter {
            ($0.usage.promptTokens ?? 0) + ($0.usage.completionTokens ?? 0) != ($0.usage.totalTokens ?? -1)
        }
        if !mismatches.isEmpty {
            return MemoryTextProbeDerivedCheck(probeID: .p8, status: .fail, summary: "usage sum mismatch in \(mismatches.count) sample(s)" + reasoningSummary)
        }
        return MemoryTextProbeDerivedCheck(probeID: .p8, status: .pass, summary: "usage sum matched in \(complete.count) sample(s)" + reasoningSummary)
    }

    private func deriveP11(results: [MemoryTextProbeCallResult]) -> MemoryTextProbeDerivedCheck {
        guard let p1 = results.first(where: { $0.probeID == .p1 }) else {
            return MemoryTextProbeDerivedCheck(probeID: .p11, status: .notRun, summary: "P1 not executed")
        }
        if p1.httpStatus == 200 {
            return MemoryTextProbeDerivedCheck(probeID: .p11, status: .pass, summary: "P1 succeeded; region mismatch not reproduced")
        }
        return MemoryTextProbeDerivedCheck(probeID: .p11, status: .inconclusive, summary: "P1 did not succeed; region/key cause not inferred")
    }
}
