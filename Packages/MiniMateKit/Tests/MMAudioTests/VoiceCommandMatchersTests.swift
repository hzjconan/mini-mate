import Foundation
import Testing
@testable import MMAudio

@Suite("VoiceCommandMatchers 静音指令与唤醒词测试")
struct VoiceCommandMatchersTests {

    @Test("4A MuteCommandMatcher：静音指令正例、呼唤前缀/语气词与反例分流")
    func muteCommandMatcherClassification() {
        let matcher = MuteCommandMatcher()
        #expect(MuteCommandMatcher.defaultMutePhrases.count == 13)
        for phrase in MuteCommandMatcher.defaultMutePhrases {
            #expect(matcher.match(in: phrase) == phrase)
            #expect(MuteCommandMatcher.isMuteCommandOnly(phrase) == true)
        }

        // 正例：含呼唤前缀、礼貌词、重复与语气助词
        let positives = [
            "静音",
            "小瓜，静音吧",
            "安静，安静。",
            "小瓜安静点啦",
            "别说话了",
            "你闭嘴",
            "静音吧小瓜",
            "请你先安静一下呀",
            "晓瓜，进入静音吧",
            "快住嘴吧",
            "不要出声了",
        ]
        for text in positives {
            #expect(MuteCommandMatcher.isMuteCommandOnly(text) == true, "Expected mute-only for: \(text)")
        }

        // 反例：纯停播词、仅呼唤词、混合新话题、疑问句、纯语气词、空串
        let negatives = [
            "停一下",
            "别说了",
            "好了好了",
            "小瓜",
            "小瓜呀",
            "安静一下，我问你个事",
            "静音模式怎么开",
            "嗯嗯",
            "",
            "  ，。！？ ",
            "闭嘴吧你，给我讲个笑话",
        ]
        for text in negatives {
            #expect(MuteCommandMatcher.isMuteCommandOnly(text) == false, "Expected NOT mute-only for: \(text)")
        }

        // 与纯停播词表严格互斥
        let stopSet = Set(StopPhraseMatcher.defaultStopPhrases)
        let muteSet = Set(MuteCommandMatcher.defaultMutePhrases)
        #expect(stopSet.isDisjoint(with: muteSet))
    }

    @Test("2A+3A WakeWordMatcher：小瓜及近音容错命中与反例")
    func wakeWordMatcherMatching() {
        let matcher = WakeWordMatcher()
        #expect(WakeWordMatcher.primaryWakeWord == "小瓜")
        for phrase in WakeWordMatcher.defaultWakePhrases {
            #expect(matcher.match(in: phrase) == phrase)
        }

        #expect(matcher.match(in: "小瓜") == "小瓜")
        #expect(matcher.match(in: "小瓜，给我讲个笑话") == "小瓜")
        #expect(matcher.match(in: "小乖帮我看看") == "小乖")
        #expect(matcher.match(in: "  晓 瓜！ ") == "晓瓜")

        #expect(matcher.match(in: "西瓜") == nil)
        #expect(matcher.match(in: "你好") == nil)
        #expect(matcher.match(in: "") == nil)
        #expect(matcher.match(in: " ，。！ ") == nil)
    }

    @Test("VoiceCommandParams 默认值与 FakeStopPhraseRecognizer contextualStrings 记录")
    func voiceCommandParamsAndContextualStrings() async {
        let params = VoiceCommandParams()
        #expect(params.mutePhrases == MuteCommandMatcher.defaultMutePhrases)
        #expect(params.wakePhrases == WakeWordMatcher.defaultWakePhrases)
        #expect(params.wakeContextualStrings == ["小瓜"])
        #expect(params.wakePreBufferDuration == 3.0)
        #expect(params.maxWakeReplayDuration == 15.0)

        let fake = FakeStopPhraseRecognizer()
        await fake.prepare()
        await fake.startListening(phrases: params.wakePhrases, contextualStrings: params.wakeContextualStrings)
        #expect(fake.activeStopPhrases == params.wakePhrases)
        #expect(fake.activeContextualStrings == ["小瓜"])
    }
}
