# 004-m3-memory-offline Phase 8: Polish（T046–T048，里程碑收口）执行单

- **状态**：已验收收口（2026-12-07）
- **Git 基线**：`main` @ `86df358`
- **关键基线**：iOS 26+ / 参考真机 iPhone 16 Pro Max（iOS 27.2.1）；`docs/tech-selection.md` 当前版本 `v3.10`；全量纯逻辑单测基线 `672/672（70 suites）`；004 Phase 1–6（T001–T042）已验收收口，Phase 7（US5 本地快速指令，T043–T045）用户已明确跳过
- **拍板决议摘要**：用户于 2026-12-07 全按推荐项拍板 **1A + 2A + 3A**（1A 暂缓启动 M4 并写入 003+004 实测依据与 3 条重评估触发条件；2A 不改代码、按 §5.1 清单真机执行 1 次对话中强杀→冷启动补摘要→新会话回忆并回写 `research.md`；3A 全面同步 `research.md`、`docs/tech-selection.md` `v3.11`、`spec.md` 与 `quickstart.md`，验收后统一收口 `tasks.md`、`spec.md`/`specs/README.md` 与 `HANDOFF_LEDGER.md`）。

> **红线声明**
> - 完整继承 `AGENTS.md` 全部规范：严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；不触碰 Keychain、环境变量密钥或 `Assets/voice-samples/*.wav`；不向仓库、日志或文档写入任何 API Key 或未脱敏隐私内容。
> - **零信任事实红线**：严禁编造任何未实测的量化数据（如未单独存档的逐题分数、20 轮垫场 CSV、五次恢复分布）；凡未采集的细项须如实注明验收方式与覆盖边界。
> - **设计阶段只写执行单**：本单起草/修订阶段仅创建/更新本文件，严禁修改任何业务代码、测试、`docs/tech-selection.md`、`specs/` 或其他文件。
> - **验收收口红线**：未经用户明确确认验收，**不得**勾选 `specs/004-m3-memory-offline/tasks.md` 中的 T046–T048，**不得**将 `spec.md` / `specs/README.md` 状态改为 `Done`，**不得**更新 `docs/HANDOFF_LEDGER.md`，**不得** `git commit` 或 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `004-m3-memory-offline` 的 **Phase 8: Polish（T046–T048）与 M3 里程碑收口**——包含：① T046 真机「对话中强杀 App」数据完整性与冷启动补摘要验证；② T047 汇总 004 实测结论至 `specs/004-m3-memory-offline/research.md` 并同步修订 `docs/tech-selection.md`（`v3.10 → v3.11`）；③ T048 基于 003/004 真实 `M_answer` 数据在 `docs/tech-selection.md` 给出有理有据的 **M4 是否启动结论**；④ 验收后同步收口 `spec.md` / `quickstart.md` / `tasks.md` / `specs/README.md` / `HANDOFF_LEDGER.md`。
- **选择理由**：004 Phase 1–6 已全部验收收口，Phase 7（US5，P3 可选）已由用户明确跳过，Phase 8 是 004 里程碑最后 3 项收口任务；全部前置依赖（T001–T042 及 003 延迟基准归档）已核验满足，无阻断冲突。
- **摸底关键发现**：
  1. **T046 代码路径完备无缺口（无需改代码）**：已逐行核验 `RealtimeTextConversationEngine.swift`、`TurnRecorder.swift`、`MemoryStore.swift`、`MemoryMaintenance.swift` 与 `AppComposition.swift`——每轮结束立即 `context.save()` 落盘 SQLite，冷启动 `AppComposition.init` 顺序执行 `store.recoverOpenSessions()`（幂等补齐 `endedAt`）→ `reloadMemoryProvider()` → `recoverMemory()` → `maintenance.recoverPending()`（筛选 `endedAt != nil && !isSummarized && !turns.isEmpty`，单 flight FIFO 补齐 `final` 摘要与事实合并），且磁盘重开与恢复已有单测覆盖。需注意一处预期行为：`recoverMemory()` 异步执行不阻塞首会话（符合 `FR-002`），冷启动后需待 ~3–5 s 看到 `已补齐 1 次会话记忆` 再重启对话验证回忆。
  2. **T047 核出 `docs/tech-selection.md` 多处 M3 假设被实测推翻或修正**：
     - **推翻 `NLEmbedding` 辅助意图匹配（T031）**：真机盲验 0/16（拟合阈值 `0.0349`、最小间距 `0.0065` 下未比词表多命中任何一条），生产已关闭（`productionPolicy = nil`），离线仅保留闭集关键词 + 固定兜底；`SFSpeechRecognizer` 离线备选因飞行模式未验证生产关闭，在线仅用于 1b 停口令 / 静音唤醒 / 009 自我介绍拦截；
     - **修正 §4.6 离线发声与预合成短句**：预合成短句（43 条 24 kHz WAV 单活 `active/` 缓存，默认自动静默生成）同样服务于离线模式，`AVSpeechSynthesizer` 降为无可用缓存时的二次兜底；
     - **推翻 §4.9 记忆默认调用与初版预算假设**：混合思考模型（`qwen3.8-flash`）默认开思考耗时达 `3.4–22.9 s`（p50 `10.05 s`），必须顶层显式传 `enable_thinking: false` 才降至 `1–2.7 s`（真机实测 `1733 ms`）；简单 prompt 在同 key 更新/废弃上不稳定，经 12 轮 probe 冻结为 `compact-contract-v12`（含动态 per-key checklist + rolling 专用 summary-only system）；人格实测 `877` 本地单位超 `800` 参考线（完整保留不裁剪）；情绪段预算从初版 `50` 修正为 `150`（模板 51–93 单位）并补齐 5 段预算与 `L=1184 / T=1010 (+17.2%)` 保守校准；情绪趋势由本地 `Turn.userEmotion` 统计而非文本模型抽取；
     - **补齐 `004/research.md` 顶部 `## 实测结果` 汇总表**：当前 SC-001/002/006/007/009 仍留 `待填`，须按文末既有真实记录如实填齐。
  3. **T048 实测数据指向「暂缓启动 M4」**：003 M2b（无记忆 N1 `1541.4 ms` / P1 `1532.5 ms`）与 004 US1（开记忆 `1589.2 ms`，对比 N1 仅 `+47.8 ms` 且 `turn_first_text` `357.1 ms` 未劣化）虽均略超 `1500 ms` 线（`+33 ~ +89 ms`），但 **>50% 来自本地固定 `800 ms` 静音关闭拖尾（`turn_endpoint` `800.2–801.2 ms`）**，整条云端推理 + 分句 + 情感 TTS 合计仅 `~730–785 ms`。启动门槛要求「完成所有低成本优化后 p50 仍 > 1.5 s 或离线成为实际痛点」，而低成本优化（T060 收紧关闭拖尾）尚未实施、离线痛点已由 M3 缓解，且国行无 Apple Foundation Models 只能走高内存/高发热且听不出语气的 MLX 路线——当前不应启动 M4。

