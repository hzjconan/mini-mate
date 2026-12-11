# 012-memory-retention-portability 执行单

- **状态**：已验收收口（2026-12-10）
- **Git 基线**：`main` @ `8c503ab`（前序提交 `04c04a3 docs(memory): spec retention policy and memory archive portability` 已落盘 012 全套规格与契约）
- **关键基线**：Swift 6（strict concurrency）、SwiftPM tools-version 6.2、Swift Testing、iOS 26 / macOS 26；004 生产 SwiftData schema（`ConversationSession`、`Turn`、`SessionSummary`、`MemoryFact`）保持不变，零第三方依赖
- **拍板决议摘要**：用户确认全按推荐项实施（`1A` IM-5 整秒对齐去重、`2A` 本单一次性实施 Phase 2–5 + T020/T021、`3A` 冷启动清理失败不阻断且在 `reloadMemoryProvider()` 后保留诊断提示）

> **红线声明**
> - **开发 / Debug 隐私红线**：严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；导出文件、日志与诊断文案严禁输出记忆内容、对话原文、API Key、厂商名或模型名。
> - **架构与存储红线**：不新增/不修改 SwiftData schema；不引入第三方依赖；不修改对话引擎、上下文组装规则与 004 既有测试预期断言；App 导出路径不得在沙盒内留存临时副本。
> - **流程红线**：设计阶段仅创建/修改本执行单，严禁改动业务代码、测试或配置；未经用户明确确认验收，不得勾选 `specs/012-memory-retention-portability/tasks.md`，不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：落地 `012-memory-retention-portability`（T001–T021），在 004 记忆存储之上补齐**自动保留策略**（`rolling` 随 `final` 清理、全局仅留最新 2 条 `final`、原文仅留 active/pending/最近 3 个本地已结束会话/持有保留 `final` 会话）与**记忆导出 / 合并导入**（`minimate.memory` v1 明文 JSON、严格校验、单事务合并与设置页 UI）。
- **选择理由**：用户明确指令推进 `012-memory-retention-portability`；已核验前置依赖 `004` 已完成且 `spec.md` 顶部 7 项已确认产品决策与 `contracts/memory-retention.md`、`contracts/memory-archive.md` 完全一致（T001 口径无冲突）。
- **摸底关键发现**：
  1. **`RetentionPlan` 级联删除与 `IM-7` 统计联动陷阱**：导入一条比本地 2 条 `final` 更旧的摘要时，其 `mode == "imported"` 占位会话因不满足任何保留条件会被 RT-5 纳入 `deletedSessionIDs` 级联删除，故该摘要**不会**出现在 `deletedSummaryIDs` 中。`importArchive` 统计 `summariesNotRetained` 必须同时检查 `deletedSummaryIDs` 与 `deletedSessionIDs`，否则会漏计为 `0`。
  2. **SwiftData 未 `save()` 事务内关系可见性 + ISO 8601 整秒截断陷阱**：(a) `applyRetentionInTransaction()` 在 `commitMemory` / `importArchive` 的 `write` 闭包内、尚未 `context.save()` 时执行，`retentionSnapshots()` 不能仅依赖 `session.summaries` 反向关系，需直接 fetch `SessionSummary` 按 `session?.id` 归组确保刚插入的摘要可见；(b) 本地 `SessionSummary.createdAt` 含亚秒精度而导出 `.iso8601` 截断到整秒，导出后立即回导本机若用精确 `Date == Date` 会破坏 IM-5 幂等（见决策 1）。
  3. **`AppComposition.init` 诊断状态覆盖**：`AppComposition.init`（`AppComposition.swift:222-240`）在 `recoverOpenSessions()` 之后紧接着调用 `reloadMemoryProvider()`，后者会覆写 `memoryMaintenanceStatus`，冷启动 `applyRetention()` 失败诊断需避免被静默冲掉（见决策 3）。

### 2. 待用户拍板的决策清单

> `spec.md` 顶部 7 项产品决策已于 2026-12-10 冻结，以下仅列代码摸底中发现的 3 项实现口径取舍；下篇正文均已按全部推荐项（`1A 2A 3A`）写成无条件分支终态。

1. **IM-5 导入摘要去重的 `createdAt` 比较精度**
   - **1A（推荐）**：按整秒对齐比较（`Int64(date.timeIntervalSince1970.rounded(.towardZero))` 相等且 `text` 相等即视为重复跳过），与 `JSONEncoder.DateEncodingStrategy.iso8601` 的整秒截断语义一致，确保“本机导出后立即回导本机”严格幂等、不因亚秒差异产生重复摘要。
   - **1B**：严格按 `Date == Date` 精确比较（*差量：若选 1B，需将下篇 §5.4 IM-5 比较改为 `==`，并移除 §7.1 亚秒级本机回导幂等用例*）。
2. **实施拆分粒度**
   - **2A（推荐）**：按本单一次性完成 Phase 2–5（保留策略 + 导出 + 导入 + 设置页 UI）及 T020–T021 自动化门禁与隐私扫描，随后统一交用户按 `quickstart.md` 真机验收（T022）并收口（T023）。改动共 11 个源码/测试文件，高度内聚于 `MMMemory` 与 `MemoryView`。
   - **2B**：拆为两单，先做 US1 保留策略并单独真机验收，再另起执行单做 US2/US3 导出与导入（*差量：若选 2B，下篇裁剪至仅包含 Phase 2–3，`MemoryArchive*` 与导入导出 UI 移出本单*）。
