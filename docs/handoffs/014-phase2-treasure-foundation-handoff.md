# 014-treasure-box Phase 2（US4 用户控制与数据基础 · T014–T019）执行单

- **状态**：已验收收口（1A 2A 3A）
- **Git 基线**：`main` @ `e26fd38`
- **关键基线**：Swift 6.4（`swift-tools-version: 6.2` 严格并发）、Xcode 27.0（`27A266a`）、iOS 26+ / macOS 26+、SwiftData（012 既有 4 表：`ConversationSession`、`Turn`、`SessionSummary`、`MemoryFact`）、Swift Testing；前置 T005、T005d（1B）、精简 Phase 1（T007/T008/T013）均已验收
- **拍板决议摘要**：`1A 2A 3A`（全按推荐项定稿：一次交付 Phase 2 T014–T019 且默认关闭自动写入门禁；平坦 Schema 追加 6 张独立百宝箱表 + 单源 RecallPolicy 真值与旧记录升级；总开关走 `UserDefaultsTreasureSettingsStore`，`invitationsAllowed` 与单调 `libraryVersion` 存 `TreasureLibraryState`）

> **红线声明**
> - 完整继承根目录 `AGENTS.md` 与 `.specify/memory/constitution.md` 全部红线：严禁读取/触碰用户真实记忆库、其他模型厂商配置、私人录音（`Assets/voice-samples/`）；严禁把 API Key 写入仓库/日志/夹具；严禁向日志、调试面板、指标或崩溃报告输出百宝箱正文、答案、标题和结构键。
> - 严禁在生产模块（`MMCore`、`MMMemory`、`MMConversation`、`App`）链接或引用 `MMProbeCore`；严禁在功能代码与存储中固化模型 ID、评分阈值（如 `0.85`/`0.15`/`1.0`）、两次调用假设或厂商协议。
> - 遵守 T013 / T019 门禁：本阶段完成数据基础、隔离网关、控制状态机与管理页，**不对用户开放自动收藏写入与自动随机重温**（默认关闭且生产装配 `trigger` 保持安全 `.skip` 守卫，直到后续 Phase 3/4 与 R1/R2/T029 通过）。
> - 设计阶段仅创建/更新本执行单，不改动业务代码、测试或任务追踪文件；未经用户明确确认验收，不勾选 `specs/014-treasure-box/tasks.md`，不 `git commit`，不 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `014-treasure-box` Phase 2（`T014`–`T019`），交付 US4「这个别再讲了」用户控制与数据基础：跨模块 `Sendable` 快照与 K1 能力边界、SwiftData 独立百宝箱表与 012 旧库无损迁移、S1.1 写入前分流隔离网关、FR-10 对话控制与撤销状态机、`AppComposition` 装配与设置页离线管理入口，以及 R4 离线验收。
- **选择理由**：用户明确指令继续推进 Phase 2（且 designer 与 reviewer 在当前会话直接完成）。前置依赖核验结果：Phase 0（T001–T005）、T005d（K1–K5 离线探针）、精简 Phase 1（T007/T008/T013）均已验收；T013 将「独立隔离存储 + 版本/停用/删除/回滚 + `enqueue` 前暂留隔离」列为可推进的隔离开发范围，同时要求未完成 R1/R2 前不启用真实自动收藏与随机重温。Phase 2 本身即 US4 持久化前提与隔离控制层，满足前置约束。
- **摸底关键发现**：
  1. **012 旧库与 `MemoryTableCounts` 兼容边界**：`MemoryStore` 当前以平坦 `Schema([ConversationSession, Turn, SessionSummary, MemoryFact])` 建库；`MemoryTableCounts(sessions:turns:summaries:facts:)` 被 12+ 处既有测试与 `ConversationDebugPanel` 直接构造和等值断言。新增独立百宝箱 `@Model` 须不改动既有 4 表字段/级联链，并以独立 `TreasureTableCounts` 保持 100% 源码与行为兼容。
  2. **0 普通轮会话触发 `MemoryMaintenance.staleSnapshot` 缺口**：现 `AppComposition.swift:1007` 在 `.sessionEnded` 提交后无条件调用 `scheduleFinalMemory(id)`，而 `MemoryMaintenance.swift:176-177` 对 `turns.count == 0` 抛 `staleSnapshot` 导致 UI 误标「待下次前台重试」。引入 S1.1 隔离后纯娱乐会话会出现 0 普通轮，须在 `scheduleFinalMemory` 入口跳过空普通轮会话，落实 S1.1 #3「没有普通内容时不强行创建空的 004 摘要请求」。
  3. **全清后保留「关闭邀请」与单调 `libraryVersion`**：S2 要求 `clearTreasureBox()` 和 `MemoryStore.clear()` 同事务清空停用标记、播放历史、偏好和邀请状态并使内容计数归零，同时**保留用户关闭邀请的选择**。将单例 `TreasureLibraryState`（仅存单调 `libraryVersion` 与 `invitationsAllowed` 偏好）与内容/运行态表解耦，可在单事务内同时实现：清空后内容计数归零、关闭邀请偏好保留、旧版本快照/迟到回调跨重启永久失效、`beforeSave` 失败原子回滚。

### 2. 待用户拍板的决策清单

1. **Phase 2 交付粒度与自动写入门禁**
   - **1A（推荐）**：本单一次交付完整 Phase 2（`T014`–`T019` 全链路：MMCore + MMMemory + S1.1 隔离网关 + MMConversation 控制协调器 + AppComposition 装配 + 设置页「小瓜的百宝箱」管理页 + R4 验收），同时生产装配默认功能开关关闭（`isTreasureBoxEnabled == false`）且默认 `trigger` 为 `.skip` 守卫，严格兑现 T013/T019「不对用户开放自动写入」红线；管理页支持离线查看/管理已有条目。
   - **1B**：拆为两单，先仅做 Phase 2A（`T014`–`T016` 纯包内存储与 S1.1 网关，不改 `MMConversation` 与 `App`），验收后再另起 Phase 2B（`T017`–`T019`）。*差量：若选 1B，需移除下篇 `MMConversation/Treasure/TreasureControlCoordinator.swift`、`TreasureControlTests.swift`、`AppComposition.swift`、`MemoryView.swift`、`TreasureBoxView.swift` 对应契约、Step 5–7 及相关测试项，仅保留 `MMCore`/`MMMemory` 改动与 `TreasureStore`/`TreasureIsolation` 门禁。*

2. **012 旧库迁移方式与已有记录升级策略**
   - **2A（推荐）**：沿用 `MemoryStore` 平坦 `Schema` 追加独立百宝箱 `@Model` 表（不改既有 4 表任何属性与关系），利用 SwiftData 轻量迁移无损打开 012 旧磁盘库，迁移失败直接抛错严禁删库重建；启停真值严格单源（仅存 `recallPolicyRaw` + `policyBeforeDisableRaw`，不维护并行 `blocked` 布尔），旧记录升级通过 `TreasureRecordUpgrade` 与 `upgradeTreasureRecordsIfNeeded(currentStrategyVersion:)` 执行（旧 `blocked == true` → `.disabled` 且 `policyBeforeDisable = nil`；缺有效来源或策略版本不符者自动排除随机池而不篡改用户限制）。
   - **2B**：将 `MemoryStore` 改造为 SwiftData `VersionedSchema`（V1 = 012 四表，V2 = 014 全部表）+ `SchemaMigrationPlan`。*差量：若选 2B，需在 `MMMemory/Models/` 新增 `MemorySchemaV1`/`MemorySchemaV2`/`MemoryMigrationPlan`，将 `MemoryModels.swift` 既有 4 个 `@Model` 迁入 `MemorySchemaV2` 命名空间并重新核对全部既有 `MMMemoryTests`。*

3. **功能开关与邀请关闭偏好的持久化落点**
   - **3A（推荐）**：总开关 `isTreasureBoxEnabled`（默认 `false`）由独立轻量 `UserDefaultsTreasureSettingsStore`（仿 009 `UserDefaultsGreetingStateStore`，带 `InMemoryTreasureSettingsStore` 替身，仅存布尔值，无内容正文）持久化；`invitationsAllowed` 与单调 `libraryVersion` 持久化在 `MemoryStore` 的 `TreasureLibraryState` 单例行中，确保纯 `MMMemoryTests` 下 `clearTreasureBox()` / `MemoryStore.clear()` 即可验证同事务回滚与保留关闭邀请偏好。
   - **3B**：把 `isTreasureBoxEnabled` 也存入 `TreasureLibraryState`，不新增 `UserDefaults` 存储。*差量：若选 3B，需移除 `TreasureSettingsStore` 及其 `UserDefaults`/内存实现，在 `MemoryStore` 新增 `setTreasureBoxEnabled(_:)`，`TreasureBoxView` 读取开关须依赖 `MemoryStore` 可用，且 `clear()` 需在 `TreasureLibraryState` 同时保留两项开关。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点、K1–K5 契约对齐与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `MMCore.Clock` | `Packages/MiniMateKit/Sources/MMCore/MMCore.swift:1-16` | 统一注入 `any MMCore.Clock`（严禁裸写 `any Clock` 冲突 `Swift.Clock`） |
