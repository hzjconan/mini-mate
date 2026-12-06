# 004 M3 Phase 6 / US4 — 记忆管理（T041–T042）执行单

- **状态**：已完成（已验收收口）
- **Git 基线**：`main` @ `ca20b24`
- **关键基线**：Swift 6.2（`Package.swift` `swift-tools-version: 6.2`，严格并发检查）、iOS 26+ / macOS 26+、SwiftData（`CloudKitDatabase.none`）、Swift Testing（当前 `MMMemoryTests` 基线 38 tests / 7 suites；全量基线 505 tests / 52 suites）、Xcode `objectVersion = 77`（`App/MiniMate/` 文件系统同步组）
- **拍板决议摘要**：用户全按推荐项拍板定稿（`1A 2A 3A`）：1A `MemoryView` 展示按类分组事实及下方「近期会话摘要」分区并支持单独左滑删除（不改 `isSummarized`）；2A 默认展示全部事实（有效在前、过时弱化并附「已过时」标签在后）；3A 引入 `TurnRecorder.invalidate()` 与 `AppComposition` 弱追踪+世代守卫防清空尾写竞态，并新增 `MemoryStore.tableCounts()` 同步展示于 `MemoryView` 与 `#if DEBUG` 调试面板。

> **红线声明**
> - **开发 / Debug 隐私红线**：开发或 debug 期间严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；API Key 只存 iOS Keychain（App）或环境变量（`mm-probe`），严禁写入仓库、日志或测试夹具。
> - **架构与依赖红线**：`MMMemory` 生产依赖仅限 `MMCore`（零第三方依赖）；公开 API 仅返回值拷贝快照，严禁暴露 SwiftData `ModelContext` 或 `@Model` 对象；不得变更四个持久化 `@Model` 的 schema。
> - **只读资产与目录保护**：严禁触碰 `Assets/voice-samples/`、`Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/`、`docs/handoffs/` 历史文件。
> - **流程与提交红线**：设计阶段仅创建本执行单；未经用户明确确认验收，严禁勾选 `specs/004-m3-memory-offline/tasks.md` / `quickstart.md`、严禁 `git commit`、严禁 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `specs/004-m3-memory-offline/tasks.md` Phase 6 / US4（T041–T042），在 App「设置 > 记忆」落地记忆管理页（按类别查看长期事实含过时标记与来源时间、单条滑动删除、二次确认一键清空全部记忆与对话），并打通 `MMMemory` / `AppComposition` / `#if DEBUG` 调试面板的并发安全收口与四表计数验收闭环（SC-008）。
- **选择理由**：004 M3 Phase 1–3（T001–T021，US1 生产记忆链路与真机验收）已全部收口；用户在并列候选（US4 记忆管理 / US3 预置短句 / US2 断网不傻）中选定 US4，紧接 US1 形成“记住 → 查看 → 删除 → 清空”完整隐私闭环。前置依赖（`MemoryStore`、`MemoryFact`、`MemoryMaintenance`、`TurnRecorder`、`AppComposition` 与 `SettingsView`）已逐一核验就绪，无阻断冲突。
- **摸底关键发现**：
  1. **SC-008 摘要漏出风险**：`SessionContextBuilder.swift:44-56` 会同时把「有效 `MemoryFact`」与「最近 2 次 `final` `SessionSummary`」注入新会话。若用户删除了最近 1–2 次会话刚学到的事实（例如“我的猫叫团子”），该会话摘要里仍可能提及“团子”，导致新会话仍能答出并让 SC-008 看似失效。
  2. **清空全部存在异步尾写与状态回写竞态**：离开 `AvatarScreen` 时 `handleScreenDisappear()` 会起未等待的 `Task { await stopConversation() }`（触发 `TurnRecorder.flush()` → `scheduleFinalMemory()`），冷启动也会跑 `recoverMemory()`。若用户立刻进「设置 > 记忆」点清空全部，旧 `TurnRecorder` 可能在 `clear()` 后补写会话或永久触发“保存失败”，且 `scheduleFinalMemory` 捕获 `CancellationError` 后会把 `memoryMaintenanceStatus` 误覆盖成 `"待前台恢复"`。
  3. **既有公开 API 与调试观测缺口**：`MemoryStore.deleteFact(_:)` 与 `clear()` 目前为 `internal`；`MemoryFact` 使用 `isObsolete: Bool` 标记过时（无 `supersededBy` 字段）；`ConversationDebugPanel` 当前仅显示轮次计数和事实/摘要列表，缺少 `ConversationSession` 计数与明确四表记录数，无法直接对应 `quickstart.md §3` 的“调试面板显示各表记录数为 0”。

### 2. 待用户拍板的决策清单

1. **删除事实后对「近期会话摘要」的可控性（防 SC-008 摘要漏出）**
   - **1A（推荐）**：`MemoryView` 以「按类别分组的长期事实（含过时标记与来源时间、左滑删除）」为主体，同时在事实分区下方提供「近期会话摘要」分区支持查看与单条左滑删除（仅删除该 `SessionSummary`，保持 `ConversationSession.isSummarized = true` 以防后台恢复重新抽取）；删除单条事实时不自动级联删除所属会话摘要（避免误删同会话其他主题），并在摘要区脚注明示“若删除事实后最近两次会话摘要仍提及该内容，可在此单独左滑删除”。
   - **1B**：严格按 T041 字面范围，`MemoryView` 仅展示长期事实与「清空全部记忆与对话」，不展示也不允许单条删除 `SessionSummary`；最近 2 次会话摘要里的提及只能等后续新会话顶出或通过清空全部消除。
     *差量：若选 1B，需对下篇 §4.1、§5.1、§5.2、§5.3、§5.5、§6、§7.1 删去 `MemoryStore.deleteSummary(_:)`、`MemoryFactGrouping.sortSummaries(_:)`、`AppComposition.deleteMemorySummary(id:)`、`MemoryView` 的「近期会话摘要」分区及相关单测，并在真机验收 T042 中注明测试对象须取自 2 次以上历史会话的事实或配合清空验证。*

