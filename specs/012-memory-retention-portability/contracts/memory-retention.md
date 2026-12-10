# Contract: 记忆保留策略

**Module**: `MMMemory` | **Feature**: `012-memory-retention-portability`

## 接口

```swift
/// 纯函数：只依据值快照计算保留结果，不访问 SwiftData。
public struct MemoryRetentionPolicy: Sendable {
    public static let finalSummaryLimit = 2
    public static let recentSessionLimit = 3
    public init()
    public func plan(sessions: [RetentionSessionSnapshot]) -> RetentionPlan
}

public struct RetentionSessionSnapshot: Sendable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public let endedAt: Date?
    public let mode: String              // "online" / "offline" / "imported"
    public let isSummarized: Bool
    public let turnCount: Int
    public let summaries: [RetentionSummarySnapshot]
}

public struct RetentionSummarySnapshot: Sendable, Equatable {
    public let id: UUID
    public let kind: String              // "final" / "rolling" / 未知
    public let createdAt: Date
}

public struct RetentionPlan: Sendable, Equatable {
    public let deletedSessionIDs: [UUID]   // 升序（uuidString）
    public let deletedSummaryIDs: [UUID]   // 升序（uuidString）；不含已随会话级联删除的摘要
}
```

`MemoryStore` 内部方法（`internal`，供 `commitMemory`、`importArchive`、`applyRetention` 在同一 `write` 事务内调用）：

```swift
extension MemoryStore {
    /// 在调用方事务内执行；不自行 save。
    func applyRetentionInTransaction() throws -> RetentionPlan
    /// 冷启动入口：单独事务执行一次。
    @discardableResult public func applyRetention() throws -> RetentionPlan
}
```

## 规则

| 编号 | 规则 |
|---|---|
| RT-1 | **pending**：`endedAt != nil && !isSummarized && turnCount > 0`。**active**：`endedAt == nil`。**local**：`mode != "imported"` |
| RT-2 | 已整理会话（`isSummarized == true`）的 `rolling` 摘要全部删除；未整理会话的 `rolling` 保留 |
| RT-3 | 保留的 `final`：所有会话的 `final` 摘要按 `createdAt` 降序、`id.uuidString` 升序排序后取前 `finalSummaryLimit` 条；其余 `final` 删除 |
| RT-4 | 近期会话：local 且已结束的会话按 `endedAt` 降序、`startedAt` 降序、`id.uuidString` 升序（与 `MoodTrend.calculate` 相同）取前 `recentSessionLimit` 个；空会话也占名额 |
| RT-5 | 会话保留集合 = active ∪ pending ∪ 近期会话 ∪ 持有保留中 `final` 的会话；不在集合中的会话整体删除（级联其轮次与摘要） |
| RT-6 | 未知 `kind` 的摘要：随所属会话的去留处理，不单独删除 |
| RT-7 | 长期事实不读不写 |
| RT-8 | 确定性：相同输入 MUST 产生相同 `RetentionPlan`；输出 ID 数组按 `uuidString` 升序；对已满足策略的数据再次执行结果为空计划（幂等） |

## 执行时机

| 时机 | 事务 | 说明 |
|---|---|---|
| `commitMemory(kind: "final")` | 与摘要写入、事实合并、`isSummarized = true` 同一事务 | 先写 `final` 并置 `isSummarized`，再计算并执行计划；任一步失败全部回滚 |
| `commitMemory(kind: "rolling")` | 不执行 | `rolling` 只更新摘要 |
| `importArchive` | 与导入写入同一事务 | 见 `memory-archive.md` IM-7 |
| 冷启动 | 独立事务 | `AppComposition` 在 `MemoryStore()` + `recoverOpenSessions()` 成功后调用 `applyRetention()`；失败只记诊断，不阻断启动 |

## 与既有行为的一致性

- `SessionContextBuilder`（004 C-3）选择“其他会话最新两个 `final`（每会话一份）”与本会话 `rolling`：保留集合覆盖这两类，注入结果不变。
- `MoodTrend`（004）选择最近 3 个已结束会话：RT-4 与其排序一致，且 `moodSessions()` 排除 `mode == "imported"`，情绪趋势不变。
- `pendingMemorySessionIDs()` 不变；pending 会话永不被删除。
- `MemoryMaintenance.perform` 在 LLM 请求期间不持有事务；`final` 提交时如发现会话已被删除，沿用既有 `missingSession` 错误。由于 pending 会话受 RT-5 保护，正常流程不会出现该情况。

## 测试要求

- RT-1 至 RT-8 每条至少一个用例；边界：恰好 2 条 / 3 条 `final`、恰好 3 / 4 个已结束会话、`createdAt` 相同按 ID 决胜、空会话占近期名额、导入占位会话不占近期名额、pending 很旧仍保留、active 会话保留。
- `MemoryStore` 集成：`final` 提交后 `rolling` 被删且旧 `final` 被删；注入 `beforeSave` 失败时摘要、事实、`isSummarized` 与删除全部回滚。
- 一致性：同一数据集清理前后 `SessionContextBuilder.build(currentSessionID: nil)` 与 `MoodTrend.calculate` 结果相等。