3. **冷启动 `applyRetention()` 失败时的诊断展示**
   - **3A（推荐）**：在 `AppComposition.init` 中 `recoverOpenSessions()` 后执行 `applyRetention()`，若失败不阻断启动、不置空 `memoryStore`，记录失败标记并在 `reloadMemoryProvider()` 之后保留诊断提示（如在 `memoryMaintenanceStatus` 末尾标注 `（启动清理失败，下次整理重试）`），防止被 `reloadMemoryProvider()` 静默覆写。
   - **3B**：直接 `do { try store.applyRetention() } catch { memoryMaintenanceStatus = ... }`，允许随后 `reloadMemoryProvider()` 正常覆盖为待机文案（*差量：若选 3B，简化下篇 §5.5 与 §6 Step 5 中的冷启动失败保留逻辑*）。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ConversationSession` / `SessionSummary` / `MemoryFact` | `Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift:15-136` | `turns`/`summaries` 均为 `@Relationship(deleteRule: .cascade)`；`MemoryFact.sourceSessionID` 为普通 `UUID` 非关系；`mode` 为自由 `String`；**严禁改动模型定义** |
| `MemoryStore.write(_:)` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:46-57` | 单事务封装：仅在 `context.hasChanges` 时调用 `beforeSave?()` 与 `context.save()`，异常自动 `context.rollback()`；新增事务操作必须复用 |
| `MemoryStore.moodSessions()` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:201-206` | 当前 fetch 全部 `ConversationSession`；需改为过滤 `$0.mode != "imported"`；调用方：`AppComposition.swift:769` 与 `MemoryManagementTests.swift:369,383,396,408` |
| `MemoryStore.pendingMemorySessionIDs()` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:213-217` | 判定 `$0.endedAt != nil && !$0.isSummarized && !$0.turns.isEmpty`，RT-1 必须与之完全一致 |
| `MemoryStore.commitMemory(...)` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:218-259` | 在 `kind == "final"` 分支 `session.isSummarized = true`（`:254`）后、闭合 `write` 前调用 `applyRetentionInTransaction()`；`rolling` 分支不触发 |
| `FactMerger` 规范化函数 | `Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift:7-26` | `normalizeExistingKey` / `normalizeValidKey` / `normalizeContent` / 类别白名单当前为 `merge` 内局部函数，需提升为 `internal static` 供 `MemoryArchiveCodec` 与 `MemoryStore.importArchive` 复用 |
| `MemoryFactCategory` | `Packages/MiniMateKit/Sources/MMMemory/MemoryFactGrouping.swift:3-31` | `allCases` 顺序为 `[.profile, .relationship, .preference, .event, .other]`，与导出排序口径一致，可直接复用 |
| `MoodTrend.calculate(sessions:)` | `Packages/MiniMateKit/Sources/MMMemory/MoodTrend.swift:12-18` | 排序为 `endedAt` 降序 → `startedAt` 降序 → `id.uuidString` 升序，取 `.prefix(3)`；RT-4 必须与之一致 |
| `SessionContextBuilder.build(...)` | `Packages/MiniMateKit/Sources/MMMemory/SessionContextBuilder.swift:44-56` | 选择本会话 `rolling` + 其他会话最新 2 条 `final`（每会话一份）；故导入摘要必须每条独立占位会话 |
| `MemoryManagementError` / `MemoryManagementSnapshot` | `App/MiniMate/AppComposition.swift:22-32` | 需扩展 `MemoryManagementError` 以承载归档与导入错误中文文案；`MemoryManagementSnapshot` 新增 `hasExportableMemory: Bool` |
| `AppComposition.init` 冷启动 | `App/MiniMate/AppComposition.swift:218-242` | `:222-223` 创建 `MemoryStore()` 并调用 `recoverOpenSessions()`，随后 `:240` 调用 `reloadMemoryProvider()` |
| `MemoryView` | `App/MiniMate/Screens/Settings/MemoryView.swift:45-93` | `:55` 为「近期会话摘要」脚注；`:61-72` 为「数据与管理」节；`:80-93` 为既有 alert |

#### 3.2 环境与第三方依赖实测陷阱
- **沙盒内 `swift test` Clang Module Cache 权限**：沙盒内运行单测须显式指定缓存目录并带 `--disable-sandbox`：
  `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`
- **Swift 6.4 `Swift.Clock` 命名冲突**：引用 `MMCore` 时钟协议必须显式写 `any MMCore.Clock`。
- **SwiftData 未 `save()` 事务内关系快照**：在 `write` 闭包中 `context.insert(SessionSummary(..., session: session))` 后尚未 `context.save()` 时，直接 fetch `SessionSummary` 按 `summary.session?.id` 归组（而非仅读 `session.summaries`），防止反向关系未即时刷新导致漏算刚插入的摘要。
- **`RetentionPlan` 与 `IM-7` 级联计数的陷阱**：被 RT-3 淘汰的导入摘要会导致其 `mode == "imported"` 占位会话同时被 RT-5 纳入 `deletedSessionIDs`，从而该摘要因“随会话级联删除”而不出现在 `deletedSummaryIDs` 中。`importArchive` 必须按 `deletedSummarySet.contains(item.summaryID) || deletedSessionSet.contains(item.sessionID)` 统计 `summariesNotRetained`。
- **两阶段 JSON 解码**：`MemoryArchiveCodec.decode` 必须先解码轻量 header（`format`、`schemaVersion`）并校验 AV-2，再解码完整 `MemoryArchive`，防止未来 `schemaVersion: 2` 文件因字段变更误报 `.malformed` 而非 `.unsupportedVersion(2)`。
- **SwiftUI `.fileImporter` 大文件内存保护**：在 security-scoped 作用域内先读 `url.resourceValues(forKeys: [.fileSizeKey]).fileSize`，超过 `MemoryArchiveCodec.maxBytes`（1 MB）直接按 `.tooLarge` 拒绝，避免把超大文件载入内存。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryRetentionPolicy.swift` | 新增 | `RetentionSessionSnapshot`、`RetentionSummarySnapshot`、`RetentionPlan`、`MemoryRetentionPolicy`（纯函数 RT-1–RT-8） |
| `Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift` | 修改 | 将 `allowedCategories`、`normalizeExistingKey`、`normalizeValidKey`、`normalizeContent`、`normalizeCategory` 提为 `internal static`，行为零变更 |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryArchive.swift` | 新增 | `MemoryArchive`、`ArchivedFact`、`ArchivedSummary`、`MemoryArchiveError`、`MemoryArchiveCodec`、`MemoryImportResult` |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift` | 修改 | `retentionSnapshots()`、`applyRetentionInTransaction()`、`applyRetention()`、`commitMemory` 接入清理、`moodSessions()` 排除 `"imported"`、`exportArchive(now:)`、`importArchive(_:at:)` |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryRetentionPolicyTests.swift` | 新增 | RT-1–RT-8 全规则与边界单测（先写失败测试） |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryArchiveCodecTests.swift` | 新增 | 编码确定性、隐私字段扫描、AV-1–AV-7 全错误分支与规范化单测（先写失败测试） |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryPortabilityTests.swift` | 新增 | 清理前后一致性、EX-1–EX-4、IM-1–IM-8、往返、亚秒回导幂等、回滚、`moodSessions`/`pending` 隔离单测（先写失败测试） |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift` | 修改 | 增补 `final` 提交触发清理（删同会话 `rolling`、删旧 `final`、级联删旧会话）、`beforeSave` 回滚、`rolling` 不触发清理用例 |
| `App/MiniMate/Screens/Settings/MemoryArchiveDocument.swift` | 新增 | 只读内存 `FileDocument`（`readableContentTypes = [.json]`），供 `.fileExporter` 使用 |
| `App/MiniMate/AppComposition.swift` | 修改 | 冷启动 `applyRetention()`（失败不阻断且保留诊断）、`MemoryManagementError` 扩展、`MemoryManagementSnapshot.hasExportableMemory`、`exportMemoryArchive()`、`importMemoryArchive(_:)` |
| `App/MiniMate/Screens/Settings/MemoryView.swift` | 修改 | UI-1–UI-6：导出/导入行、空数据禁用与提示、明文确认与 `.fileExporter`、`.fileImporter` security-scoped 大小预检与解码、导入确认/结果/错误 alert、摘要节脚注更新 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改**：`Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift`（不改 SwiftData schema）、`SessionContextBuilder.swift`、`MoodTrend.swift`、`MemoryMaintenance.swift`、`TurnRecorder.swift`、任何 `MMConversation` / `MMPhoto` / `MMAvatar` / `MMSecurity` 模块代码、既有单测的预期断言。
- **严禁新增**：第三方依赖、加密/密码机制、覆盖导入模式、原文导出、云同步、沙盒导出临时文件。
- **本阶段不执行**：真机验收（T022，交用户执行）与验收收口（T023 的 `tasks.md` 勾选、`git commit`、`git push`、`HANDOFF_LEDGER.md` 更新，待用户确认验收后再做）。