2. **过时事实（`isObsolete == true`）在 `MemoryView` 中的默认展示方式**
   - **2A（推荐）**：默认直接展示全部事实——各类别内「有效事实在前、过时事实在后」（每组内按最近确认时间降序 → 创建时间降序 → ID 升序），过时条目弱化字色并带「已过时」胶囊标签，同样支持左滑删除（删除不复活旧值、过时事实不进入新会话上下文）。一步满足 `spec.md` AS-1“列出全部事实”与 T041“含过时标记”，无需额外切换即可直接核验 US1 过时效果。
   - **2B**：默认仅展示有效事实（`!isObsolete`），在页面内提供「显示已过时事实」开关（默认关闭），开启后再按同规则展示并支持左滑删除。
     *差量：若选 2B，需对下篇 §5.2 `MemoryFactGrouping.group` 增加 `includeObsolete: Bool = true` 参数，§5.5 `MemoryView` 增加 `@State private var showObsolete = false` 与开关控件，并在 §7.1 增加 `includeObsolete: false` 过滤单测。*

3. **「清空全部」并发防竞态与四表计数展示**
   - **3A（推荐）**：为 `TurnRecorder` 增加 `@MainActor public func invalidate()`（同步置位丢弃未提交事件并安全放行 `flush()` 屏障），在 `AppComposition.clearAllMemory()` 中统一按世代守卫取消全部后台整理/恢复任务、失效全部活跃/挂起 `TurnRecorder`、清理 `failedMemoryWriters` 后执行 `memoryStore.clear()`；同时新增 `MemoryStore.tableCounts() -> MemoryTableCounts`（四表精确计数），在 `MemoryView`「数据与管理」区与 `#if DEBUG` `ConversationDebugPanel`「对话保存」区同步展示（Release 仍隐藏调试面板）。
   - **3B**：仅在 `AppComposition.clearAllMemory()` 取消 `memoryMaintenance` 与后台任务，不修改 `TurnRecorder`；四表计数仅在 `#if DEBUG` 调试面板展示，不在 `MemoryView` 展示。
     *差量：若选 3B，需对下篇 §4.1、§5.1、§5.3、§6、§7.1 撤回 `TurnRecorder.invalidate()` 与 `AppComposition.activeRecorders` 追踪，从 `MemoryView` 移除四表数量行（清空按钮仅在 `memoryStore == nil` 时禁用）；风险是快速离开形象页进入设置并立刻清空时存在极窄的尾帧回写/假“保存失败”竞态窗口。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ConversationSession` / `Turn` / `SessionSummary` / `MemoryFact` | `Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift:14-177` | 四个 SwiftData `@Model`；`ConversationSession` 对 `turns`/`summaries` 声明 `.cascade` 级联删除（`L22-23`）；`MemoryFact` 含 `category`/`key`/`content`/`sourceSessionID`/`createdAt`/`lastConfirmedAt`/`isObsolete`（无 `supersededBy`）。**严禁改 schema**。 |
| `MemoryFactSnapshot` / `SummarySnapshot` | `Packages/MiniMateKit/Sources/MMMemory/ContextTypes.swift:4-42` | 公开值拷贝快照（已有 `public let id: UUID`，尚未声明 `Identifiable`）；全仓引用在 `MMMemory`、`MMProbeCore`、`AppComposition`、`ConversationDebugPanel` 与单测，追加 `: Identifiable` 完全向后兼容。 |
| `MemoryStore.deleteFact` / `clear` / `preview` / `memoryFacts` / `memorySummaries` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:138-200` | `deleteFact(_:)`（`L138`）与 `clear()`（`L146`）目前为 `internal` 且仅在 `MemoryFoundationTests.swift:129,132` 调用；`write(_:)`（`L46-57`）统一事务提交、支持 `beforeSave` 故障注入与失败回滚；`commitMemory`（`L222`）在事务内重读 `memoryFacts()`。 |
| `TurnRecorder` | `Packages/MiniMateKit/Sources/MMMemory/TurnRecorder.swift:4-59` | `@MainActor` 串行落盘任务与 `flush()` 屏障；注意内部 `Task { @MainActor in }` **不得强捕获 `self`**（否则破坏 `deinit { input.finish() }` 导致泄漏）；`flush()` 在流终止后调用 `input.yield` 若不检查 `.terminated` 会永久挂起。 |
| `MemoryMaintenance.cancel` / `perform` | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:160-170,220-228` | `cancel()` 递增 `generation`、取消 worker、唤醒所有 waiters 为 `CancellationError` 并清空队列；`perform` 提交前重查 `store.memorySession(id:)`，会话已被删时抛 `.missingSession`。 |
| `SessionContextBuilder.build` | `Packages/MiniMateKit/Sources/MMMemory/SessionContextBuilder.swift:37-56` | 类别优先级固定为 `["profile", "relationship", "preference", "event", "other"]`；事实仅取 `!isObsolete`；摘要取本会话最新 `rolling` + 其他会话最新 2 条 `final`。 |
| `AppComposition` 记忆编排 | `App/MiniMate/AppComposition.swift:31-100,255-300,348-468,504-529` | 持有唯一 `MemoryStore?`、`memoryRevision`、`pendingRecorders`、`failedMemoryWriters`、`memoryMaintenance`、`memoryTasks`、`memoryRecoveryTask`、`memoryBackgroundExpiry` 及 `#if os(iOS)` `memoryBackgroundTaskID`；`scheduleFinalMemory`（`L368-380`）仅校验 `memoryMaintenance === maintenance`，清空时须叠加世代守卫防误覆盖状态。 |
| `SettingsView` | `App/MiniMate/Screens/SettingsView.swift:20-41,117-151` | `@Environment(AppComposition.self)`，使用 `List` 分区、`.onDelete` 滑动删除、`.alert("操作失败", ...)` 与 `SecretRedactor.sanitizedErrorMessage(error)`。 |
| `AvatarScreen` / `AvatarScene` | `App/MiniMate/Screens/AvatarScreen.swift:590-600,848-865` | `handleScreenDisappear()` 异步调用 `stopConversation()`；`L848-865` 为 `#if DEBUG` 记忆桥接区。 |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:370-430` | `#if DEBUG` `savedTurnsSection` 通过 `.task(id: scene.savedMemoryRevision)` 刷新，当前缺四表计数展示。 |
| `MiniMate.xcodeproj` | `App/MiniMate.xcodeproj/project.pbxproj:6,84-86` | `objectVersion = 77` + `fileSystemSynchronizedGroups`，在 `App/MiniMate/Screens/Settings/` 新增 `.swift` 文件自动纳入 target，**无需修改 `project.pbxproj`**。 |

