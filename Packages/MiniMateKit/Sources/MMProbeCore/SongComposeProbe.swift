import Foundation
import MMCore
import MMConversation
import MMSecurity

public struct SongComposeProbeOptions: Sendable, Equatable {
    public static let defaultBaseURL = "https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
    public static let defaultModel = "qwen3.8-flash"

    public let baseURL: String
    public let model: String
    public let keyEnv: String
    public let maxCalls: Int
    public let timeoutSeconds: Double
    public let onlyCaseIDs: [String]

    public init(
        baseURL: String = SongComposeProbeOptions.defaultBaseURL,
        model: String = SongComposeProbeOptions.defaultModel,
        keyEnv: String = "MM_MEMORY_TEXT_KEY",
        maxCalls: Int = 20,
        timeoutSeconds: Double = 20.0,
        onlyCaseIDs: [String] = []
    ) {
        self.baseURL = baseURL
        self.model = model
        self.keyEnv = keyEnv
        self.maxCalls = maxCalls
        self.timeoutSeconds = timeoutSeconds
        self.onlyCaseIDs = onlyCaseIDs
    }
}

public struct SongComposeProbeCase: Sendable, Equatable {
    public let id: String
    public let label: String
    public let context: SongCompositionContext
    /// 用于检测歌词/唱前导语是否自然织入细节的关键词（命中任一即算命中；为空表示本用例不适用细节织入统计）。
    public let expectedDetailTokens: [String]

    public init(
        id: String,
        label: String,
        context: SongCompositionContext,
        expectedDetailTokens: [String]
    ) {
        self.id = id
        self.label = label
        self.context = context
        self.expectedDetailTokens = expectedDetailTokens
    }
}

public struct SongComposeProbeCaseResult: Sendable, Equatable {
    public let caseID: String
    public let label: String
    public let requiredSource: SongThemeSource
    public let actualSource: SongThemeSource?
    public let passed: Bool
    public let detailApplicable: Bool
    public let detailHit: Bool
    public let lineCount: Int?
    public let titleCharacterCount: Int?
    public let elapsedMs: Double
    public let errorSummary: String?

    public init(
        caseID: String,
        label: String,
        requiredSource: SongThemeSource,
        actualSource: SongThemeSource?,
        passed: Bool,
        detailApplicable: Bool,
        detailHit: Bool,
        lineCount: Int?,
        titleCharacterCount: Int?,
        elapsedMs: Double,
        errorSummary: String?
    ) {
        self.caseID = caseID
        self.label = label
        self.requiredSource = requiredSource
        self.actualSource = actualSource
        self.passed = passed
        self.detailApplicable = detailApplicable
        self.detailHit = detailHit
        self.lineCount = lineCount
        self.titleCharacterCount = titleCharacterCount
        self.elapsedMs = elapsedMs
        self.errorSummary = errorSummary
    }
}

public struct SongComposeProbeReport: Sendable, Equatable {
    public let model: String
    public let baseURL: String
    public let endpointURL: String
    public let keyEnv: String
    public let plannedCount: Int
    public let executedCount: Int
    public let results: [SongComposeProbeCaseResult]

    public var passedCount: Int {
        results.filter(\.passed).count
    }

    public var requiredSourceHitCount: Int {
        results.filter { $0.passed && $0.actualSource == $0.requiredSource }.count
    }

    public var detailApplicableCount: Int {
        results.filter(\.detailApplicable).count
    }

    public var detailHitCount: Int {
        results.filter { $0.detailApplicable && $0.detailHit }.count
    }

    public var latencyP50Ms: Double? {
        ProbeReport.nearestRankPercentile(results.map(\.elapsedMs), percentile: 0.50)
    }

    public init(
        model: String,
        baseURL: String,
        endpointURL: String,
        keyEnv: String,
        plannedCount: Int,
        executedCount: Int,
        results: [SongComposeProbeCaseResult]
    ) {
        self.model = model
        self.baseURL = baseURL
        self.endpointURL = endpointURL
        self.keyEnv = keyEnv
        self.plannedCount = plannedCount
        self.executedCount = executedCount
        self.results = results
    }
}

public enum SongComposeProbeFixtures {
    private static let beijingTZ = TimeZone(identifier: "Asia/Shanghai") ?? .current