### 2. 待用户拍板的决策清单

1. **T048：M4 端侧小脑是否启动结论**
   - **1A（推荐）**：明确结论为 **「暂缓启动 M4（当前不立项）」**——在 `docs/tech-selection.md` §4.10/§6.2/§7/§9 写明 003+004 完整 `M_answer` 分段依据、不启动理由（低成本 T060 拖尾优化未执行、记忆零劣化、离线已缓解、国行仅 MLX 代价高且丢语气）及 3 条客观重评估触发条件。
   - **1B**：立即立项启动 M4（MLX 路线）并进入 V12 `increased-memory-limit` 真机探测。*差量：若选 1B，需将下篇 §5.3、§6 Step 3 中 `docs/tech-selection.md` §4.10/§6.2/§7 的 M4 结论改为“有条件启动 M4（MLX 预研）”，并将 §5.4 / §6 Step 6 中 `specs/README.md` 的 M4 行改为 `Planned (MLX)`。*

2. **T046：对话中强杀 App 与冷启动补摘要验证方式**
   - **2A（推荐）**：**不改业务代码**，按本单 §5.1 真机操作清单由用户在参考真机执行 1 次「对话进行中上滑强杀 App → 冷启动自动补摘要 → 新会话验证回忆」（可选附加断网冷启动保留 pending 延后补齐验证），将真实日期与观测证据回写 `specs/004-m3-memory-offline/research.md` 后统一验收。
   - **2B**：直接凭现有磁盘重开单测（`MemoryFoundationTests` + `MemoryMaintenanceTests`）与 US1 验收中的强杀重启记忆回忆经验放行 T046，不再单独执行一次「对话中强杀 App」真机实测（在 `research.md` 如实注明未做独立对话中强杀回归）。*差量：若选 2B，跳过下篇 §6 Step 1 真机手动实测，在 §5.2 / §6 Step 2 的 T046 节如实记录“以现有磁盘重开单测 + US1 强杀重启回忆经历放行，未单做对话进行中强杀专项复测”。*

3. **004 里程碑收口文档同步范围**
   - **3A（推荐）**：全面同步收口——验收前先完成 `research.md`、`docs/tech-selection.md`（`v3.11`）、`spec.md`（US5 标跳过 + 清理文末已过时的第一阶段 Mock 说明）与 `quickstart.md`（补 T046 步骤、补勾已验收的 SC-006/SC-007 并标明 SC-009 跳过）；待用户明确确认验收后，再勾选 `tasks.md` T046–T048（Phase 7 T043–T045 保持 `[ ]` 并标跳过）、将 `spec.md` 与 `specs/README.md` 切为 `Done` 并更新 `docs/HANDOFF_LEDGER.md`。
   - **3B**：最小同步范围——仅修改 `research.md`、`docs/tech-selection.md`（`v3.11`），验收后仅更新 `tasks.md`、`specs/README.md` 与 `docs/HANDOFF_LEDGER.md`，不改动 `spec.md` 与 `quickstart.md`。*差量：若选 3B，从下篇 §4.1、§5.4、§6 Step 4/Step 6 中移除 `spec.md` 与 `quickstart.md` 的改动项。*

---

## 下篇：面向实施方的零歧义施工图

> 本篇按全部推荐项（`1A 2A 3A`）编写为无条件分支终态。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码与文档锚点
| 模块/文档 | 精确位置 | 职责与核验结论 |
| :--- | :--- | :--- |
| 轮次录制触发点 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:4085,4689-4720` | `startRecordingSession` 发出 `.sessionStarted`；每轮自然播完（`4085`）或打断/停止（`721,2574,2707,2899,4168,4246,4476`）调用 `finishRecordingTurn` 发出 `.turnFinished`，不等待会话结束 |
| 顺序录制消费者 | `Packages/MiniMateKit/Sources/MMMemory/TurnRecorder.swift:27-67` | `@MainActor Task` 逐条消费事件并写入 `MemoryStore`，按 `turn.id` 去重，写失败保留 `pending` 重试 |
| 磁盘持久化与冷启动修复 | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:33-57,99-109,213-259` | `context.autosaveEnabled = false`，每次 `write` 显式 `try context.save()` 立即落盘 SQLite（失败 `rollback`）；`recoverOpenSessions()` 幂等将 `endedAt == nil` 补为 `turns.map(\.endedAt).max() ?? startedAt`；`pendingMemorySessionIDs()` 过滤 `endedAt != nil && !isSummarized && !turns.isEmpty`；`commitMemory` 原子提交摘要 + 事实合并 + `isSummarized = true` |
| 异步补齐与早停 | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:113-158,172-228` | `recoverPending()` 按时间顺序逐会话执行 `kind == "final"`，单 flight FIFO，JSON/结构异常重试 1 次，provider `.unavailable`/`.timedOut` 早停并保留 pending |
| 组合根冷启动入口 | `App/MiniMate/AppComposition.swift:209-216,230-231,489-562,793-828` | `init` 顺序执行 `MemoryStore()` → `recoverOpenSessions()` → `reloadMemoryProvider()` → `recoverMemory()`；补齐成功更新 `memoryMaintenanceStatus = "已补齐 \(summary.committed) 次会话记忆"` 并递增 `memoryRevision` |
| 调试与管理观测界面 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:498-546` & `App/MiniMate/Screens/Settings/MemoryView.swift:61-72` | 分别展示 `memoryMaintenanceStatus`、`memoryLastCallDiagnostic`、`各表记录数（会话/轮次/摘要/事实）`、`最近两轮` 与分组事实/近期会话摘要 |
| 磁盘重开与恢复单测 | `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryFoundationTests.swift:91-137` & `MemoryMaintenanceTests.swift:247-270` | 已覆盖磁盘 `MemoryStore(url:)` 写入 → 重开 → `recoverOpenSessions()` → `recoverPending()` → 重开验证全链路 |
| 离线转写与句向量开关 | `Packages/MiniMateKit/Sources/MMConversation/Offline/LocalTranscriber.swift:26` & `IntentMatcher.swift:55` | `enablesLegacyFallback = false`（旧 `SFSpeechRecognizer` 离线备选生产关闭）；`productionPolicy: EmbeddingPolicy? = nil`（`NLEmbedding` 生产关闭） |
| 004 研究实测文档 | `specs/004-m3-memory-offline/research.md:53-65,719-791` | `53-65` 汇总表多处仍为 `待填`；`719-791` 已记录 US1/US4/US2/US3 真实数据 |
| 003 延迟基准与 Issue 003 | `specs/003-m2-voice-conversation/research.md:131-168` & `docs/issues/003-m2b-latency-threshold-overshoot.md:15-99` | M2b 2026-12-04 完整 N0/N1/N2/N3/P1 原始 CSV 与瓶颈拆解（`M_answer` N1 `1541.4 ms` / P1 `1532.5 ms`，`turn_endpoint` `800.2–800.3 ms` 占 >50%） |
| 技术选型文档（待升 `v3.11`） | `docs/tech-selection.md:1-5,24,175,194-204,216-252,354-386,409-466,520-536` | 当前 `v3.10`，尚未回写 004 M3 实测结论与 M4 决策 |
| 004 规格 / 指南 / 任务 / 索引 | `specs/004-m3-memory-offline/{spec.md,quickstart.md,tasks.md}` & `specs/README.md:12-13` | `spec.md:7` 为 `In Progress`、`:174-176` 残留已过时的第一阶段 Mock 段落；`quickstart.md:75-78` SC-006/007 未勾；`tasks.md:133-149` Phase 7/8 待同步；`specs/README.md:12-13` 待收口 |