#### 3.2 环境与第三方依赖实测陷阱
- **沙盒内 `swift test` Clang/Swift Module Cache 权限**：在沙盒终端执行 `swift test` 必须携带缓存环境变量与 `--disable-sandbox`（见 §7.2 门禁命令）；常规本机终端可直接 `swift test`。已实测 `MMMemoryTests` 当前基线 38/38 在 0.23 s 通过。
- **Swift 6 `Swift.Clock` 命名冲突**：任何引用 `MMCore` 时钟协议处必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **Swift 6 `TurnRecorder` 严格并发与无循环引用**：`TurnRecorder` 是 `final class ...: Sendable`，其可变失效标记必须封装在独立的 `@MainActor private final class InvalidationState` 中，由 `Task { @MainActor in }` 捕获该状态对象而非 `self`，同时确保 `flush()` 检查 `input.yield(...)` 的 `.terminated` 返回值防 continuation 永久挂起。
- **SwiftData `clear()` 全表清空顺序**：先删除子实体 `SessionSummary` 与 `Turn`，再删除 `ConversationSession` 与 `MemoryFact`（同一 `write` 事务内），既避免级联冲突又清掉任何潜在孤儿记录；必须用内存库和磁盘重开库双测验证 `tableCounts() == (0, 0, 0, 0)`。
- **本任务不引入任何第三方依赖**，已核对 `Package.swift` 无新增依赖或权限需求。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMMemory/ContextTypes.swift` | 修改 | 为 `MemoryFactSnapshot`、`SummarySnapshot` 追加 `Identifiable`；新增 `MemoryTableCounts` 值类型。 |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryFactGrouping.swift` | 新增 | 纯逻辑分类与排序：`MemoryFactCategory`（5 类中文标题与未知类别回退 `.other`）、`MemoryFactGroup`、`MemoryFactGrouping.group(_:)` 与 `sortSummaries(_:)`。 |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift` | 修改 | 公开 `deleteFact(_:)` 与 `clear()`（四表显式同事务删除）；新增公开 `deleteSummary(_:)` 与 `tableCounts()`。 |
| `Packages/MiniMateKit/Sources/MMMemory/TurnRecorder.swift` | 修改 | 新增 `@MainActor public func invalidate()` 同步失效未提交写入并放行 `flush()`；加固 `flush()` 防 `.terminated` 挂起。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 新增 | US4 纯逻辑与持久化确定性单测（分类排序、单删事实、单删摘要不改 `isSummarized`、四表计数与磁盘重开清空、保存失败回滚、`TurnRecorder.invalidate()` 竞态、删除/清空后 `SessionContextBuilder` 回归）。 |
| `App/MiniMate/AppComposition.swift` | 修改 | 支持可选 `memoryStore: MemoryStore? = nil` 预览注入；新增 `MemoryManagementError`、`MemoryManagementSnapshot`、`isMemoryStoreAvailable`、`memoryManagementSnapshot()`、`memoryTableCounts()`、`deleteMemoryFact(id:)`、`deleteMemorySummary(id:)`、`clearAllMemory()`；补齐 `activeRecorders` 弱追踪与 `memoryClearGeneration` 世代守卫。 |
| `App/MiniMate/Screens/Settings/MemoryView.swift` | 新增 | 设置 > 记忆管理页（Debug/Release 均可用）：按类别列出事实（含「已过时」标签与来源/最近确认时间）与左滑删除、近期会话摘要分区与左滑删除、四表统计、二次确认清空全部、不可用与错误弹窗处理及 `#Preview`。 |
| `App/MiniMate/Screens/SettingsView.swift` | 修改 | 在「诊断」分区上方新增「记忆」分区与 `NavigationLink` 入口（附实时事实数量/不可用摘要）。 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 微调 | 在 `#if DEBUG` 区新增 `memoryTableCounts()` 桥接方法（3 行）。 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 微调 | 在 `#if DEBUG` `savedTurnsSection` 增加「各表记录数」行（`会话 / 轮次 / 摘要 / 事实`）并随 `savedMemoryRevision` 刷新与错误重置。 |

