# Contract: 记忆导出 / 导入

**Module**: `MMMemory`（格式、校验、合并）+ App（`MemoryView` 交互） | **Feature**: `012-memory-retention-portability`

## 文件格式（schemaVersion 1）

```json
{
  "format": "minimate.memory",
  "schemaVersion": 1,
  "exportedAt": "2026-12-10T08:30:00Z",
  "facts": [
    {
      "category": "relationship",
      "key": "pet.cat.name",
      "content": "用户养了一只叫团子的猫",
      "createdAt": "2026-11-20T10:00:00Z",
      "lastConfirmedAt": "2026-12-01T09:00:00Z"
    }
  ],
  "summaries": [
    {
      "text": "用户聊到最近在准备考试，有点焦虑……",
      "createdAt": "2026-12-09T21:00:00Z"
    }
  ]
}
```

| 项 | 约定 |
|---|---|
| 编码 | UTF-8 JSON；`JSONEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]` |
| 日期 | ISO 8601 UTC，秒精度（`JSONEncoder.DateEncodingStrategy.iso8601`） |
| 不导出的字段 | 本地 `id`、`sourceSessionID`、`isObsolete`（只导出有效事实）、摘要 `kind`（只导出 `final`）、`firstTurn` / `lastTurn`、会话 / 轮次任何字段、厂商 / 模型 / 密钥 / 诊断 |
| 事实顺序 | `category` 按 `profile, relationship, preference, event, other`，再 `key` 升序 |
| 摘要顺序 | `createdAt` 降序，再 `text` 升序 |
| 文件名 | `MiniMate-Memory-<yyyy-MM-dd>.json`（本地日期） |
| UTType | `.json` |

## 接口

```swift
public struct MemoryArchive: Sendable, Equatable, Codable {
    public static let format = "minimate.memory"
    public static let currentSchemaVersion = 1
    public let format: String
    public let schemaVersion: Int
    public let exportedAt: Date
    public let facts: [ArchivedFact]
    public let summaries: [ArchivedSummary]
}
public struct ArchivedFact: Sendable, Equatable, Codable {
    public let category: String, key: String, content: String
    public let createdAt: Date, lastConfirmedAt: Date
}
public struct ArchivedSummary: Sendable, Equatable, Codable {
    public let text: String, createdAt: Date
}

public enum MemoryArchiveError: Error, Sendable, Equatable {
    case tooLarge                       // > 1 MB
    case malformed                      // 非 JSON / 缺字段 / 类型错误
    case unsupportedFormat              // format 不等于 "minimate.memory"
    case unsupportedVersion(Int)        // schemaVersion > current 或 < 1
    case tooManyItems                   // facts > 2000 或 summaries > 20
    case invalidFact(index: Int)
    case duplicateFactKey(String)
    case invalidSummary(index: Int)
}

public enum MemoryArchiveCodec {
    public static let maxBytes = 1_048_576
    public static func encode(_ archive: MemoryArchive) throws -> Data
    /// 解析 + 完整校验 + 规范化（key 小写去空白、content 换行转空格、非法类别 → other）。
    public static func decode(_ data: Data, now: Date) throws(MemoryArchiveError) -> MemoryArchive
}

public struct MemoryImportResult: Sendable, Equatable {
    public var factsInserted: Int, factsUpdated: Int, factsSkipped: Int
    public var summariesInserted: Int, summariesSkipped: Int, summariesNotRetained: Int
}

extension MemoryStore {
    public func exportArchive(now: Date) throws -> MemoryArchive
    public func importArchive(_ archive: MemoryArchive, at now: Date) throws -> MemoryImportResult
}
```

## 校验规则（decode）

| 编号 | 规则 |
|---|---|
| AV-1 | 数据大于 `maxBytes` → `tooLarge`（解析前判断） |
| AV-2 | `format` 不匹配 → `unsupportedFormat`；`schemaVersion` 不在 `1...currentSchemaVersion` → `unsupportedVersion` |
| AV-3 | 事实：规范化后 `key` 非空且不含换行 / 控制字符（同 `FactMerger.normalizeValidKey`）；`content` 规范化后非空且 ≤ 500 字符；`createdAt ≤ lastConfirmedAt`；任一日期不得晚于 `now + 1 天`，不得早于 2020-01-01 → 否则 `invalidFact(index)` |
| AV-4 | 规范化后同一 `key` 出现多次 → `duplicateFactKey` |
| AV-5 | 摘要：去首尾空白后非空且 ≤ 200 字符（与 004 摘要上限一致）；日期范围同 AV-3 → 否则 `invalidSummary(index)` |
| AV-6 | 数量上限：`facts ≤ 2000`、`summaries ≤ 20` → 否则 `tooManyItems` |
| AV-7 | 未知的额外字段忽略（向前兼容同版本的增量字段）；不支持部分导入，任一失败整份拒绝 |

## 导出规则

| 编号 | 规则 |
|---|---|
| EX-1 | 事实取 `memoryFacts()` 中 `isObsolete == false` 且内容去空白后非空者 |
| EX-2 | 摘要取 `memorySummaries()` 中 `kind == "final"` 者（保留策略下最多 2 条）；`rolling`、未知 kind 不导出 |
| EX-3 | 在 MainActor 上一次同步读取完成，得到一致快照；不写库 |
| EX-4 | 事实与摘要都为空时，App 禁用导出按钮 |