#### 3.2 实测口径与执行陷阱预警
- **陷阱 1（T046 冷启动异步补齐不阻塞首会话）**：`AppComposition.init` 启动的 `recoverMemory()` 为异步网络请求（约 `1.5–3 s`），不阻塞 `makeConversationEngine()` 建立首会话（设计遵循 `FR-002` / `spec.md:99`）。因此强杀后重新打开 App 时，若 0 秒立刻对首会话提问，新会话初始上下文尚未包含刚被杀会话的新事实 → **真机验证必须先等待 ~3–5 s 确认 `已补齐 1 次会话记忆`（或设置 > 记忆已出现新摘要与事实），再点击「重启对话」或切前后台开启新会话验证回忆**。
- **陷阱 2（强杀时机与未完成轮次边界）**：只有已完成（触发过 `finishRecordingTurn`）的轮次会落盘；强杀瞬间正在回复、尚未结束的那一轮不会落盘（符合 `spec.md:98`「已完成的轮次 MUST 已落盘」）。验证前必须先完整聊完至少 1–2 轮（含明确新事实），再在后续一轮对话进行中强杀。
- **陷阱 3（严禁捏造未采集量化值）**：SC-001（无逐题 `X/10` 存档表）、SC-004（用户报 `9/10` 未注明单轮/双轮）、SC-005（目测 `~5 s` 无 5 次分布）、SC-006/SC-007（2026-12-07 功能验收通过，未存档 `< 50 ms` 或 20 轮垫场 CSV）均须**如实写明验收形式与数据边界**，禁止把功能验收写成量化数字。
- **陷阱 4（`M_answer` 分段不可直接相加）**：`turn_first_text` 包含 `turn_manual_commit`，且未覆盖 `userStoppedAt → manualCommitStartedAt` 与 `firstAudioChunkAt → firstAudioPlayedAt`，各分段 p50 之和 ≠ `M_answer` p50；写 T048 分析时必须严格引用原始实测数，不可凭减法反推不存在的指标。
- **陷阱 5（沙盒运行 `swift test` 缓存权限）**：沙盒内运行单测须指定缓存目录：`CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- **陷阱 6（验收前后两阶段边界）**：阶段 A 完成文档修订与 `task-review-loop` 独立复审并向用户汇报验收；**仅在用户明确回复确认验收后**，才进入阶段 B 勾选 `tasks.md`、将 `spec.md` / `specs/README.md` 改为 `Done` 并更新 `docs/HANDOFF_LEDGER.md`。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 阶段 | 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- | :--- |
| 阶段 A（验收前） | `specs/004-m3-memory-offline/research.md` | 修改 | 补齐顶部 `## 实测结果` 汇总表（消除全部 `待填`）；文末追加「T046 强杀数据完整性与冷启动补摘要实测」与「T048 M3 延迟汇总与 M4 评估结论」两节 |
| 阶段 A（验收前） | `docs/tech-selection.md` | 修改 | 升级 `v3.10 → v3.11`：逐节回写 M3 实测修正/推翻项（§1、§4.4、§4.6、§4.8、§4.9、§6.2、§7、§9.1、§9.2 + M3 实测摘要）与 T048 M4 暂缓结论（§4.10、§6.2、§7、§9.1），附录 B 新增 `v3.11` |
| 阶段 A（验收前） | `specs/004-m3-memory-offline/spec.md` | 修改 | 仅同步正文事实：标注 US5 / FR-017 / SC-009 已跳过（不实施）；更新文末已过时的 `### US1 分阶段验收` 段落为第二阶段生产验收已收口（**阶段 A 暂保持 `Status: In Progress`**） |
| 阶段 A（验收前） | `specs/004-m3-memory-offline/quickstart.md` | 修改 | 移除第 22 行过时的“后续 US4”括号；第 6 节 US5 标明跳过；新增「七、强杀与冷启动补摘要（T046）」手动验证步骤；验收清单补勾已验收的 SC-006/SC-007（注明功能验收口径）、标明 SC-009 跳过并增列 T046 项 |
| 阶段 B（用户确认验收后） | `specs/004-m3-memory-offline/tasks.md` | 修改 | 勾选 T046–T048；Phase 7（T043–T045）保持 `[ ]` 并显式加注`（已跳过，用户确认不实施）` |
| 阶段 B（用户确认验收后） | `specs/004-m3-memory-offline/spec.md` | 微调 | 第 7 行 `**Status**: In Progress` → `**Status**: Done` |
| 阶段 B（用户确认验收后） | `specs/README.md` | 微调 | 第 12 行 `004-m3-memory-offline` 状态改为 `Done`；第 13 行 M4 状态更新为 `暂缓启动（见 tech-selection.md §4.10）` |
| 阶段 B（用户确认验收后） | `docs/HANDOFF_LEDGER.md` | 修改 | 新增 `[004-m3-phase8-polish]` 收口摘要，并按滚动裁剪原则严格维持总行数 `≤ 100` 行 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改任何业务代码、测试代码与 Xcode 工程配置**（`App/`、`Packages/`、`scripts/`、`Assets/` 全目录零改动）。
- **严禁实施 Phase 7 / US5（T043–T045 本地快速指令）**。
- **严禁实施 T060（`closeSilenceDuration` / 首句切分调优）或 M4（MLX 端侧模型）**。
- **严禁读取或记录任何用户本地模型厂商凭证、Keychain、环境变量密钥或 `Assets/voice-samples/`**。
- **严禁移动、重命名或修改 `docs/handoffs/` 下其他历史执行单**。
- **严禁修改 `docs/CODEBASE_MAP.md`**（本任务不改变任何模块边界、生产入口或公共设施）。

---

### 5. 文档结构、事实口径与真机验证步骤契约

#### 5.1 T046 真机强杀数据完整性与冷启动补摘要验证契约
- **构建与前置**：
  - 使用当前 `main`（无代码修改）的 Debug 构建安装至参考真机（iPhone 16 Pro Max），确保已配置可用 `.realtimeBrain`（含 `memoryModelName = qwen3.8-flash`）与 `.emotionalTTS`，家庭 Wi-Fi 在线。
  - 验证前先打开「对话调试面板 > 对话保存」或「设置 > 记忆」，记录初始四表计数：`会话 S0 · 轮次 T0 · 摘要 M0 · 事实 F0`。