#### 4.2 明确不做清单（Non-Goals）
- 严禁修改四个 SwiftData `@Model` 持久化 schema（`Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift`）。
- 严禁修改 `MemoryMaintenance` prompt / 解析逻辑、`FactMerger` 合并规则、`SessionContextBuilder` 预算规则或 `AppComposition.reloadMemoryProvider()` 的现有配置加载逻辑。
- 严禁触碰 US2（离线引擎/意图）、US3（预置短句/垫场）、US5（本地快速指令）或 `MMProbeCore` / `MMProbeCLI`。
- 严禁实现语音指令删记忆（`spec.md` 已明确不支持）、事实编辑/手动新增、搜索或导出功能。
- 严禁在 Release 构建中暴露任何 `#if DEBUG` 记忆调试区块或情绪预算滑块。
- 严禁修改 `App/MiniMate.xcodeproj/project.pbxproj`、`specs/004-m3-memory-offline/tasks.md` 勾选状态或历史执行单。

---

### 5. 精确接口与行为契约

#### 5.1 `MMMemory` 存储与录制契约（`ContextTypes.swift` / `MemoryStore.swift` / `TurnRecorder.swift`）
- **位置与精确签名**：
  - `Packages/MiniMateKit/Sources/MMMemory/ContextTypes.swift`：
    ```swift
    public struct MemoryFactSnapshot: Identifiable, Sendable, Equatable { /* 现有字段与 init 保持不变 */ }
    public struct SummarySnapshot: Identifiable, Sendable, Equatable { /* 现有字段与 init 保持不变 */ }

    public struct MemoryTableCounts: Equatable, Sendable {
        public let sessions: Int
        public let turns: Int
        public let summaries: Int
        public let facts: Int

        public init(sessions: Int, turns: Int, summaries: Int, facts: Int)
        public var isEmpty: Bool { sessions == 0 && turns == 0 && summaries == 0 && facts == 0 }
    }
    ```
  - `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift`：
    ```swift
    public func deleteFact(_ id: UUID) throws
    public func deleteSummary(_ id: UUID) throws
    public func clear() throws
    public func tableCounts() throws -> MemoryTableCounts
    ```
  - `Packages/MiniMateKit/Sources/MMMemory/TurnRecorder.swift`：
    ```swift
    @MainActor
    public func invalidate()
    ```
- **复用与实现约束**：
  - `deleteFact`、`deleteSummary`、`clear` 必须全部经由现有私有 `write(_:)`（`MemoryStore.swift:46-57`）执行，保证 `beforeSave` 钩子、单事务原子提交与失败 `context.rollback()`。
  - `clear()` 在单次 `write` 内按 `SessionSummary` → `Turn` → `ConversationSession` → `MemoryFact` 顺序删除全部记录，确保提交后 `tableCounts() == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0)` 且重开磁盘库仍全为 0。
  - `deleteSummary(_:)` 仅删除匹配 `id` 的 `SessionSummary` 记录，**不得修改**所属 `ConversationSession.isSummarized`、不得删除 `ConversationSession` 或其 `turns`；删除后 `pendingMemorySessionIDs()` 不得重新纳入该会话。
  - `TurnRecorder.invalidate()` 同步将 `invalidation.isInvalidated = true` 并 `input.yield(.invalidate)`；消费循环每轮首要检查 `invalidation.isInvalidated`，一旦为 `true` 则立即丢弃 `pending`、对 `.barrier(waiter)` 执行 `waiter.resume()`、跳过一切 `store` 写入及 `onWriteStatus`/`onCommittedEvent` 回调；`flush()` 检查 `if case .terminated = input.yield(.barrier(waiter)) { waiter.resume() }`。
- **边界与异常口径**：
  - `deleteFact(unknownID)` / `deleteSummary(unknownID)` / 空库 `clear()` 均幂等成功，不抛错、不产生无效脏写。
  - 底层持久化保存失败时：`write(_:)` 执行 `context.rollback()` 并向上抛出原错误，原有记录完整保留，禁止静默吞错。
  - `TurnRecorder.invalidate()` 重复调用幂等；`invalidate()` 后继续 `enqueue(_:)` 与 `flush()` 均安全无写入、不抛错、不挂起。
- **兼容性约束**：
  - 既有 `MemoryFoundationTests`、`MemoryMaintenanceTests`、`SessionContextBuilderTests`、`FactMergerTests`、`MoodTrendTests` 与 `MMProbeCore` 无需改写任何既有断言。

#### 5.2 `MMMemory` 纯逻辑分类与排序契约（`MemoryFactGrouping.swift`）
- **位置与精确签名**：
  ```swift
  public enum MemoryFactCategory: String, CaseIterable, Sendable, Identifiable {
      case profile
      case relationship
      case preference
      case event
      case other

      public var id: String { rawValue }
      public var displayTitle: String // 基本信息 / 人与宠物 / 喜好 / 近期事件 / 其他
      public init(rawCategory: String)
  }

  public struct MemoryFactGroup: Equatable, Sendable, Identifiable {
      public let category: MemoryFactCategory
      public let facts: [MemoryFactSnapshot]
      public var id: MemoryFactCategory { category }
      public init(category: MemoryFactCategory, facts: [MemoryFactSnapshot])
  }

  public enum MemoryFactGrouping {
      public static func group(_ facts: [MemoryFactSnapshot]) -> [MemoryFactGroup]
      public static func sortSummaries(_ summaries: [SummarySnapshot]) -> [SummarySnapshot]
  }
  ```
