import Foundation
import Testing
import MMCore
@testable import MMConversation

/// 用于比较的相邻 `.text` 合并辅助函数。
private func coalescingText(_ segments: [TaggedSegment]) -> [TaggedSegment] {
    var result: [TaggedSegment] = []
    for seg in segments {
        if case .text(let rhs) = seg, case .text(let lhs) = result.last {
            result[result.count - 1] = .text(lhs + rhs)
        } else {
            result.append(seg)
        }
    }
    return result
}

/// 确定性线性同余伪随机数生成器，用于参数化随机切分。
private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 1 : seed }
    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int((state >> 16) % span)
    }
}

enum ChunkStrategy: Sendable, CustomTestStringConvertible {
    case perCharacter
    case fixedStep(Int)
    case randomSeed(UInt64)

    var testDescription: String {
        switch self {
        case .perCharacter: "perCharacter"
        case .fixedStep(let n): "fixedStep(\(n))"
        case .randomSeed(let seed): "randomSeed(\(seed))"
        }
    }

    func split(_ input: String) -> [String] {
        let chars = Array(input)
        switch self {
        case .perCharacter:
            return chars.map { String($0) }
        case .fixedStep(let step):
            var chunks: [String] = []
            var idx = 0
            while idx < chars.count {
                let end = min(idx + step, chars.count)
                chunks.append(String(chars[idx..<end]))
                idx = end
            }
            return chunks
        case .randomSeed(let seed):
            var rng = SeededRNG(seed: seed)
            var chunks: [String] = []
            var idx = 0
            while idx < chars.count {
                let len = rng.nextInt(in: 1...6)
                let end = min(idx + len, chars.count)
                chunks.append(String(chars[idx..<end]))
                idx = end
            }
            return chunks
        }
    }
}

private let randomChunkStrategies: [ChunkStrategy] =
    [.perCharacter, .fixedStep(2), .fixedStep(3), .fixedStep(5), .fixedStep(7)]
    + (1...20).map { ChunkStrategy.randomSeed(UInt64($0 * 7919)) }

@Suite("TagParser 流式标签解析（T-1–T-10）")
struct TagParserTests {