- **主场景（必测）：对话中强杀 App → 冷启动补摘要 → 新会话回忆**
  1. 在形象页开启在线语音对话，连续完成 **2 轮** 自然对话，其中至少包含 1 条此前记忆库中不存在的新事实（例如：“我新买了一盆绿萝放在书桌上”或等价个人测试句），确认小瓜完整播完第 2 轮回答（确保前 2 轮均触发 `finishRecordingTurn` 并落盘）。
  2. 发起 **第 3 轮** 说话；当小瓜处于 `Thinking` 或正在 `Speaking` 回复第 3 轮的过程中（会话未正常 `stop`、无机会执行 `sessionEnded`），**立即从系统底部上滑进入 App Switcher 彻底强杀 MiniMate 进程（SIGKILL）**。
  3. 保持在线状态，重新点击图标**冷启动** MiniMate。
  4. **数据完整性检查（启动后立即看）**：打开「对话调试面板 > 对话保存」，核验：
     - 未出现「保存失败」或「读取失败」红/橙色告警；
     - `各表记录数` 中 `会话 ≥ S0 + 1`、`轮次 ≥ T0 + 2`（前 2 轮已完成对话完整保留，强杀瞬间未完成的第 3 轮不要求落盘）；
     - `最近两轮` 中清晰可见强杀前已完成的第 1、2 轮对话文本。
  5. **冷启动自动补摘要检查（启动后等待 3–8 秒）**：观察「对话保存」区与「设置 > 记忆」：
     - `memoryMaintenanceStatus` 变为 **`已补齐 1 次会话记忆`**；
     - `memoryLastCallDiagnostic` 显示 `HTTP 200 · <ms> · L=... T=... (L-T=+...) · C=... · reasoning=no`（延迟远低于 60 s）；
     - `各表记录数` 中 `摘要 ≥ M0 + 1`；
     - 进入「设置 > 记忆」，可见刚补齐的新增「会话摘要」与从强杀会话抽取的新增长期事实（若说了新事实）。
  6. **跨会话回忆验证**：在确认出现 `已补齐 1 次会话记忆` 后，点击调试面板「重启对话」（或退后台再回前台开启全新会话），向小瓜询问刚才在第 1–2 轮提到的新事实，确认小瓜能准确回忆。
- **附加场景（可选增强）：断网冷启动保留 pending → 恢复在线后补齐**
  1. 重复步骤 1–2 在对话中强杀 App；
  2. 先开启飞行模式（关闭 Wi-Fi）再冷启动 App：确认已完成轮次仍在本地不丢失，`memoryMaintenanceStatus` 显示 `待下次前台重试（服务不可用）`，不崩溃、不丢 pending；
  3. 关闭飞行模式恢复网络，切回桌面再回到前台：确认自动触发 `recoverMemory()` 补齐摘要与事实。
- **可观测通过标准**：主场景步骤 4、5、6 全部满足（已完成轮次零丢失、无数据库损坏/读取错误、冷启动自动补齐 `final` 摘要与事实且 `isSummarized = true`、新会话可回忆）。将实测日期、设备/构建版本、四表计数变化、补齐耗时及是否执行附加场景如实写入 `specs/004-m3-memory-offline/research.md`。

#### 5.2 T047 `specs/004-m3-memory-offline/research.md` 汇总与回写契约
1. **替换顶部 `## 实测结果` 汇总表（`research.md:53-65`）**：消除全部 `待填`，补齐全部 SC-001–SC-009、T031、T046 与 004 `M_answer` 摘要行，严格使用已验证事实：
   | 项 | 结果 | 备注 |
   |---|---|---|
   | SC-001 回忆正确数 / 10 | 通过（2026-12-06 真机验收） | 跨会话回忆、正向更新不复述旧值、过时失效全通过；未另存逐题 `X/10` 得分表，见 US1 第二阶段实测 |
   | SC-002 摘要耗时 | `1733 ms`（约 1.73 s，≤ 60 s） | 真机 `qwen3.8-flash`（`enable_thinking: false`）实测；离线 probe 单次通常 1–4 s；前后台/断网恢复通过 |
   | SC-003 上下文预算与 Token 校准 | 通过（2026-12-06 真机验收） | 分段 `事实 238/500 · 摘要 312/500 · 情绪 51/150 · 近轮 103/300 · 丢弃 0`，人格 `877 / 参考 800`；真实调用 `L=1184 / T=1010 (+17.2%) / C=106 / reasoning=no`（保守高估零低估） |
   | SC-004 离线指令正确数 / 10 | 用户报告 `9/10` | 「笑一个」「笑一下」命中偏低；未注明单轮或双轮，见 T032 |
   | SC-005 恢复在线耗时 | 目测约 `5 s`（≤ 10 s） | 用户报告；无五次逐次计时分布，见 T032 |
   | SC-006 短句播放延迟与音色一致 | 功能验收通过（2026-12-07） | 43 条预合成生成/试听与离线同音色播报确认通过；未另归档 `< 50 ms` 量化 CSV，见 US3 收口 |
   | SC-007 垫场触发情况 | 功能验收通过（2026-12-07） | 默认阈值 `1200 ms`（起点 `userStoppedAt`）、间隔 ≥ 3 轮；未另归档 20 轮量化 CSV，见 US3 收口 |
   | SC-008 记忆查看、删除与清空 | 功能验收通过（2026-12-06） | 设置 > 记忆单删事实/摘要与二次确认四表归零通过，见 US4 实测 |
   | `NLEmbedding` 阈值 | 校准未过放行门槛（盲验 `0/16`） | 拟合阈值 `0.0349`、最小间距 `0.0065`；生产阈值保持 `nil`（仅关键词 + 固定兜底），见 T031 |
   | SC-009 快速指令 p50（可选） | 已跳过（不实施） | 用户明确跳过 US5（T043–T045） |
   | T046 强杀完整性与冷启动补摘要 | `<回填实测日期与通过结论>` | 详见文末「T046 强杀数据完整性与冷启动补摘要实测」 |
2. **在文末追加两节（位于 `## US3 预置短句与垫场` 之后）**：
   - `## T046 强杀数据完整性与冷启动补摘要实测（<实测日期>）`：记录设备/构建、代码链路核验结论（无代码缺口 + 既有磁盘重开单测锚点）、真机主场景（及是否执行可选离线场景）实测过程、四表前后计数、冷启动补齐遥测与新会话回忆结果。
   - `## T048 M3 延迟汇总与 M4 是否启动评估（<日期>）`：引用下节 §5.3 的 003+004 统一 `M_answer` 对比表与 **暂缓启动 M4** 结论及 3 条重评估触发条件，确保 `research.md` 与 `docs/tech-selection.md` 双向一致。

#### 5.3 T047 + T048 `docs/tech-selection.md`（`v3.10 → v3.11`）精确修订契约

**版本号升级**：全文由 `v3.10` 升至 **`v3.11`**。

