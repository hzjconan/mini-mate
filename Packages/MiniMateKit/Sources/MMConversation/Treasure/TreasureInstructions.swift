import Foundation

/// 014 小瓜的百宝箱第 8 条 `<cmd:treasure>` 指令说明（单源维护，显式限定作用域）。
public enum TreasureInstructions {
    /// 仅当百宝箱总开关开启时追加到会话 instructions。
    public static let text: String = """
    8. 只有当用户明确点播笑话、短故事、脑筋急转弯或谜语，或明确要求“再来一个”“换个新的”“再讲一遍”时，
       才可在回答开头附带 <cmd:treasure> 交给 App 协调去重与受控播放；
       普通闲聊、日常问答以及用户正在给你讲他自己的笑话或故事时，绝对不要插入 <cmd:treasure>。
       本条仅用于百宝箱点播标记，严禁缩短笑话、故事或任何娱乐内容的完整讲完规则，也不要干扰普通闲聊的自然长度。
    """
}
