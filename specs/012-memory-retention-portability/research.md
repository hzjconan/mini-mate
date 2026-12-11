# Research: 记忆保留策略与导出 / 导入

**Feature**: `012-memory-retention-portability` | **Date**: 2026-12-10

## 现状（代码走查，2026-12-10）

| 主题 | 现状锚点 | 影响 |
|---|---|---|
| 存储模型 | `ConversationSession` 对 `turns` / `summaries` 为 `.cascade`（`Packages/MiniMateKit/Sources/MMMemory/Models/MemoryModels.swift:15-23`）；`MemoryFact.sourceSessionID` 只是 `UUID`，不是关系（同文件 `MemoryFact`） | 删除会话即可级联清理轮次与摘要；事实不受会话删除影响 |
| 摘要写入 | `commitMemory` 同会话同 kind 只更新一条，`final` 时合并事实并置 `isSummarized`，全部在一个 `write` 事务内（`MemoryStore.swift:218-259`） | 保留策略可直接接在该事务尾部，天然原子 |
| 事务封装 | `write` 失败时 `context.rollback()`，`beforeSave` 为测试注入点（`MemoryStore.swift:46-57`） | 导入与清理复用同一封装，回滚测试沿用 `beforeSave` |
| pending 定义 | `endedAt != nil && !isSummarized && !turns.isEmpty`（`MemoryStore.swift:213-217`） | 保留策略 RT-1 与之保持一致 |
| 摘要选择 | 本会话最新 `rolling` + 其他会话最新两个 `final`（每会话一份）（`SessionContextBuilder.swift:44-56`） | 更早的 `final` 与旧会话 `rolling` 不参与注入 → 可删除；导入摘要每条需独立会话，否则“每会话一份”会吞掉一条 |
| 情绪趋势 | 最近 3 个已结束会话，按 `endedAt`、`startedAt` 降序、UUID 升序，空会话占名额（`MoodTrend.swift:13-18`）；数据来自 `moodSessions()` 全部会话（`MemoryStore.swift:200-205`） | 保留最近 3 个已结束本地会话即可保持情绪趋势不变；导入占位会话必须从 `moodSessions()` 排除 |
| 维护并发 | `MemoryMaintenance.perform` 在 LLM 请求前后各读一次快照，请求期间不持有事务（`MemoryMaintenance.swift:172-228`）；`MemoryStore` 为 `@MainActor` | 导入 / 导出 / 清理都是同步 MainActor 调用，与维护提交串行，无交错风险 |
| 冷启动 | `MemoryStore()` 后立即 `recoverOpenSessions()`（`App/MiniMate/AppComposition.swift:222-223`） | 冷启动清理挂在这之后 |
| 清空 | `clearAllMemory` 递增 `memoryClearGeneration`、取消维护与写入器后 `memoryStore.clear()`（`AppComposition.swift:144-188`） | 导入不需要参与 generation；行为不变 |
| 管理页 | 「近期会话摘要」节脚注写“最近 2 次会话摘要会参与新会话上下文”（`App/MiniMate/Screens/Settings/MemoryView.swift:45-57`）；「数据与管理」节（`MemoryView.swift:61-72`） | 导入导出入口放在「数据与管理」；脚注改为保留口径 |
| 现有导出模式 | 调试面板均用 `ShareLink`（如 `ConversationDebugPanel.swift:295`），无 `fileExporter` / `fileImporter` 先例 | 生产功能改用 `.fileExporter` / `.fileImporter`，避免沙盒临时文件且可选保存位置 |
| 下游使用 | 011 歌曲创作读取 `memorySummaries()` 最近 ≤ 2 条与 `memoryFacts()`（`specs/011-singing/plan.md` §6）；歌本存 `contentSnapshot` 独立快照（011 `contracts/song-book.md` SB-10） | 保留 2 条 `final` 满足 011；歌本不受清理影响 |

## 决策