| `ConversationRecordingEvent` / `RecordedTurn` | `Packages/MiniMateKit/Sources/MMCore/ConversationRecordingEvent.swift:3-41` | 对话落盘契约；保持现有枚举与字段 100% 兼容 |
| `ConversationSession` / `Turn` / `SessionSummary` / `MemoryFact` | `Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift:14-177` | 012 既有 4 个 `@Model`；**严禁修改任何字段名、类型或关系** |
| `MemoryStore` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:24-183, 322-496` | `@MainActor` SwiftData 存储；复用 `write(_:)`、`beforeSave` 错误注入点；`clear()`（154-161）须同事务清空百宝箱；`exportArchive`/`importArchive`（322-495）保持 012 v1 纯普通记忆口径 |
| `MemoryTableCounts` | `Packages/MiniMateKit/Sources/MMMemory/ContextTypes.swift:44-60` | 保持 4 字段签名不变，兼容 12+ 处既有测试与调试面板 |
| `TurnRecorder` | `Packages/MiniMateKit/Sources/MMMemory/TurnRecorder.swift:4-87` | 串行入库队列与 `flush()` / `invalidate()`；S1.1 分流网关置于其 `enqueue(_:)` 之前 |
| `MemoryMaintenance` | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:32-228` | FIFO 整理器；仅从 `MemoryStore` 读取已放行的普通轮，不接触未放行草稿或百宝箱表 |
| `SessionContextBuilder` | `Packages/MiniMateKit/Sources/MMMemory/SessionContextBuilder.swift:4-64` | 仅拼装普通 `facts`/`summaries`/`mood`/`recentTurns`，不得携带娱乐正文或隐藏答案 |
| `UserDefaultsGreetingStateStore` | `Packages/MiniMateKit/Sources/MMConversation/GreetingStateStore.swift:22-86` | `OSAllocatedUnfairLock` + 独立 `UserDefaults(suiteName:)` + `InMemory` 替身范式（复用该风格实现 `TreasureSettingsStore`） |
| `AppComposition` | `App/MiniMate/AppComposition.swift:45-50, 147-298, 345-404, 997-1164` | `MemoryStore` 启动恢复/retention、`clearAllMemory()`、`makeConversationEngine()` 的 `onRecordingEvent` 接线（1078-1080）、`scheduleFinalMemory()`（1130-1164） |
| `MemoryView` | `App/MiniMate/Screens/Settings/MemoryView.swift:7-201, 361-381` | 设置 > 记忆管理页；新增「小瓜的百宝箱」入口、更新全清文案与可用态、明示 012 备份限制 |
| `MMProbeCore/TreasurePolicyProbe.swift` | `Packages/MiniMateKit/Sources/MMProbeCore/TreasurePolicyProbe.swift:3-424` | **只读参考**（T005d 探针）；生产目标严禁 import 或依赖 `MMProbeCore` |

#### 3.2 K1–K5 能力替换与宿主约束声明（014 后续执行单必含）
本阶段**不引入云端模型调用或厂商协议**，在 `MMCore` 确立生产级 K1 值类型与可注入函数边界，在 `MMMemory` 落地持久化真值与版本控制，在 `MMConversation` 落地控制/撤销宿主逻辑，在 `AppComposition` 完成保守默认装配。

| 注入点（K1） | 受影响状态与输入边界 | 当前生产实现（Phase 2 保守基线） | 至少一个测试替身（离线确定性） | 宿主不可绕过的限制与副作用边界 | 取消、迟到与迁移行为 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `trigger` 发现 | 输入：已通过 S1.1 封口且合规的用户片段标识、会话/批次/库版本与开关状态；输出：`skip` / `inspect` / `inline(TreasureCandidate)` / `unavailable` | `TreasureCapabilities.disabledBaseline`：恒返回 `.skip`（Phase 2 不对用户开放自动写入） | `ScriptedTrigger`：按场景返回 `.skip` / `.inspect` / `.inline(candidate)` / `.unavailable` | 宿主先验开关、拒收、撤回、版本；禁止把未授权或受限片段送入 `trigger`；`unavailable`/`skip` 静默跳过不切厂商；能力函数无 `MemoryStore`/UI/凭据引用 | 切换实现、关闭开关、清空库或收到「别记」立即递增代际并取消在途任务；迟到返回丢弃 |
| `extract` 提取 | 输入：仅本次获准的用户最终转写切片及临时轮号（带边界、版本、用途）；输出：`[TreasureCandidate]`（零或多条） | Phase 2 保守基线返回空数组 `[]`（仅 `inspect` 触发，当前零调用） | `ScriptedExtractor`：返回完整候选、缺答案/越界伪造原文候选、挂起可取消候选或 `nil` | `inline` 路径提取计数必须为 `0`；宿主强制校验轮号归属、原文必须出自用户最终转写子串、类型必填字段（谜题须有答案、故事须有结局、笑话须有包袱），禁止助手补写正文入库 | 每次 `await` 后复核 `Task.isCancelled`、会话/批次代际、撤回状态与 `libraryVersion`；失败丢弃不污染 004 |
| `assess` 评估 | 输入：已核实来源的 `TreasureCandidate` 与当前策略版本；输出：`TreasureAssessment?`（`allowSave`、建议 `RecallPolicy`、风险标记、证据轮次、策略版本、可选有限分数 `0...1`） | 纯函数 `TreasurePolicyHost.conservativeAssess`（验证必要结构与非风险标记，不固化 0.85/0.15/1.0 阈值） | `ScriptedAssessor`：返回放行、收紧为 `.explicitOnly`、拒绝、越界分数（`NaN`/`1.5`/`-0.1`）或企图放宽用户限制 | 宿主取 `strictestPolicy(用户限制, 评估建议)`，模型只可缩小权限不可放宽；缺证据、风险为真、分数非有限或越界均放弃；不存模型解释或被拒原文 | 策略版本变更不改变已有条目 ID、用户限制与删除结果；缺少新策略证据的旧条目退出自动随机池待复评 |
| `select` 重温 | 输入：宿主按 K3 预过滤后的允许候选 `TreasureCandidateKey` 集合、意图、时间、最近两次交付、可注入样本；输出：`TreasureSelectionProposal` | Phase 2 保守基线返回 `.fresh`（不接入实时点播抢占，留 Phase 3/5） | `ScriptedSelector`：正常返回合法 ID、越权返回未在允许集合/已停用/已删/旧版本 ID、挂起迟到返回 | 宿主先按开关、`RecallPolicy`、安全标记、策略版本、冷却与近两次窗口过滤可见集合；`select` 返回任何不在允许集合或过期的 `(id, revision)` 一律被宿主拒绝（普通点播回 `.fresh`，明确查找回 `.noMatch`） | 表达式前/首音前/提交前复核快照版本与 `RecallPolicy`；停用/删除/关停后旧候选立即作废 |

- **沿用与未变契约**：本阶段不修改 `ConversationEngine`、`RealtimeTextConversationEngine`、`TagParser`、`Persona`、`MemoryArchive` v1 格式或 `MMProbeCore`；沿用 004 `MemoryStore` 事务模型与 012 保留策略。
- **验收覆盖（SC-10 / K4）**：单测必须包含固定时钟/样本/版本下的**逐点替换等价性**（`inspect` 计 1 次提取、`inline` 计 0 次提取、等价建议产出一致结果）、**越权返回拦截**（越界原文、企图放宽策略、返回未授权/过期 ID）、**旧结果迟到丢弃**（挂起 `await` 期间撤回/停用/全清/关闭后恢复）和**禁用降级**（关闭功能后不外发/不写入/不重温，但管理页仍可离线读删改）。