**逐节精确修订清单**：

| 目标位置 | 原文假设/状态 | `v3.11` 精确修订内容 |
| :--- | :--- | :--- |
| 标题 & 文档状态表（`:1, :5`） | `v3.10`；止步于 M2b 实测 | 标题改为 `v3.11`；状态行开头补充：`v3.11 回写 M3（004）全阶段实测结论与 T048 M4 决策（推翻 NLEmbedding 离线辅助与默认开思考记忆模型假设，修订 §4.4/§4.6/§4.8/§4.9 记忆与离线/预置短句设计；基于 003+004 M_answer 实测明确暂缓启动 M4）` |
| §1 结论摘要第 6 条（`:24`） | `端侧小脑推迟到 M4，且是否启动由量化指标决定；届时首选 Apple Foundation Models，MLX 为备选。` | 保持核心句并追加括号结论：`（M0 已实测国行设备 FM 不可用；M3 收口后基于 003/004 M_answer 实测明确暂缓启动 M4，见 4.10 与第 6 章）` |
| §4.4 独立 ASR 的位置（`:175`） | `SpeechTranscriber（需确认支持 zh-CN）只用于两处：断网时的本地指令识别（4.8），以及可选的本地快速指令通道。` | 改为：V2 已确认 `SpeechTranscriber` 支持且预装 `zh-CN`，M3 离线模式已采用其做端侧转写（旧版 `SFSpeechRecognizer` 离线备选因飞行模式未验证而在生产保持关闭）；在线场景另由 `SFSpeechRecognizer(requiresOnDeviceRecognition = true)` 承担未注视 1b 停口令、静音期“小瓜”唤醒及 009 自我介绍端侧拦截；M3 可选本地快速指令通道（US5）已明确跳过不实施。保留“不采用 WhisperKit”结论。 |
| §4.6 语音合成（TTS）（`:200, :203`） | `:200` 泛述预合成短句 0 延迟；`:203` 写 `AVSpeechSynthesizer，仅断网时使用` | `:200` 更新为 M3 US3 实测落地：初版清单 43 条（问候/道别/附和/垫场/夸奖/离线提示与兜底/回网/动作配话），用同一 `TTSProvider` 批量合成 24 kHz WAV 单活 `active/` 原子缓存并冷启动预加载至内存，默认在冷启动与切换活跃情感 TTS 后自动静默生成（保留设置页手动触发/试听与首页 `.stale` 轻提示），同时被在线垫场与离线模式共享复用；`:203` 修正为：`AVSpeechSynthesizer`（`SystemTTSProvider`）仅作为断网**且无可用同音色预合成缓存（未生成或失效）**时的二次兜底。 |
| §4.8 指令、离线与垫场（`:216-227`） | `:222` 写 `关键词 / NLEmbedding 意图匹配` + `AVSpeechSynthesizer`；`:223` 写 M3 可选本地快速指令；`:225` 写“覆盖率全部待测”；`:227` 写“TTFT 超过阈值” | ① 表格离线模式行更新为：`端侧 SpeechTranscriber（zh-CN；旧版 SFSpeechRecognizer 备选生产关闭）→ 闭集关键词正则匹配（NLEmbedding 层经 T031 盲验 0/16 已关闭）→ 动作 + 同音色预合成短句（失效/缺失时回退 AVSpeechSynthesizer）+ 固定兜底话术`；② 本地快速指令行状态标明 **`已跳过（不实施）`**（004 US5 用户确认跳过）；③ 替换 `:225` 为 M3 T031/T032 实测注记：真机 `-offlineIntentCalibration` 盲验在零误触阈值（余弦距离 `0.0349`、间距 `0.0065`）下词表外命中 `0/16`，**正式推翻 `NLEmbedding` 中文短句辅助匹配假设**，生产保持 `productionPolicy = nil`；真机报告离线闭集指令 SC-004 达 `9/10`（「笑一个/笑一下」命中偏低待后续定位）、回网目测约 `5 s`（`< 10 s`，未采五次分布）；④ `:227` 补全 US3 垫场落地细节：默认阈值 `1200 ms`（起点为本地端点确认 `userStoppedAt`）、同会话间隔 `≥ 3` 轮（DEBUG 滑杆 `200–2000 ms`），垫场期间并发预取首句实质回答 TTS 以保证自然衔接（设计目标 `< 150 ms`）。 |
| §4.9 会话与记忆（`:229-237`） | `:233` 用户转写“需确认可用”；`:235` 写 `人格 ≤ 800、长期事实 ≤ 500、摘要 ≤ 500`；`:236` 写“异步调用文本模型抽取长期事实（含情绪趋势）” | ① `:233` 删去“需确认可用”，注明 V7 已实测百炼提供输入转写（9/9）且已直接落盘，无需端侧转写；② `:235` 修订为 M3 实测确认的 5 段本地预算口径：**人格 + 标签协议实测 `877` 本地单位，800 仅作诊断参考，完整保留不裁剪不阻断**；长期事实 `≤ 500`；摘要 `≤ 500`（本会话 `rolling` + 最近 2 次 `final`）；情绪趋势默认 `≤ 150`（推翻工程初版 `50`——固定中文模板实测 `51–93` 单位；DEBUG 内存滑杆 100–500 可调）；20 轮/重连重建附带最近 4 轮原文独立 `≤ 300`；`TokenEstimator`（中文 1 字/unit、ASCII 4 字符/unit + 10% 余量）经真实调用校准 `L=1184 vs T=1010（+17.2%）`（probe 区间 `+14.1%–42.5%`），保守高估零低估风险；③ `:236` 修正两处实测结论：(a) **情绪趋势（`MoodTrend`）由本地最近 3 次会话 `Turn.userEmotion` 确定性统计得出**，不靠文本模型抽取、不单独存表；(b) **文本整理模型实测推翻“默认调用即可”假设**：复用 `.realtimeBrain` 同域派生 HTTPS endpoint 与 Keychain 主密钥（经可选 `ProviderProfile.memoryModelName` 指定，如 `qwen3.8-flash`，未填时优雅降级不阻断对话），**必须显式关闭思考模式（请求体顶层 `enable_thinking: false`）**——默认思考耗时 `3.4–22.9 s`（p50 `10.05 s`），关闭后降至 `1–2.7 s`（真机实测 `1733 ms`，`reasoning=no`，远低于 60 s）；提示词经 12 轮受控 probe 冻结为 `compact-contract-v12`（对象三段点分 key + 动态已知事实 per-key checklist + rolling 专用 summary-only system，probe 16/18 strict / 18/18 merge / 0 harmful violation）；④ `:237` 补充本地 SwiftData 持久化保障：每轮立即 `save()`、退后台 `beginBackgroundTask` + 20 s 限时保活、强杀后冷启动 `recoverOpenSessions()` + `recoverPending()` 自动补摘要，并在「设置 > 记忆」提供分组查看、单删事实/摘要与二次确认全清。 |
| §4.10 端侧小脑（M4，条件启动）（`:239-252`） | 仅列启动条件与 M0 FM 不可用 | 在 `:252` 后新增 **「M4 启动评估结论（T048，2026-12-08）：暂缓启动」** 子段，写明完整论证与 3 条重评估触发条件（见下方 T048 统一口径）。 |
| §6.2 预算与实测校准（`:361-372`） | 仅含 003 M2b N1/P1 实测 | 保留原表不动，在表后注记段落补充 **004 M3 实测对照**：① US1 开启真实跨会话记忆注入（2026-12-06，n=16 有效回答 / n=21 反馈）：`M_answer` p50 `1589.2 ms` / p90 `1816.4 ms`（`turn_endpoint` `801.2 ms`、`turn_manual_commit` `1.2 ms`、`turn_first_text` `357.1 ms`、`turn_first_sentence` `135.7 ms`、`turn_tts_first_chunk` `291.0 ms`），`M_feedback` p50 `88.3 ms` / p90 `115.2 ms`——证明完整记忆注入对 `turn_first_text` 零劣化（对比 N1 `367.6 ms` 反而略低），总体 `+47.8 ms` 主要来自单场 TTS 首包波动；② US2 T032 在线/离线混合小样本（n=7，未分组）：`M_answer` p50 `1659.9 ms`（仅供参考）；③ 汇总指向 T048 结论：核心瓶颈仍是 800 ms 本地拖尾，优先留待低成本 T060 优化，**暂缓启动 M4**。 |
| §7 实施顺序表（`:384-385`） | M3 未标完成结果；M4 仅写条件启动 | M3 行验收标准列补齐 `✅ 已完成（US1–US4 验收收口，US5 跳过，T046 强杀补摘要已验）`；M4 行改为 `端侧小脑（T048 结论：暂缓启动，见 4.10）`。 |
| §9.1 已决议表（`:409-428`） | 缺 M3 关键决议与 M4 结论 | 在表末追加 4 行：① `离线意图匹配是否启用 NLEmbedding` → `否（T031 盲验 0/16，生产仅用闭集关键词 + 固定兜底）`；② `跨会话记忆文本整理方案` → `复用 .realtimeBrain 同域 HTTPS + qwen3.8-flash，必须顶层 enable_thinking: false 与 compact-contract-v12 动态 checklist`；③ `M3 本地快速指令（US5）` → `不实施（用户明确跳过，云端响应体感可接受）`；④ `M4 端侧小脑是否启动（T048）` → `暂缓启动（003/004 M_answer 越线仅 33–89 ms 且 800 ms 本地拖尾占 >50%，优先待低成本 T060 优化，且国行无 FM 只能走 MLX）`。 |
| §9.2 待验证项表 & 已完成实测结论摘要（`:433, :444, :466`） | `:433` V1 退路仍称 `NLEmbedding 仅作辅助层`；`:466` 止步于 M2b 实测 | ① `:433` V1 退路更新为“M4 若启动只能走 MLX；离线意图匹配在 M3 T031 实测 `NLEmbedding` 盲验 0/16 后已关闭该层，生产仅用闭集关键词 + 固定兜底”；② `:444` V12 时间点加注“（当前 M4 暂缓，暂不执行）”；③ `:466` 之后新增 **`M3 实测（2026-12-06–<T046实测日>，004 M3；iPhone 16 Pro Max / iOS 27.2.1）`** 摘要段，简明涵盖 US1（`1733 ms`、`L=1184/T=1010`、`M_answer 1589.2 ms`）、US4（记忆管理 SC-008）、US2（T031 盲验 `0/16`、SC-004 `9/10`、SC-005 `~5 s`）、US3（43 条同音色自动静默预合成与 `1200 ms` 垫场）、T046（强杀数据完整性与冷启动补摘要）及 T048（暂缓 M4）。 |
| 附录 B 修订记录（`:536` 后） | 止步于 `v3.10` | 新增 `v3.11` 行，精确概括本次 M3 实测修订与 T048 暂缓 M4 结论。 |