- **边界与行为口径**：
  - `MemoryFactCategory(rawCategory:)` 先 `.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()`，未匹配 5 个标准值（含空串、未知值）一律归入 `.other`。
  - `group(_:)` 输出严格遵循 `MemoryFactCategory.allCases` 顺序（与 `SessionContextBuilder.swift:37` 一致），**省略空类别**；输入为空数组时返回 `[]`。
  - 类别内排序规则（完全确定性）：
    1. `!lhs.isObsolete` 排在 `rhs.isObsolete` 之前；
    2. 同为有效或同为过时时，`lhs.lastConfirmedAt > rhs.lastConfirmedAt` 优先；
    3. `lastConfirmedAt` 相等时，`lhs.createdAt > rhs.createdAt` 优先；
    4. `createdAt` 仍相等时，`lhs.id.uuidString < rhs.id.uuidString` 优先。
  - `sortSummaries(_:)` 按 `createdAt` 降序、同时间按 `id.uuidString` 升序排列。

#### 5.3 `AppComposition` 记忆管理与防竞态契约（`App/MiniMate/AppComposition.swift`）
- **位置与精确签名**：
  ```swift
  enum MemoryManagementError: LocalizedError, Equatable {
      case storeUnavailable
      var errorDescription: String? { "记忆存储不可用" }
  }

  struct MemoryManagementSnapshot: Equatable {
      let factGroups: [MemoryFactGroup]
      let summaries: [SummarySnapshot]
      let tableCounts: MemoryTableCounts
  }

  // AppComposition.init 新增默认参数（保持零参/既有调用完全兼容）
  @MainActor
  init(
      clock: any MMCore.Clock = SystemClock(),
      credentialStore: any CredentialStore = KeychainCredentialStore(),
      profileStore: (any ProviderProfileStore)? = nil,
      providerRegistry: ProviderRegistry = .makeDefault(),
      memoryStore: MemoryStore? = nil
  )

  // AppComposition 新增方法与只读属性
  var isMemoryStoreAvailable: Bool { memoryStore != nil }
  @MainActor func memoryTableCounts() throws -> MemoryTableCounts
  @MainActor func memoryManagementSnapshot() throws -> MemoryManagementSnapshot
  @MainActor func deleteMemoryFact(id: UUID) throws
  @MainActor func deleteMemorySummary(id: UUID) throws
  @MainActor func clearAllMemory() throws
  ```
- **精确执行序列与并发守卫**：
  - `init` 中若传入非 `nil` `memoryStore`，直接使用该实例（不调用默认磁盘 `MemoryStore()`），否则保留现有 `try MemoryStore()` + `try store.recoverOpenSessions()` 逻辑。
  - `makeConversationEngine` 创建 `TurnRecorder` 时：捕获当前 `let expectedClearGeneration = memoryClearGeneration`，在 `onWriteStatus` 与 `onCommittedEvent` 中先校验 `self.memoryClearGeneration == expectedClearGeneration`；同时清理 `activeRecorders` 中已释放弱引用并登记新的 `WeakRecorder(value: recorder)`。
  - `scheduleFinalMemory(_:)` 捕获 `let expectedClearGeneration = memoryClearGeneration`；所有完成/取消/失败分支更新 `memoryMaintenanceStatus` 前，均须同时满足 `self.memoryClearGeneration == expectedClearGeneration && self.memoryMaintenance === maintenance`。
  - `memoryManagementSnapshot()`：当 `memoryStore == nil` 抛 `MemoryManagementError.storeUnavailable`；否则读取 `memoryFacts()`、`memorySummaries()`、`tableCounts()`，经 `MemoryFactGrouping.group` 与 `MemoryFactGrouping.sortSummaries` 返回快照。
  - `deleteMemoryFact(id:)` / `deleteMemorySummary(id:)`：当 `memoryStore == nil` 抛 `MemoryManagementError.storeUnavailable`；成功删除后 `memoryRevision &+= 1`（失败时原样抛错，不吞错）。
  - `clearAllMemory()` 严格按以下顺序执行：
    1. `guard let memoryStore else { throw MemoryManagementError.storeUnavailable }`
    2. `defer { memoryRevision &+= 1 }`
    3. `memoryClearGeneration &+= 1`
    4. 取消全部后台记忆工作：`memoryRecoveryTask?.cancel(); memoryRecoveryTask = nil; memoryRecoveryToken = nil`；遍历取消 `memoryTasks.values` 并 `memoryTasks.removeAll()`；`memoryBackgroundExpiry?.cancel(); memoryBackgroundExpiry = nil`；`endBackgroundMemoryTaskIfNeeded()`；`memoryMaintenance?.cancel()`。
    5. 失效全部录制器：对 `activeRecorders` 存活实例及 `pendingRecorders` 全部调用 `invalidate()`；清空 `activeRecorders`、`pendingRecorders`、`failedMemoryWriters`。
    6. `try memoryStore.clear()`（若抛错则由 `MemoryStore` 回滚并向上抛出，不进入第 7 步）。
    7. 若 `memoryMaintenance != nil`，更新 `memoryMaintenanceStatus = "已清空记忆"`（未配置记忆模型时保留原提示文案）；`#if DEBUG` 下清空 `memoryContextDiagnostic = ""` 与 `memoryLastCallDiagnostic = ""`。

#### 5.4 `SettingsView` 入口与 `ConversationDebugPanel` 观测契约
- **`App/MiniMate/Screens/SettingsView.swift`**：
  - 在 `ForEach(ProviderRole.allCases)` 与 `Section("诊断")` 之间新增 `Section("记忆")`：
    - `NavigationLink` 指向 `MemoryView()`，主标题严格为 `"记忆"`（与 `spec.md` / `quickstart.md`「设置 > 记忆」一致）。
    - 右侧副文案通过 `composition.memoryTableCounts()` 得出：若存储不可用或读取失败显示 `"不可用"`；否则当 `counts.facts > 0` 显示 `"\(counts.facts) 条事实"`，当 `counts.facts == 0 && !counts.isEmpty` 显示 `"\(counts.turns) 轮对话"`，当 `counts.isEmpty` 显示 `"暂无"`。
    - 通过 `.task(id: composition.memoryRevision)`（及 `.onAppear`）同步刷新该摘要。