### 5. 精确接口与行为契约

#### 5.1 `MemoryRetentionPolicy`（`MMMemory/MemoryRetentionPolicy.swift`）
- **精确签名**：
  ```swift
  public struct RetentionSummarySnapshot: Sendable, Equatable {
      public let id: UUID
      public let kind: String
      public let createdAt: Date
      public init(id: UUID, kind: String, createdAt: Date)
  }

  public struct RetentionSessionSnapshot: Sendable, Equatable {
      public let id: UUID
      public let startedAt: Date
      public let endedAt: Date?
      public let mode: String
      public let isSummarized: Bool
      public let turnCount: Int
      public let summaries: [RetentionSummarySnapshot]
      public init(id: UUID, startedAt: Date, endedAt: Date?, mode: String, isSummarized: Bool, turnCount: Int, summaries: [RetentionSummarySnapshot])
  }

  public struct RetentionPlan: Sendable, Equatable {
      public let deletedSessionIDs: [UUID]   // 按 uuidString 升序
      public let deletedSummaryIDs: [UUID]   // 按 uuidString 升序；不含已随会话级联删除的摘要
      public var isEmpty: Bool { deletedSessionIDs.isEmpty && deletedSummaryIDs.isEmpty }
      public init(deletedSessionIDs: [UUID], deletedSummaryIDs: [UUID])
  }

  public struct MemoryRetentionPolicy: Sendable {
      public static let finalSummaryLimit = 2
      public static let recentSessionLimit = 3
      public init()
      public func plan(sessions: [RetentionSessionSnapshot]) -> RetentionPlan
  }
  ```
