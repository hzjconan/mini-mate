import Foundation
import Testing
@testable import MMCore
@testable import MMConversation

@Suite("011 作曲简报生成器（SongBriefBuilder）")
struct SongBriefBuilderTests {
    private let beijingTZ = TimeZone(identifier: "Asia/Shanghai")!

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = beijingTZ
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return comps.date!
    }

    private func makeRequest(
        transcript: String? = "小瓜给我唱首歌",
        emotion: UserEmotion? = nil,
        at date: Date
    ) -> SongRequest {
        SongRequest(
            kind: .newSong,
            sourceTurnID: UUID(),
            requestTranscript: transcript,
            userEmotion: emotion,
            receivedAt: date
        )
    }

    // MARK: - ExplicitThemeDetector (BR-6)

    @Test("BR-6 ExplicitThemeDetector 正例（>= 8 条）")
    func explicitThemePositives() {
        let positives = [
            "给我唱一首关于下雨天吃火锅的歌",
            "唱首哄我睡觉的歌",
            "来一首给羽毛球比赛加油的歌",
            "帮我写一首关于我家橘猫团子的歌",
            "唱一首毕业快乐的歌吧",
            "能不能唱首周末去海边散步的歌",
            "小瓜，写首关于桂花拿铁的歌",
            "来一首像《孤勇者》那种感觉的歌",
            "帮我唱一首庆祝升职的歌",
        ]
        for sentence in positives {
            let extracted = ExplicitThemeDetector.extractTheme(from: sentence)
            #expect(extracted != nil, "应识别显式主题：\(sentence)")
            #expect(ExplicitThemeDetector.hasExplicitTheme(sentence))
        }
    }

    @Test("BR-6 ExplicitThemeDetector 负例（>= 6 条泛化套话）")
    func explicitThemeNegatives() {
        let negatives = [
            "",
            "   ",
            "给我唱首歌",
            "小瓜唱一首歌吧",
            "能不能给我唱个歌呀",
            "来一首歌",
            "帮我唱首歌好不好",
            "小瓜呀，请你现在给我唱一首歌嘛",
        ]
        for sentence in negatives {
            #expect(ExplicitThemeDetector.extractTheme(from: sentence) == nil, "不应误判套话为显式主题：\(sentence)")
            #expect(!ExplicitThemeDetector.hasExplicitTheme(sentence))
        }
    }

    // MARK: - SC-M 情绪映射表

    @Test("SC-M 6 种用户情绪映射表完整且默认情绪一致")
    func moodDirectionTableComplete() {
        #expect(SongMoodDirection.table.count == 6)
        #expect(SongMoodDirection.table[.sad]?.songEmotion == .gentle)
        #expect(SongMoodDirection.table[.sad]?.tempoHint == .slow)
        #expect(SongMoodDirection.table[.anxious]?.songEmotion == .gentle)
        #expect(SongMoodDirection.table[.anxious]?.tempoHint == .medium)
        #expect(SongMoodDirection.table[.tired]?.songEmotion == .gentle)
        #expect(SongMoodDirection.table[.tired]?.tempoHint == .slow)
        #expect(SongMoodDirection.table[.angry]?.songEmotion == .concerned)
        #expect(SongMoodDirection.table[.angry]?.tempoHint == .medium)
        #expect(SongMoodDirection.table[.happy]?.songEmotion == .happy)
        #expect(SongMoodDirection.table[.happy]?.tempoHint == .lively)
        #expect(SongMoodDirection.table[.calm]?.songEmotion == .gentle)
        #expect(SongMoodDirection.table[.calm]?.tempoHint == .medium)

        for emotion in UserEmotion.allCases {
            #expect(SongMoodDirection.table[emotion] != nil)
        }
        #expect(SongMoodDirection.defaultSongEmotion(for: .lively) == .happy)
        #expect(SongMoodDirection.defaultSongEmotion(for: .medium) == .happy)
        #expect(SongMoodDirection.defaultSongEmotion(for: .slow) == .gentle)
    }

    // MARK: - BR-1 ~ BR-5 优先级矩阵

    @Test("BR-1~BR-5 优先级矩阵：explicit > mood > memory > ambient > preference")
    func priorityMatrix() {
        let afternoon = makeDate(year: 2026, month: 4, day: 15, hour: 15)
        let lateNight = makeDate(year: 2026, month: 4, day: 15, hour: 23, minute: 30)
        let memory = SongMemoryItem(
            id: UUID(),
            category: "event",
            key: "sport.badminton",
            content: "周末要参加羽毛球比赛",
            lastConfirmedAt: afternoon
        )
        let builder = SongBriefBuilder(randomIndex: { _ in 0 })

        // 1. explicit 压过 mood + memory + ambient
        let briefExplicit = builder.build(SongCompositionContext(
            request: makeRequest(transcript: "唱一首关于下雨天吃火锅的歌", emotion: .sad, at: lateNight),
            memoryItems: [memory],
            now: lateNight,
            timeZone: beijingTZ
        ))
        #expect(briefExplicit.requiredSource == .explicit)
        #expect(briefExplicit.moodDirection?.userEmotion == .sad)

        // 2. 非 calm 情绪压过 memory + ambient
        let briefMood = builder.build(SongCompositionContext(
            request: makeRequest(transcript: "给我唱首歌", emotion: .tired, at: lateNight),
            memoryItems: [memory],
            now: lateNight,
            timeZone: beijingTZ
        ))
        #expect(briefMood.requiredSource == .mood)

        // 3. calm 情绪不抢占 memory（按 BR-2，只有非 calm 才生成 mood 候选）
        let briefMemory = builder.build(SongCompositionContext(
            request: makeRequest(transcript: "给我唱首歌", emotion: .calm, at: lateNight),
            memoryItems: [memory],
            now: lateNight,
            timeZone: beijingTZ
        ))
        #expect(briefMemory.requiredSource == .memory)
        #expect(briefMemory.allowedMemoryIDs.contains(memory.id))

        // 4. 无记忆时深夜触发 ambient
        let briefAmbient = builder.build(SongCompositionContext(
            request: makeRequest(transcript: "给我唱首歌", emotion: nil, at: lateNight),
            now: lateNight,
            timeZone: beijingTZ
        ))
        #expect(briefAmbient.requiredSource == .ambient)
        #expect(briefAmbient.ambient.contains { $0.key == "time.late-night" })

        // 5. 平常白天无记忆兜底 preference（且池子默认 10 项）
        let briefPref = builder.build(SongCompositionContext(
            request: makeRequest(transcript: "给我唱首歌", emotion: nil, at: afternoon),
            now: afternoon,
            timeZone: beijingTZ
        ))
        #expect(briefPref.requiredSource == .preference)
        #expect(SongBriefBuilder.defaultPreferencePool.count == 10)
        #expect(briefPref.candidates.first?.summary == SongBriefBuilder.defaultPreferencePool[0])
    }

    // MARK: - BR-3 记忆排序权重、BR-8 去重、SF-3 过滤

    @Test("BR-3 记忆评分按 recency × categoryWeight 取 Top 3 且排除敏感与已唱主题")
    func memoryRankingAndFiltering() {
        let now = makeDate(year: 2026, month: 4, day: 15, hour: 15)
        let eventMem = SongMemoryItem(id: UUID(), category: "event", key: "event.match", content: "周末比赛", lastConfirmedAt: now)
        let relMem = SongMemoryItem(id: UUID(), category: "relationship", key: "rel.sister", content: "妹妹来看我", lastConfirmedAt: now)
        let prefMem = SongMemoryItem(id: UUID(), category: "preference", key: "pref.tea", content: "爱喝桂花茶", lastConfirmedAt: now)
        let oldProfileMem = SongMemoryItem(
            id: UUID(),
            category: "profile",
            key: "profile.city",
            content: "住在杭州",
            lastConfirmedAt: now.addingTimeInterval(-25 * 86_400)
        )
        let sensitiveMem = SongMemoryItem(id: UUID(), category: "event", key: "health.hospital", content: "上周住院做手术", lastConfirmedAt: now)
        let excludedMem = SongMemoryItem(id: UUID(), category: "event", key: "event.recent", content: "刚唱过的主题", lastConfirmedAt: now)

        let builder = SongBriefBuilder(randomIndex: { _ in 0 })
        let brief = builder.build(SongCompositionContext(
            request: makeRequest(at: now),
            memoryItems: [oldProfileMem, prefMem, sensitiveMem, excludedMem, relMem, eventMem],
            recentThemes: [SongRecentTheme(themeKey: "event.recent", performedAt: now.addingTimeInterval(-3600))],
            now: now,
            timeZone: beijingTZ
        ))

        let memoryCandidates = brief.candidates.filter { $0.source == .memory }
        #expect(memoryCandidates.count == 3)
        #expect(memoryCandidates[0].summary == "周末比赛")
        #expect(memoryCandidates[1].summary == "妹妹来看我")
        #expect(memoryCandidates[2].summary == "爱喝桂花茶")
        #expect(!brief.allowedMemoryIDs.contains(sensitiveMem.id))
        #expect(!brief.allowedMemoryIDs.contains(excludedMem.id))
        #expect(!brief.detailPool.contains { $0.contains("住院") })
    }

    @Test("BR-8 excludedThemeKeys 取最近 5 首与最近 7 天并集")
    func excludedThemesUnion() {
        let now = makeDate(year: 2026, month: 4, day: 15, hour: 15)
        var recent: [SongRecentTheme] = []
        // 6 首在 3 天内（全部应排除）
        for i in 1...6 {
            recent.append(SongRecentTheme(
                themeKey: "recent.day.\(i)",
                performedAt: now.addingTimeInterval(Double(-i) * 3600)
            ))
        }
        // 第 7 首在 10 天前（不在最近 5 首且超过 7 天，不应排除）
        recent.append(SongRecentTheme(
            themeKey: "old.beyond.window",
            performedAt: now.addingTimeInterval(-10 * 86_400)
        ))

        let builder = SongBriefBuilder(randomIndex: { _ in 0 })
        let brief = builder.build(SongCompositionContext(
            request: makeRequest(at: now),
            recentThemes: recent,
            now: now,
            timeZone: beijingTZ
        ))

        for i in 1...6 {
            #expect(brief.excludedThemeKeys.contains("recent.day.\(i)"))
        }
        #expect(!brief.excludedThemeKeys.contains("old.beyond.window"))
    }

    // MARK: - BR-4 节日 / 生日 / 清晨 / 深夜

    @Test("BR-4 节日、小瓜生日（9/27）、清晨与深夜环境信号")
    func ambientSignalsHolidayAndTimeOfDay() {
        let builder = SongBriefBuilder(randomIndex: { _ in 0 })

        let birthdayMorning = makeDate(year: 2026, month: 9, day: 27, hour: 7, minute: 30)
        let briefBirthday = builder.build(SongCompositionContext(
            request: makeRequest(at: birthdayMorning),
            now: birthdayMorning,
            timeZone: beijingTZ
        ))
        #expect(briefBirthday.ambient.contains { $0.key == "xiaogua.birthday" })
        #expect(briefBirthday.ambient.contains { $0.key == "time.early-morning" })

        let christmasNight = makeDate(year: 2026, month: 12, day: 25, hour: 23, minute: 0)
        let briefXmas = builder.build(SongCompositionContext(
            request: makeRequest(at: christmasNight),
            now: christmasNight,
            timeZone: beijingTZ
        ))
        #expect(briefXmas.ambient.contains { $0.key == "holiday.christmas" })
        #expect(briefXmas.ambient.contains { $0.key == "time.late-night" })
    }

    // MARK: - BR-9 & BR-10 & Injectable RNG

    @Test("BR-9 detailPool 上限 6 条且去重并过滤敏感轮次；BR-10 提取书名号与点歌片段")
    func detailPoolAndForbiddenFragments() {
        let now = makeDate(year: 2026, month: 4, day: 15, hour: 15)
        let turns = [
            SongRecentTurn(userText: "今天买了新鲜草莓", assistantText: "好甜呀"),
            SongRecentTurn(userText: "上周住院了", assistantText: "好好休息"),
            SongRecentTurn(userText: "今天买了新鲜草莓", assistantText: "重复"),
            SongRecentTurn(userText: "阳台薄荷长新叶了", assistantText: "真棒"),
        ]
        let memories = (1...6).map { idx in
            SongMemoryItem(
                id: UUID(),
                category: "preference",
                key: "pref.\(idx)",
                content: "细节项目\(idx)",
                lastConfirmedAt: now
            )
        }

        let builder = SongBriefBuilder(randomIndex: { count in count - 1 })
        let brief = builder.build(SongCompositionContext(
            request: makeRequest(transcript: "给我来一首像《晴天》那样感觉的歌", at: now),
            recentTurns: turns,
            memoryItems: memories,
            now: now,
            timeZone: beijingTZ
        ))

        #expect(brief.detailPool.count <= 6)
        #expect(!brief.detailPool.contains { $0.contains("住院") })
        #expect(Set(brief.detailPool).count == brief.detailPool.count)
        #expect(brief.forbiddenFragments.contains("晴天"))
    }
}
