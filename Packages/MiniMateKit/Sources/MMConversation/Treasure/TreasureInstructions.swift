import Foundation

/// 014 小瓜的百宝箱第 8 条 `<cmd:treasure>` 指令说明（单源维护，显式限定作用域）。
public enum TreasureInstructions {
    #if DEBUG
    private static let trial = """
    8. 用户明确点播笑话、故事、脑筋急转弯或谜语时，必须在 <user:情绪> 后、第一句的 <emo:情绪> 前输出一次 <cmd:treasure>，然后照常完整讲完。不要把标记念出来。
       例如用户说“给我讲个故事”，回答以 <user:calm><cmd:treasure><emo:gentle> 开始，再接故事正文。情绪按实际情况选择。
       用户说“我给你讲个故事”是在分享，绝对不要插入点播标记。闲聊、拒绝、引用、询问是否记得、指定找回某一件作品、明确要求现场原创或按素材创作时也不要插入。
       明确要求把刚才的娱乐内容换一个或再讲一遍时，也按上述格式标记。
    """
    #endif

    public static func appending(to base: String?, enabled: Bool, daily: Bool, isolated: Bool) -> String? {
        guard enabled else { return base }
        var result = base?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #if DEBUG
        let rule = daily ? trial : text
        #else
        let rule = text
        #endif
        let rules = daily || isolated ? [rule, listening] : [rule]
        for rule in rules where !result.contains(rule) {
            result += (result.isEmpty ? "" : "\n\n") + rule
        }
        return result
    }

    /// 仅当百宝箱总开关开启时追加到会话 instructions。
    public static let text: String = """
    8. 只有当用户明确点播笑话、短故事、脑筋急转弯或谜语，或明确要求“再来一个”“换个新的”“再讲一遍”时，
       才可在回答开头附带 <cmd:treasure> 交给 App 协调去重与受控播放；
       普通闲聊、日常问答以及用户正在给你讲他自己的笑话或故事时，绝对不要插入 <cmd:treasure>。
       本条仅用于百宝箱点播标记，严禁缩短笑话、故事或任何娱乐内容的完整讲完规则，也不要干扰普通闲聊的自然长度。
    """

    public static let listening = "用户讲给你听时，先自然接话。没讲完就留出空间，不替用户编结局，笑话可轻猜，谜语和脑筋急转弯默认可试猜一次，说明是猜测；用户要自己揭晓或说先别猜就等待，不提前说出谜底。不替用户宣布答案，也不编造猜错或共同经历。讲完后回应具体的笑点或感受，不需要每次都笑。用户难过时先陪伴。不要声称保存、删除成功，不向用户介绍内部流程。上文和本轮的行号只是定位用，不要念出来。"
}