- **精确算法（RT-1–RT-8）**：
  1. **RT-3 保留 `final`**：收集所有会话下 `kind == "final"` 的 `(sessionID, summary)`，按 `summary.createdAt` 降序、`summary.id.uuidString` 升序排序，取前 `finalSummaryLimit`（2）条，得到 `retainedFinalSummaryIDs` 与其所属 `sessionsHoldingRetainedFinal`。
  2. **RT-4 近期本地会话**：筛选 `mode != "imported" && endedAt != nil` 的会话，按 `endedAt!` 降序、`startedAt` 降序、`id.uuidString` 升序排序，取前 `recentSessionLimit`（3）个，得到 `recentLocalSessionIDs`（空会话 `turnCount == 0` 同样占位）。
  3. **RT-1 & RT-5 会话保留集合**：对每个会话，若满足以下任一条件则保留：
     - active：`endedAt == nil`
     - pending：`endedAt != nil && !isSummarized && turnCount > 0`
     - `recentLocalSessionIDs.contains(id)`
     - `sessionsHoldingRetainedFinal.contains(id)`
     其余会话全部进入 `deletedSessionIDs`（按 `uuidString` 升序）。
  4. **RT-2 & RT-3 & RT-6 独立删除摘要**：仅在**未被删除的会话**中遍历其摘要：
     - `kind == "rolling"` 且 `session.isSummarized == true` → 加入 `deletedSummaryIDs`；
     - `kind == "final"` 且 `!retainedFinalSummaryIDs.contains(summary.id)` → 加入 `deletedSummaryIDs`；
     - 其他 `kind`（含未知 kind）→ 不加入 `deletedSummaryIDs`（RT-6）。
     对 `deletedSummaryIDs` 按 `uuidString` 升序排列返回。

#### 5.2 `FactMerger` 复用抽取（`MMMemory/FactMerger.swift`）
- 抽取为 `internal static` 方法（`FactMerger.merge` 内部直接调用，外部语义零变更）：
  - `static let allowedCategories: Set<String> = ["profile", "relationship", "preference", "event", "other"]`
  - `static func normalizeExistingKey(_ key: String) -> String`
  - `static func normalizeValidKey(_ raw: String) -> String?`
  - `static func normalizeContent(_ raw: String) -> String`
  - `static func normalizeCategory(_ raw: String) -> String`（去首尾空白小写，不在白名单内返回 `"other"`）

#### 5.3 `MemoryArchive` 与 `MemoryArchiveCodec`（`MMMemory/MemoryArchive.swift`）
- **精确签名**：
  ```swift
  public struct MemoryArchive: Sendable, Equatable, Codable {
      public static let format = "minimate.memory"
      public static let currentSchemaVersion = 1
      public let format: String
      public let schemaVersion: Int
      public let exportedAt: Date
      public let facts: [ArchivedFact]
      public let summaries: [ArchivedSummary]
      public init(format: String = MemoryArchive.format, schemaVersion: Int = MemoryArchive.currentSchemaVersion, exportedAt: Date, facts: [ArchivedFact], summaries: [ArchivedSummary])
  }

  public struct ArchivedFact: Sendable, Equatable, Codable {
      public let category: String
      public let key: String
      public let content: String
      public let createdAt: Date
      public let lastConfirmedAt: Date
      public init(category: String, key: String, content: String, createdAt: Date, lastConfirmedAt: Date)
  }

  public struct ArchivedSummary: Sendable, Equatable, Codable {
      public let text: String
      public let createdAt: Date
      public init(text: String, createdAt: Date)
  }

  public enum MemoryArchiveError: Error, Sendable, Equatable {
      case tooLarge
      case malformed
      case unsupportedFormat
      case unsupportedVersion(Int)
      case tooManyItems
      case invalidFact(index: Int)
      case duplicateFactKey(String)
      case invalidSummary(index: Int)
  }

  public struct MemoryImportResult: Sendable, Equatable {
      public var factsInserted: Int
      public var factsUpdated: Int
      public var factsSkipped: Int
      public var summariesInserted: Int
      public var summariesSkipped: Int
      public var summariesNotRetained: Int
      public init(factsInserted: Int = 0, factsUpdated: Int = 0, factsSkipped: Int = 0, summariesInserted: Int = 0, summariesSkipped: Int = 0, summariesNotRetained: Int = 0)
  }

  public enum MemoryArchiveCodec {
      public static let maxBytes = 1_048_576
      public static let maxFacts = 2_000
      public static let maxSummaries = 20
      public static let maxFactContentLength = 500
      public static let maxSummaryTextLength = 200
      public static let earliestAllowedDate = Date(timeIntervalSince1970: 1_577_836_800) // 2020-01-01T00:00:00Z
      public static func encode(_ archive: MemoryArchive) throws -> Data
      public static func decode(_ data: Data, now: Date) throws(MemoryArchiveError) -> MemoryArchive
  }
  ```
