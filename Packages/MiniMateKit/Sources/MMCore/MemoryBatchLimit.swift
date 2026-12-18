import Foundation

/// 同一批的用户原话上限。模型提示、已有事实和助手回答不计入用户字数。
public enum MemoryBatchLimit {
    public static let standard = 6_000
    public static let range = 500...12_000
    public static let step = 500

    public static func normalized(_ value: Int) -> Int {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        return ((clamped + step / 2) / step) * step
    }

    #if DEBUG
    public static let preferenceKey = "debugPanel.conversation.memoryBatchLimit"
    #endif

    public static var current: Int {
        #if DEBUG
        if let configured = UserDefaults.standard.object(forKey: preferenceKey) as? Int {
            return normalized(configured)
        }
        #endif
        return standard
    }
}