#### 3.3 环境与第三方依赖实测陷阱
- **Swift 6.4 `Swift.Clock` 命名冲突**（已实测）：裸写 `any Clock` 与标准库 `Swift.Clock` 歧义报错 → 所有新增源码与测试必须显式写 `any MMCore.Clock`。
- **SwiftData 未 `save()` 事务反向关系陷阱**（012 实测）：同一 `write { ... }` 事务内尚未 `context.save()` 前，读取父对象 `@Relationship` 数组可能漏算刚插入/删除的子对象 → 查多源链接或级联关联时，直接按 `FetchDescriptor<TreasureDeliverySourceLink>` / `FetchDescriptor<TreasureDeliveryRecord>` 查询，不依赖未保存的反向集合缓存。
- **SwiftData `#Predicate` 限制**：SwiftData 宏 `#Predicate` 不支持在闭包内调用自定义枚举属性、自定义方法或复杂捕获表达式 → `@Model` 持久化字段使用基础标量（`String` rawValue、`UUID`、`Int`、`Int64`、`Bool`、`Date`），predicate 仅比较本地捕获的标量常量（如 `let targetID = id`）。
- **沙盒内 `swift test` Clang/Swift 缓存目录不可写**（已实测）：若在沙盒终端执行 `swift test`，须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- **`App/MiniMate.xcodeproj` objectVersion 77 文件系统同步组**：在 `App/MiniMate/Screens/Settings/` 新增 `TreasureBoxView.swift` 会自动纳入 `MiniMate` target，**严禁手工修改 `project.pbxproj`**。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMCore/Treasure/TreasureTypes.swift` | 新增 | 跨模块 `Sendable` 值快照、枚举（`TreasureKind`/`RecallPolicy`/`TreasureDeliverySource`/`TreasureTier`）、多源引用 `TreasureSourceRef`、版本戳、`TreasureTableCounts`、`TreasureLegacyRecord`、`TreasureStructureKey`（SHA256 归一化键）与 `TreasureSettingsStore` 协议/值快照 |
| `Packages/MiniMateKit/Sources/MMCore/Treasure/TreasureCapabilities.swift` | 新增 | K1–K5 能力输入输出值类型、`TreasureCapabilities` 闭包容器（4 个 `async` 注入点 + `clock` + 可注入样本源）及纯逻辑宿主校验器 `TreasurePolicyHost`（权限交集、来源校验、越权拒绝、迟到版本核验） |
| `Packages/MiniMateKit/Sources/MMMemory/Models/TreasureModels.swift` | 新增 | 6 个独立 SwiftData `@Model`（`TreasureRecord`、`TreasureDeliveryRecord`、`TreasureDeliverySourceLink`、`TreasurePreferenceRecord`、`TreasureInvitationRecord`、`TreasureLibraryState`），不挂在 `ConversationSession` 级联链上 |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift` | 修改 | 在 `Schema` 注册新增 6 个 `@Model`；扩展 `clear()` 同事务清空百宝箱（保留 `invitationsAllowed` 偏好并递增 `libraryVersion`） |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryStore+Treasure.swift` | 新增 | 百宝箱读写、版本冲突检测、重复保存与纠正升级 `revision`、多源播放记录与单一来源删除联动、停用/恢复/改策略、新作提升为长期禁讲标记、90 天冷启动/新增清理、旧记录策略升级、`clearTreasureBox()`、`treasureTableCounts()`、偏好与邀请状态读写 |
| `Packages/MiniMateKit/Sources/MMMemory/TreasureRecordingGate.swift` | 新增 | S1.1 写入前分流隔离网关：`ShareDraft`（上限 12 轮/3000 字、5 分钟空闲超时）、`SealedShareBatch`、单调序列屏障、混合轮可安全分离与不可分整轮隔离、撤回/禁存/功能关闭不回流、崩溃恢复只留已提交普通轮 |
| `Packages/MiniMateKit/Sources/MMMemory/TreasureSettingsStore.swift` | 新增 | `UserDefaultsTreasureSettingsStore`（独立 `UserDefaults(suiteName:)` + `OSAllocatedUnfairLock`）与 `InMemoryTreasureSettingsStore` |
| `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureControlCoordinator.swift` | 新增 | FR-10 对话控制与撤销协调器（`doNotRemember`/`explicitOnly`/`stopTelling`/`forget`）、对象歧义最多 2 线索澄清、迟到回调代际/版本拦截、假存储失败保护（不谎称成功、停用/删除失败本会话保持本地抑制） |
| `Packages/MiniMateKit/Tests/MMMemoryTests/TreasureStoreTests.swift` | 新增 | T014/T015 TDD 单测：012 真实磁盘 SQLite 旧库迁移、损坏库不删库重建、版本冲突、重复保存与纠正、停用/恢复幂等、新作禁讲标记、90 天清理、多源关联与单删、会话级联隔离、删除交错并发、全清保留关闭邀请与 `beforeSave` 失败回滚、旧记录升级 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/TreasureIsolationTests.swift` | 新增 | T016 TDD 单测：S1.1 序列/暂留/封口/超限/5 分钟超时/崩溃恢复、rolling/final 零泄漏、混合轮可分与不可分、功能关闭不回流、0 普通轮不建空摘要、`SessionContextBuilder` 隔离、012 导入导出隔离 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TreasureControlTests.swift` | 新增 | T017 + SC-10 TDD 单测：「别记」「只在点名时讲」「别再讲」「忘掉」、对象歧义、迟到回调、假存储失败不谎称成功、K1 四点独立替换等价性/越权拒绝/挂起撤回/禁用降级 |
| `App/MiniMate/AppComposition.swift` | 修改 | 装配 `TreasureSettingsStore`、`TreasureCapabilities`（保守默认 `.skip`）、启动 90 天清理与记录升级（降级不阻断）、接入 `TreasureRecordingGate`（`onRecordingEvent` → gate → `TurnRecorder.enqueue`）、`scheduleFinalMemory` 跳过 0 普通轮会话、`clearAllMemory` 联动网关/代际失效、提供 `MemoryView`/`TreasureBoxView` 快照与变更方法 |
| `App/MiniMate/Screens/Settings/MemoryView.swift` | 修改 | 增加「小瓜的百宝箱」导航入口；全清按钮支持普通记忆或百宝箱任一非空；更新全清确认文案明示同时清空百宝箱；在导入导出区补充 012 备份不含百宝箱说明 |
| `App/MiniMate/Screens/Settings/TreasureBoxView.swift` | 新增 | 离线可管理的百宝箱设置页：总开关、主动邀请开关、隐私/在线处理/012 备份限制说明、分类筛选、条目列表、新作禁讲标记列表、详情页（答案默认折叠防泄底、切换自动/仅点名、停用与恢复、单删）、二次确认清空百宝箱、失败重试弹窗 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改**：`Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift`（012 既有 4 表）、`MemoryArchive.swift`（012 v1 导出格式）、`MemoryRetentionPolicy.swift`、`ContextTypes.swift` 中的 `MemoryTableCounts` 签名、`MMProbeCore/`、`MMProbeCLI/`、`RealtimeTextConversationEngine.swift`、`TagParser.swift`、`Persona.swift`、`ConversationDebugPanel.swift`、`App/MiniMate.xcodeproj/project.pbxproj`。
- **严禁启用**：生产自动收藏写入、自动二次发给 LLM 提取、普通点播随机重温接管、主动邀请发声、派生检索索引（S3 留 Phase 5 `T030a`）。
- **严禁引入**：任何第三方依赖、后端服务、`MMMemory` 与 `MMConversation` 之间的相互导入、`App` 对 `MMProbeCore` 的依赖。

---

### 5. 精确接口与行为契约

#### 5.1 `MMCore/Treasure/TreasureTypes.swift`
- **枚举与核心标识**（全部 `public`, `Sendable`, `Equatable`, `Hashable` where needed）：
  ```swift
  public enum TreasureKind: String, CaseIterable, Codable, Sendable, Equatable, Hashable {
      case joke
      case story
      case brainTeaser
      case riddle
  }

  public enum TreasureOrigin: String, Codable, Sendable, Equatable, Hashable {
      case userShared
  }

  public enum TreasureDeliverySource: String, Codable, Sendable, Equatable, Hashable {
      case fresh
      case userRetell
      case adaptation
  }

  public enum RecallPolicy: String, CaseIterable, Codable, Sendable, Equatable, Hashable {
      case automatic
      case explicitOnly
      case disabled

      /// K3: 模型/组合只可收紧，不可放宽。
      public static func strictest(_ policies: RecallPolicy...) -> RecallPolicy { ... }
  }

  public enum TreasureTier: String, Codable, Sendable, Equatable, Comparable {
      case ordinary
      case liked
      case sharedMeme
      case cherished
  }

  public struct TreasureSourceRef: Codable, Sendable, Equatable, Hashable {
      public let treasureID: UUID
      public let revision: Int
  }

  public struct TreasureVersionStamp: Sendable, Equatable, Hashable {
      public let sessionOrBatchID: UUID
      public let operationGeneration: UInt64
      public let libraryVersion: Int64
      public let strategyVersion: String
  }

  public enum TreasureChallenger: String, Codable, Sendable, Equatable {
      case assistant
      case user
  }

  public struct TreasureChallengeResult: Codable, Sendable, Equatable {
      public let challenger: TreasureChallenger
      public let guessedCorrectly: Bool
      public let recordedAt: Date
  }
  ```
- **持久化快照值类型**（跨模块唯一载体，绝不暴露 `@Model`）：
  - `TreasureItemSnapshot`: `Identifiable, Sendable, Equatable`，包含 `data-model.md` 全部逻辑字段：
    - `id: UUID`, `revision: Int`, `kind: TreasureKind`, `origin: TreasureOrigin`, `isExplicitlyUserOriginal: Bool`
    - `title: String`, `body: String`, `answer: String?`, `hint: String?`, `structureKey: String`
    - `createdAt: Date`, `updatedAt: Date`, `lastUsedAt: Date?`
    - `recallPolicy: RecallPolicy`, `policyBeforeDisable: RecallPolicy?`（不变量：仅可为 `.automatic` / `.explicitOnly` / `nil`，严禁为 `.disabled`）
    - `sourceSessionID: UUID?`, `sourceTurnIDs: [UUID]`, `sourceExcerpt: String`, `sourceVersion: Int`
    - `assessmentStrategyVersion: String`
    - `isUserLiked: Bool`, `isCherished: Bool`, `sharedReferenceCount: Int`, `sharedReferenceSessionIDs: [UUID]`（最多追踪去重会话 ID，用于判定 ≥2 不同会话专属梗）, `lastSharedReferenceSessionID: UUID?`, `mutualJoyfulInteractionCount: Int`, `lastInteractionAt: Date?`, `lastChallengeResult: TreasureChallengeResult?`
    - 计算属性：
      - `var derivedTier: TreasureTier`：按 `data-model.md` 优先级 `isCherished` > `sharedReferenceSessionIDs.count >= 2` > `isUserLiked` > `.ordinary`
      - `var hasValidSourceEvidence: Bool`：`!sourceTurnIDs.isEmpty && !sourceExcerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`
      - `func isEligibleForAutomaticRecall(currentStrategyVersion: String) -> Bool`：`recallPolicy == .automatic && hasValidSourceEvidence && !assessmentStrategyVersion.isEmpty && assessmentStrategyVersion == currentStrategyVersion`
  - `TreasureDeliverySnapshot`: `Identifiable, Sendable, Equatable`：
    - `id: UUID`, `playID: UUID`, `kind: TreasureKind`, `source: TreasureDeliverySource`, `primaryTreasureID: UUID?`, `sourceRefs: [TreasureSourceRef]`, `structureKey: String`, `contentHash: String`, `startedAt: Date`, `completed: Bool`, `isDisabledMarker: Bool`, `safeShortTitle: String?`
  - `TreasurePreferenceSnapshot`: `Identifiable, Sendable, Equatable`：
    - `id: UUID`, `scopeKey: String`, `explicitScore: Int`（夹紧 `-2...2`）, `recallBias: Int`（夹紧 `-10...10`）, `lastFeedbackEventID: UUID?`, `updatedAt: Date`
  - `TreasureInvitationStateSnapshot`: `Sendable, Equatable`：
    - `isAllowed: Bool`, `lastSpokenAt: Date?`, `lastSpokenLocalDay: String?`, `pendingTreasureID: UUID?`, `pendingExpiresAt: Date?`, `isConsumed: Bool`
  - `TreasureSnapshot`: `Sendable, Equatable`：
    - `libraryVersion: Int64`, `items: [TreasureItemSnapshot]`, `deliveries: [TreasureDeliverySnapshot]`, `preferences: [TreasurePreferenceSnapshot]`, `invitationState: TreasureInvitationStateSnapshot`
  - `TreasureTableCounts`: `Sendable, Equatable`：
    - `treasures: Int`, `deliveries: Int`, `disabledFreshMarkers: Int`, `preferences: Int`, `pendingInvitations: Int`
    - `var isEmpty: Bool`（五项全为 `0`）
  - `TreasureLegacyRecord`: `Sendable, Equatable`（用于 T015 旧记录升级测试与迁移逻辑：含 `id`, `kind`, `title`, `body`, `answer`, `hint`, `legacyBlocked: Bool`, `recallPolicy: RecallPolicy?`, `sourceTurnIDs: [UUID]`, `sourceExcerpt: String`, `assessmentStrategyVersion: String?`, `createdAt: Date`）。
- **结构键与哈希工具 `TreasureStructureKey`**：
  - `public static func normalize(_ raw: String) -> String`（去首尾空白、折叠连续空白、全角空格归一、小写，保留核心汉字/字母数字）
  - `public static func makeKey(kind: TreasureKind, title: String, body: String, answer: String?) -> String`（基于归一化内容生成确定性 SHA256 hex，仅用于精确比对，**绝不写入日志**）
  - `public static func contentHash(_ text: String) -> String`（归一化文本 SHA256 hex，用于 `Delivery.contentHash`）
- **配置存储契约 `TreasureSettingsStore`**：
  - `public struct TreasureSettingsSnapshot: Sendable, Equatable { public var isEnabled: Bool }`（默认 `isEnabled = false`）
  - `public protocol TreasureSettingsStore: Sendable { func load() -> TreasureSettingsSnapshot; func setEnabled(_ enabled: Bool) }`

#### 5.2 `MMCore/Treasure/TreasureCapabilities.swift`
- **K1 值类型与闭包容器**：
  - `TreasureTurnFragment`: `sessionID: UUID`, `turnID: UUID`, `turnNumber: Int`, `userFinalText: String`, `recordedAt: Date`
  - `TreasureCandidate`: `kind: TreasureKind`, `title: String`, `body: String`, `answer: String?`, `hint: String?`, `sourceTurnIDs: [UUID]`, `sourceExcerpt: String`, `isExplicitlyUserOriginal: Bool`, `structureKey: String`
  - `TreasureTriggerDecision`: `.skip` | `.inspect` | `.inline([TreasureCandidate])` | `.unavailable`
  - `TreasureAssessment`: `allowSave: Bool`, `suggestedPolicy: RecallPolicy`, `riskReasons: [String]`, `evidenceTurnIDs: [UUID]`, `strategyVersion: String`, `score: Double?`
  - `TreasureRecallRequest`: `.ordinary(kind: TreasureKind, forceFresh: Bool)` | `.named(treasureID: UUID)` | `.userShared(kind: TreasureKind?)`
  - `TreasureCandidateKey`: `id: UUID`, `revision: Int`
  - `TreasureSelectionProposal`: `.fresh` | `.replay(TreasureCandidateKey)` | `.adaptation(TreasureCandidateKey)` | `.noMatch` | `.clarify([TreasureCandidateKey])`
  - `TreasureCapabilities: Sendable`：
    ```swift
    public struct TreasureCapabilities: Sendable {
        public let strategyVersion: String
        public let clock: any MMCore.Clock
        public let nextBucketSample: @Sendable () -> Int
        public let nextSelectionSample: @Sendable () -> Int
        public let trigger: @Sendable (TreasureTriggerInput) async -> TreasureTriggerDecision
        public let extract: @Sendable (TreasureExtractInput) async -> [TreasureCandidate]
        public let assess: @Sendable (TreasureAssessInput) async -> TreasureAssessment?
        public let select: @Sendable (TreasureSelectInput) async -> TreasureSelectionProposal

        public static func disabledBaseline(
            strategyVersion: String = "phase2-baseline-v1",
            clock: any MMCore.Clock = SystemClock(),
            nextBucketSample: @escaping @Sendable () -> Int = { 0 },
            nextSelectionSample: @escaping @Sendable () -> Int = { 0 }
        ) -> TreasureCapabilities
    }
    ```
- **宿主不可绕过校验器 `TreasurePolicyHost`**（纯逻辑，零存储/UI 依赖）：
  - `evaluateCollection(batch:guardReader:capabilities:) async -> TreasureHostCollectionResult`：
    - 校验顺序严格对齐 K2：`initial guard` → `trigger` →（仅 `.inspect` 时 `beforeExtract guard` → `extract`；`.inline` 时提取计数为 0）→ 候选结构与来源核验（`sourceTurnIDs` 非空且全属于批次用户轮、`sourceExcerpt` 必须出自获准用户最终转写、`body` 非空、`.riddle`/`.brainTeaser` 必有非空 `answer`）→ `beforeAssess guard` → `assess` → 评估核验（`allowSave == true`、`riskReasons.isEmpty`、`!evidenceTurnIDs.isEmpty` 且全在来源轮内、`!strategyVersion.isEmpty`、若 `score != nil` 则必须 `score.isFinite && (0.0...1.0).contains(score)`）→ `beforeCommit guard` → 计算 `effectivePolicy = RecallPolicy.strictest(initial.userLimit, beforeCommit.userLimit, assessment.suggestedPolicy)`（若为 `.disabled` 则不写入）→ 返回可提交的 `TreasureCommitDraft` 与执行轨迹 `stages`。
    - 任意 `await` 之后 `Task.isCancelled` 或 `guardState` 发生 `enabled == false` / `refused` / `withdrawn` / `version mismatch`（会话/批次/操作代际/库版本任一变化）→ 立即中止，返回 `draft: nil`。
  - `evaluateRecall(request:snapshotReader:capabilities:) async -> TreasureHostRecallResult`：
    - `initial snapshot` 按 K3 + C2 过滤合法候选集（关闭时为空；排除 `.disabled`、无效来源、策略版本不符的自动项；`.ordinary` 仅见 `.automatic` 且满足 14 天冷却与近 2 次同类来源排除；`.named`/`.userShared` 可见 `.explicitOnly`）；
    - 调用 `capabilities.select` → **宿主强校验**：返回的 `.replay(key)` / `.adaptation(key)` 必须在宿主预过滤的 `allowedKeys` 中，否则拒收并按请求回退（`.ordinary` → `.fresh`，明确请求 → `.noMatch`）；
    - `beforeExpression`、`beforePlay` 两次挂起复核版本与可见性，失效返回 `.discarded`。

#### 5.3 `MMMemory/Models/TreasureModels.swift` & `MemoryStore+Treasure.swift`
- **6 个独立 `@Model`（全部不引用 `ConversationSession`）**：
  1. `TreasureLibraryState`：singleton（`@Attribute(.unique) var key: String = "singleton"`）、`var libraryVersion: Int64`（初始 `0`，每次成功提交/更新/删除/清空递增 `1`）、`var invitationsAllowed: Bool`（默认 `true`）。
  2. `TreasureRecord`：`@Attribute(.unique) var id: UUID`、`var revision: Int`、`var kindRaw: String`、`var originRaw: String`、`var isExplicitlyUserOriginal: Bool`、`var title: String`、`var body: String`、`var answer: String?`、`var hint: String?`、`var structureKey: String`、`var createdAt: Date`、`var updatedAt: Date`、`var lastUsedAt: Date?`、`var recallPolicyRaw: String`、`var policyBeforeDisableRaw: String?`、`var sourceSessionID: UUID?`、`var sourceTurnIDs: [UUID]`、`var sourceExcerpt: String`、`var sourceVersion: Int`、`var assessmentStrategyVersion: String`、`var isUserLiked: Bool`、`var isCherished: Bool`、`var sharedReferenceCount: Int`、`var sharedReferenceSessionIDs: [UUID]`、`var lastSharedReferenceSessionID: UUID?`、`var mutualJoyfulInteractionCount: Int`、`var lastInteractionAt: Date?`、`var lastChallengeChallengerRaw: String?`、`var lastChallengeGuessedCorrectly: Bool?`、`var lastChallengeRecordedAt: Date?`。
  3. `TreasureDeliveryRecord`：`@Attribute(.unique) var id: UUID`、`@Attribute(.unique) var playID: UUID`、`var kindRaw: String`、`var sourceKindRaw: String`、`var primaryTreasureID: UUID?`、`var structureKey: String`、`var contentHash: String`、`var startedAt: Date`、`var completed: Bool`、`var isDisabledMarker: Bool`、`var safeShortTitle: String?`、`@Relationship(deleteRule: .cascade, inverse: \TreasureDeliverySourceLink.delivery) var sourceLinks: [TreasureDeliverySourceLink] = []`。
  4. `TreasureDeliverySourceLink`：`@Attribute(.unique) var id: UUID`、`var deliveryID: UUID`、`var treasureID: UUID`、`var treasureRevision: Int`、`var delivery: TreasureDeliveryRecord?`。
  5. `TreasurePreferenceRecord`：`@Attribute(.unique) var id: UUID`、`@Attribute(.unique) var scopeKey: String`、`var explicitScore: Int`、`var recallBias: Int`、`var lastFeedbackEventID: UUID?`、`var updatedAt: Date`。
  6. `TreasureInvitationRecord`：`@Attribute(.unique) var key: String = "active"`、`var lastSpokenAt: Date?`、`var lastSpokenLocalDay: String?`、`var pendingTreasureID: UUID?`、`var pendingExpiresAt: Date?`、`var isConsumed: Bool`。
- **错误枚举 `TreasureStoreError: Error, Sendable, Equatable`**：
  - `case versionConflict(expected: Int64, actual: Int64)`
  - `case itemNotFound(UUID)`
  - `case deliveryNotFound(UUID)`
  - `case invalidContent(String)`
  - `case missingSourceAssociation`
  - `case duplicatePlayID(UUID)`
  - `case cannotDisableNonFreshDelivery(UUID)`
  - `case cannotDisableExpiredDelivery(UUID)`
- **核心公开 API（全部 `@MainActor` on `MemoryStore`，全部经 `write { ... }` 原子事务与失败 `context.rollback()`）**：
  - `public func treasureLibraryVersion() throws -> Int64`
  - `public func treasureSnapshot() throws -> TreasureSnapshot`（确定性排序：`items` 按 `updatedAt` 降序 → `id.uuidString` 升序；`deliveries` 按 `startedAt` 降序 → `playID.uuidString` 升序）
  - `public func treasureTableCounts() throws -> TreasureTableCounts`
  - `public func saveTreasure(_ request: TreasureSaveRequest, expectedLibraryVersion: Int64?, at now: Date) throws -> TreasureSaveOutcome`
    - 校验：若 `expectedLibraryVersion != nil && expectedLibraryVersion != currentVersion` → 抛 `.versionConflict`；校验非空标题/正文、谜题/脑筋急转弯必有答案、非空 `sourceTurnIDs`/`sourceExcerpt`、`assessmentStrategyVersion` 非空、允许策略不可直接传入 `.disabled` 建新条。
    - **重复分享合并（S2）**：若按 `structureKey` 命中已有条目且 `correctionTargetID == nil`：不建重复条目，保留原 `id`、`origin`、`recallPolicy`、`policyBeforeDisable`、`isUserLiked`/`isCherished` 与历史引用统计（绝不因重复分享把 `.disabled` 或 `.explicitOnly` 自动恢复！），仅刷新 `updatedAt`，递增 `libraryVersion`，返回 `.deduplicated(existingSnapshot, libraryVersion:)`。
    - **显式纠正（data-model.md）**：若指定 `correctionTargetID`：必须找到目标，更新正文/答案/提示/`structureKey`，递增 `revision += 1`，**若 `answer` 发生变化则清除 `lastChallenge*` 旧结论**，不放宽已有 `recallPolicy`，递增 `libraryVersion`，返回 `.corrected(updatedSnapshot, libraryVersion:)`。
    - **新建**：插入 `TreasureRecord`（`revision = 1`），递增 `libraryVersion`，返回 `.created(newSnapshot, libraryVersion:)`。
  - `public func upgradeLegacyTreasure(_ legacy: TreasureLegacyRecord, currentStrategyVersion: String, at now: Date) throws -> TreasureItemSnapshot`
    - 单源真值映射：若 `legacy.legacyBlocked == true` → `recallPolicy = .disabled`, `policyBeforeDisable = nil`；否则取 `legacy.recallPolicy ?? .automatic`，且若缺少有效来源或 `assessmentStrategyVersion` 为空，保留最小来源标记并由 `isEligibleForAutomaticRecall(currentStrategyVersion:)` 排除出自动随机池（若原本无有效来源/策略且未明示禁讲，记录为空 `assessmentStrategyVersion` 标记需重评）。
  - `public func upgradeTreasureRecordsIfNeeded(currentStrategyVersion: String) throws -> Int`
    - 启动扫描：修正任何非法 `policyBeforeDisableRaw == "disabled"`（归 `nil`）；不修改条目 `id`、不自动把 `.disabled` 改回 `.automatic`、不从已删数据重建。
  - `public func updateTreasureRecallPolicy(id: UUID, policy: RecallPolicy, expectedLibraryVersion: Int64?, at now: Date) throws -> TreasureItemSnapshot`
    - 校验版本冲突与存在性。
    - 设为 `.disabled` 时：若当前非 `.disabled`，记录 `policyBeforeDisable = currentPolicy`；若已是 `.disabled`，**幂等保持原 `policyBeforeDisable` 不被覆盖**；同时清除指向该 `id` 的 `pendingTreasureID` 邀请。
    - 设为 `.automatic` 或 `.explicitOnly` 时：清空 `policyBeforeDisable = nil`（若需「恢复」，使用下述 `restoreTreasure`）。
    - 递增 `libraryVersion`。
  - `public func restoreTreasure(id: UUID, expectedLibraryVersion: Int64?, at now: Date) throws -> TreasureItemSnapshot`
    - 若当前非 `.disabled`，幂等返回当前快照不放宽权限。
    - 若当前为 `.disabled`：恢复至 `policyBeforeDisable`（仅限 `.automatic` 或 `.explicitOnly`）；**若 `policyBeforeDisable == nil` 或非法，安全默认恢复为 `.explicitOnly`**（绝不无意扩大到 `.automatic`）；清空 `policyBeforeDisable`，递增 `libraryVersion`。
  - `public func recordTreasureDelivery(_ request: TreasureDeliveryRequest, expectedLibraryVersion: Int64?, at now: Date) throws -> TreasureDeliverySnapshot`
    - 校验 `playID` 唯一；若 `source == .userRetell || source == .adaptation`，**强制要求 `sourceRefs` 非空**（且若指定 `primaryTreasureID` 必包含于 `sourceRefs`），否则抛 `.missingSourceAssociation`。
    - 插入 `TreasureDeliveryRecord` 及其全部 `TreasureDeliverySourceLink` 子行；若关联主条目存在，更新其 `lastUsedAt = max(lastUsedAt, request.startedAt)`。
    - 同事务执行 `pruneExpiredTreasureDeliveriesInTransaction(now: now)`（清理超过 90 天且 `!isDisabledMarker` 的普通播放记录）。
    - 递增 `libraryVersion`。
  - `public func promoteFreshDeliveryToDisabledMarker(playID: UUID, safeShortTitle: String, expectedLibraryVersion: Int64?, at now: Date) throws -> TreasureDeliverySnapshot`
    - 校验播放记录存在、为 `.fresh`、未超过 90 天保留期、`safeShortTitle` 清理后非空且限长（≤ 40 字符，不含全文）。设置 `isDisabledMarker = true` 与 `safeShortTitle`，递增 `libraryVersion`。
  - `public func pruneExpiredTreasureDeliveries(now: Date) throws -> Int`
    - 事务内删除 `!isDisabledMarker && startedAt < now.addingTimeInterval(-90 * 86_400)` 的 `TreasureDeliveryRecord`（自动级联删除其 `TreasureDeliverySourceLink`），返回删除条数；若删除 > 0 递增 `libraryVersion`。长期停用标记（`isDisabledMarker == true`）**豁免清理**。
  - `public func deleteTreasure(id: UUID, expectedLibraryVersion: Int64?) throws`
    - 校验版本冲突（若传入）。
    - 同事务删除：
      1. 目标 `TreasureRecord`；
      2. 所有 `primaryTreasureID == id` 或拥有 `TreasureDeliverySourceLink.treasureID == id` 的 `TreasureDeliveryRecord`（自动级联删除其全部 `TreasureDeliverySourceLink`），**绝不连带删除同多源播放关联的其他独立 `TreasureRecord`**；
      3. 单条偏好记录（`scopeKey == "item:\(id.uuidString)"`）；
      4. 若 `TreasureInvitationRecord.pendingTreasureID == id`，清空该待兑现邀请关联字段。
    - 不保留任何内容指纹；递增 `libraryVersion`。
  - `public func deleteTreasureDelivery(playID: UUID, expectedLibraryVersion: Int64?) throws`
    - 删除指定播放记录或新作禁讲标记（连带 `sourceLinks`），不保留内容指纹；递增 `libraryVersion`。
  - `public func setTreasureInvitationsAllowed(_ allowed: Bool) throws`
    - 持久化 `TreasureLibraryState.invitationsAllowed`（同时若设为 `false`，清除当前未消费的待兑现邀请提示），递增 `libraryVersion`。
  - `public func saveTreasureInvitationState(_ state: TreasureInvitationStateSnapshot, expectedLibraryVersion: Int64?) throws` / `public func upsertTreasurePreference(_ pref: TreasurePreferenceSnapshot, expectedLibraryVersion: Int64?) throws`
  - `public func clearTreasureBox() throws`
    - 单事务删除全部 `TreasureDeliverySourceLink`、`TreasureDeliveryRecord`（含普通播放与新作禁讲标记）、`TreasureRecord`、`TreasurePreferenceRecord`、`TreasureInvitationRecord`；**保留 `TreasureLibraryState.invitationsAllowed`（若用户已关闭邀请则仍为 `false`）**，并递增 `libraryVersion += 1`。
  - `public func clear() throws`（修改 `MemoryStore.swift:154-161`）
    - 在同一 `write { ... }` 事务中既删除既有 4 表（`SessionSummary`/`Turn`/`ConversationSession`/`MemoryFact`），又执行 `clearTreasureBoxInTransaction()`（清空全部百宝箱数据、保留 `invitationsAllowed`、递增 `libraryVersion`）。任意 `beforeSave` 抛错触发 `context.rollback()`，普通记忆与百宝箱同时完整回滚。

#### 5.4 `MMMemory/TreasureRecordingGate.swift`（S1.1 写入前隔离网关）
- **核心类型**：
  ```swift
  public enum RecordingTurnDisposition: Sendable, Equatable {
      case ordinary
      case pendingShare(userExcerpt: String)
      case entertainmentIsolated
      case mixed(ordinaryTurn: RecordedTurn?, shareUserExcerpt: String?)
      case refusedOrWithdrawn
  }

  public struct ShareDraftSnapshot: Sendable, Equatable {
      public let sessionID: UUID
      public let generation: UInt64
      public let sourceVersion: Int
      public let userTurnIDs: [UUID]
      public let userFragments: [String]
      public let totalCharacterCount: Int
      public let isComplete: Bool
      public let isSensitiveBlocked: Bool
      public let recallLimit: RecallPolicy
      public let updatedAt: Date
  }

  public struct SealedShareBatch: Sendable, Equatable {
      public let batchID: UUID
      public let sessionID: UUID
      public let generation: UInt64
      public let sourceVersion: Int
      public let libraryVersion: Int64
      public let userTurnIDs: [UUID]
      public let userFragments: [String]
      public let recallLimit: RecallPolicy
      public let sealedAt: Date
  }
  ```
- **常量（对齐 `data-model.md`）**：
  - `maxDraftTurns = 12`、`maxDraftCharacters = 3000`、`draftIdleTimeout: TimeInterval = 300`（5 分钟）。
- **核心行为（`@MainActor` 或线程安全状态机，配合 `@Sendable` 入口给 `onRecordingEvent`）**：
  - 构造注入：`clock: any MMCore.Clock`、`isFeatureEnabled: () -> Bool`、`currentLibraryVersion: () -> Int64`、`classifyTurn: (UUID, RecordedTurn) -> RecordingTurnDisposition`（生产 Phase 2 默认返回 `.ordinary` 除非本轮已被控制状态标记隔离/撤回）、`forwardToRecorder: (ConversationRecordingEvent) -> Void`、`onBatchSealed: (SealedShareBatch) -> Void`。
  - **严格 S1.1 规则**：
    1. `.sessionStarted(id, date)`：记录活动会话并透传给 `forwardToRecorder`。
    2. `.turnFinished(sessionID, turn)`：
       - 先检查现有 `ShareDraft` 是否超过 5 分钟空闲超时（超过即丢弃草稿并清除其关联待决轮次，不漏入普通记忆）。
       - 若功能已关闭（`!isFeatureEnabled()`）：**仅对非隔离/非撤回的普通轮透传**；若该轮已被标记 `.entertainmentIsolated` / `.refusedOrWithdrawn` 或曾进入已隔离草稿，**严禁因功能关闭回流到普通 `TurnRecorder`**。
       - 按 `classifyTurn` 处置：
         - `.ordinary`：若此前无阻塞草稿直接转发；若之前有未决 `.pendingShare` 草稿则先按完整度封口（合规且完整→封口；不完整→释放草稿，不把已标记疑似娱乐片段偷渡回普通记忆）再转发本普通轮；
         - `.pendingShare(excerpt)`：仅保存在内存 `heldTurns` 与 `ShareDraft`，**不转发给 `TurnRecorder`**；若累计轮数 > 12 或总字数 > 3000，直接废弃本次收藏草稿（不截断收藏、不泄漏到普通记忆）；
         - `.entertainmentIsolated`：整轮隔离，不转发给 `TurnRecorder`；
         - `.mixed(ordinaryTurn, shareExcerpt)`：仅当 `ordinaryTurn != nil`（可安全分离且正文非空）时将剥离娱乐内容后的 `ordinaryTurn` 转发给 `TurnRecorder`；若 `ordinaryTurn == nil`（不可安全分离）则整轮不转发；若有合法 `shareExcerpt` 且功能开启则并入 `ShareDraft`；
         - `.refusedOrWithdrawn`：标记该轮及当会话当前草稿/未决批次撤回失效，不转发给 `TurnRecorder`。
    3. `resolvePendingAsOrdinary(sessionID:)`（仅当未决轮尚未被后续普通轮越过、未被撤回/隔离、且确认确为普通对话误判时）：按原序释放到 `TurnRecorder`；若已被隔离/撤回/越序则拒绝回流。
    4. `sealCurrentDraftIfComplete(sessionID:)` / `.sessionEnded(sessionID, date)`：先封口仍合规且完整的 `ShareDraft` 为 `SealedShareBatch`（带 `sessionID`/`generation`/`sourceVersion`/`libraryVersion`），清除所有未决草稿，再转发 `.sessionEnded(sessionID, date)`。
    5. `invalidateAll(reason:)`（功能关闭、全清、重置）：递增 `generation`，清空内存 `heldTurns`、`ShareDraft`、全部 `sealedBatches`，标记已隔离集合永久禁止回流。
  - **崩溃恢复保证**：`ShareDraft`、`heldTurns`、`sealedBatches` **全部仅存内存，永不写入 SwiftData**；进程崩溃后重启，`MemoryStore.recoverOpenSessions()` 仅看到崩溃前已放行提交的普通轮。

#### 5.5 `MMConversation/Treasure/TreasureControlCoordinator.swift`（FR-10 控制与撤销）
- **控制指令与结果值类型（无 `MMMemory` 依赖，全部 `Sendable, Equatable`）**：
  ```swift
  public enum TreasureControlCommand: Sendable, Equatable {
      case doNotRemember
      case explicitOnly(cue: String?, explicitTargetID: UUID?)
      case stopTelling(cue: String?, explicitTargetID: UUID?, freshPlayID: UUID?, safeShortTitle: String?)
      case forget(cue: String?, explicitTargetID: UUID?)
  }

  public struct TreasureClarificationOption: Identifiable, Sendable, Equatable {
      public let id: UUID
      public let kind: TreasureKind
      public let title: String
  }

  public enum TreasureControlOutcome: Sendable, Equatable {
      case cancelledPendingCollection(revokedCreatedID: UUID?)
      case updatedRecallPolicy(targetID: UUID, policy: RecallPolicy)
      case disabledItem(targetID: UUID)
      case disabledFreshDelivery(playID: UUID)
      case disabledAndGuideToSettings(targetID: UUID, guidance: String)
      case clarify([TreasureClarificationOption]) // 严格 2 条上限
      case noMatch(message: String)
      case staleDiscarded
      case failed(message: String, localSuppressionActive: Bool)
  }
  ```
- **注入钩子 `TreasureControlHooks: Sendable`**（由 `AppComposition` 桥接 `MemoryStore` 与 `TreasureRecordingGate`，测试用可挂起/可注入错误的 Fake）：
  - `readSnapshot: @Sendable () async throws -> TreasureSnapshot`
  - `revokeCreatedItem: @Sendable (UUID, Int64) async throws -> Void`（仅用于「别记」撤销本次刚新建条目）
  - `setRecallPolicy: @Sendable (UUID, RecallPolicy, Int64) async throws -> TreasureItemSnapshot`
  - `disableFreshDelivery: @Sendable (UUID, String, Int64) async throws -> TreasureDeliverySnapshot`
  - `cancelPendingCollection: @Sendable (UUID) async -> Void`（取消当会话待写与在途任务）
  - `invalidateActivePlaybackAndContext: @Sendable (UUID?, UUID?) async -> Void`（撤销候选、在播上下文与关联邀请）
- **核心不变量**：
  - `recordRecentSave(treasureID:wasNewlyCreated:sessionID:)` 追踪最近一次由本次会话新建的条目；只有 `wasNewlyCreated == true` 且归属当前会话时，「别记」才调用 `revokeCreatedItem`，绝不误删原有旧条目！
  - `forget` **永远不直接执行永久删除**，而是持久化 `.disabled` + 立即加入本地 `suppressedTreasureIDs`，返回 `.disabledAndGuideToSettings(targetID:, guidance: "我已经先不讲这条了。如果想彻底删除，可以到「设置 > 记忆 > 小瓜的百宝箱」里手动删除。")`（文案不含「已删除」）。
  - `stopTelling` / `forget` 在 `await` 持久化之前或抛错时均将目标加入本会话 `suppressedTreasureIDs` / `suppressedPlayIDs`，保证「停用或删除失败时本会话保持禁用，且返回 `.failed(..., localSuppressionActive: true)` 不谎称成功」。
  - `doNotRemember` 若 `revokeCreatedItem` 失败，返回 `.failed(..., localSuppressionActive: true)` 并保持本会话抑制，绝不谎称撤销成功。
  - **代际与迟到回调防线**：每次 `handle(_:)` 捕获 `(sessionID, opGeneration)`，`await` 后复核 `!Task.isCancelled && sessionID == currentSessionID && opGeneration == currentGeneration`；若已被新控制指令/关停/全清/切会话超越，返回 `.staleDiscarded`；并提供 `shouldAcceptLateCallback(sessionID:generation:libraryVersion:treasureID:playID:) -> Bool` 供后台任务回写前核验。

#### 5.6 `App/MiniMate/AppComposition.swift` & `MemoryView.swift` & `TreasureBoxView.swift`
- **`AppComposition` 增量**：
  - 属性：`let treasureSettingsStore: any TreasureSettingsStore`（默认 `UserDefaultsTreasureSettingsStore()`，可由 `init` 注入 `InMemoryTreasureSettingsStore()`）、`private(set) var isTreasureBoxEnabled: Bool`（初始化读自 `treasureSettingsStore.load().isEnabled`，默认 `false`）、`private(set) var treasureRevision: UInt64 = 0`、`let treasureCapabilities: TreasureCapabilities`（默认 `.disabledBaseline(clock: clock)`，可由 `init` 注入替换）。
  - 冷启动 `init`：在 `MemoryStore` 创建后，紧随 `recoverOpenSessions()` / `applyRetention()` 执行 `try store.pruneExpiredTreasureDeliveries(now: clock.now)` 与 `try store.upgradeTreasureRecordsIfNeeded(currentStrategyVersion: treasureCapabilities.strategyVersion)`（单步 `do/catch`，失败只记录降级状态，**绝不删库重建**）。
  - `makeConversationEngine`：构建会话级 `TreasureRecordingGate` 放在 `onRecordingEvent` 与 `TurnRecorder.enqueue` 之间；在 `activeTreasureGates` 弱引用追踪，`setTreasureBoxEnabled(false)` 与 `clearAllMemory()` 时同步 `invalidateAll`；`scheduleFinalMemory(id)` 先检查 `guard (try? memoryStore?.memorySession(id: id)?.turns.isEmpty) == false else { return }` 避免纯娱乐 0 普通轮会话误报维护失败。
  - 公开管理方法（`@MainActor`）：
    - `setTreasureBoxEnabled(_ enabled: Bool)`（关闭时不清空收藏，仅递增代际并取消在途门控草稿）
    - `treasureManagementSnapshot() throws -> TreasureSnapshot`
    - `treasureTableCounts() throws -> TreasureTableCounts`
    - `updateTreasureRecallPolicy(id: UUID, policy: RecallPolicy, expectedLibraryVersion: Int64) throws`
    - `restoreTreasure(id: UUID, expectedLibraryVersion: Int64) throws`
    - `deleteTreasure(id: UUID, expectedLibraryVersion: Int64) throws`
    - `deleteTreasureDelivery(playID: UUID, expectedLibraryVersion: Int64) throws`
    - `setTreasureInvitationsAllowed(_ allowed: Bool) throws`
    - `clearTreasureBox() throws`（递增 `treasureRevision` 与 `memoryRevision`）
    - `clearAllMemory() throws`（先取消记忆任务、失效 `activeRecorders` 与 `activeTreasureGates`，再 `try memoryStore.clear()`，递增 `memoryRevision` 与 `treasureRevision`）
- **`MemoryView.swift` 增量**：
  - `MemoryManagementSnapshot` 增加 `treasureCounts: TreasureTableCounts`（`hasAnyStoredData = !tableCounts.isEmpty || !treasureCounts.isEmpty`）。
  - 顶部或管理区增加 `NavigationLink { TreasureBoxView() } label: { ... }`（「小瓜的百宝箱」，副标题显示开启/关闭状态与收藏条数）。
  - 「导出记忆」/「导入记忆」区补充 footer 说明：「记忆备份仅包含长期事实与近期摘要，不包含小瓜的百宝箱；本机删除不影响既有外部备份文件。」
  - 「清空全部记忆与对话」按钮 `.disabled(!canUseStore || !(snapshot?.hasAnyStoredData ?? false))`，确认弹窗文案明确说明「将同时删除所有本地对话记录、会话摘要、长期事实以及小瓜的百宝箱（保留关闭主动邀请的设置），此操作不可撤销。」
- **`TreasureBoxView.swift`（新增，离线可管理）**：
  - 独立 `List`，不依赖网络或 Provider 配置：
    1. **功能与说明区**：
       - `Toggle("启用小瓜的百宝箱", ...)`（关闭时提示「已停止专项处理与自动重温，已有收藏仍可在此查看、恢复或删除」）；
       - `Toggle("允许小瓜主动邀请", ...)`（绑定 `invitationState.isAllowed`，清空后保持用户关闭选择）；
       - 清晰说明文案：本机存储范围、在线提取处理边界、以及 012 备份限制（「百宝箱内容仅保存在本机，不随记忆备份导出或导入，本机删除不会影响既有外部备份文件」）。
    2. **分类筛选**：`Picker`（全部 / 笑话 / 短故事 / 脑筋急转弯 / 谜语 / 已停用）。
    3. **收藏列表区**：按分类展示条目安全标题、类型胶囊、来源标注（「你分享的」/「你原创的」）、使用范围标签（「自动重温」/「仅点名时讲」/「已停用」），支持左滑单删与点击进详情页。
    4. **已禁讲的新作区**（当存在 `isDisabledMarker == true` 时显示）：仅展示类型、日期与 `safeShortTitle`（无全文），支持左滑删除标记。
    5. **详情页 `TreasureDetailView`**：
       - 类型、来源、是否明确原创、记录/最近使用时间、策略版本；
       - 正文；若为谜语/脑筋急转弯且有 `answer`，默认折叠显示「点击查看答案」（防误泄底），可选展示 `hint`；
       - 使用范围控制：未停用时可在「自动重温」与「仅点名时讲」之间切换 + 「以后别讲（停用）」按钮；已停用时显示「恢复使用」按钮（明确提示恢复目标范围，无可靠原范围回「仅点名时讲」）；
       - 底部「删除这条收藏」破坏性按钮（确认后单删）。
    6. **管理区**：二次确认「清空百宝箱」（明示仅清百宝箱含停用标记与历史、不动普通记忆、保留关闭主动邀请设置）；所有操作失败弹窗提示可重试，不虚报成功。

---

### 6. 原子化施工步骤（自底向上，严格 TDD）

- **Step 1：`MMCore` 百宝箱值类型与 K1 能力宿主边界（T015 上半）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMCore/Treasure/TreasureTypes.swift`、`Packages/MiniMateKit/Sources/MMCore/Treasure/TreasureCapabilities.swift`
  - 改动要点：定义全部跨模块 `Sendable` 快照、枚举、多源引用、版本戳、`TreasureTableCounts`、`TreasureStructureKey`、`TreasureSettingsStore`、`TreasureCapabilities` 与 `TreasurePolicyHost`（零 `MMProbeCore` 依赖、零模型名/阈值固化、显式 `any MMCore.Clock`）。
  - 最小验证命令：`cd Packages/MiniMateKit && swift build --target MMCore`