- **`encode` 约定**：`JSONEncoder` 设置 `outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]`、`dateEncodingStrategy = .iso8601`。
- **`decode(_:now:)` 严格校验顺序（AV-1–AV-7）**：
  1. **AV-1**：`guard data.count <= maxBytes else { throw .tooLarge }`。
  2. **AV-2（两阶段解码）**：先解码私有 `ArchiveHeader: Decodable { let format: String; let schemaVersion: Int }`（失败 → `.malformed`）；若 `header.format != MemoryArchive.format` → `.unsupportedFormat`；若 `header.schemaVersion < 1 || header.schemaVersion > MemoryArchive.currentSchemaVersion` → `.unsupportedVersion(header.schemaVersion)`。
  3. 解码完整 `MemoryArchive`（`dateDecodingStrategy = .iso8601`，未知额外字段由 `Codable` 自动忽略，满足 AV-7；解码失败 → `.malformed`）。
  4. **AV-6**：`guard raw.facts.count <= maxFacts && raw.summaries.count <= maxSummaries else { throw .tooManyItems }`。
  5. **AV-3 & AV-4**：令 `maxAllowedDate = now.addingTimeInterval(86_400)`；逐项检查 `raw.facts.enumerated()`：
     - `key = FactMerger.normalizeValidKey(fact.key)` 非 nil；
     - `content = FactMerger.normalizeContent(fact.content)` 非空且 `content.count <= maxFactContentLength`；
     - `category = FactMerger.normalizeCategory(fact.category)`；
     - `fact.createdAt >= earliestAllowedDate && fact.createdAt <= maxAllowedDate`；
     - `fact.lastConfirmedAt >= earliestAllowedDate && fact.lastConfirmedAt <= maxAllowedDate`；
     - `fact.createdAt <= fact.lastConfirmedAt`；
     - 任一不满足 → `throw .invalidFact(index: index)`；
     - `seenKeys.insert(key).inserted` 为 `false` → `throw .duplicateFactKey(key)`。
  6. **AV-5**：逐项检查 `raw.summaries.enumerated()`：
     - `text = summary.text.trimmingCharacters(in: .whitespacesAndNewlines)` 非空且 `text.count <= maxSummaryTextLength`；
     - `summary.createdAt >= earliestAllowedDate && summary.createdAt <= maxAllowedDate`；
     - 任一不满足 → `throw .invalidSummary(index: index)`。
  7. 返回规范化后的 `MemoryArchive`（保持规范化后的 `facts` / `summaries`）。

#### 5.4 `MemoryStore` 扩展（`MMMemory/MemoryStore.swift`）
- **保留策略执行**：
  - `private func retentionSnapshots() throws -> [RetentionSessionSnapshot]`：fetch 全部 `ConversationSession` 与全部 `SessionSummary`，按 `summary.session?.id` 归组构造快照（不单独依赖未 save 的 `session.summaries` 反向关系），`turnCount` 取 `session.turns.count`。
  - `@discardableResult func applyRetentionInTransaction() throws -> RetentionPlan`（`internal`，不自行 `save`）：
    1. 计算 `plan = MemoryRetentionPolicy().plan(sessions: try retentionSnapshots())`；
    2. 若 `plan.isEmpty` 直接返回；
    3. 若 `!plan.deletedSummaryIDs.isEmpty`，fetch `SessionSummary` 中 `deletedSummarySet.contains($0.id)` 者逐一 `context.delete($0)`；
    4. 若 `!plan.deletedSessionIDs.isEmpty`，fetch `ConversationSession` 中 `deletedSessionSet.contains($0.id)` 者逐一 `context.delete($0)`（级联删除其 `turns` 与 `summaries`）；
    5. 返回 `plan`。
  - `@discardableResult public func applyRetention() throws -> RetentionPlan`：在 `try write { plan = try applyRetentionInTransaction() }` 内执行。
  - `commitMemory(...)`：在 `if kind == "final"` 分支 `session.isSummarized = true` 之后调用 `_ = try applyRetentionInTransaction()`。
- **`moodSessions()` 修正**：改为 `try context.fetch(FetchDescriptor<ConversationSession>()).filter { $0.mode != "imported" }.map { ... }`。
- **`exportArchive(now: Date) throws -> MemoryArchive`（EX-1–EX-3）**：
  - 读取 `memoryFacts()`：过滤 `!$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`，映射为 `ArchivedFact`（`category` 经 `MemoryFactCategory(rawCategory:).rawValue` 规范化），按 `MemoryFactCategory.allCases` 索引升序 → `FactMerger.normalizeExistingKey(key)` 升序 → `createdAt` 升序 → `content` 升序排列。
  - 读取 `memorySummaries()`：过滤 `$0.kind == "final"`，映射为 `ArchivedSummary`，按 `createdAt` 降序 → `text` 升序排列。
  - 返回 `MemoryArchive(exportedAt: now, facts: ..., summaries: ...)`；只读不写库。
- **`importArchive(_ archive: MemoryArchive, at now: Date) throws -> MemoryImportResult`（IM-1–IM-8）**：
  - 单一 `try write { ... }` 事务内执行：
    1. 生成 `batchID = UUID()`；
    2. **事实合并（IM-1–IM-4）**：fetch 全部 `MemoryFact` 模型，筛选 `!$0.isObsolete` 按 `FactMerger.normalizeExistingKey($0.key)` 分组：
       - 对每条 `archived` 事实，取 `normalizedKey = FactMerger.normalizeExistingKey(archived.key)` 与 `normalizedCategory = FactMerger.normalizeCategory(archived.category)`、`normalizedContent = FactMerger.normalizeContent(archived.content)`；
       - 无本地同 key 有效事实（IM-1）：插入新 `MemoryFact`（新 `UUID()`、`sourceSessionID = batchID`、`isObsolete = false`），`factsInserted += 1`；
       - 本地存在同 key 且 `content == normalizedContent`（IM-2）：若 `archived.lastConfirmedAt > local.lastConfirmedAt`，更新 `local.lastConfirmedAt = archived.lastConfirmedAt` 且 `factsUpdated += 1`，否则 `factsSkipped += 1`；
       - 本地存在同 key 且 `content != normalizedContent`：取本地该 key 有效事实的最大 `lastConfirmedAt`（通常仅 1 条）；若 `archived.lastConfirmedAt > localMaxConfirmedAt`（IM-3），将本地该 key 所有有效事实置 `isObsolete = true`，并按 IM-1 插入新事实，`factsUpdated += 1`；否则（IM-4）跳过，`factsSkipped += 1`。
    3. **摘要合并（IM-5–IM-6）**：fetch 现有 `SessionSummary` 中 `kind == "final"` 者，建立去重集合（按 `text` + 整秒时间戳 `Int64(createdAt.timeIntervalSince1970.rounded(.towardZero))`，见决策 1A）；记录本次新插入的 `insertedSummaries: [(summaryID: UUID, sessionID: UUID)]`：
       - 若命中去重集合（IM-5）→ `summariesSkipped += 1`；
       - 否则（IM-6）：新建占位 `ConversationSession`（`id = UUID()`、`startedAt = summary.createdAt`、`endedAt = summary.createdAt`、`vendor = "import"`、`mode = "imported"`、`isSummarized = true`）并插入 `context`，再在其下插入 `SessionSummary`（`id = UUID()`、`kind = "final"`、`text = summary.text`、`firstTurn = 0`、`lastTurn = 0`、`createdAt = summary.createdAt`）；加入去重集合与 `insertedSummaries`，`summariesInserted += 1`。
    4. **事务内执行保留策略（IM-7）**：`let plan = try applyRetentionInTransaction()`；令 `deletedSummaries = Set(plan.deletedSummaryIDs)`、`deletedSessions = Set(plan.deletedSessionIDs)`；统计 `notRetained = insertedSummaries.filter { deletedSummaries.contains($0.summaryID) || deletedSessions.contains($0.sessionID) }.count`，更新 `summariesInserted -= notRetained`、`summariesNotRetained = notRetained`。
    5. 任一步抛错（含 `beforeSave` 失败）由 `write` 自动 `context.rollback()`（IM-8）。