- **`App/MiniMate/Screens/AvatarScreen.swift` + `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`（仅 `#if DEBUG`）**：
  - `AvatarScene` 新增 `func memoryTableCounts() throws -> MemoryTableCounts? { try composition?.memoryTableCounts() }`。
  - `ConversationDebugPanel` 在 `.task(id: scene.savedMemoryRevision)` 读取 `memoryTableCounts = try scene.memoryTableCounts()`（异常分支置 `memoryTableCounts = nil`），并在 `savedTurnsSection` 的 `已保存轮次` 上方展示：
    `LabeledContent("各表记录数", value: "会话 \(counts.sessions) · 轮次 \(counts.turns) · 摘要 \(counts.summaries) · 事实 \(counts.facts)")`。

#### 5.5 `MemoryView` UI 与交互契约（`App/MiniMate/Screens/Settings/MemoryView.swift`）
- **注入与刷新**：`@Environment(AppComposition.self) private var composition`，使用 `.task(id: composition.memoryRevision) { reload() }` 自动跟随删除、清空、后台整理完成刷新。
- **页面结构（`List`，`.navigationTitle("记忆")`）**：
  1. **存储不可用 / 读取失败态**：当 `!composition.isMemoryStoreAvailable` 或 `loadError != nil` 时，展示显眼的橙色 `Label` 提示（`"记忆存储不可用"` 或脱敏错误），隐藏清空成功假象并禁用破坏性按钮。
  2. **长期事实分区**：
     - 当 `snapshot.factGroups.isEmpty`：渲染 `Section("长期事实")` → `Text("还没有记住任何长期事实").font(.subheadline).foregroundStyle(.secondary)`。
     - 当非空：`ForEach(snapshot.factGroups)` 为每个类别渲染 `Section("\(group.category.displayTitle)（\(group.facts.count)）")`：
       - `ForEach(group.facts)` 展示每条事实：
         - 主文案：`Text(fact.content)`（有效为 `.primary`，过时为 `.secondary`）；过时时同行或下方附 `"已过时"` 胶囊标签（`.caption2`、`.secondary`、柔灰背景）。
         - 来源时间行（`.caption`，`.secondary`）：
           - 始终显示 `"来源：\(formattedDate(fact.createdAt))"`；
           - 若 `fact.lastConfirmedAt.timeIntervalSince(fact.createdAt) >= 60`，追加 `" · 最近确认：\(formattedDate(fact.lastConfirmedAt))"`。
       - `.onDelete` 调用 `deleteFacts(at: offsets, in: group.facts)`，逐条调用 `try composition.deleteMemoryFact(id: fact.id)`；捕获异常经 `SecretRedactor.sanitizedErrorMessage(error)` 弹出 `.alert("操作失败", ...)` 并 `reload()` 还原真实状态。
  3. **近期会话摘要分区（`Section("近期会话摘要")`）**：
     - 仅当 `!snapshot.summaries.isEmpty` 时展示；每行显示类型胶囊（`"final"` → `"会话摘要"`，`"rolling"` → `"阶段摘要"`，其他原样）、`summary.text`、创建时间 `formattedDate(summary.createdAt)`；支持 `.onDelete` 调用 `try composition.deleteMemorySummary(id: summary.id)`。
     - 分区 footer：`"最近 2 次会话摘要会参与新会话上下文；若删除某条事实后其来源会话摘要仍提及该内容，可在此单独左滑删除。"`
  4. **数据与管理分区（`Section("数据与管理")`）**：
     - 展示 `LabeledContent("本地记录", value: "会话 \(counts.sessions) · 轮次 \(counts.turns) · 摘要 \(counts.summaries) · 事实 \(counts.facts)")`。
     - 破坏性按钮 `Button("清空全部记忆与对话", role: .destructive) { isConfirmingClearAll = true }`，当 `counts.isEmpty` 时 `.disabled(true)`。
- **二次确认与错误处理**：
  - `.alert("清空全部记忆与对话？", isPresented: $isConfirmingClearAll)`：
    - `Button("确认清空", role: .destructive) { clearAll() }`
    - `Button("取消", role: .cancel) {}`
    - Message：`Text("将删除所有本地对话记录、会话摘要和长期事实，此操作不可撤销。")`
  - 任何删除或清空抛出错误时，通过 `.alert("操作失败", ...)` 展示 `SecretRedactor.sanitizedErrorMessage(error)`，并立即 `reload()` 保证视图与磁盘一致。
  - 日期格式化统一复用辅助函数 `date.formatted(date: .numeric, time: .shortened)`，禁止散落重复 `DateFormatter`。
- **预览**：提供 `#Preview` 使用 `try? MemoryStore(inMemory: true)` 注入 `AppComposition(...)`，不得在预览中污染真实磁盘库。

---

### 6. 原子化施工步骤（自底向上，遵循宪章 V 测试先行）