- **Step 2：先写失败测试 — `TreasureStoreTests.swift`（T014）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMMemoryTests/TreasureStoreTests.swift`
  - 改动要点：按 §7.1 测试矩阵编写 012 真实磁盘 SQLite 旧库迁移、损坏库不删库、版本冲突、重复保存与纠正、停用/恢复幂等、新作禁讲标记、90 天清理、多源关联与删单一来源、会话级联隔离、删除交错并发、全清保留关闭邀请与 `beforeSave` 回滚、旧记录升级测试；运行确认因缺少实现而编译/测试失败并记录。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter TreasureStoreTests`（预期失败）

- **Step 3：实现 `MMMemory` SwiftData 独立模型、`MemoryStore+Treasure` 与 `TreasureSettingsStore`（T015 下半）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMMemory/Models/TreasureModels.swift`、`Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift`、`Packages/MiniMateKit/Sources/MMMemory/MemoryStore+Treasure.swift`、`Packages/MiniMateKit/Sources/MMMemory/TreasureSettingsStore.swift`
  - 改动要点：注册 6 个独立 `@Model`（不动既有 4 表），实现全部读写/升级/清理/多源单删/全清事务，并复跑全部 `MMMemoryTests` 验证零回归。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter MMMemoryTests`

- **Step 4：先测后写 S1.1 写入前隔离网关（T016）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMMemoryTests/TreasureIsolationTests.swift`（先写失败测试）→ `Packages/MiniMateKit/Sources/MMMemory/TreasureRecordingGate.swift`
  - 改动要点：实现 `TreasureRecordingGate` 与 `ShareDraft`/`SealedShareBatch` 生命周期，验证 rolling、final、崩溃恢复、混合轮分离与不可分隔离、关闭不回流、0 普通轮不建空摘要、`SessionContextBuilder` 与 012 导入导出零泄漏。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter TreasureIsolationTests`