#### 5.5 App 层接口与 UI 契约（`AppComposition.swift`、`MemoryArchiveDocument.swift`、`MemoryView.swift`）
- **`MemoryManagementError`**（`AppComposition.swift`）：
  ```swift
  enum MemoryManagementError: LocalizedError, Equatable {
      case storeUnavailable
      case archive(MemoryArchiveError)
      case importFailed

      var errorDescription: String? {
          switch self {
          case .storeUnavailable:
              "记忆存储不可用"
          case .archive(.tooLarge):
              "文件过大，不是有效的记忆备份"
          case .archive(.malformed), .archive(.unsupportedFormat):
              "不是小瓜的记忆备份文件"
          case .archive(.unsupportedVersion):
              "这个备份来自更新版本的 App，请先更新 App"
          case .archive(.tooManyItems), .archive(.invalidFact), .archive(.duplicateFactKey), .archive(.invalidSummary):
              "备份文件内容不完整或已损坏"
          case .importFailed:
              "导入失败，现有记忆未改变"
          }
      }
  }
  ```
- **`MemoryManagementSnapshot`**：新增 `let hasExportableMemory: Bool`（`facts.contains { !$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } || summaries.contains { $0.kind == "final" }`）。
- **`AppComposition` 新增入口**：
  - 冷启动（`init`）：`try store.recoverOpenSessions()` 之后运行 `do { try store.applyRetention() } catch { retentionFailedOnLaunch = true }`；在 `reloadMemoryProvider()` 之后若 `retentionFailedOnLaunch == true`，更新 `memoryMaintenanceStatus = "\(memoryMaintenanceStatus)（启动清理失败，下次整理重试）"`（不阻断启动）。
  - `func exportMemoryArchive() throws -> (data: Data, filename: String)`：调用 `memoryStore.exportArchive(now: clock.now)` → `MemoryArchiveCodec.encode(archive)`，文件名按本地日期格式化为 `MiniMate-Memory-yyyy-MM-dd.json`（`Locale(identifier: "en_US_POSIX")`，`TimeZone.current`）。
  - `func importMemoryArchive(_ archive: MemoryArchive) throws -> MemoryImportResult`：调用 `memoryStore.importArchive(archive, at: clock.now)`；失败映射为 `MemoryManagementError.importFailed`；成功后 `memoryRevision &+= 1` 并返回结果。
- **`MemoryArchiveDocument`**（`App/MiniMate/Screens/Settings/MemoryArchiveDocument.swift`）：
  - `struct MemoryArchiveDocument: FileDocument`：`static var readableContentTypes: [UTType] { [.json] }`；持有 `let data: Data`；`init(data: Data)`；`init(configuration:)` 仅读取 `configuration.file.regularFileContents ?? Data()`；`fileWrapper(configuration:)` 返回 `FileWrapper(regularFileWithContents: data)`。
- **`MemoryView`**（UI-1–UI-6）：
  - 「近期会话摘要」脚注改为：`只保留最近 2 次会话摘要，用于新会话衔接；若删除某条事实后摘要仍提及该内容，可在此单独左滑删除。`（UI-6）
  - 「数据与管理」节顺序：本地记录 → 导出记忆（无导出数据时禁用，并展示脚注/副标题“暂无可导出的记忆”）→ 导入记忆 → 清空全部记忆与对话；记忆库不可用或加载失败时导出与导入均禁用（UI-1、EX-4）。
  - 导出流程（UI-2）：点「导出记忆」→ 弹确认 alert（“导出的文件是明文，包含小瓜记住的个人信息。请妥善保管，不要发给他人。”）→ 确认后调用 `composition.exportMemoryArchive()` 构造 `MemoryArchiveDocument` 并置 `isExporting = true` 拉起 `.fileExporter(isPresented:document:contentType:defaultFilename:onCompletion:)`；完成回调分别提示成功 / 失败（取消静默或轻提示，不报错）。
  - 导入流程（UI-3–UI-5）：点「导入记忆」→ 拉起 `.fileImporter(isPresented:allowedContentTypes: [.json])` → `.success(let url)` 内 `startAccessingSecurityScopedResource()` + `defer { stopAccessingSecurityScopedResource() }` → 先检 `fileSize` > `MemoryArchiveCodec.maxBytes` 直接映射 `.archive(.tooLarge)` → 读 `Data` → `MemoryArchiveCodec.decode(data, now: composition.clock.now)` → 失败按 `MemoryManagementError.archive(error).localizedDescription` 弹窗 → 成功暂存 `pendingImportArchive` 弹确认 alert（“文件包含 N 条记忆事实、M 条会话摘要，将与现有记忆合并。”）→ 确认调用 `composition.importMemoryArchive(archive)` → 成功弹结果 alert（“新增 a 条、更新 b 条、跳过 c 条事实；摘要新增 d 条”，当 `summariesNotRetained > 0` 追加“，e 条较旧的摘要因只保留最近 2 条未保存”）。

