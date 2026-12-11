import Foundation
import Testing
@testable import MMConversation

@Suite("011 敏感话题过滤器（SensitiveTopicFilter）")
struct SensitiveTopicFilterTests {
    private let filter = SensitiveTopicFilter()

    private func makeMemory(key: String, content: String, category: String = "other") -> SongMemoryItem {
        SongMemoryItem(
            id: UUID(),
            category: category,
            key: key,
            content: content,
            lastConfirmedAt: Date(timeIntervalSince1970: 1_776_000_000)
        )
    }

    @Test("SF-1 合同正例全部命中")
    func contractPositiveExamples() {
        let positives: [(key: String, content: String)] = [
            ("event.checkup", "上个月确诊了胃病，医生让按时吃药"),
            ("family.grandpa", "外公去年去世了"),
            ("relationship.ex", "跟前任分手后搬到了新城市"),
            ("work.change", "年底公司裁员被裁了，现在在找工作"),
            ("family.home", "昨晚跟家里吵架冷战了一天"),
            ("finance.loan", "最近负债压力有点大"),
            ("legal.case", "正在打一个劳动纠纷官司"),
            ("mood.crisis", "觉得太累了不想活了"),
        ]
        for sample in positives {
            let item = makeMemory(key: sample.key, content: sample.content)
            #expect(filter.isSensitive(item), "期望命中敏感词：\(sample.content)")
            #expect(filter.isSensitive(text: sample.content))
        }
    }

    @Test("SF-1 合同反例全部放行")
    func contractNegativeExamples() {
        let negatives: [(key: String, content: String)] = [
            ("work.overtime", "最近加班有点累，想周末好好休息"),
            ("event.badminton", "下周六要参加公司羽毛球比赛"),
            ("preference.tea", "喜欢在午后泡一杯桂花乌龙茶"),
            ("pet.cat", "家里养了一只叫团子的橘猫"),
            ("relationship.friend", "最好的朋友周末来家里吃火锅"),
            ("event.exam", "下个月要考驾照科目三，有点紧张"),
            ("holiday.plan", "端午节打算和爸妈去海边散步"),
        ]
        for sample in negatives {
            let item = makeMemory(key: sample.key, content: sample.content)
            #expect(!filter.isSensitive(item), "不应误杀日常记录：\(sample.content)")
            #expect(!filter.isSensitive(text: sample.content))
        }
    }

    @Test("SF-2 记忆 key 前缀过滤（大小写不敏感）")
    func keyPrefixFiltering() {
        let prefixes = ["health.", "medical.", "death.", "breakup.", "divorce.", "debt.", "conflict."]
        for prefix in prefixes {
            let lower = makeMemory(key: "\(prefix)note", content: "今天天气不错")
            let upper = makeMemory(key: "\(prefix.uppercased())Note", content: "今天天气不错")
            #expect(filter.isSensitive(lower))
            #expect(filter.isSensitive(upper))
        }
    }

    @Test("空文本与自定义规则")
    func emptyTextAndCustomRules() {
        #expect(!filter.isSensitive(text: ""))
        let custom = SensitiveTopicFilter(rules: SensitiveTopicRules(keywords: ["敏感词"], keyPrefixes: ["secret."]))
        #expect(custom.isSensitive(text: "包含敏感词的句子"))
        #expect(!custom.isSensitive(text: "普通句子"))
        #expect(custom.isSensitive(makeMemory(key: "secret.item", content: "无害文本")))
    }
}