- **Step 5：先测后写 FR-10 控制协调器与 K1–K5 替换性测试（T017）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/TreasureControlTests.swift`（先写失败测试）→ `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureControlCoordinator.swift`
  - 改动要点：实现「别记」「只在点名时讲」「别再讲」「忘掉」、对象歧义（最多 2 线索）、迟到回调代际拦截、假存储失败不谎称成功与本会话抑制；同测试文件补齐 `TreasurePolicyHost` 四点独立替换等价性、越权拒绝、挂起撤回与禁用降级验证。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter TreasureControlTests`

- **Step 6：App 组合根装配与设置页管理 UI（T018）**
  - 改动文件：`App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/Settings/MemoryView.swift`、`App/MiniMate/Screens/Settings/TreasureBoxView.swift`
  - 改动要点：装配 `TreasureSettingsStore`、`TreasureCapabilities.disabledBaseline`、冷启动清理与升级、`TreasureRecordingGate` 接线、`scheduleFinalMemory` 0 普通轮守卫、`clearAllMemory` 联动、以及离线可用的 `TreasureBoxView` 与 `MemoryView` 入口/提示更新。
  - 最小验证命令：`xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`

- **Step 7：R4 完整门禁验证与结果记录（T019）**
  - 改动文件：无（只读运行 §7.2 全部门禁命令，校验 Q4 迁移/归档/清空/隔离覆盖度，不开放自动写入，进入 `task-review-loop` 独立复审）。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言，全部注入可控 `MMCore.Clock`、固定 UUID 与确定性样本）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMMemoryTests/TreasureStoreTests.swift` | 正例/迁移 | 012 旧 4 表磁盘 SQLite 库升级为 014 同库，重启再打开 | 打开无异常；既有 sessions/turns/summaries/facts 逐字段完全一致；可正常写入/读出百宝箱；删旧会话或 `applyRetention()` 后百宝箱条目计数与内容不变 |
| `MMMemoryTests/TreasureStoreTests.swift` | 异常反例 | 损坏数据库文件触发打开失败 | `MemoryStore(url:)` 抛出错误；磁盘文件字节数与原始内容未被删除或覆盖重建 |
| `MMMemoryTests/TreasureStoreTests.swift` | 边界/冲突 | 版本冲突写入/改策略/删除（传旧 `expectedLibraryVersion`） | 精准抛出 `TreasureStoreError.versionConflict(expected:, actual:)`；库中条目字段、版本号与计数零变更 |
| `MMMemoryTests/TreasureStoreTests.swift` | 正例/边界 | 重复分享同 `structureKey`（含已停用、仅点名、已喜爱条目）与显式纠正谜底 | 重复分享不增条目、`id` 不变、`.disabled`/`.explicitOnly` 不被自动恢复、偏好不丢；纠正目标 `revision` 递增 1 且旧 `lastChallengeResult` 清空 |
| `MMMemoryTests/TreasureStoreTests.swift` | 正例/边界 | 停用、重复停用幂等、恢复回原范围、无可靠原范围恢复、旧 `blocked == true` 记录升级 | `automatic → disabled → disabled → restore` 回到 `.automatic`；`explicitOnly → disabled → restore` 回到 `.explicitOnly`；`policyBeforeDisable == nil` 或旧 `blocked == true` 升级后恢复落 `.explicitOnly`；缺策略证据旧项 `isEligibleForAutomaticRecall == false` |
| `MMMemoryTests/TreasureStoreTests.swift` | 正例/清理 | 90 天冷启动与新增时清理 + 新作提升为长期禁讲标记 | `startedAt == now - 90d - 1s` 的普通播放被清理，`now - 90d + 1s` 保留；提升为禁讲标记的新作超过 90 天仍保留且不含正文全文；非 `.fresh` 或已过期记录提升抛精准错误 |
| `MMMemoryTests/TreasureStoreTests.swift` | 正例/关联 | 多源播放记录（关联 A+B 两原作）与删除单一来源 A | 缺 `sourceRefs` 的复述/改编抛 `.missingSourceAssociation`；删 A 后 A 及多源播放与全部 `sourceLinks` 被删、关联待兑现邀请清除，但独立原作 B 完好留存且无内容指纹残留 |
| `MMMemoryTests/TreasureStoreTests.swift` | 边界/并发 | 交错删除与更新（先读同快照版本，删除提交后再以旧版本更新/停用） | 先提交者成功并递增 `libraryVersion`，后提交者精准抛 `.versionConflict` 或 `.itemNotFound`，最终状态确定无复活 |
| `MMMemoryTests/TreasureStoreTests.swift` | 异常反例/全清 | `clearTreasureBox()` 与 `MemoryStore.clear()` 保留 `invitationsAllowed == false`，以及 `beforeSave` 注入失败回滚 | 成功全清后 4 张普通表与 5 项百宝箱计数全为 `0`、`libraryVersion` 递增、`invitationsAllowed` 仍为 `false`；注入 `beforeSave` 失败后抛错，普通 4 表 + 百宝箱全表 + `libraryVersion` 100% 回滚 |
| `MMMemoryTests/TreasureIsolationTests.swift` | 正例/S1.1 | `onRecordingEvent` → `TreasureRecordingGate` → `TurnRecorder.enqueue` 跨 rolling、final 与上下文重建 | 娱乐/疑似分享/撤回轮不入 `MemoryStore.turns`；rolling 与 final 发送给 `TextLLMProvider` 的请求正文、摘要、事实及 `SessionContextBuilder` 输出均零包含娱乐正文与谜底；前后普通轮顺序与事实提取完全保留 |
| `MMMemoryTests/TreasureIsolationTests.swift` | 正例/边界 | 混合轮可安全分离 vs 不可安全分离；草稿超 12 轮 / 3000 字；5 分钟空闲超时；崩溃恢复 | 可分混合轮仅普通部分入 `TurnRecorder` 且用户分享切片进 `ShareDraft`；不可分混合轮整轮不入库；超限不截断收藏；5 分钟后未封口草稿清除；模拟崩溃重启后仅已提交普通轮恢复，草稿零泄漏 |
| `MMMemoryTests/TreasureIsolationTests.swift` | 兼容回归/安全 | 功能关闭不回流已隔离/撤回轮；0 普通轮会话不建空 004 摘要；012 导出 JSON 与导入 | 已隔离/撤回轮在关闭功能后 `turns` 仍为 0；0 普通轮会话 `pendingMemorySessionIDs()` 为空；012 导出 JSON 不含任何百宝箱标题/正文/答案；导入不新建百宝箱条目 |
| `MMConversationTests/TreasureControlTests.swift` | 正例/FR-10 | 「别记」（取消待写 + 撤销刚新建 vs 保护已有重讲旧条）、「只在点名时讲」、「别再讲」（条目与新作）、「忘掉」 | 「别记」取消待写并仅删 `wasNewlyCreated == true` 条目，不删旧条；「只在点名时讲」写 `.explicitOnly`；「别再讲」持久停用并调用上下文/候选失效回调；「忘掉」只停用并引导到设置删除（不调用删除钩子、文案不含「已删除」） |
| `MMConversationTests/TreasureControlTests.swift` | 边界/异常反例 | 对象歧义（3 条匹配只给最多 2 线索）、迟到回调（挂起中关停/清库/换会话）、假存储写失败 | 歧义返回 `.clarify` 且 `options.count == 2` 且 0 次写库；挂起后失效返回 `.staleDiscarded` 且迟到结果被拒绝；写失败返回 `.failed(..., localSuppressionActive: true)` 且 `isSuppressed(...) == true` |
| `MMConversationTests/TreasureControlTests.swift` | SC-10/K1–K5 | `TreasurePolicyHost` 四注入点（`trigger`/`extract`/`assess`/`select`）独立换实现、越权返回、迟到与禁用降级 | 相同输入下 `inspect` 提取计 1 次、`inline` 提取计 0 次且产出一致；伪造越界原文、企图放宽权限、非法分数（`NaN`/`1.5`）、越权选择 ID 均被宿主拒绝；挂起期间撤回/改版/关闭后无提交无播放 |

#### 7.2 完整门禁命令清单
```bash
# 1. Phase 2 目标单测（沙盒内按需加 CLANG_MODULE_CACHE_PATH/SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE 与 --disable-sandbox）
swift test --package-path Packages/MiniMateKit --filter TreasureStoreTests
swift test --package-path Packages/MiniMateKit --filter TreasureIsolationTests
swift test --package-path Packages/MiniMateKit --filter TreasureControlTests