### 6. 原子化施工步骤（自底向上，Test-First）

- **Step 1：Phase 2 保留策略纯逻辑（T002 → T003）**
  - 改动文件：`MemoryRetentionPolicyTests.swift`（先写失败测试）、`MemoryRetentionPolicy.swift`
  - 改动要点：实现 `RetentionSessionSnapshot` / `RetentionSummarySnapshot` / `RetentionPlan` / `MemoryRetentionPolicy` 并使 RT-1–RT-8 与边界测试全绿。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MemoryRetentionPolicyTests
    ```

- **Step 2：Phase 3 保留策略接入 `MemoryStore` 与 `moodSessions` 过滤（T004、T005、T006、T007）**
  - 改动文件：`MemoryMaintenanceTests.swift`、`MemoryPortabilityTests.swift`（先写失败测试）、`MemoryStore.swift`
  - 改动要点：在 `MemoryStore.swift` 实现 `retentionSnapshots()`、`applyRetentionInTransaction()`、`applyRetention()`；在 `commitMemory(kind: "final")` 中接入清理；`moodSessions()` 排除 `mode == "imported"`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MemoryMaintenanceTests|MemoryPortabilityTests"
    ```

- **Step 3：Phase 4 归档格式与导出（T010 → T011、T012 → T013）**
  - 改动文件：`FactMerger.swift`、`MemoryArchiveCodecTests.swift`（先写失败测试）、`MemoryArchive.swift`、`MemoryPortabilityTests.swift`、`MemoryStore.swift`
  - 改动要点：抽取 `FactMerger` 内部静态规范化工具；实现 `MemoryArchive` 与 `MemoryArchiveCodec`（两阶段解码 + AV-1–AV-7）；实现 `MemoryStore.exportArchive(now:)`（EX-1–EX-3）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MemoryArchiveCodecTests|MemoryPortabilityTests"
    ```

- **Step 4：Phase 5 合并导入（T016 → T017）**
  - 改动文件：`MemoryPortabilityTests.swift`（先写失败测试）、`MemoryStore.swift`
  - 改动要点：实现 `MemoryStore.importArchive(_:at:)`（IM-1–IM-8、整秒对齐去重、`deletedSessionIDs` 联动 `summariesNotRetained`、单事务回滚）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMMemoryTests
    ```

- **Step 5：App 层接线与设置页 UI（T008、T009、T014、T015、T018、T019）**
  - 改动文件：`MemoryArchiveDocument.swift`、`AppComposition.swift`、`MemoryView.swift`
  - 改动要点：冷启动 `applyRetention()` 及诊断保留；`MemoryManagementError` 与 `hasExportableMemory`；`exportMemoryArchive()` / `importMemoryArchive(_:)`；`MemoryView` UI-1–UI-6 全交互。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 6：全量门禁与隐私静态扫描（T020、T021）**
  - 运行 §7.2 全部门禁命令与静态扫描确认零日志泄漏、零临时文件写出。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MemoryRetentionPolicyTests.swift` | 正例/边界 | RT-1–RT-8 全覆盖：恰好 2/3 条 `final`、恰好 3/4 个已结束本地会话、`createdAt` 相同按 `uuidString` 升序决胜、空会话占近期名额、`mode == "imported"` 不占近期名额、旧 pending 保留、active 保留、未知 kind 随所属会话去留、幂等空计划 | 精确断言 `plan.deletedSessionIDs` 与 `plan.deletedSummaryIDs` 等于预期有序 `[UUID]`；确认被删会话的摘要不出现在 `deletedSummaryIDs`；对保留结果二次执行 `plan.isEmpty == true` |
| `MemoryMaintenanceTests.swift` | 集成/回滚 | `final` 提交删除同会话 `rolling`；第 3 条 `final` 提交删除最早 `final`；第 4 个已整理会话提交后最旧会话级联删除；`beforeSave` 抛错全回滚；`rolling` 提交不触发清理 | 精确断言 `memorySummaries()`、`tableCounts()`、`memorySession(id:)` 存在性；回滚后 `facts`/`summaries`/`isSummarized`/`sessions` 与提交前完全相等 |
| `MemoryArchiveCodecTests.swift` | 正例/边界/反例 | 固定 `exportedAt` 两次 `encode` 字节相等；`sortedKeys` 与 ISO 8601 格式；隐私字段名（`vendor`/`sourceSessionID`/`id`/`userText`/`assistantText`）不出现；AV-1（`1_048_577` 字节）→ `.tooLarge`；AV-2 错误 `format` → `.unsupportedFormat`，`schemaVersion = 0` / `2`（含不同 body 结构）→ `.unsupportedVersion`；AV-3 空 key/换行 key/控制字符 key/空 content/501 字 content/`createdAt > lastConfirmedAt`/早于 2020-01-01/晚于 `now + 1d` → `.invalidFact(index:)`；AV-4 规范化后重 key → `.duplicateFactKey`；AV-5 空摘要/201 字摘要/越界日期 → `.invalidSummary(index:)`；AV-6 2001 条事实或 21 条摘要 → `.tooManyItems`；AV-7 未知额外字段忽略 + 规范化（key 小写去空白、content 换行转空格、非法类别 → `"other"`） | 逐一 `#expect(throws: MemoryArchiveError.<exactCase>)`；确定性断言 `data1 == data2`；隐私断言 JSON 字符串不包含禁出键名 |
| `MemoryPortabilityTests.swift` | 一致性/导出 | 清理前后 `SessionContextBuilder.build(currentSessionID: nil)` 与 `MoodTrend.calculate(sessions: store.moodSessions())` 结果相等、事实表不变、二次 `applyRetention()` 返回空计划；EX-1–EX-4（过时事实/空内容/`rolling`/未知 kind 不导出、排序固定、空库空数组） | 精确断言 `beforeContext == afterContext`、`beforeMood == afterMood`、`beforeFacts == afterFacts`；导出数组顺序与内容逐项相等 |
| `MemoryPortabilityTests.swift` | 导入合并/幂等/回滚/隔离 | IM-1 新增（新 UUID、共享批次 `sourceSessionID`）；IM-2 同 key 同内容（导入更新→updated、导入更旧/相等→skipped）；IM-3 同 key 异内容导入更新（旧值 `isObsolete = true` + 新值插入，updated）；IM-4 同 key 异内容导入不更新（含相等→skipped）；IM-5 同 `text` + 同 `createdAt`（含本机亚秒级 `createdAt` 导出后立即回导）→ skipped；IM-6 新占位会话（`mode == "imported"`, `vendor == "import"`, `isSummarized == true`, `turns == 0`, `firstTurn == 0`, `lastTurn == 0`）；IM-7 导入旧摘要计入 `summariesNotRetained` 且对应占位会话已删除；IM-8 `beforeSave` 失败四表与快照全回滚；空库往返；同文件两次导入四表计数不变；导入后 `moodSessions()` 不含占位会话、`pendingMemorySessionIDs()` 不变 | 精确断言 `MemoryImportResult` 全部 6 个计数字段、`tableCounts()`、`memoryFacts()`、`memorySummaries()`、`moodSessions().map(\.id)`、`pendingMemorySessionIDs()` |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标模块单测
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMMemoryTests

# 2. 全量 Swift Package 单元测试
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox

# 3. MMMemory iOS 平台编译验证
cd Packages/MiniMateKit && xcodebuild -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器编译验证
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 隐私与沙盒临时文件静态扫描（T021）
git grep -n -E 'print\(|NSLog|Logger|os_log|temporaryDirectory|FileManager\.default\.createFile|\.write\(to:' -- \
  Packages/MiniMateKit/Sources/MMMemory/MemoryRetentionPolicy.swift \
  Packages/MiniMateKit/Sources/MMMemory/MemoryArchive.swift \
  App/MiniMate/Screens/Settings/MemoryView.swift \
  App/MiniMate/Screens/Settings/MemoryArchiveDocument.swift

# 6. 仓库状态检查
git status
```

### 8. 项目附加产出要求（验收收口时同步，验收前不改）
待用户真机验收（T022）确认收口后，按 T023 一并更新：
- `specs/004-m3-memory-offline/data-model.md` 与 `specs/004-m3-memory-offline/contracts/memory-extraction.md`：补充指向 012 保留策略规则的说明；
- `specs/012-memory-retention-portability/research.md`：追加真机验收记录（SC-002–SC-006）；
- `specs/012-memory-retention-portability/tasks.md` 与 `specs/README.md`：勾选完成项并更新 012 状态；
- `docs/CODEBASE_MAP.md`（`:10` `Settings/MemoryView`、`:25` `MMMemory`、`:108` `AppComposition`）与 `docs/HANDOFF_LEDGER.md`：同步新模块与契约变更。

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、隐私、只读或隔离红线；
  5. 实测发现新的第三方库、SwiftData 或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **复审轮次与档位**：Round 1，标准档（通过，阻断项 = 0）。
- **复审通道与降级说明**：已派发独立只读子代理（`c_5244e396d4519c01`），因云端隔离沙盒无本地仓库文件访问权限，按 `task-review-loop` 降级 2 策略由实施方对照 `reviewer-protocol.md` 与 `checklists.md` 完成 6 类攻击面逐项自查。
- **整树快照与只读核验**：`HEAD = 8c503ab`，`T_CUR = c42f99b3d4acefe429b26fefcc978a9bbce4d0c1`；`MemoryModels.swift`、`tasks.md`、`HANDOFF_LEDGER.md`、`CODEBASE_MAP.md` 均未改动，无提前 commit。
- **发现与处置**：无阻断项；确认 Xcode 工程使用目录同步组（`MemoryArchiveDocument.swift` 自动纳入）、`MoodTrend` 与 RT-4 排序一致、IM-5 整秒对齐在亚秒回导测试下实测幂等、T021 隐私与沙盒临时文件扫描洁净（`PRIVACY_SCAN_CLEAN`）。
- **最终门禁实测**：`MMMemoryTests` 14 suites / 65 tests 全绿；App 相关文件 Swift 6 严格并发 `swiftc -typecheck` 与 `MemoryArchiveDocument.swift` iOS SDK `-typecheck` 均零错零警告；`xcodebuild` 与 `MMPhotoTests`（Metal）受沙盒环境限制，已列本地复验命令交用户随 T022 验收。