- **Step 1（Test-First 红灯）：新增 US4 纯逻辑与存储测试**
  - 改动文件：`Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift`
  - 改动要点：按 §7.1 测试矩阵完整编写 `MemoryFactGroupingTests`、`MemoryManagementStoreTests`、`TurnRecorderInvalidationTests` 与 `MemoryDeletionContextRegressionTests`。
  - 最小验证命令（预期因符号未实现而编译失败，确认测试先行红灯）：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMMemoryTests
    ```

- **Step 2：实现 `MMMemory` 公开契约与纯逻辑分组**
  - 改动文件：
    - `Packages/MiniMateKit/Sources/MMMemory/ContextTypes.swift`
    - `Packages/MiniMateKit/Sources/MMMemory/MemoryFactGrouping.swift`
    - `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift`
    - `Packages/MiniMateKit/Sources/MMMemory/TurnRecorder.swift`
  - 改动要点：按 §5.1–§5.2 补齐 `Identifiable`、`MemoryTableCounts`、`MemoryFactCategory`/`MemoryFactGroup`/`MemoryFactGrouping`、公开 `deleteFact`/`deleteSummary`/`clear`/`tableCounts` 以及 `TurnRecorder.invalidate()` 与 `flush()` 终止保护。
  - 最小验证命令（预期全部转绿）：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMMemoryTests
    ```

- **Step 3：组合根 `AppComposition` 记忆管理编排与并发收口**
  - 改动文件：`App/MiniMate/AppComposition.swift`
  - 改动要点：按 §5.3 增加 `MemoryManagementError`、`MemoryManagementSnapshot`、可选 `memoryStore` 初始化参数、`activeRecorders`/`memoryClearGeneration` 守卫、`memoryTableCounts()`、`memoryManagementSnapshot()`、`deleteMemoryFact(id:)`、`deleteMemorySummary(id:)`、`clearAllMemory()`。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 4：落地 `MemoryView`、`SettingsView` 入口与 `#if DEBUG` 调试面板四表计数**
  - 改动文件：
    - `App/MiniMate/Screens/Settings/MemoryView.swift`
    - `App/MiniMate/Screens/SettingsView.swift`
    - `App/MiniMate/Screens/AvatarScreen.swift`
    - `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：按 §5.4–§5.5 实现 `MemoryView`、设置页「记忆」分区入口与 Debug 面板「各表记录数」行。
  - 最小验证命令（验证 Debug 与 Release 均无编译错误、无 `#if DEBUG` 泄漏）：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 5：全量单测、静态隐私/红线核查与真机 T042 验收（SC-008）**
  - 改动文件：无代码改动（仅验收执行与记录实测结果）
  - 改动要点：运行 §7.2 全部自动化门禁；完成后先走独立复审闭环，再按以下 T042 真机验收步骤（`specs/004-m3-memory-offline/quickstart.md` 第三节）由用户在真机验证 SC-008：
    1. 前置条件：真机已有至少 1–2 次会话产出的真实长期事实（包含至少 1 条有效事实与 1 条过时事实更佳）。
    2. 打开「设置 > 记忆」，核对事实按中文类别分组展示、带来源时间，过时事实带「已过时」标记，且「近期会话摘要」与「本地记录」四表计数准确。
    3. 左滑删除一条明确事实（例如宠物名/城市/某爱好）；若该事实来自最近 2 次会话且其摘要仍提及该内容，确认可按需同步左滑删除对应摘要或验证行为符合预期。
    4. 返回首页进入「形象」开启新会话，询问刚删除的事实相关问题，确认小瓜回答不知道 / 不再提起（SC-008 前半段）。
    5. 回到「设置 > 记忆」，点击「清空全部记忆与对话」，先点「取消」确认数据零变化；再次点击并点「确认清空」。
    6. 核对「设置 > 记忆」列表为空且四表计数为 `会话 0 · 轮次 0 · 摘要 0 · 事实 0`；在 Debug 构建进入「形象 → 调试面板 → 对话调试面板」，核对「对话保存」区 `各表记录数` 显示 `会话 0 · 轮次 0 · 摘要 0 · 事实 0`、`已保存轮次` 为 `0`；强杀重启 App 后复查四表仍全为 0（SC-008 后半段）。
    7. （推荐）部署 Release 构建验证「设置 > 记忆」在 Release 下正常查看/删除/清空，且对话调试面板不暴露记忆调试区。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 正例 | `MemoryFactGrouping.group` 分类顺序、中英文标题与同组排序 | 5 类顺序严格为 `[.profile, .relationship, .preference, .event, .other]`；中文标题精确匹配；同类别内所有 `!isObsolete` 严格排在 `isObsolete` 之前，组内按 `lastConfirmedAt` 降序 → `createdAt` 降序 → `id.uuidString` 升序；`sortSummaries` 按 `createdAt` 降序 → `id.uuidString` 升序。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 边界 | 空事实列表、仅部分类别、大小写/空白与未知类别归一化 | `group([]) == []`；空类别不出现在输出数组；`" Relationship "` 归入 `.relationship`；`""`、`"unknown"` 归入 `.other`。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 正例 | 公开 `deleteFact` 与 `deleteSummary` 精确语义 | `deleteFact(activeID)` 后 `memoryFacts()` 不含 `activeID`、同 key 过时事实保持 `isObsolete == true` 不复活、`tableCounts().facts` 减 1 且其他表计数不变；`deleteSummary(summaryID)` 后 `memorySummaries()` 不含 `summaryID`、所属 `ConversationSession` 与 `turns` 完整保留、`isSummarized == true` 且 `pendingMemorySessionIDs().isEmpty`。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 正例 + 磁盘重开 | `clear()` 与 `tableCounts()` 全表归零及持久化生效 | 插入 2 会话 + 3 轮次 + 2 摘要（含 `rolling`/`final`）+ 2 事实后，`tableCounts() == MemoryTableCounts(sessions: 2, turns: 3, summaries: 2, facts: 2)` 且 `isEmpty == false`；执行 `clear()` 后 `tableCounts() == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0)` 且 `isEmpty == true`、`preview().count == 0`；**重新打开同一磁盘 URL `MemoryStore(url:)`** 后 `tableCounts()` 仍为全 0。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 边界 + 异常反例 | 幂等删除不存在 ID、空库清空、保存失败全量回滚 | `deleteFact(UUID())`、`deleteSummary(UUID())` 与空库 `clear()` 均不抛错；注入 `store.beforeSave = { throw ... }` 时，`deleteFact`、`deleteSummary`、`clear` 均抛出该错误且 `tableCounts()`、`memoryFacts()`、`memorySummaries()` 保持原值零丢失。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 并发竞态反例 | `TurnRecorder.invalidate()` 阻止滞后/重放事件回写已清空库 | 先用 `beforeSave` 让 `TurnRecorder` 积压未提交 `.sessionStarted`/`.turnFinished`/`.sessionEnded`，随后恢复 `beforeSave = nil`、调用 `recorder.invalidate()` 并 `try store.clear()`；再继续 `enqueue` 新事件并 `try await recorder.flush()`：断言 `flush()` 正常返回不挂起、`store.tableCounts() == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0)` 且 `onWriteStatus`/`onCommittedEvent` 回调计数在 `invalidate()` 后零增长。 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift` | 兼容回归（SC-008 端到端纯逻辑） | 删除单条事实（及可选摘要）与清空全部后 `SessionContextBuilder` 输出验证 | 构造含事实“用户养了一只叫团子的猫”与另一条事实“用户喜欢拿铁”及摘要的 `MemoryStore`；删除“团子”事实后，由 `SessionContextBuilder.build` 产出的 `extraInstructions` 不包含“团子”且保留“拿铁”；再 `clear()` 后，由 `MemoryStore` 读取所有输入交给 `SessionContextBuilder.build` 返回 `extraInstructions == nil` 且 `estimatedTokens[.facts] == 0 && [.summaries] == 0 && [.mood] == 0`。 |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标模块单测（沙盒模式；常规终端可直接 swift test --filter MMMemoryTests）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter MMMemoryTests

# 2. 全量 Swift Package 单测（确保 505+ 既有测试全绿零回归）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. iOS 单模块条件编译（验证 MMMemory 在 iOS 目标下零告警/错误）
cd Packages/MiniMateKit && \
  xcodebuild -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug 与 Release 双构建验证（验证自动同步组收录 MemoryView 及 #if DEBUG 隔离）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 静态红线检查（确保无 bare `any Clock`、无敏感 key 写入、无误改只读文件）
git status
```