## 导入合并规则（单一事务）

本地比较对象只限 `isObsolete == false` 的事实；key 比较使用规范化后的值。

| 编号 | 情况 | 处理 | 计数 |
|---|---|---|---|
| IM-1 | 本地无同 key 有效事实 | 插入：新 `UUID`、导入的 category / key / content / createdAt / lastConfirmedAt、`isObsolete = false`、`sourceSessionID = 本次导入批次 UUID` | factsInserted |
| IM-2 | 本地有同 key 且 content 相同 | `lastConfirmedAt = max(本地, 导入)`；有变化计 updated，否则计 skipped | factsUpdated / factsSkipped |
| IM-3 | 本地有同 key 且 content 不同，导入 `lastConfirmedAt` 严格更新 | 本地旧值 `isObsolete = true`；按 IM-1 插入导入值 | factsUpdated |
| IM-4 | 本地有同 key 且 content 不同，导入不更新（含相等） | 保留本地，跳过导入值 | factsSkipped |
| IM-5 | 导入摘要与本地任一 `final` 的 `text` 与 `createdAt` 都相同 | 跳过 | summariesSkipped |
| IM-6 | 其余导入摘要 | 每条新建一个占位会话：`id` 新 `UUID`、`startedAt = endedAt = summary.createdAt`、`vendor = "import"`、`mode = "imported"`、`isSummarized = true`、无轮次；在其下插入 `kind = "final"`、`firstTurn = 0`、`lastTurn = 0` 的摘要 | summariesInserted |
| IM-7 | 写入后 | 同一事务内执行保留策略（`memory-retention.md`）；被策略删除的、本次刚插入的摘要从 inserted 移到 `summariesNotRetained` | summariesNotRetained |
| IM-8 | 任一步失败 | 整个事务回滚，抛错；四表计数不变 | — |

幂等性：同一文件第二次导入时，事实全部命中 IM-2（无变化 → skipped），摘要命中 IM-5 或已被保留策略移除后再插入又被移除（计 notRetained，最终库不变）。

## 与其他记忆路径的关系

- `moodSessions()` MUST 排除 `mode == "imported"` 会话；`pendingMemorySessionIDs()` 因 `isSummarized == true` 自然排除。
- `SessionContextBuilder` 不区分导入摘要与本地摘要，按 004 C-3 选择。
- `MemoryStore` 为 `@MainActor`，导入 / 导出均为同步 MainActor 调用，与 `MemoryMaintenance` 的提交事务天然串行；无需取消维护任务，也不改 `memoryClearGeneration`。
- 导入成功后 App 递增 `memoryRevision` 刷新界面；进行中的会话上下文不立即替换，下次建立会话或会话重建时生效。

## App 交互（`MemoryView` > 数据与管理）

| 编号 | 规则 |
|---|---|
| UI-1 | 新增「导出记忆」「导入记忆」两行，位于「本地记录」之后、「清空全部记忆与对话」之前；记忆库不可用或加载失败时两者禁用 |
| UI-2 | 导出：先弹确认 alert（“导出的文件是明文，包含小瓜记住的个人信息。请妥善保管，不要发给他人。”），确认后调用 `.fileExporter`，文档为内存 `FileDocument`，不写沙盒临时文件；成功 / 取消 / 失败分别提示 |
| UI-3 | 导入：`.fileImporter(allowedContentTypes: [.json])`；读取时使用 security-scoped 访问并在读取后立即释放；解析失败按 `MemoryArchiveError` 映射中文提示 |
| UI-4 | 解析成功后弹确认 alert：“文件包含 N 条记忆事实、M 条会话摘要，将与现有记忆合并。” → 确认后调用 `importArchive`；取消不写库 |
| UI-5 | 导入结果 alert：“新增 a 条、更新 b 条、跳过 c 条事实；摘要新增 d 条”，`summariesNotRetained > 0` 时追加“e 条较旧的摘要因只保留最近 2 条未保存” |
| UI-6 | “近期会话摘要”节脚注改为：“只保留最近 2 次会话摘要，用于新会话衔接；若删除某条事实后摘要仍提及该内容，可在此单独左滑删除。” |

### 错误提示映射

| 错误 | 提示 |
|---|---|
| tooLarge | 文件过大，不是有效的记忆备份 |
| malformed / unsupportedFormat | 不是小瓜的记忆备份文件 |
| unsupportedVersion | 这个备份来自更新版本的 App，请先更新 App |
| tooManyItems / invalidFact / duplicateFactKey / invalidSummary | 备份文件内容不完整或已损坏 |
| 写库失败 | 导入失败，现有记忆未改变 |

## 测试要求

- AV-1–AV-7、EX-1–EX-4、IM-1–IM-8 每条至少一个用例。
- 往返：`exportArchive` → `encode` → `decode` → `importArchive` 到空库，有效事实（category / key / content / 日期）与 `final` 摘要文本一致。
- 确定性：同数据两次 `encode`（固定 `exportedAt`）字节相等。
- 隐私：导出 JSON 不含 `vendor`、`sourceSessionID`、`id`、`userText`、`assistantText` 字段名。
- 回滚：注入 `beforeSave` 失败，导入后四表计数与快照不变。
- 并发口径：导入后 `moodSessions()` 不含占位会话、`pendingMemorySessionIDs()` 不变。