**T048 M4 决策核心数据表与四条硬论证（`research.md` 与 `docs/tech-selection.md` 共享同一事实口径）**：
- **实测数据对照**：
  - 003 M2b N1（Release，无记忆，n=27）：`M_answer` p50 **`1541.4 ms`** / p90 `1700.9 ms`（`turn_endpoint` `800.2 ms` 占 **51.9%**、`turn_manual_commit` `1.8 ms`、`turn_first_text` `367.6 ms`、`turn_first_sentence` `135.8 ms`、`turn_tts_first_chunk` `230.2 ms`）；
  - 003 M2b P1（Release，无记忆晚间对比 23:00–23:12，n=27）：`M_answer` p50 **`1532.5 ms`** / p90 `1736.3 ms`（`turn_endpoint` `800.3 ms` 占 **52.2%**、`turn_manual_commit` `2.0 ms`、`turn_first_text` `354.7 ms`、`turn_first_sentence` `157.3 ms`、`turn_tts_first_chunk` `207.3 ms`）；
  - 004 US1（开真实记忆注入，2026-12-06，n=16）：`M_answer` p50 **`1589.2 ms`** / p90 `1816.4 ms`（`turn_endpoint` `801.2 ms` 占 **50.4%**、`turn_manual_commit` `1.2 ms`、`turn_first_text` `357.1 ms`、`turn_first_sentence` `135.7 ms`、`turn_tts_first_chunk` `291.0 ms`；`M_feedback` p50 `88.3 ms` n=21）；
  - 004 US2 T032（在线/离线未分组混合小样本，n=7）：`M_answer` p50 `1659.9 ms` / p90 `4424.5 ms`（仅供参考，不替代分组统计）。
- **暂缓启动 M4 的四条硬理由**：
  1. **未满足“完成所有低成本优化后仍 > 1.5 s”的启动前提**：名义 p50 仅超线 `+33 ~ +89 ms`，而云端推理 + 分句 + TTS 合计仅 `~730–785 ms`，超过 `50%` 的耗时是客户端本地固定 `800 ms` 静音关闭拖尾（`closeSilenceDuration = 0.80 s`）。端侧小脑无法缩短本地静音拖尾；优先做低成本 T060（收紧/自适应关闭拖尾与首句切分）即可把 `M_answer` 压回 `1.3–1.4 s`；
  2. **跨会话记忆注入未导致云端首字劣化**：004 US1 开启记忆后 `turn_first_text`（`357.1 ms`）与 003 无记忆（`354.7–367.6 ms`）基本持平；
  3. **离线与慢轮体感痛点已由 M3 缓解**：离线模式已有 `SpeechTranscriber` + 闭集关键词（`9/10`）+ 同音色 43 条预合成短句 + ~5 s 自动回网，慢轮已有 `1200 ms` 垫场短句，且用户明确跳过 US5 说明当前在线闭集延迟可接受；
  4. **国行 MLX 方案性价比过低且违背核心体验**：M0 已证实国行设备 Apple Foundation Models 硬屏蔽（`deviceNotEligible`），M4 只剩 MLX 路线；在 M1 视觉常驻已占 `~518 MiB` 之上叠加 1.7B–3B 模型将逼近 8 GB 机型 jetsam 与热降频红线，且端侧文本模型**无法听出用户语气**，丧失方案 B 核心差异化体验。