---

### 8. 项目附加产出要求
待 T041 实施、独立复审闭环通过且用户在真机完成 T042（SC-008）明确确认验收进入收口时，一并同步以下文档（验收确认前不得提前勾选或提交）：
- `specs/004-m3-memory-offline/tasks.md`：勾选 T041、T042。
- `specs/004-m3-memory-offline/quickstart.md`：勾选验收清单 `SC-008` 并注明真机验收日期与结果。
- `specs/004-m3-memory-offline/research.md`：补充 US4 / SC-008 真机验收实测记录。
- `docs/CODEBASE_MAP.md`：
  - 第 1 节 `App/MiniMate/Screens/` 补充 `Settings/MemoryView` 与 `SettingsView` 记忆入口、`ConversationDebugPanel` 四表记录数；
  - 第 1 节 `Packages/MiniMateKit/Sources/MMMemory/` 补充 `MemoryFactGrouping`、公开 `deleteFact`/`deleteSummary`/`clear`/`tableCounts` 及 `TurnRecorder.invalidate()`。
- `docs/HANDOFF_LEDGER.md`：第 3 节追加 `[004 M3 Phase 6 / US4 记忆管理]` 验收基线与新单测计数（保持总行数 ≤ 100 行）。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、SwiftUI 间距/字号样式微调与注释格式调整（不改变对外契约、交互口径与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件（含 `project.pbxproj` 或 SwiftData `@Model` schema）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽隐私、安全、只读或 `#if DEBUG` 隔离红线；
  5. 实测发现 SwiftData 级联删除、Swift 6 并发或 Xcode 构建的新环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

---

## 独立复审闭环记录

- **闭环结果**：Round 1 一致通过（阻断项 = 0，无未决异议），已回收 `implementer` 与 `reviewer` 节点。
- **实现通道**：隔离单节点 `implementer`（`gemini-4-neon-medium` / Gemini 4 Neon (Medium)，因改动 10 文件触发隔离阈值）。
- **复审档位与通道**：标准档，独立只读单节点 `reviewer`（`gemini-4-neon-high` / Gemini 4 Neon (High)），送审前后整树指纹 `T_CUR = c0584b0414532a9722ab154d3967650d02390b5c` 字节级零修改。
- **每轮问题与处置**：
  - **Round 1**：阻断项 0；2 条低风险非阻断建议留作备忘（`MemoryView.swift:102-110`「已过时」胶囊可补 `.fixedSize()` 防极长文本挤压；`SettingsView.swift:261-265` `#Preview` 可补内存库注入）。
- **最终门禁实测**（实施方与审查员双侧独立实测一致）：
  - `MMMemoryTests`：`45 tests in 11 suites passed`（较基线 38/7 新增 7/4）；
  - 全量 `swift test --disable-sandbox`：8 个测试目标合计 `512 tests in 56 suites passed`（0 failed / 0 skipped）；
  - `xcodebuild -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：`** BUILD SUCCEEDED **`；
  - `MiniMate` iOS Simulator Debug / Release 构建：均 `** BUILD SUCCEEDED **` 且零告警；
  - 待用户真机执行 T042（`specs/004-m3-memory-offline/quickstart.md §3` / SC-008）确认验收。