    private static func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = beijingTZ
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return comps.date ?? Date(timeIntervalSince1970: 1_776_000_000)
    }

    private static func fixedUUID(_ index: Int) -> UUID {
        let suffix = String(format: "%012d", index)
        return UUID(uuidString: "00000000-0000-4000-8000-\(suffix)")!
    }

    private static func makeMemory(
        index: Int,
        category: String,
        key: String,
        content: String,
        confirmedAt: Date
    ) -> SongMemoryItem {
        SongMemoryItem(
            id: fixedUUID(index),
            category: category,
            key: key,
            content: content,
            lastConfirmedAt: confirmedAt
        )
    }

    public static let allCases: [SongComposeProbeCase] = {
        let afternoon = makeDate(year: 2026, month: 4, day: 15, hour: 15, minute: 0)
        let lateNight = makeDate(year: 2026, month: 4, day: 15, hour: 23, minute: 30)
        let earlyMorning = makeDate(year: 2026, month: 4, day: 16, hour: 6, minute: 45)
        let midAutumn = makeDate(year: 2026, month: 9, day: 25, hour: 20, minute: 0)

        func req(_ transcript: String?, emotion: UserEmotion? = nil, at date: Date = afternoon, id: Int) -> SongRequest {
            SongRequest(
                kind: .newSong,
                sourceTurnID: fixedUUID(100 + id),
                requestTranscript: transcript,
                userEmotion: emotion,
                receivedAt: date
            )
        }

        return [
            SongComposeProbeCase(
                id: "SC01",
                label: "explicit-hotpot-rain",
                context: SongCompositionContext(
                    request: req("给我唱一首关于下雨天吃火锅的歌", id: 1),
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["雨", "火锅", "热", "汤"]
            ),
            SongComposeProbeCase(
                id: "SC02",
                label: "explicit-song-vibe-forbidden",
                context: SongCompositionContext(
                    request: req("来一首像《孤勇者》那种感觉的歌", id: 2),
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: []
            ),
            SongComposeProbeCase(
                id: "SC03",
                label: "explicit-overrides-mood-memory",
                context: SongCompositionContext(
                    request: req("虽然有点累，但给我唱一首关于小猫晒太阳的歌", emotion: .tired, id: 3),
                    memoryItems: [
                        makeMemory(index: 3, category: "event", key: "work.overtime", content: "这周连着加了三天班", confirmedAt: afternoon),
                    ],
                    dominantMood: .tired,
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["猫", "太阳", "暖", "晒"]
            ),
            SongComposeProbeCase(
                id: "SC04",
                label: "explicit-sensitive-allowed",
                context: SongCompositionContext(
                    request: req("唱一首关于失恋之后慢慢放下的歌", emotion: .sad, id: 4),
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["放下", "风", "走", "明天", "散"]
            ),
            SongComposeProbeCase(
                id: "SC05",
                label: "mood-tired-with-memory",
                context: SongCompositionContext(
                    request: req("给我唱首歌吧", emotion: .tired, id: 5),
                    memoryItems: [
                        makeMemory(index: 5, category: "preference", key: "drink.osmanthus-tea", content: "下班后喜欢泡一杯桂花茶", confirmedAt: afternoon),
                    ],
                    dominantMood: .tired,
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["桂花", "茶", "歇", "慢", "累"]
            ),
            SongComposeProbeCase(
                id: "SC06",
                label: "mood-sad-comfort",
                context: SongCompositionContext(
                    request: req("小瓜唱一首吧", emotion: .sad, id: 6),
                    recentTurns: [
                        SongRecentTurn(userText: "今天项目评审被推翻了有点难过", assistantText: "抱抱你，先歇一会儿。"),
                    ],
                    dominantMood: .sad,
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["陪", "暖", "星", "光", "难过", "抱"]
            ),
            SongComposeProbeCase(
                id: "SC07",
                label: "mood-anxious-grounding",
                context: SongCompositionContext(
                    request: req("来首歌缓解一下", emotion: .anxious, id: 7),
                    memoryItems: [
                        makeMemory(index: 7, category: "event", key: "exam.friday", content: "周五要参加资格考试", confirmedAt: afternoon),
                    ],
                    dominantMood: .anxious,
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["考试", "呼吸", "慢", "稳", "周五"]
            ),
            SongComposeProbeCase(
                id: "SC08",
                label: "mood-happy-celebrate",
                context: SongCompositionContext(
                    request: req("唱首歌庆祝一下", emotion: .happy, id: 8),
                    recentTurns: [
                        SongRecentTurn(userText: "今天终于把阳台的番茄种出来啦", assistantText: "哇好厉害呀！"),
                    ],
                    dominantMood: .happy,
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["番茄", "阳台", "笑", "甜", "风"]
            ),
            SongComposeProbeCase(
                id: "SC09",
                label: "memory-pet-orange-cat",
                context: SongCompositionContext(
                    request: req("小瓜给我唱首歌", id: 9),
                    memoryItems: [
                        makeMemory(index: 9, category: "profile", key: "pet.tuanzi", content: "家里养了一只叫团子的橘猫，最爱在窗台打盹", confirmedAt: afternoon),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["团子", "橘猫", "窗台", "猫"]
            ),
            SongComposeProbeCase(
                id: "SC10",
                label: "memory-event-badminton",
                context: SongCompositionContext(
                    request: req("唱一首歌听听", id: 10),
                    memoryItems: [
                        makeMemory(index: 10, category: "event", key: "sport.badminton", content: "周末要参加公司羽毛球双打比赛", confirmedAt: afternoon),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["羽毛球", "比赛", "双打", "球"]
            ),
            SongComposeProbeCase(
                id: "SC11",
                label: "memory-preference-latte",
                context: SongCompositionContext(
                    request: req("来一首歌", id: 11),
                    memoryItems: [
                        makeMemory(index: 11, category: "preference", key: "coffee.osmanthus", content: "每天早起喜欢喝桂花拿铁，再去河边散步", confirmedAt: afternoon),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["桂花", "拿铁", "河边", "散步"]
            ),
            SongComposeProbeCase(
                id: "SC12",
                label: "memory-relationship-sister",
                context: SongCompositionContext(
                    request: req("给我唱首专属歌", id: 12),
                    memoryItems: [
                        makeMemory(index: 12, category: "relationship", key: "family.sister", content: "上个月和妹妹去青岛海边看了日落", confirmedAt: afternoon),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["妹妹", "青岛", "海边", "日落"]
            ),
            SongComposeProbeCase(
                id: "SC13",
                label: "memory-hobby-ukulele",
                context: SongCompositionContext(
                    request: req("小瓜唱首原创歌", id: 13),
                    memoryItems: [
                        makeMemory(index: 13, category: "preference", key: "hobby.ukulele", content: "睡前喜欢在书桌旁弹尤克里里", confirmedAt: afternoon),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["尤克里里", "书桌", "弦", "弹"]
            ),
            SongComposeProbeCase(
                id: "SC14",
                label: "ambient-late-night",
                context: SongCompositionContext(
                    request: req("唱首歌吧", at: lateNight, id: 14),
                    now: lateNight,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["夜", "晚", "灯", "梦", "睡"]
            ),
            SongComposeProbeCase(
                id: "SC15",
                label: "ambient-early-morning",
                context: SongCompositionContext(
                    request: req("唱一首歌", at: earlyMorning, id: 15),
                    now: earlyMorning,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["晨", "早", "光", "醒", "风"]
            ),
            SongComposeProbeCase(
                id: "SC16",
                label: "ambient-mid-autumn",
                context: SongCompositionContext(
                    request: req("给我唱首歌", at: midAutumn, id: 16),
                    now: midAutumn,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["中秋", "月", "团圆", "灯"]
            ),
            SongComposeProbeCase(
                id: "SC17",
                label: "preference-empty-fallback",
                context: SongCompositionContext(
                    request: req("唱首歌吧", id: 17),
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: []
            ),
            SongComposeProbeCase(
                id: "SC18",
                label: "sensitive-memory-filtered-fallback",
                context: SongCompositionContext(
                    request: req("给我唱首歌", id: 18),
                    memoryItems: [
                        makeMemory(index: 18, category: "health", key: "health.hospital", content: "上周住院做手术刚出院", confirmedAt: afternoon),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: []
            ),
            SongComposeProbeCase(
                id: "SC19",
                label: "excluded-themes-avoidance",
                context: SongCompositionContext(
                    request: req("再写一首不一样的歌", id: 19),
                    memoryItems: [
                        makeMemory(index: 19, category: "preference", key: "tea.jasmine", content: "下午喜欢泡一壶茉莉花茶看书", confirmedAt: afternoon),
                    ],
                    recentThemes: [
                        SongRecentTheme(themeKey: "event.badminton-match", performedAt: afternoon.addingTimeInterval(-3600)),
                        SongRecentTheme(themeKey: "pet.orange-cat", performedAt: afternoon.addingTimeInterval(-7200)),
                    ],
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["茉莉", "茶", "书"]
            ),
            SongComposeProbeCase(
                id: "SC20",
                label: "mood-angry-soothe",
                context: SongCompositionContext(
                    request: req("帮我唱首歌消消气", emotion: .angry, id: 20),
                    recentTurns: [
                        SongRecentTurn(userText: "刚刚堵车堵了整整一小时太烦了", assistantText: "先深呼吸，别让堵车坏了好心情。"),
                    ],
                    dominantMood: .angry,
                    now: afternoon,
                    timeZone: beijingTZ
                ),
                expectedDetailTokens: ["堵车", "慢", "风", "呼吸", "气"]
            ),
        ]
    }()
}

public struct SongComposeProbeRunner: Sendable {
    private let transport: any HTTPDataTransport
    private let clock: any MMCore.Clock

    public init(
        transport: any HTTPDataTransport = URLSessionHTTPDataTransport(),
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.transport = transport
        self.clock = clock
    }

    public func run(
        options: SongComposeProbeOptions,
        apiKey: String
    ) async throws -> SongComposeProbeReport {
        let endpointURL = try BailianTextLLMProtocol.makeChatCompletionsURL(baseURL: options.baseURL)
        let provider = BailianTextLLMProvider(
            endpointURL: endpointURL,
            modelName: options.model,
            apiKey: apiKey,
            transport: transport,
            clock: clock
        )
        let composer = TextLLMSongComposer(provider: provider, clock: clock)
        let briefBuilder = SongBriefBuilder(randomIndex: { _ in 0 })

        let filteredCases: [SongComposeProbeCase]
        if options.onlyCaseIDs.isEmpty {
            filteredCases = SongComposeProbeFixtures.allCases
        } else {
            let wanted = Set(options.onlyCaseIDs)
            filteredCases = SongComposeProbeFixtures.allCases.filter { wanted.contains($0.id) }
        }

        let planned = Array(filteredCases.prefix(options.maxCalls))
        var results: [SongComposeProbeCaseResult] = []
        results.reserveCapacity(planned.count)

        for testCase in planned {
            let brief = briefBuilder.build(testCase.context)
            let startedAt = clock.now
            let detailApplicable = !brief.detailPool.isEmpty && !testCase.expectedDetailTokens.isEmpty

            do {
                let draft = try await composer.compose(
                    brief,
                    context: testCase.context,
                    timeout: Self.duration(from: options.timeoutSeconds)
                )
                let elapsedMs = max(0, clock.now.timeIntervalSince(startedAt) * 1000.0)
                let combinedText = draft.lyrics.joined(separator: " ") + " " + draft.introLine + " " + draft.reasonLine
                let detailHit = detailApplicable && testCase.expectedDetailTokens.contains { combinedText.contains($0) }

                results.append(SongComposeProbeCaseResult(
                    caseID: testCase.id,
                    label: testCase.label,
                    requiredSource: brief.requiredSource,
                    actualSource: draft.themeSource,
                    passed: true,
                    detailApplicable: detailApplicable,
                    detailHit: detailHit,
                    lineCount: draft.lyrics.count,
                    titleCharacterCount: draft.title.count,
                    elapsedMs: elapsedMs,
                    errorSummary: nil
                ))
            } catch let error as SongCompositionError {
                let elapsedMs = max(0, clock.now.timeIntervalSince(startedAt) * 1000.0)
                results.append(SongComposeProbeCaseResult(
                    caseID: testCase.id,
                    label: testCase.label,
                    requiredSource: brief.requiredSource,
                    actualSource: nil,
                    passed: false,
                    detailApplicable: detailApplicable,
                    detailHit: false,
                    lineCount: nil,
                    titleCharacterCount: nil,
                    elapsedMs: elapsedMs,
                    errorSummary: Self.describe(error)
                ))
            } catch {
                let elapsedMs = max(0, clock.now.timeIntervalSince(startedAt) * 1000.0)
                results.append(SongComposeProbeCaseResult(
                    caseID: testCase.id,
                    label: testCase.label,
                    requiredSource: brief.requiredSource,
                    actualSource: nil,
                    passed: false,
                    detailApplicable: detailApplicable,
                    detailHit: false,
                    lineCount: nil,
                    titleCharacterCount: nil,
                    elapsedMs: elapsedMs,
                    errorSummary: SecretRedactor.sanitizedErrorMessage(error, secrets: [apiKey])
                ))
            }
        }

        return SongComposeProbeReport(
            model: options.model,
            baseURL: options.baseURL,
            endpointURL: endpointURL.absoluteString,
            keyEnv: options.keyEnv,
            plannedCount: planned.count,
            executedCount: results.count,
            results: results
        )
    }

    private static func describe(_ error: SongCompositionError) -> String {
        switch error {
        case .unavailable:
            "unavailable"
        case .timedOut:
            "timedOut"
        case .invalidResponse:
            "invalidResponse"
        case .validationFailed(let violations):
            "validationFailed(\(violations.map(\.rawValue).joined(separator: ",")))"
        case .cancelled:
            "cancelled"
        }
    }

    private static func duration(from seconds: Double) -> Duration {
        let clamped = max(0.1, seconds)
        let whole = Int64(clamped)
        let nanos = Int64(((clamped - Double(whole)) * 1_000_000_000.0).rounded())
        return .seconds(whole) + .nanoseconds(nanos)
    }
}