### D1. `rolling` 在 `final` 成功后删除

- **Decision**：RT-2——已整理会话的 `rolling` 全部删除；在 `final` 提交事务内执行，冷启动也清理历史遗留。
- **Rationale**：`final` 覆盖全部轮次，`rolling` 已过时；旧会话 `rolling` 从不注入。`final` 失败时会话仍是 pending，`rolling` 保留供会话重建与诊断。
- **Alternatives**：`final` 缺失时用旧 `rolling` 兜底注入（增加选择规则复杂度，收益小）。

### D2. 全局保留最新 2 条 `final`

- **Decision**：RT-3，按 `createdAt` 降序、ID 决胜。
- **Rationale**：与 004 C-3 注入上限一致；更早的 `final` 不影响行为，只扩大隐私暴露面。长期需要的信息由事实承载。
- **Alternatives**：保留 10 条 / 30 天（便于回看，但界面与隐私负担增加）。

### D3. 原文保留 = active ∪ pending ∪ 最近 3 个已结束本地会话 ∪ 持有保留中 `final` 的会话

- **Decision**：RT-4 / RT-5；不在集合内的会话整体删除。
- **Rationale**：pending 原文是补做摘要的唯一来源，必须保留；最近 3 个已结束会话正好是情绪趋势的数据源，保留后 `MoodTrend` 不变；持有保留 `final` 的会话通常已在近期 3 个内，显式纳入保证摘要不随会话被级联删除。
- **Alternatives**：只删 turns 保留空会话（元数据残留、空会话还会占情绪名额，改变情绪趋势）；按天数保留（与注入规则无对应关系）。

### D4. 导出只含有效事实 + `final` 摘要，JSON 明文

- **Decision**：见 `contracts/memory-archive.md`。不导出本地 ID、来源会话、过时事实、原文、厂商信息。
- **Rationale**：覆盖“备份核心记忆 / 换设备”的需要；原文是最敏感数据且导入合并复杂；不加密避免密码遗忘、密钥派生与兼容成本，以明文警示替代。
- **Alternatives**：完整备份（含原文）；zip 包；带密码加密。

### D5. 合并导入、时间戳胜出、整份校验、单事务

- **Decision**：IM-1–IM-8；导入事实总是新 ID；摘要每条一个 `mode = "imported"` 占位会话。
- **Rationale**：合并不会误删本地记忆；按 `lastConfirmedAt` 比较与 `FactMerger`“新者覆盖旧者”的语义一致；新 ID 杜绝 `@Attribute(.unique)` 冲突；占位会话是挂接 `SessionSummary` 关系的最小改动，且不需要 schema 迁移。
- **Alternatives**：覆盖导入（需二次确认，误操作风险）；为摘要新增“无会话”可选关系（需要 SwiftData schema 迁移）。

### D6. 不改 SwiftData schema

- **Decision**：只用既有字段（`mode` 取新值 `"imported"`），不新增模型 / 属性。
- **Rationale**：避免 004 生产库迁移风险；`mode` 本就是自由字符串。

## 已知限制

- 未配置记忆模型时会话永远 pending，原文不会被清理；本 feature 不处理（保留未整理数据优先于数据最小化）。
- 首次升级的冷启动清理不可逆；quickstart 提示升级前可先导出（导出不含原文）。
- 导入的 `final` 若比本地新，会挤掉本地较旧的 `final`；这是“最新 2 条”口径的直接结果。

## 真机验收记录（2026-12-10）

- 用户于 2026-12-10 完成 `quickstart.md` §2–§6 实机验收（SC-002–SC-006），确认保留策略、明文导出（`.fileExporter` 内存文档）、合并导入（`.fileImporter` security-scoped 读取、去重幂等与错误拦截）全部通过。
- 实测中另发现云端实时语音 WebSocket close code `1007`（内容安全审核断开）后的既有重连死循环问题，确认与 012 改动无关，已另起专项修复。