- **后续重评估触发条件（满足任一再重开 M4 评估）**：
  1. 完成 T060 低成本优化（拖尾收紧/自适应 + 首句切分）并做严格高峰复测后，云端 `M_answer` p50 仍持续 `> 1.5 s` 且瓶颈转移至不可优化的云端/网络首字；
  2. 实际使用中高频出现长时间无网/弱网场景，现有离线闭集 + 预置短句无法满足陪伴需求；
  3. 目标设备可用 Apple Foundation Models（解除国行屏蔽），显著降低内存与热负担。

#### 5.4 004 里程碑文档收口契约（分阶段边界）
- **阶段 A（验收前完成）**：
  1. `specs/004-m3-memory-offline/spec.md`：
     - `### User Story 5 - 简单指令更快 (Priority: P3，可选)`（`:81`）标题下补 1 行：`> **状态**：已跳过（用户明确确认不实施，T043–T045 / FR-017 / SC-009 均不纳入 004 交付范围）。`；
     - `FR-017`（`:140`）与 `SC-009`（`:164`）末尾加注 `（已跳过，用户确认不实施）`；
     - 替换文末已过时的 `### US1 分阶段验收`（`:174-176`）为历史收口注记：说明第一阶段 Mock 验证与第二阶段真实生产适配（`BailianTextLLMProvider` + `compact-contract-v12` + 删除 `MemoryMock-v1` + 真机 SC-001/002/003 & Release 回归）均已于 2026-12-06 验收完成；
     - **保持第 7 行 `**Status**: In Progress` 不变**（留阶段 B 改 `Done`）。
  2. `specs/004-m3-memory-offline/quickstart.md`：
     - 第 22 行删除末尾已过时的 `（“设置 > 记忆”管理页为后续 US4。）`；
     - 第 56 行 `## 六、本地快速指令（US5，可选）` 标题后加 `（已跳过，不实施）`；
     - 在现第七节「Mac 上测试」之前新增 `## 七、强杀与冷启动补摘要（T046）`（简明收录 §5.1 主场景 6 步与可选断网冷启动步骤），原「七、Mac 上测试」顺延为「八、Mac 上测试」；
     - `## 验收清单`（`:68-78`）：补勾已于 2026-12-07 真机功能验收通过的 `SC-006`、`SC-007`（均如实标注「2026-12-07 真机功能验收通过，未另存量化 CSV，见 `research.md`」）；`SC-009` 保持 `[ ]` 并标明「（可选，已跳过不实施）」；新增 `- [ ] T046 对话中强杀 App 数据完整性与冷启动补摘要`（阶段 A 完成 T046 实测后如实注明实测日期与结果，勾选框留阶段 B 或按验收同步——为严格恪守验收前不勾选追踪清单规则，阶段 A 先填实测结果但保持 `[ ]`，阶段 B 随 `tasks.md` 一并勾选）。
- **阶段 B（仅在用户明确确认验收后执行）**：
  1. `specs/004-m3-memory-offline/tasks.md`：
     - Phase 7（`:139-141`）T043–T045 保持 `- [ ]`，每行末尾（或 Phase 7 标题下）显式标注 `（已跳过，用户确认不实施）`；
     - Phase 8（`:147-149`）勾选 `- [x] T046`、`- [x] T047`、`- [x] T048`，并附简要实测/结论锚点（如 `docs/tech-selection.md` `v3.11`、M4 暂缓启动）。
  2. `specs/004-m3-memory-offline/quickstart.md`：勾选 `T046` 验收项。
  3. `specs/004-m3-memory-offline/spec.md`：第 7 行 `**Status**: In Progress` → `**Status**: Done`。
  4. `specs/README.md`：
     - 第 12 行 `004-m3-memory-offline` 状态由 `In Progress` 改为 `Done`（描述可注明 US5 跳过）；
     - 第 13 行 M4 行状态由 `未立项` 改为 `暂缓启动（003/004 实测见 tech-selection.md §4.10）`。
  5. `docs/HANDOFF_LEDGER.md`：在 `## 3. 近期关键契约变更` 顶部新增 `[004-m3-phase8-polish]` 里程碑收口记录，并滚动裁剪最旧条目确保总行数严格 `≤ 100` 行。

---

### 6. 原子化施工步骤（自底向上）

#### 阶段 A：真机实测、文档修订与独立复审（用户验收前）

- **Step 1：执行 T046 真机「对话中强杀 App」与冷启动补摘要验证**
  - 改动文件：无（只读真机实测）
  - 改动要点：向用户给出 §5.1 主场景（及可选断网冷启动附加场景）的精确操作清单，请用户在参考真机（Debug 构建）完成强杀实测并回传观测结果（实测日期、强杀前后四表计数、`memoryMaintenanceStatus`、`memoryLastCallDiagnostic`、`设置 > 记忆` 新增摘要/事实、新会话回忆是否成功）。若用户实测暴露真实持久化或冷启动恢复缺陷，立即停工上报，转入偏差止损。
  - 最小验证：确认主场景步骤 4、5、6 观测证据齐全，无数据库损坏、无丢已完结轮次、无补摘要失败。

- **Step 2：修订 `specs/004-m3-memory-offline/research.md`**
  - 改动文件：`specs/004-m3-memory-offline/research.md`
  - 改动要点：按 §5.2 补齐顶部 `## 实测结果` 汇总表（消除全部 `待填`），并在文末追加 `## T046 强杀数据完整性与冷启动补摘要实测` 与 `## T048 M3 延迟汇总与 M4 是否启动评估`。
  - 最小验证命令：
    ```bash
    git grep -n "待填" specs/004-m3-memory-offline/research.md || true
    ```
    （预期：零命中）

- **Step 3：修订 `docs/tech-selection.md`（升级 `v3.10 → v3.11`）**
  - 改动文件：`docs/tech-selection.md`
  - 改动要点：按 §5.3 逐节更新标题/状态表、§1 第 6 条、§4.4、§4.6、§4.8、§4.9、§4.10（含 T048 暂缓 M4 完整论证与 3 条重评估条件）、§6.2（补充 004 US1 延迟对照）、§7、§9.1、§9.2（更新 V1/V12 与新增 M3 实测摘要段）及附录 B `v3.11`。
  - 最小验证命令：
    ```bash
    git grep -n "v3.11\|暂缓启动\|enable_thinking\|0/16\|1589.2" docs/tech-selection.md
    ```
    （预期：全部命中且无残留旧“需确认支持 zh-CN”“输入转写事件，需确认可用”表述）

