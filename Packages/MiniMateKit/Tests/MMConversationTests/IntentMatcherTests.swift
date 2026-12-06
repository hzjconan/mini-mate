import MMCore
import Testing
@testable import MMConversation

struct IntentMatcherTests {
    @Test func bundledKeywordsAndMetadata() {
        let matcher = OfflineIntentMatcher.bundled
        let samples: [(String, [String], ActionTag?, EmotionTag, String)] = [
            ("greet", ["你好", "嗨", "早上好", "我回来了"], .wave, .happy, "greet"),
            ("bye", ["再见", "拜拜", "我走了", "晚安"], .wave, .gentle, "bye"),
            ("praise", ["你真可爱", "好棒", "喜欢你"], .shyCover, .shy, "praise"),
            ("smile", ["笑一个", "笑一下", "开心点"], nil, .happy, "action.smile"),
            ("spin", ["转个圈", "转一下", "绕一圈看看"], .spin, .playful, "action.spin"),
            ("nod", ["点点头", "点个头"], .nod, .gentle, "action.nod"),
            ("wave", ["挥挥手", "招招手"], .wave, .playful, "action.wave"),
            ("heart", ["比个心", "比心"], .heart, .playful, "action.heart"),
        ]
        for (id, phrases, action, emotion, reply) in samples {
            for phrase in phrases {
                #expect(matcher.match(phrase) == IntentMatch(intentID: id, layer: .keyword, score: nil))
            }
            let intent = matcher.intent(id)
            #expect(intent.action == action)
            #expect(intent.emotion == emotion)
            #expect(intent.replyCategory == reply)
        }
        #expect(matcher.match("  转、个 圈呀吧嘛呢！").intentID == "spin")
        #expect(matcher.match("今天天气怎么样") == .fallback)
    }

    @Test func embeddingsRequireThresholdMarginAndSingleIntent() {
        let base = OfflineIntentMatcher.bundled
        let policy = OfflineIntentMatcher.EmbeddingPolicy(threshold: 0.2, minimumMargin: 0.1)
        let matcher = OfflineIntentMatcher(intents: base.intents, policy: policy) { input, example in
            switch input {
            case "等于阈值": example == "转个圈" ? 0.2 : 0.8
            case "不足间距": example == "转个圈" ? 0.1 : 0.15
            case "相同分数": 0.1
            case "没有次佳": example == "转个圈" ? 0.1 : .nan
            default: example == "转个圈" ? 0.1 : 0.7
            }
        }
        #expect(matcher.match("给我原地旋转一圈") == IntentMatch(intentID: "spin", layer: .embedding, score: 0.1))
        for input in ["", "！", "别转圈", "我说过转个圈", "先挥挥手再转个圈", "等于阈值", "不足间距", "相同分数", "没有次佳"] {
            #expect(matcher.match(input) == .fallback)
        }
        #expect(matcher.match("拜拜").layer == .keyword)
        #expect(OfflineIntentMatcher(intents: [], policy: policy).match("笑一个") == .fallback)
    }
}
