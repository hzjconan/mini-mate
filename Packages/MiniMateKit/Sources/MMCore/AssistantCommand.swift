/// 模型输出的 App 指令。rawValue 即 `<cmd:...>` 标签值（005 `contracts/command-tag.md`、011 `contracts/song-performance.md`、014 `014-treasure-box`）。
public enum AssistantCommand: String, CaseIterable, Codable, Sendable {
    case photo
    case photoReady
    case photoCancel
    case sing
    case singAgain
    case treasure
    case treasureMention
    case treasureReplay
    case treasureFollow
    case treasureShelf

    public var isTreasure: Bool {
        self == .treasure || self == .treasureMention || self == .treasureReplay || self == .treasureFollow || self == .treasureShelf
    }
}
