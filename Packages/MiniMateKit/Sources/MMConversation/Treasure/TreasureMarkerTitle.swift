import Foundation

/// 禁讲标记只保存一条短线索。输入限于已播完的句子，不读取预取队列。
public enum TreasureMarkerTitle {
    static let fallback = "未保留内容线索"
    private static let limit = 24

    /// 旧记录可能只剩开场白，显示时保留已有主题，不推测缺失的正文。
    public static func displayTitle(_ saved: String?) -> String {
        guard let saved, !["刚才讲的内容", "这条内容"].contains(saved) else { return fallback }
        let (topic, body) = skipIntroduction(saved)
        return body.isEmpty ? topic ?? fallback : body
    }

    static func make(from spoken: String) -> String? {
        let (topic, body) = skipIntroduction(spoken)
        guard !body.isEmpty else { return topic }

        // 只取铺垫或题面。冒号后紧跟答案、或一句话讲完时，也不能把全文当标题。
        let stop = body.firstIndex { "。！？!?；;\n".contains($0) }
        var setup = String(body[..<(stop ?? body.endIndex)])
        if let reveal = setup.firstMatch(of: /(?:谜底|答案|正确答案)(?:是|为|[:：])/) {
            setup = String(setup[..<reveal.range.lowerBound])
        }
        setup = setup.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        guard !setup.isEmpty, isSafe(setup) else { return topic }
        let hasMore = stop.map { body[body.index(after: $0)...].contains { $0.isLetter || $0.isNumber } } ?? false
        if setup.count >= limit { return String(setup.prefix(limit - 1)) + "…" }
        if hasMore {
            if let stop, "？?".contains(body[stop]) { return setup + "？" }
            return setup
        }
        if let split = setup.firstIndex(where: { "，,：:".contains($0) }),
           setup[..<split].count >= 5 { return String(setup[..<split]) + "…" }
        guard setup.count >= 5 else { return topic }
        return String(setup.prefix(setup.count * 2 / 3)) + "…"
    }

    private static func isSafe(_ text: String) -> Bool {
        !SensitiveTopicFilter().isSensitive(text: text)
            && !ShareDraft.sensitiveContinuation(text)
            && !text.contains(where: { "<>@".contains($0) })
    }

    private static func skipIntroduction(_ text: String) -> (topic: String?, body: String) {
        let separators = CharacterSet(charactersIn: "，,。！!：:～~…").union(.whitespacesAndNewlines)
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var topic: String?
        while !body.isEmpty {
            let end = body.rangeOfCharacter(from: separators)?.lowerBound ?? body.endIndex
            let clause = body[..<end]
            if let intro = clause.wholeMatch(
                of: /(?:那|接下来)?(?:我|小瓜)?(?:再|来)?(?:给你|为你)?(?:讲|说|来|出|分享)一?[个则条段道]?(?:关于)?(.{1,14}的)?(冷笑话|笑话|段子|短故事|小故事|故事|谜语|脑筋急转弯)[吧哦呀]?/
            ) {
                if let subject = intro.1 {
                    let label = String(subject) + intro.2
                    if isSafe(label) { topic = String(label) }
                }
            } else if clause.wholeMatch(of: /好[呀啊的嘞哇啦]?|当然可以|没问题|行[啊呀]?|我来考考你|你听好|听好了/) == nil {
                break
            }
            body = String(body[end...].drop(while: { $0.isWhitespace || $0.isPunctuation || "～~".contains($0) }))
        }
        return (topic, body)
    }
}