- **Step 4：同步修订 `specs/004-m3-memory-offline/spec.md` 与 `quickstart.md`（阶段 A 内容）**
  - 改动文件：`specs/004-m3-memory-offline/spec.md`、`specs/004-m3-memory-offline/quickstart.md`
  - 改动要点：按 §5.4 阶段 A 要求同步 US5 跳过说明、清理 `spec.md` 文末过时的第一阶段 Mock 段落（保持 `Status: In Progress`）、在 `quickstart.md` 增补 T046 手动步骤与补勾既往已验收的 SC-006/SC-007 并标注 SC-009 跳过。
  - 最小验证命令：
    ```bash
    git grep -n "T017/T021整体及US1最终验收尚未完成\|后续 US4" specs/004-m3-memory-offline/ || true
    ```
    （预期：零命中）

- **Step 5：只读回归验证与独立复审闭环（`task-review-loop`）**
  - 改动文件：无（只读门禁与复审）
  - 改动要点：运行 §7.2 全部门禁命令确认代码零改动、全量单测零回归、零敏感信息残留、文档交叉数字完全一致；随后调用 `task-review-loop` 进行独立只读复审闭环，零阻断后向用户汇报验收（**阶段 A 结束，停步等待用户明确确认验收**）。
  - 最小验证命令：见 §7.2。

#### 阶段 B：用户明确确认验收后的里程碑收口落盘

- **Step 6：勾选 `tasks.md`、切 `Done` 与更新台账**
  - 改动文件：`specs/004-m3-memory-offline/tasks.md`、`specs/004-m3-memory-offline/quickstart.md`、`specs/004-m3-memory-offline/spec.md`、`specs/README.md`、`docs/HANDOFF_LEDGER.md`
  - 改动要点：严格按 §5.4 阶段 B 落盘——勾选 T046–T048 与 `quickstart.md` T046 项、显式标注 Phase 7 T043–T045 跳过、`spec.md` 与 `specs/README.md` 切 `Done` 并更新 M4 暂缓状态、更新 `docs/HANDOFF_LEDGER.md` 并核验总行数 `≤ 100`。
  - 最小验证命令：
    ```bash
    wc -l docs/HANDOFF_LEDGER.md && git diff --stat
    ```

---

### 7. 确定性验收检查矩阵与门禁命令

#### 7.1 检查矩阵（严禁弱检查或模糊放行）
| 检查维度 | 覆盖类别 | 检查项 | 必须满足的确定性底线 |
| :--- | :--- | :--- | :--- |
| T046 真机强杀 | 正例 | 对话进行中强杀 App → 冷启动补摘要 → 新会话回忆 | 强杀前已完成轮次计数与文本 100% 保留、无读取/保存错误；冷启动出现 `已补齐 1 次会话记忆` 与 `HTTP 200 · reasoning=no`；摘要数 `+1`；新会话成功回忆新事实 |
| T046 代码完整性 | 兼容回归 | `MemoryFoundationTests` + `MemoryMaintenanceTests` + 全量单测 | 源码零改动；`swift test` 全量 **672/672（70 suites）** 通过 |
| T047 `research.md` | 正例/边界 | 汇总表完整性与零编造校验 | `specs/004-m3-memory-offline/research.md` 零 `待填`；SC-001/004/005/006/007 不得编造未采集量化分值或 CSV；T046 与 T048 实测节已落盘 |
| T047 `tech-selection.md` | 正例 | 版本升至 `v3.11` 与 M3 推翻/修正项逐条落地 | 顶部标题、状态行与附录 B 均为 `v3.11`；§4.4/§4.6/§4.8/§4.9/§6.2/§7/§9.1/§9.2 全部覆盖 `NLEmbedding` 0/16 关闭、43 条预合成与离线复用、`enable_thinking: false`、`compact-contract-v12`、人格 877 / 情绪 150 / `L=1184 T=1010`、US5 跳过 |
| T048 M4 结论 | 一致性 | 003 与 004 `M_answer` 实测数字跨文档核对 | `research.md` 与 `tech-selection.md` 中 N1 `1541.4 ms`、P1 `1532.5 ms`、US1 `1589.2 ms`、`turn_endpoint` `800.2/800.3/801.2 ms`、`turn_first_text` `367.6/354.7/357.1 ms` 与源文档逐字一致；明确写出「暂缓启动 M4」与 3 条重评估条件 |
| 红线与隐私 | 异常反例 | 验收前红线、隐私脱敏与代码边界 | 阶段 A `git diff --name-only` 仅含阶段 A 4 个文档文件（不含 `tasks.md`/`specs/README.md`/`HANDOFF_LEDGER.md`/任何 `.swift`）；新增内容零 API Key、零个人隐私原文、零其他厂商配置泄露 |
| 阶段 B 收口 | 正例 | 里程碑状态与台账行数 | 仅在用户确认验收后：`tasks.md` T046–T048 全勾、T043–T045 标跳过未伪造勾选；`spec.md` 与 `specs/README.md` 为 `Done`；`wc -l docs/HANDOFF_LEDGER.md <= 100` |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标记忆恢复单测（验证 T046 磁盘重开与 pending 恢复零回归）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter 'MemoryStoreTests|MemoryMaintenanceTests'

# 2. 全量纯逻辑单测（验证 672/672 零回归）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. 文档零残影与一致性检查（阶段 A 验收前执行）
git grep -n "待填" specs/004-m3-memory-offline/research.md || true
git grep -n "需确认支持 zh-CN\|输入转写事件，需确认可用" docs/tech-selection.md || true
git grep -n "T017/T021整体及US1最终验收尚未完成" specs/004-m3-memory-offline/spec.md || true

# 4. 变更边界、格式与脱敏检查
git diff --check
git diff --stat
git status -s
```

---

### 8. 项目附加产出要求
- **`docs/CODEBASE_MAP.md`**：本任务不新增/修改任何代码模块边界、生产入口或公共设施，**无需修改**。
- **`docs/HANDOFF_LEDGER.md`**：待用户明确确认验收进入阶段 B 后，按 §5.4 同步新增 `[004-m3-phase8-polish]` 收口记录，并滚动裁剪最旧条目使总行数严格 `≤ 100` 行。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：文档措辞润色、Markdown 表格列宽/排版格式、非实质性的标题锚点整理（不改变任何数据口径、结论与验收边界）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. T046 真机「对话中强杀 App」实测暴露任何真实代码缺陷（如已完成轮次丢失、冷启动未补齐 `endedAt` / 未触发 `recoverPending()`、SwiftData 打开失败或崩溃）——不得在本单内顺手改业务代码，须立即停工上报并另起修复项或经用户拍板扩展范围；
  2. 核对过程中发现 `003` / `004` 源文档数字与本单 §5.2/§5.3 存在不一致；
  3. 需要修改 §4.1 文件改动表之外的任何文件（尤其是 `App/` 或 `Packages/` 源码）；
  4. 需要放宽隐私脱敏红线、或试图在用户确认验收前勾选 `tasks.md` / 改 `Done` / `git commit`；
  5. 实测或审稿发现新的阻断项。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->