    @Test("正例：完整对话样例精确产出序列且零警告")
    func fullConversationExample() {
        var parser = TagParser()
        let input = "<user:tired><emo:gentle>今天累坏了吧？<act:nod>先歇会儿，我陪着你。<cmd:photo>"
        let output = parser.feed(input) + parser.finish()

        #expect(output == [
            .userEmotion(.tired),
            .emotion(.gentle),
            .text("今天累坏了吧？"),
            .action(.nod),
            .text("先歇会儿，我陪着你。"),
            .command(.photo),
        ])
        #expect(parser.warnings.isEmpty)
    }

    @Test("T-1：标签跨 2/3 个增量切分与整段输入完全一致")
    func splitAcrossDeltas() {
        let full = "<user:happy><emo:happy>哇！<act:spin>好的<cmd:photoCancel>"
        var whole = TagParser()
        let expected = whole.feed(full) + whole.finish()

        var streamed = TagParser()
        let deltas = ["<us", "er:ha", "ppy><em", "o:happy>哇！<a", "ct:sp", "in>好的<cm", "d:photo", "Cancel>"]
        var actual: [TaggedSegment] = []
        for delta in deltas {
            actual.append(contentsOf: streamed.feed(delta))
        }
        actual.append(contentsOf: streamed.finish())

        #expect(coalescingText(actual) == expected)
        #expect(streamed.warnings.isEmpty)
    }

    @Test("T-2 / T-6 / T-7：超长未闭合 <、数学不等号、嵌套 < 与 finish 幂等")
    func unclosedAndNonTagBrackets() {
        // T-2：超过 24 字符未闭合，在 feed 内立即刷出
        var pLong = TagParser()
        let longUnclosed = "<123456789012345678901234" // 25 chars
        let flushed = pLong.feed(longUnclosed)
        #expect(flushed == [.text(longUnclosed)])
        #expect(pLong.finish().isEmpty)
        #expect(pLong.warnings.isEmpty)

        // T-6：数学比较与中文尖括号不构成标签，原样输出且零警告
        var pMath = TagParser()
        let mathOut = pMath.feed("1<2 and 3>2") + pMath.finish()
        #expect(coalescingText(mathOut) == [.text("1<2 and 3>2")])
        #expect(pMath.warnings.isEmpty)

        // T-6 + 嵌套 < 后接合法标签
        var pNested = TagParser()
        let nestedOut = pNested.feed("1<2<emo:happy>你好") + pNested.finish()
        #expect(coalescingText(nestedOut) == [.text("1<2"), .emotion(.happy), .text("你好")])
        #expect(pNested.warnings.isEmpty)

        // T-7：结束时刷出未闭合缓存，二次 finish 返回 []
        var pTail = TagParser()
        #expect(pTail.feed("1<2") == [.text("1")])
        #expect(pTail.finish() == [.text("<2")])
        #expect(pTail.finish().isEmpty)
    }

    @Test("T-7：结束时丢弃截断的控制标签，不猜值、不执行命令，重复收尾不重复警告")
    func truncatedControlTagsAtEnd() {
        for tail in ["<emo:g", "<emo:", "<emo:gentle", "<act:nod", "<cmd:photo", "<cmd:treasure",
                     "<user:happy", "<emo", "</act", "</emo:gentle", "<act : leanB", "<cmd: sing\t"] {
            var parser = TagParser()
            #expect(parser.feed("我在。" + tail) == [.text("我在。")])
            #expect(parser.isBufferingTag)
            #expect(parser.warnings.isEmpty)
            #expect(parser.finish().isEmpty)
            #expect(!parser.isBufferingTag)
            #expect(parser.finish().isEmpty)
            #expect(parser.warnings == [TagParseWarning(rawTag: tail, reason: .incompleteTag)])
        }
    }

    @Test("T-1 / T-7：遇新标签才放弃前一个残片，跨分片的合法标签仍能补全")
    func truncatedControlTagsAcrossChunks() {
        let input = "<user:calm><emo:g<act:no<emo:gentle>我在。<cmd:photo"
        for strategy in randomChunkStrategies + [.fixedStep(input.count)] {
            var parser = TagParser()
            var segments = strategy.split(input).flatMap { parser.feed($0) }
            segments += parser.finish()
            #expect(coalescingText(segments) == [.userEmotion(.calm), .emotion(.gentle), .text("我在。")])
            #expect(parser.warnings.map(\.rawTag) == ["<emo:g", "<act:no", "<cmd:photo"])
        }
        var parser = TagParser()
        #expect(parser.feed("<user:calm><emo:g") == [.userEmotion(.calm)])
        #expect(parser.feed("entle>我在。") == [.emotion(.gentle), .text("我在。")])
        #expect(parser.finish().isEmpty)
        #expect(parser.warnings.isEmpty)
    }

    @Test("T-6：未完成的普通尖括号、比较表达式和非协议名称保持原文")
    func truncatedControlTagsPreserveOrdinaryText() {
        for text in ["1<2", "a < b", "x<em", "a<emotion:g", "a<unknown:value", "<中文", "<12:30", "a<emo:文本"] {
            var parser = TagParser()
            let result = parser.feed(text) + parser.finish()
            #expect(coalescingText(result) == [.text(text)])
            #expect(parser.warnings.isEmpty)
        }
    }

    @Test("T-3 / T-9：未知标签类型与未知枚举值丢弃且精确记录警告")
    func unknownTagsAndValuesRecordWarnings() {
        var parser = TagParser()
        let input = "<emo:excited><foo:bar><act:jump><user:unknown><cmd:video><cmd:>你好"
        let out = parser.feed(input) + parser.finish()

        #expect(out == [.text("你好")])
        #expect(parser.warnings == [
            TagParseWarning(rawTag: "<emo:excited>", reason: .unknownEmotion("excited")),
            TagParseWarning(rawTag: "<foo:bar>", reason: .unknownTagType("foo")),
            TagParseWarning(rawTag: "<act:jump>", reason: .unknownAction("jump")),
            TagParseWarning(rawTag: "<user:unknown>", reason: .unknownUserEmotion("unknown")),
            TagParseWarning(rawTag: "<cmd:video>", reason: .unknownCommand("video")),
            TagParseWarning(rawTag: "<cmd:>", reason: .unknownCommand("")),
        ])
    }

    @Test("T-4 / T-5：无 <user>、文字后/重复/<emo> 后的 <user> 丢弃、前导换行后 <user> 生效")
    func userTagPositionAndUniqueness() {
        // T-4：无 <user>
        var pNoUser = TagParser()
        #expect(pNoUser.feed("<emo:playful>你猜？") + pNoUser.finish() == [.emotion(.playful), .text("你猜？")])

        // T-5：文字后 <user:sad> 丢弃
        var pAfterText = TagParser()
        #expect(pAfterText.feed("你好<user:sad>呀") + pAfterText.finish() == [.text("你好呀")])
        #expect(pAfterText.warnings.isEmpty)

        // T-5：重复 <user> 仅保留第一个
        var pDup = TagParser()
        #expect(pDup.feed("<user:happy><user:sad>嗨") + pDup.finish() == [.userEmotion(.happy), .text("嗨")])
        #expect(pDup.warnings.isEmpty)

        // T-5：<emo> 之后出现的 <user> 丢弃
        var pAfterEmo = TagParser()
        #expect(pAfterEmo.feed("<emo:happy><user:sad>嗨") + pAfterEmo.finish() == [.emotion(.happy), .text("嗨")])
        #expect(pAfterEmo.warnings.isEmpty)

        // 前导换行/空白后 <user> 正常产出
        var pLeadingWS = TagParser()
        let out = pLeadingWS.feed("\n  <user:tired><emo:gentle>累了吧") + pLeadingWS.finish()
        #expect(out == [.text("\n  "), .userEmotion(.tired), .emotion(.gentle), .text("累了吧")])
        #expect(pLeadingWS.warnings.isEmpty)
    }

    @Test("T-8 / T-10：全部 <cmd>（含 011 sing/singAgain）精确产出且同轮多指令按原序全量保留")
    func commandTagsAndMultiCommandOrder() {
        var pSingle = TagParser()
        #expect(pSingle.feed("<cmd:photo><cmd:photoReady><cmd:photoCancel><cmd:sing><cmd:singAgain>") + pSingle.finish() == [
            .command(.photo),
            .command(.photoReady),
            .command(.photoCancel),
            .command(.sing),
            .command(.singAgain),
        ])
        #expect(pSingle.warnings.isEmpty)

        // T-10：重复与冲突指令按原序全量产出
        var pMulti = TagParser()
        let out = pMulti.feed("好呀<cmd:photo>等一下<cmd:photo><cmd:photoCancel><cmd:sing>再来<cmd:singAgain>") + pMulti.finish()
        #expect(out == [
            .text("好呀"),
            .command(.photo),
            .text("等一下"),
            .command(.photo),
            .command(.photoCancel),
            .command(.sing),
            .text("再来"),
            .command(.singAgain),
        ])
    }

    @Test("<act:thinking> 精确解析为 .action(.thinking) 且零 warning")
    func parsesThinkingActionTag() {
        var parser = TagParser()
        let out = parser.feed("让我想想<act:thinking>嗯…") + parser.finish()
        #expect(out == [.text("让我想想"), .action(.thinking), .text("嗯…")])
        #expect(parser.warnings.isEmpty)
    }

    @Test("reset 清空状态、标记位与 warnings 供复用")
    func resetClearsAllState() {
        var parser = TagParser()
        _ = parser.feed("<user:happy><emo:bad><unclosed")
        #expect(parser.warnings.count == 1)

        parser.reset()
        #expect(parser.warnings.isEmpty)
        let out = parser.feed("<user:calm><emo:gentle>重置成功") + parser.finish()
        #expect(out == [.userEmotion(.calm), .emotion(.gentle), .text("重置成功")])
        #expect(parser.warnings.isEmpty)
    }

    @Test("参数化随机切分一致性：任意切分点产出与单次整段输入 100% 相等", arguments: randomChunkStrategies)
    func randomChunkingEquivalence(strategy: ChunkStrategy) {
        let sample =
            "<user:tired><emo:gentle>今天1<2 and 3>2累坏了吧？<act:nod>"
            + "<emo:excited><user:happy><cmd:photo>先歇会儿<foo:bar>1<2<emo:happy>哇！"
            + "<act:spin><cmd:photoReady><cmd:video>好的<cmd:photoCancel><cmd:sing><cmd:singAgain>尾<unclosed"

        var ref = TagParser()
        let expectedSegments = coalescingText(ref.feed(sample) + ref.finish())
        let expectedWarnings = ref.warnings

        var streamed = TagParser()
        var actual: [TaggedSegment] = []
        for piece in strategy.split(sample) {
            actual.append(contentsOf: streamed.feed(piece))
        }
        actual.append(contentsOf: streamed.finish())

        #expect(coalescingText(actual) == expectedSegments)
        #expect(streamed.warnings == expectedWarnings)
    }

    @Test("014 <cmd:treasure> 整段、指定跨分片与 25 种随机切分均精确产出且 TTS 正文零残留")
    func treasureCommandAcrossChunks() {
        // 指定跨分片："<cm", "d:trea", "sure>"
        var manual = TagParser()
        var manualOut: [TaggedSegment] = []
        for piece in ["好呀", "<cm", "d:trea", "sure>", "来个笑话！"] {
            manualOut.append(contentsOf: manual.feed(piece))
        }
        manualOut.append(contentsOf: manual.finish())
        #expect(coalescingText(manualOut) == [
            .text("好呀"),
            .command(.treasure),
            .text("来个笑话！"),
        ])
        #expect(manual.warnings.isEmpty)

        // 25 种随机切分策略一致性与零标签残余
        let sample = "<user:happy><emo:playful>好呀！<cmd:treasure>从前有一只小企鹅。<cmd:treasure>讲完啦！"
        var ref = TagParser()
        let expected = coalescingText(ref.feed(sample) + ref.finish())
        #expect(ref.warnings.isEmpty)
        #expect(expected.contains(.command(.treasure)))
        let refText = expected.compactMap { seg -> String? in
            if case .text(let t) = seg { return t }
            return nil
        }.joined()
        #expect(!refText.contains("<cmd:"))
        #expect(!refText.contains("treasure>"))

        for strategy in randomChunkStrategies {
            var streamed = TagParser()
            var actual: [TaggedSegment] = []
            for piece in strategy.split(sample) {
                actual.append(contentsOf: streamed.feed(piece))
            }
            actual.append(contentsOf: streamed.finish())
            #expect(coalescingText(actual) == expected)
            #expect(streamed.warnings.isEmpty)
        }
    }

    @Test("容错 1：冒号两侧 ASCII 空白正常解析或按 T-3 记录 warning（含流式逐字切分）")
    func colonWhitespaceTolerance() {
        let input = "<user : calm><emo: happy>太好了<act : nod><emo : excited>！"
        var whole = TagParser()
        let expected = whole.feed(input) + whole.finish()

        #expect(expected == [
            .userEmotion(.calm),
            .emotion(.happy),
            .text("太好了"),
            .action(.nod),
            .text("！"),
        ])
        #expect(whole.warnings == [
            TagParseWarning(rawTag: "<emo : excited>", reason: .unknownEmotion("excited")),
        ])

        var streamed = TagParser()
        var actual: [TaggedSegment] = []
        for ch in input {
            actual.append(contentsOf: streamed.feed(String(ch)))
        }
        actual.append(contentsOf: streamed.finish())

        #expect(coalescingText(actual) == expected)
        #expect(streamed.warnings == whole.warnings)
    }

    @Test("容错 2：kind 含下划线或连字符时静默剥离并记 .unknownTagType（含流式逐字切分）")
    func underscoreAndHyphenKindStrippedWithWarning() {
        let input = "你好<audio_tag:laugh>呀<audio-tag:sigh>！"
        var whole = TagParser()
        let expected = whole.feed(input) + whole.finish()

        #expect(expected == [.text("你好呀！")])
        #expect(whole.warnings == [
            TagParseWarning(rawTag: "<audio_tag:laugh>", reason: .unknownTagType("audio_tag")),
            TagParseWarning(rawTag: "<audio-tag:sigh>", reason: .unknownTagType("audio-tag")),
        ])

        var streamed = TagParser()
        var actual: [TaggedSegment] = []
        for ch in input {
            actual.append(contentsOf: streamed.feed(String(ch)))
        }
        actual.append(contentsOf: streamed.finish())

        #expect(coalescingText(actual) == expected)
        #expect(streamed.warnings == whole.warnings)
    }

    @Test("容错 3：XML 风格闭合标签静默剥离并记 .unknownTagType(\"/kind\")（含流式逐字切分）")
    func closingTagsStrippedWithWarning() {
        let input = "<emo:gentle>别怕</emo><act:nod>我在</act></audio_tag></audio-tag>"
        var whole = TagParser()
        let expected = whole.feed(input) + whole.finish()

        #expect(expected == [
            .emotion(.gentle),
            .text("别怕"),
            .action(.nod),
            .text("我在"),
        ])
        #expect(whole.warnings == [
            TagParseWarning(rawTag: "</emo>", reason: .unknownTagType("/emo")),
            TagParseWarning(rawTag: "</act>", reason: .unknownTagType("/act")),
            TagParseWarning(rawTag: "</audio_tag>", reason: .unknownTagType("/audio_tag")),
            TagParseWarning(rawTag: "</audio-tag>", reason: .unknownTagType("/audio-tag")),
        ])

        var streamed = TagParser()
        var actual: [TaggedSegment] = []
        for ch in input {
            actual.append(contentsOf: streamed.feed(String(ch)))
        }
        actual.append(contentsOf: streamed.finish())

        #expect(coalescingText(actual) == expected)
        #expect(streamed.warnings == whole.warnings)
    }

    @Test("零误伤：不拦截 [...]、无冒号尖括号、中文尖括号、空尖括号、非法首字符与非协议斜杠尖括号")
    func nonTagBracketsAndSquareBracketsPreserved() {
        let input = "[笑声] 1<2 and 3>2 <你好> <> </> <_bad:1> <12:30> <word word> </:val> </12:30> </_bad:1> </emo:中文> </a:b:c> </ emo:neutral>"
        var parser = TagParser()
        let out = parser.feed(input) + parser.finish()

        #expect(coalescingText(out) == [.text(input)])
        #expect(parser.warnings.isEmpty)
    }

    @Test("容错 3b：带取值闭合标签 </kind:value> 静默剥离、不触发语义且逐字流式一致")
    func valuedClosingTagsStrippedWithoutSemanticTrigger() {
        // 1) 真机复现：<user:calm><emo:gently>嗯，知道啦。</emo:gently>
        let repro1 = "<user:calm><emo:gently>嗯，知道啦。</emo:gently>"
        var p1 = TagParser()
        let out1 = p1.feed(repro1) + p1.finish()
        #expect(out1 == [
            .userEmotion(.calm),
            .text("嗯，知道啦。"),
        ])
        #expect(p1.warnings == [
            TagParseWarning(rawTag: "<emo:gently>", reason: .unknownEmotion("gently")),
            TagParseWarning(rawTag: "</emo:gently>", reason: .unknownTagType("/emo")),
        ])

        // 2) 成对标签不重复触发动作或污染后续情绪
        let paired = "<emo:happy>太好了！</emo:happy><act:nod>走吧</act:nod><emo:neutral>嗯</emo:neutral>"
        var pPaired = TagParser()
        let outPaired = pPaired.feed(paired) + pPaired.finish()
        #expect(outPaired == [
            .emotion(.happy),
            .text("太好了！"),
            .action(.nod),
            .text("走吧"),
            .emotion(.neutral),
            .text("嗯"),
        ])
        #expect(pPaired.warnings == [
            TagParseWarning(rawTag: "</emo:happy>", reason: .unknownTagType("/emo")),
            TagParseWarning(rawTag: "</act:nod>", reason: .unknownTagType("/act")),
            TagParseWarning(rawTag: "</emo:neutral>", reason: .unknownTagType("/emo")),
        ])

        // 3) 空白、空值、指令与未知标签名闭合变体均静默剥离
        let variants = "前</emo : neutral>中</cmd:photo>后</emo:></audio_tag:laugh>"
        var pVariants = TagParser()
        let outVariants = coalescingText(pVariants.feed(variants) + pVariants.finish())
        #expect(outVariants == [.text("前中后")])
        #expect(pVariants.warnings == [
            TagParseWarning(rawTag: "</emo : neutral>", reason: .unknownTagType("/emo")),
            TagParseWarning(rawTag: "</cmd:photo>", reason: .unknownTagType("/cmd")),
            TagParseWarning(rawTag: "</emo:>", reason: .unknownTagType("/emo")),
            TagParseWarning(rawTag: "</audio_tag:laugh>", reason: .unknownTagType("/audio_tag")),
        ])

        // 4) 单字符流式切分一致性断言
        for sample in [repro1, paired, variants] {
            var whole = TagParser()
            let expected = coalescingText(whole.feed(sample) + whole.finish())
            let expectedWarnings = whole.warnings

            var streamed = TagParser()
            var actual: [TaggedSegment] = []
            for ch in sample {
                actual.append(contentsOf: streamed.feed(String(ch)))
            }
            actual.append(contentsOf: streamed.finish())

            #expect(coalescingText(actual) == expected)
            #expect(streamed.warnings == expectedWarnings)
        }
    }

    @Test("容错 4：已知标签缺冒号畸形（<act>nod> / <act>leanBack> / <emo>playful> / <act>unknownAct> / <act>你好）与逐字流式一致")
    func malformedKnownKindWithoutColonRecoveryAndStripping() {
        // 1) 真机复现 1：句中 <act>nod> 自动恢复为 .action(.nod)，不进入 .text
        let repro1 = "<user:neutral><emo:genty>好呀，我给你讲个故事。<act>nod><emo:playful>从前有只小瓜"
        var p1 = TagParser()
        let out1 = p1.feed(repro1) + p1.finish()
        #expect(out1 == [
            .text("好呀，我给你讲个故事。"),
            .action(.nod),
            .emotion(.playful),
            .text("从前有只小瓜"),
        ])
        #expect(p1.warnings == [
            TagParseWarning(rawTag: "<user:neutral>", reason: .unknownUserEmotion("neutral")),
            TagParseWarning(rawTag: "<emo:genty>", reason: .unknownEmotion("genty")),
        ])

        // 2) 真机复现 2：句尾 <act>leanBack> 自动恢复，并经 SentenceSplitter 进入 trailingActions、不进入 .text
        let repro2 = "<user:neutral><emo:genty>我在呢，别烦我嘛。<act>leanBack>"
        var p2 = TagParser()
        let out2 = p2.feed(repro2) + p2.finish()
        #expect(out2 == [
            .text("我在呢，别烦我嘛。"),
            .action(.leanBack),
        ])
        var splitter = SentenceSplitter(turnID: UUID())
        var sentences: [Sentence] = []
        for seg in out2 {
            sentences.append(contentsOf: splitter.feed(seg))
        }
        sentences.append(contentsOf: splitter.finish())
        #expect(sentences.map(\.text) == ["我在呢，别烦我嘛。"])
        #expect(splitter.trailingActions == [.leanBack])

        // 3) <emo>playful> / <act>unknownAct> / <act>你好 / <act><emo:happy>嗨 / 尾残 <act>abc
        let mixed = "<emo>playful>嘿<act>unknownAct>哈<act>你好<act><emo:happy>嗨<act>abc"
        var pMixed = TagParser()
        let outMixed = coalescingText(pMixed.feed(mixed) + pMixed.finish())
        #expect(outMixed == [
            .emotion(.playful),
            .text("嘿哈你好"),
            .emotion(.happy),
            .text("嗨abc"),
        ])
        #expect(pMixed.warnings == [
            TagParseWarning(rawTag: "<act>unknownAct>", reason: .unknownAction("unknownAct")),
            TagParseWarning(rawTag: "<act>", reason: .unknownTagType("act")),
            TagParseWarning(rawTag: "<act>", reason: .unknownTagType("act")),
            TagParseWarning(rawTag: "<act>", reason: .unknownTagType("act")),
        ])

        // 4) 空值闭合 <act>> 与超 maxTagLength 未闭合畸形（静默剥离 <act>、保留正文且逐字流式一致）
        let edgeMalformed = "前<act>>中<act>abcdefghijklmnopqrstuvwxyz后"
        var pEdge = TagParser()
        let outEdge = coalescingText(pEdge.feed(edgeMalformed) + pEdge.finish())
        #expect(outEdge == [.text("前>中abcdefghijklmnopqrstuvwxyz后")])
        #expect(pEdge.warnings == [
            TagParseWarning(rawTag: "<act>", reason: .unknownTagType("act")),
            TagParseWarning(rawTag: "<act>", reason: .unknownTagType("act")),
        ])

        // 5) 单字符流式切分一致性断言（覆盖 repro1 / repro2 / mixed / edgeMalformed）
        for sample in [repro1, repro2, mixed, edgeMalformed] {
            var whole = TagParser()
            let expected = coalescingText(whole.feed(sample) + whole.finish())
            let expectedWarnings = whole.warnings

            var streamed = TagParser()
            var actual: [TaggedSegment] = []
            for ch in sample {
                actual.append(contentsOf: streamed.feed(String(ch)))
            }
            actual.append(contentsOf: streamed.finish())

            #expect(coalescingText(actual) == expected)
            #expect(streamed.warnings == expectedWarnings)
        }
    }
}
