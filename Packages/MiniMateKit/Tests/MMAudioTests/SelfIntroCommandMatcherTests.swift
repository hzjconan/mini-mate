import Foundation
import Testing
@testable import MMAudio

@Suite("SelfIntroCommandMatcher 自我介绍请求整句匹配测试")
struct SelfIntroCommandMatcherTests {
    private let matcher = SelfIntroCommandMatcher()

    @Test("契约正例 SI-P1–P10 全部命中")
    func contractPositives() {
        let positives = [
            "介绍一下你自己",
            "自我介绍一下",
            "小瓜，介绍一下你自己",
            "介绍一下你自己吧",
            "你是谁",
            "你到底是谁呀",
            "你是做什么的",
            "你是干什么的",
            "你能做什么",
            "你能干什么呀",
        ]
        for text in positives {
            #expect(matcher.matches(text) == true, "Expected self-intro match for: \(text)")
        }
    }

    @Test("契约负例 SI-N1–N10 全部不命中")
    func contractNegatives() {
        let negatives = [
            "介绍一下这个功能",
            "介绍一下今天的新闻",
            "别介绍你自己",
            "不用介绍你自己",
            "我不想听你介绍",
            "你刚才介绍了什么",
            "你介绍了你自己吗",
            "我介绍一下我自己",
            "你给我介绍个对象",
            "你好小瓜",
        ]
        for text in negatives {
            #expect(matcher.matches(text) == false, "Expected NO self-intro match for: \(text)")
        }
    }

    @Test("空串、纯标点空白与只叫小瓜均不命中")
    func emptyAndWakeOnlyInputs() {
        for text in ["", "  ，。！？ ", "小瓜", "小瓜呀", "小瓜小瓜"] {
            #expect(matcher.matches(text) == false, "Expected NO self-intro match for boundary input: \(text)")
        }
    }

    @Test("长句夹带其他任务或实质残余均不命中")
    func longSentencesWithAdditionalTasks() {
        let negatives = [
            "介绍一下你自己，顺便讲个笑话",
            "你是谁呀我觉得你不是机器人",
            "你能做什么然后呢",
        ]
        for text in negatives {
            #expect(matcher.matches(text) == false, "Expected NO self-intro match for residual sentence: \(text)")
        }
    }

    @Test("1A 适度变体正例全部命中")
    func variantPositives() {
        let positives = [
            "介绍下你自己",
            "给我介绍一下你自己",
            "你自我介绍一下",
            "请介绍一下你自己",
            "小瓜你是谁",
            "你能不能介绍一下你自己",
            "你是干嘛的",
            "你可以干什么",
            "小瓜，你能做什么呀",
            "晓瓜介绍一下你自己",
        ]
        for text in positives {
            #expect(matcher.matches(text) == true, "Expected self-intro variant match for: \(text)")
        }
    }

    @Test("B1 回归：干嘛构词成分不被尾语气词剥离，嘛作尾语气词仍可剥离")
    func ganmaLexicalParticleRegression() {
        let positives = [
            "你能干嘛",
            "你可以干嘛",
            "你能干嘛呀",
            "你可以干嘛呀",
            "介绍一下你自己嘛",
        ]
        for text in positives {
            #expect(matcher.matches(text) == true, "Expected self-intro match for: \(text)")
        }

        let negatives = [
            "你能干",
            "你可以干",
        ]
        for text in negatives {
            #expect(matcher.matches(text) == false, "Expected NO self-intro match for incomplete kernel: \(text)")
        }
    }

    @Test("追加保守负例全部不命中")
    func additionalConservativeNegatives() {
        let negatives = [
            "我想听自我介绍",
            "听你介绍自己",
            "你要不要介绍一下你自己",
            "讲个笑话",
            "你是谁的女朋友吗",
        ]
        for text in negatives {
            #expect(matcher.matches(text) == false, "Expected NO self-intro match for conservative negative: \(text)")
        }
    }

    @Test("normalize 精确剥离标点、句末语气词与开头称呼")
    func normalizeExactBehavior() {
        #expect(SelfIntroCommandMatcher.normalize(" 小瓜，介绍一下你自己吧！") == "介绍一下你自己")
        #expect(SelfIntroCommandMatcher.normalize("你到底是谁呀") == "你到底是谁")
        #expect(SelfIntroCommandMatcher.normalize("小瓜小瓜你是谁") == "你是谁")
        #expect(SelfIntroCommandMatcher.normalize("你介绍了你自己吗").hasSuffix("吗"))
    }

    @Test("contextualStrings 精确等于识别偏置表")
    func contextualStringsExactTable() {
        #expect(SelfIntroCommandMatcher.contextualStrings == [
            "介绍一下你自己",
            "自我介绍一下",
            "你是谁",
            "你到底是谁",
            "你是做什么的",
            "你是干什么的",
            "你能做什么",
            "你能干什么",
            "你可以做什么",
            "你自我介绍一下",
            "小瓜介绍一下你自己",
        ])
        for item in SelfIntroCommandMatcher.contextualStrings {
            #expect(item.allSatisfy { !$0.isPunctuation && !$0.isSymbol && !$0.isWhitespace })
        }
    }
}