# 2. 全包单测（确保 004/012/011/014 既有测试零回归）
swift test --package-path Packages/MiniMateKit

# 3. iOS 单模块条件编译校验
cd Packages/MiniMateKit && xcodebuild -scheme MMCore -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug & Release 无签名构建（Q0）
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 仓库状态与依赖/隐私边界检查（确认无 MMProbeCore 泄露、无敏感键、无非授权改动）
git status
git grep -n "MMProbeCore" -- App/MiniMate Packages/MiniMateKit/Sources/MMCore Packages/MiniMateKit/Sources/MMMemory Packages/MiniMateKit/Sources/MMConversation
```

### 8. 项目附加产出要求
- 本阶段验收完成后（待用户明确确认验收进入收口时再一并落盘，实施阶段暂不修改）：
  - 同步更新 `docs/CODEBASE_MAP.md`（补充 `MMCore/Treasure`、`MMMemory` 百宝箱表与 `TreasureRecordingGate`、`MMConversation/Treasure/TreasureControlCoordinator` 与 `App/MiniMate/Screens/Settings/TreasureBoxView.swift`）。
  - 同步更新 `docs/HANDOFF_LEDGER.md`（记录 Phase 2 / R4 结果、保留自动收藏与随机重温未启用状态）。
  - 按 T019 要求在 `specs/014-treasure-box/research.md` 记录 R4 离线迁移/归档/清空验证结果（标注播放中撤销与语音控制待 T023/T029 联合验证）。

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、SwiftUI 局部视图子组件拆分、注释与格式调整（不改变对外契约、持久化 schema 字段语义与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突（例如 SwiftData 012 磁盘库轻量迁移在 Xcode 27 / macOS 26 实测出现意外 schema 不兼容）；
  2. 需要修改文件改动表之外的文件（尤其是 `MemoryModels.swift`、`MemoryArchive.swift`、`project.pbxproj`、`RealtimeTextConversationEngine.swift`）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、隐私、只读或隔离红线（如打开自动收藏写入或向调试日志写入正文/答案）；
  5. 实测发现新的第三方库或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
- **闭环结论**：通过（初审 2 轮 + 外部评审第 1–3 轮定向返工复审全部 0 阻断通过；实现通道：隔离单节点 `implementer`/`implementer-v2`/`implementer-v3`/`implementer-v4`（Gemini 4 Neon Medium，均已回收）；审查通道：当前会话直接执行（高思考模式））。
- **初审 + 外部评审第 1–2 轮（已闭环）**：完成 C2 冷却/近两次窗口、SwiftData 唯一键/来源策略事务核验、对话禁解除停用、最小投影与改编授权、调用前批次输入校验、分享批次级撤销及同步原子桥接守卫。
- **外部评审第 3 轮定向返工（通过，0 阻断）**：精准修复 3 类问题——① `TreasureRecordingGate` 在 `.pendingShare`/`.mixed` 入口阻断 `permanentlyIsolatedTurnIDs` 防撤回重收藏，新增 `isBatchWithdrawn(_:)` 并使批次级撤回与全局 `generation`（仅 `invalidateAll` 递增）彻底解耦；② `TreasureCapabilities` 全程追踪 `strictestUserLimit` 并在 `finalGuard` 后重新收紧回写全部草稿、在所有 `await guardReader()` / `snapshotReader(.initial)` 后补齐 `Task.isCancelled` 检查、`validateBatchInput` 增加 `batchID == versionStamp.sessionOrBatchID` 校验；③ `TreasureControlBridgeGuard` 拆分独立 `sessionSequence` 与 `epoch`，`TreasureControlCoordinator` 各入口经 `syncSessionFromBridgeGuardIfNeeded()` 单向同步最新会话，彻底消除「新会话 B + 快速关开」状态不同步。
- **最终门禁实测**：`TreasureStoreTests` 13/13、`TreasureIsolationTests` 7/7、`TreasureControlTests` 11/11（Phase 2 合计 31/31）；全包 `swift test` 1,106/1,106（128 suites）；`MMCore`/`MMMemory`/`MMConversation` iOS 编译、`MiniMate` iOS Simulator Debug & Release 构建与 `git diff --check` 全部通过；`HEAD` 保持 `e26fd38`（未 commit、未勾选 `tasks.md`）。
- **验收收口待办（待用户确认验收后落盘）**：勾选 `specs/014-treasure-box/tasks.md` T014–T019；在 `specs/014-treasure-box/research.md` 记录 R4 离线结果；同步 `docs/CODEBASE_MAP.md` 与 `docs/HANDOFF_LEDGER.md`。
