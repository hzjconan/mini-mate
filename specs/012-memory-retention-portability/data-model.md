# Data Model: 记忆保留策略与导出 / 导入

**Feature**: `012-memory-retention-portability`

## 持久化模型

**不新增、不修改 SwiftData 模型**（沿用 004 `data-model.md`）。仅新增字段取值约定：

| 模型 | 字段 | 新取值 | 含义 |
|---|---|---|---|
| `ConversationSession` | `mode` | `"imported"` | 导入摘要的占位会话：无轮次、`isSummarized = true`、`startedAt = endedAt = 摘要 createdAt`、`vendor = "import"` |
| `SessionSummary` | `firstTurn` / `lastTurn` | `0` / `0` | 导入摘要不对应任何本地轮次 |
| `MemoryFact` | `sourceSessionID` | 导入批次 UUID | 一次导入共享一个随机 UUID，不对应任何会话 |

## 保留状态（由规则推导，不存储）

| 状态 | 判定 | 保留 |
|---|---|---|
| active | `endedAt == nil` | 是 |
| pending | `endedAt != nil && !isSummarized && turns 非空` | 是 |
| 近期 | local（`mode != "imported"`）且已结束，按 `MoodTrend` 排序前 3 | 是 |
| 持有保留 `final` | 拥有全局最新 2 条 `final` 之一 | 是 |
| 其他 | — | 整体删除（级联轮次与摘要） |

摘要层面：已整理会话的 `rolling` 删除；全局最新 2 条以外的 `final` 删除。

## 非持久化类型（`MMMemory`）

| 类型 | 用途 | 定义 |
|---|---|---|
| `RetentionSessionSnapshot` / `RetentionSummarySnapshot` | 保留策略输入 | `contracts/memory-retention.md` |
| `RetentionPlan` | 保留策略输出 | 同上 |
| `MemoryRetentionPolicy` | 纯函数计算 | 同上 |
| `MemoryArchive` / `ArchivedFact` / `ArchivedSummary` | 导出文件内存表示 | `contracts/memory-archive.md` |
| `MemoryArchiveCodec` / `MemoryArchiveError` | 编解码与校验 | 同上 |
| `MemoryImportResult` | 导入统计 | 同上 |

## App 层类型

| 类型 | 位置 | 说明 |
|---|---|---|
| `MemoryArchiveDocument: FileDocument` | `App/MiniMate/Screens/Settings/MemoryArchiveDocument.swift` | 只读内存 JSON 文档，`readableContentTypes = [.json]`，供 `.fileExporter` 使用 |
| `MemoryManagementError` | `AppComposition.swift`（既有） | 新增 `.archive(MemoryArchiveError)` 与 `.importFailed` 两个 case 的中文描述 |

## 数据量上限

| 项 | 上限 |
|---|---|
| 导入文件大小 | 1 MB |
| 导入事实数 | 2000 |
| 导入摘要数 | 20 |
| 事实 `content` | 500 字符 |
| 摘要 `text` | 200 字符（同 004） |
