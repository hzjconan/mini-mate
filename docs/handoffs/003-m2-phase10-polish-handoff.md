# 003 M2 Phase 10 Polish 收口 执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `9f48b83`
- **关键基线**：Swift 6 / Xcode 26 / iOS 26+；参考真机 iPhone 16 Pro Max；台账记录的最近全量单测基线为 **378/378（42 suites）**；本任务不读取、不复制、不打印任何真实 API Key 或用户私有厂商配置。
- **拍板决议摘要**：2026-12-04 用户按全部推荐项拍板（1A 完整 M2b 分场矩阵含独立 N0 与 CSV 落盘、2A 补齐最小指标埋点修正且无法推断保持 `nil`、3A 本单只测基线与判定且 T060 触发后保持未勾并另立项、4A 保留 `M_feedback` 本地端点确认口径并同步澄清 `spec.md` / `tech-selection.md` §6.1 / `research.md`）。

> **红线声明**
> - 设计阶段仅创建本执行单；实施阶段也必须等用户拍板定稿后才能开始。未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/003-m2-voice-conversation/tasks.md` 或 quickstart 验收项。
> - `docs/handoffs/` 历史执行单只读留档，严禁移动、重命名、删除或“顺手修订”。
> - API Key 只存 iOS Keychain（App）或环境变量（`mm-probe`）；严禁写入仓库、日志、测试夹具、执行单、聊天汇报。实施方不得读取 Keychain、App 设置页中的用户私有配置、shell 环境变量值或 `.env*` 文件。
> - 开发 / Debug 隐私红线：不得擅自读取用户配置的其他模型厂商任何信息；本任务只允许使用仓库已提交文档中已有的厂商/方案结论。
> - `Assets/voice-samples/` 含个人声音，严禁读取、上传、复制或提交；密钥扫描必须排除该目录。
> - 密钥扫描命中疑似内容时，严禁输出或复制原文；只记录 `path:line`、命中类型与脱敏类别，并立即停工请用户本地核验。
> - 纯逻辑改动遵守 Constitution V：先写/改确定性测试，再实现；不得引入第三方依赖。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：完成 `specs/003-m2-voice-conversation/tasks.md` Phase 10 的 T059–T062：补齐 M2b 真机指标与 quickstart 验收证据、核查日志/夹具无 Key、把实测结论回写 `docs/tech-selection.md`。
- **选择理由**：用户已在候选中拍板“003 Polish 收口”。前置依赖已核验：US1–US6 已勾选；T024 / `research.md` 已明确方案 B 跨厂商组合成立，US7（T056–T058）为方案 C 条件任务，不适用，不纳入本单。
- **摸底关键发现**：
  1. **仅补晚间高峰 20 轮不足以完成当前表格**：`research.md` 的 M2b 表中 `M_feedback`、`M_answer`、分段耗时、`M_bargein`、SC-003、SC-008 全部为“待填”；SC-005 要求常态与高峰各 20 轮以上，因此本任务必须补齐常态基准、打断样本与静默上传证据，不能只跑高峰 20 轮。
  2. **当前指标埋点不足以支撑 T060 的真实判断**：Manual 模式下服务端通常不提供 `speechEnded`；现有 `endpointLatency` 依赖该事件，且 `userStoppedAt` 是本地闸门 800 ms 拖尾后的 close 时刻，导致面板中的 `M_answer` 不包含这 800 ms；Manual commit/create 客户端耗时也没有任何时间戳。若不先做最小埋点修正，填入 research 的数据会系统性偏乐观，且无法评估 T060。
  3. **T060 是条件优化任务，不能写成施工分支**：推荐把它固化为“完成统一基线测量、门禁判定与文档回写；优化实验不纳入本单，触发后 T060 保持未勾并由用户另行立项”的终态，避免实施方在未确认收益/风险前擅自改延迟参数。
  4. **SC-004 上游文字与 Manual 架构冲突**：`spec.md` 第 40 行与 `tech-selection.md` §6.1 都按“用户实际停止发声”描述起点，但固定 800 ms 本地拖尾使该字面口径不可能达标；必须把“端点确认后反应”与“用户实际停声后总等待”拆成两个明确指标并由用户拍板。

### 2. 待用户拍板的决策清单

1. **测量收口范围**
   - **1A（推荐）**：按完整 M2b 收口矩阵测量：独立 N0 SC-003 外放 10 轮（只计自问自答/误打断，不进延迟基线，失败事件不可通过重测抹除）、N1 常态 baseline ≥20 轮、P1 晚间高峰 baseline ≥20 轮、N2 独立 10 次插话、N3 静默 1 分钟上传字节数；各场 CSV 落盘到 `debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv`；测量后再用 Debug build 跑一次 TTS 网络探针，导出运行时 JSONL 供脱敏扫描。理由：当前 research 表与 SC-005/SC-006/SC-008 都缺这些数据，且 SC-003 失败事件不能被延迟 baseline 的清空重测洗掉，只有分场完整矩阵才能让 T059/T062 真正收口。
   - **1B**：只做 quickstart 第七节的晚间高峰 20 轮。*差量：若选 1B，需由 designer 先把下篇测量步骤缩为高峰单块；`research.md` 常态列、SC-003/SC-006/SC-008 仍只能保留“待填”，T062 只能写部分结论，不能把 M2b 收口。*
2. **是否先做最小指标埋点修正**
   - **2A（推荐）**：先修正 `TurnMetrics` / 引擎埋点：新增估算实际停止发声点（`estimatedSpeechEndAt`）与 Manual commit 时间戳（`manualCommitStartedAt` / `manualCommitFinishedAt`）及派生属性 `manualCommitLatency`，使 `M_answer` 表示“估算实际停止发声 → 首个回答音频播放”的用户体验总延迟，并新增 `turn_manual_commit` 指标；无法可靠推断停声点的路径一律保持 `estimatedSpeechEndAt == nil`，严禁用 `userStoppedAt` 伪造成回退。理由：否则 T060 的 800 ms 拖尾与 commit 耗时无法测量，M4 门槛判断会失真。
   - **2B**：不改代码，直接按现有面板抄数。*差量：若选 2B，需由 designer 先把下篇代码/测试步骤删除；但必须在 research 与 tech-selection 中明确 `M_answer` 不含本地 800 ms 拖尾、端点/Manual commit 分段缺失，T060 无法得出可靠前后对比，只能记录限制性结论。*
3. **T060 条件优化的处理策略**
   - **3A（推荐）**：本单只做统一基线测量与门禁判定；优化实验不纳入本单。无论结果如何都先完成 measurement report、密钥扫描与文档回写；只要常态或高峰 `M_answer p50 > 1.5 s`，实施方不得改参数，而是在最终汇报中注明“T060 已触发、优化另行立项”，`tasks.md` 的 T060 保持未勾，Phase 10 不完整收口。理由：首句切分与 800 ms 拖尾直接影响截尾、误触发与体验，不应在验收测量任务中被自动改入。
   - **3B**：用户预先授权在本单内做窄范围优化对比。*差量：若选 3B，下篇需新增首句下限可调化、拖尾参数 A/B 轮次、额外真机测量与回归门禁；任务规模和用户配合时间显著增加，需由 designer 重写施工步骤。*
4. **SC-004 验收口径与上游文档同步**
   - **4A（推荐）**：保留 `M_feedback` 的本地端点确认口径（`userStoppedAt` / E-1 `userSpeechEnded` → Thinking 首次实际应用），并**同时**修订 `specs/003-m2-voice-conversation/spec.md:40`（加澄清注释/精确化起点表述）、`docs/tech-selection.md` §6.1（第 349–359 行）与 `specs/003-m2-voice-conversation/research.md`，明确注明 **“SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking”**，用户实际感知的 ~0.8 s 本地拖尾与指令核查耗时改由 `M_answer`、`turn_endpoint` 如实暴露。理由：在固定 800 ms 本地拖尾下，`spec.md:40` 与 `tech-selection.md:349` 原文字面与 Manual 架构直接冲突，三处同步澄清可彻底避免误读。
   - **4B**：保留本地端点确认口径，并在 `docs/tech-selection.md` §6.1 与 `specs/003-m2-voice-conversation/research.md` 明确注明“SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking”，但**保持 `specs/003-m2-voice-conversation/spec.md` 不动**。*差量：若选 4B，需从 §4.1 文件改动表、§5.5、Step 5、§8 移除 `specs/003-m2-voice-conversation/spec.md`（并将其加入 §4.2 明确不做清单），仅在 `tech-selection.md` §6.1 与 `research.md` 记录该口径偏差与说明。*
   - **4C**：坚持按 `spec.md:40` / `tech-selection.md:349` 字面的“用户实际停止发声 → Thinking”解释 SC-004。*差量：若选 4C，固定 800 ms 拖尾将导致 SC-004 预计直接未达标；需由 designer 重写 §5.1（`M_feedback` 改为 `estimatedSpeechEndAt → thinkingShownAt`）、§5.5 与测量结论步骤，本单按记录未达标上报并另行 redesign。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码与文档锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| Phase 10 任务源 | `specs/003-m2-voice-conversation/tasks.md:170-175` | T059–T062 原文；T060 为条件任务 |
| US7 条件依赖 | `specs/003-m2-voice-conversation/tasks.md:162-166`、`specs/003-m2-voice-conversation/tasks.md:179-185` | US7 仅在 T024 结论为方案 C 时执行；当前方案 B 已成立 |
| FR-018 / FR-019 | `specs/003-m2-voice-conversation/spec.md:178-181` | 每轮记录 M_feedback/M_answer/M_bargein/分段耗时并可导出；日志不得含 API Key |
| SC-001–SC-009 | `specs/003-m2-voice-conversation/spec.md:197-205` | SC-005 明确要求常态与高峰各 20 轮以上；SC-006 要求 10 次插话 |
| SC-004 原始字面口径 | `specs/003-m2-voice-conversation/spec.md:40`、`specs/003-m2-voice-conversation/spec.md:200` | 第 40 行写“我说完后 100 ms 内进入 Thinking（M_feedback）”；与 Manual 固定 800 ms 拖尾冲突，按决策 4A 澄清 |
| quickstart 高峰与验收清单 | `specs/003-m2-voice-conversation/quickstart.md:69-90` | 当前 SC-001–SC-006、SC-008 未勾，SC-007/SC-009 已勾；实施方不得擅自改勾选态 |
| SC-001/SC-002 已有证据 | `specs/003-m2-voice-conversation/research.md:73-81`、`specs/003-m2-voice-conversation/research.md:103-113` | V4–V7（含第 76 行声学优先 instructions 3/3 连续两轮达 SC-002）与 US3 三轮真机语气验收已落盘；收口时可据用户确认勾选，不需重复测量 |
| M2b 待填表与旧验收状态 | `specs/003-m2-voice-conversation/research.md:95-101`、`specs/003-m2-voice-conversation/research.md:131-149` | 本任务主要补齐对象；`research.md:101` 仍写“完整 SC-003/SC-004/SC-008 矩阵、V8/V3 与高峰补测尚未完成”，Step 9 须同步修订 |
| 现有 TurnMetrics 字段/派生值 | `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:5-25`、`Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:33-59` | 当前 `userStoppedAt` 是本地 gate close；`endpointLatency` 依赖 `serverSpeechEndAt`；无 Manual commit 时间点与派生属性 |
| 指标写入 recorder | `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:61-84` | 只记录非 nil、非负、有限值；新增 `manualCommitLatency` 必须沿用此防御口径 |
| 高峰判定 | `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:86-90` | 本地时间 20:00–22:00，含 20:00 不含 22:00；CSV 不分桶，测量必须按场次清空/导出 |
| 默认 800 ms 关闭拖尾 | `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:21-25` | `VoiceGateParams.closeSilenceDuration = 0.80` |
| gate close 判定 | `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:98-112`、`Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:161-170` | 引擎调用 `voiceGate.process(chunk, threshold:)`；open 后连续非人声累计达到 `closeSilenceDuration` 才返回 `.close` |
| 分句下限现状 | `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:57-66`、`Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:147-157` | 首句逗号切分下限默认 6 字、最大 40 字；本单严禁擅自调参 |
| 引擎配置 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:5-28` | `voiceGateKind` / `voiceGateParams` 注入点；`TurnRuntime` 默认分句器位于 `RealtimeTextConversationEngine.swift:262-264` |
| 输入块 close edge 与三条 close 路径 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:768-774`、`:842-860`、`:870-877`、`:954`、`:1033-1040` | `processInputChunk` 顶部第 773 行计算局部 `now`；引擎经 `voiceGate.process(chunk, threshold:)` 走唤醒连说 close（`:855-859`）、flush 期间 close（`:874-876`）、普通 close（`:1033-1040`，先 `interceptVoiceCommandOnGateCloseIfNeeded()` 再 `endUserSpeechLocally()` / `finishUserTurnIfConnected()`）；唤醒上限截断位于 `:847-852` |
| flush 完结兜底与服务端兼容边界 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:1650-1654`、`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2291-2303` | `flushPendingWakeTurnIfNeeded` 末尾 `:1652` 调用 `endUserSpeechLocally()`；`handleServerSpeechEnded()` 位于 `:2291-2303`；两处均不得写入/回填 `estimatedSpeechEndAt` |
| 上传字节计数 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2010-2025` | 仅在 gate open + connected + 非重连且 `session.send` 成功后累计 |
| Manual commit 调用 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2027-2045` | 本单在此测量客户端 `session.finishUserTurn()` 调用耗时 |
| 本地端点写入 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2136-2147` | `endUserSpeechLocally` 当前 `userStoppedAt` 写入点；本单扩展可选 `estimatedSpeechEndAt` 参数 |
| 首字/首句/首播时间 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2198-2202`、`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2359-2364`、`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2702-2706` | 分段指标已有基础，不重复造采集层 |
| 指标归档 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:3379-3389` | turn 收尾时写入 `LatencyRecorder`；新增指标须随同一归档路径导出 |
| 集成测试现有桩 | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift:108-295`、`:433-464`、`:1614`、`:4397-4467` | `StopSuspendingPhraseRecognizer`（`:4397-4467`）已支持挂起/释放 `stopListening()` 且 `lastTranscript == nil`，可直接复用；`ControlledRealtimeSession`（`:108-295`）需按需增加 test-only `suspendsFinishUserTurn` 挂起钩子；`updateVoiceGateKind(.speechDetector)`（`:1614`）可直接触发 SpeechDetector 边界 |
| 面板指标与导出 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:10-18`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:266-287` | `metricKeys`、p50/p90 汇总、CSV 导出、清空指标与字节计数 |
| 面板轮次明细 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:329-339` | 分段耗时与 M_feedback/M_answer/M_bargein 展示 |
| 状态、闸门模式与上传字节展示 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:22-35`、`:210`、`:251`、`:463-482` | N3 前置与结束后复核入口（连接状态、闸门状态、闸门模式、视线决策、注视状态、已上传音频） |
| 拖尾滑杆 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:201-206` | 可现场调 `closeSilenceDuration`；本单测量期间必须保持默认 0.80 s |
| 闸门类型切换入口 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:132-142` | 第 141 行可切 `SpeechDetector`；本单测量必须锁定默认 `Energy`，否则“close edge - 0.8 s”估算口径失效 |
| LatencyRecorder CSV | `Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift:3-4`、`Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift:48-68` | nearest-rank p50/p90、CSV 只含聚合行，不含逐轮样本；异常轮处理必须遵守 §5.2 |
| data-model 现有口径 | `specs/003-m2-voice-conversation/data-model.md:99-112` | 需随埋点修正同步澄清 |
| tech-selection 版本头与方案 B/Manual | `docs/tech-selection.md:1-5`、`:139-147`、`:165-170`、`:512-526` | 头部当前标 `v3.9`、附录 B 最新行 `v3.8`；T062 升级版本号并补齐附录 B 修订记录 |
| tech-selection 指标定义 | `docs/tech-selection.md:347-359` | 第 349 行标题写“起点均为用户实际停止发声的时刻”，与拟澄清的 `M_feedback` 口径冲突，T062 必须同步修订 |
| 延迟定义与预算 | `docs/tech-selection.md:361-371`、`docs/tech-selection.md:382` | `M_answer` 1.5 s 为 M4 门槛；第 7 章 M2b 验收行位于 `:382` |
| V4–V9 表与已完成摘要 | `docs/tech-selection.md:428-444`、`docs/tech-selection.md:445-459` | V4–V7 已测；V8（`:439`）待 N0+N2 证据回写，V9（`:440`）已有 US5/SC-007 证据待回写；`:445-459` 追加 M2b 实测摘要 |
| V9 已有真机证据 | `specs/003-m2-voice-conversation/research.md:115-121`、`specs/003-m2-voice-conversation/research.md:146` | US5 12/12 验收与 SC-007（2026-12-04）通过记录已存在；T062 不得把 V9 伪写成本任务新测 |
| SecretRedactor | `Packages/MiniMateKit/Sources/MMConversation/Transport/SecretRedactor.swift:3-21` | Bearer、sk-token、敏感 JSON 字段脱敏规则 |
| 夹具录制脱敏 | `Packages/MiniMateKit/Sources/MMConversation/Transport/FixtureRecordingTransport.swift:41-45`、`Packages/MiniMateKit/Sources/MMConversation/Transport/FixtureRecordingTransport.swift:58-70`、`Packages/MiniMateKit/Sources/MMConversation/Transport/FixtureRecordingTransport.swift:84-95` | 握手头不记录；header 值加入脱敏集；上行音频默认过滤 |
| 既有 fixture 防泄漏测试 | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift:726-747` | bundled fixture 不得含 Bearer/sk/Authorization，且 outbound 不得带原始音频 |
| TTS probe 日志脱敏 | `Packages/MiniMateKit/Sources/MMConversation/TTSNetworkProbe.swift:16-18`、`Packages/MiniMateKit/Sources/MMConversation/TTSNetworkProbe.swift:1054-1062` | probe JSONL 的 error/endReason 边界脱敏 |
| 真机部署脚本与忽略规则 | `scripts/deploy-ios.sh:4-8`、`.gitignore:22` | 支持 `--configuration Debug|Release`；`/debug/` 已 gitignore，用于本地落盘测量 CSV 与 probe JSONL |

#### 3.2 环境与第三方依赖实测陷阱

- **全屏调试面板影响渲染 tick**：台账 `docs/HANDOFF_LEDGER.md:27` 已记录，推入全屏 `AvatarDebugPanel` 时底层 `RealityView` 暂停；测量对话期间不得一直开着调试面板，只能在每场结束后进入面板读数/导出。
- **M_feedback 双 recorder 不得混用**：App 侧会把 Thinking 反馈同时写入场景 recorder 并回调引擎 recorder；本任务唯一事实源是“对话调试面板”内引擎 `latencyRecorder` 的汇总/CSV。形象调试面板中的反馈耗时只作交叉参考，严禁把两个 recorder 的样本混合计算。
- **清空按钮只重置聚合指标与字节计数**：引擎 `resetDiagnostics()` 当前仅重建 `LatencyRecorder`、清零上传字节/错误/输入电平（`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:738-744`），不会清空 recent turn 明细；测量判定必须以清空后的聚合 CSV/count 为准，不得用残留明细反推样本归属。
- **沙盒内 Swift 测试缓存**：若实施环境因沙盒无法写 Clang Module Cache，使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；普通本机终端直接 `swift test`。
- **Swift 6.4 Clock 命名冲突**：源码/测试中引用时钟协议必须写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **Manual commit 尾音**：`BailianRealtimeSession.finishUserTurn()` 已先 flush PCM 重采样尾音再 commit/create（`Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift:609-629`）；本单只测量，不得绕过或重构该顺序。
- **网络环境影响真实延迟**：`research.md:90` 已记录代理/VPN 对 TTS 建连影响显著；常态/高峰测量必须使用同一网络类型与代理状态，并在测量记录中写明。
- **峰值分桶不在 CSV 内**：`isPeakHour` 只存在 `TurnMetrics`，`LatencyRecorder.csv()` 不分常态/高峰；每个测量场次开始前必须清空指标，结束后立即导出/抄录，不能混场。
- **Debug 与 Release 不可混用**：延迟验收统一用 Release 真机 build；DEBUG TTS 网络探针只用于 T061 的运行时日志抽查，不用于性能数据。
- **输入块粒度误差**：iOS tap `bufferSize: 1024`（`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:936-963`），估算实际停声点存在约一个输入缓冲（通常约 20–25 ms）的量化误差；文档中必须保留该口径，不得伪造成精确声学端点。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift` | 修改 | 新增估算实际停声点与 Manual commit 时间点、派生耗时与 recorder 指标；澄清 M_answer / endpoint / firstText 口径 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 在本地 gate close 时写入估算实际停声点；在 `finishUserTurn()` 前后写入 Manual commit 时间戳；不改编排、重连、隐私闸门行为 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift` | 修改 | 更新/新增确定性派生指标、CSV、逆序与缺省防御测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | 新增 gate close 估算停声点与 Manual commit 耗时集成测试；必要时仅扩展测试专用 controlled session，不改生产 API |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 指标列表与轮次明细补入 `turn_manual_commit`；端点行文案改为准确口径；复用现有 CSV 导出 |
| `specs/003-m2-voice-conversation/spec.md` | 修改 | 仅按决策 4A 澄清 SC-004 的 M_feedback 起点为本地端点确认/E-1；不得改动其他需求或验收数值 |
| `specs/003-m2-voice-conversation/data-model.md` | 修改 | 同步 TurnMetrics 新字段与指标定义 |
| `specs/003-m2-voice-conversation/quickstart.md` | 修改 | 把第七/八节及验收说明补成可执行的测量口径；不得擅自勾选验收项 |
| `specs/003-m2-voice-conversation/research.md` | 修改 | 填入真实测量数据、样本数、异常口径、T060 门禁判定与密钥扫描结果 |
| `docs/tech-selection.md` | 修改 | 数据齐全后回写版本头、厂商/方案、§6.1 指标定义（含 SC-004 说明）、M2b 指标、§6.2 延迟预算修订、第 7 章、§9.2 V8/V9 状态与已完成摘要、附录 B 新版本记录 |

#### 4.2 明确不做清单（Non-Goals）

- 严禁实施 US7 / T056–T058；方案 C 仍是不启用的备选。
- 严禁调整 `closeSilenceDuration` 默认值、首句下限、`maxSentenceLength`、TTS 策略、M4 启动状态或任何对话生产行为；本单只允许增加测量时间戳与面板展示。
- 严禁接入/查询备选厂商，严禁读取用户 Keychain、App 设置、`.env*` 或 shell 环境变量值。
- 严禁读取、复制、上传或提交 `Assets/voice-samples/`；严禁把用户语音转写以外的音频写入夹具或日志。
- 严禁删除 DEBUG TTS 网络探针、处理半死连接遗留优化、重构 `BailianRealtimeSession` 或改公共会话协议；这些不是本任务目标。
- 严禁勾选 `tasks.md` / quickstart 验收项、更新 `HANDOFF_LEDGER.md` / `CODEBASE_MAP.md`、`git commit` 或 `git push`，直到用户明确确认验收并进入收口。
- 不新增第三方依赖、不新增持久化后端、不改变密钥存储位置。

### 5. 文档结构与事实口径契约

#### 5.1 修正后的指标时间点、Swift 接口与派生口径

`Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift` 必须严格采用以下公开符号（命名完全一致，不得另造同义词；既有字段与 `init(turnID:driverID:isPeakHour:)` 默认行为保持兼容）：

- **新增静态指标键**：`public static let manualCommitMetricKey = "turn_manual_commit"`
- **新增存储属性**：
  - `public var estimatedSpeechEndAt: TimeInterval?`
  - `public var manualCommitStartedAt: TimeInterval?`
  - `public var manualCommitFinishedAt: TimeInterval?`
- **新增与更新的派生属性**：
  - `public var manualCommitLatency: TimeInterval?` → `duration(from: manualCommitStartedAt, to: manualCommitFinishedAt)`（**新增**）
  - `public var mFeedback: TimeInterval?` → `duration(from: userStoppedAt, to: thinkingShownAt)`（不变）
  - `public var mAnswer: TimeInterval?` → `duration(from: estimatedSpeechEndAt ?? userStoppedAt, to: firstAudioPlayedAt)`（**更新**）
  - `public var endpointLatency: TimeInterval?` → `duration(from: estimatedSpeechEndAt, to: userStoppedAt)`（**更新**；`estimatedSpeechEndAt == nil` 时必须返回 `nil`，不再读取 `serverSpeechEndAt`）
  - `public var firstTextLatency: TimeInterval?` → `duration(from: manualCommitStartedAt ?? serverSpeechEndAt ?? userStoppedAt, to: firstTextAt)`（**更新**）
  - `public var firstSentenceLatency: TimeInterval?` / `ttsFirstChunkLatency: TimeInterval?` / `mBargeIn: TimeInterval?`（不变）
- **`record(into:includeFeedback:)`**：紧接 `Self.endpointMetricKey` 之后、在 `Self.firstTextMetricKey` 之前追加 `if let value = valid(manualCommitLatency) { recorder.record(value, metric: Self.manualCommitMetricKey) }`。

各字段与派生指标的精确事实口径：

| 字段 / 指标 | 精确口径 |
| :--- | :--- |
| `estimatedSpeechEndAt` | 估算用户实际停止发声时刻。仅 `config.voiceGateKind == .energy` 且 `closeSilenceDuration` 有限非负时的三条本地 close 路径（普通本地 close / 唤醒连说 close / flush 期间 close）可写：`close edge - config.voiceGateParams.closeSilenceDuration`。唤醒补发达到 `maxWakeReplayDuration` 上限、SpeechDetector 路径、服务端 `speechEnded` 兼容边界或任何无法可靠推断的情况**一律保持 `nil`**；严禁把 `userStoppedAt` 写入该字段充当回退。允许约一个输入缓冲（约 20–25 ms）的量化误差。 |
| `userStoppedAt` | 本地端点确认并发出 E-1 `userSpeechEnded` 的时刻；普通路径发生在 gate close 后的端侧指令核查完成之后，保留现有事件语义，不代表声学上的精确停声点。 |
| `thinkingShownAt` | App 状态机首次实际进入 Thinking 的时刻。 |
| `manualCommitStartedAt` / `manualCommitFinishedAt` | 引擎调用 `RealtimeTextSession.finishUserTurn()` 前后客户端时间。该耗时只表示本地 flush/append drain + commit/create 帧写入返回，不包含服务端生成思考时间；调用抛错时不写 `manualCommitFinishedAt`。 |
| `firstTextAt` / `firstSentenceAt` / `firstAudioChunkAt` / `firstAudioPlayedAt` | 沿用现有实现，不改事件含义。 |
| `M_feedback`（`mFeedback`） | `userStoppedAt → thinkingShownAt`。这是按决策 4A 澄清后的 SC-004“本地端点确认/E-1 后反馈反应时间”；**SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking**，端点拖尾与指令核查成本由 `M_answer` / `turn_endpoint` 暴露。 |
| `M_answer`（`mAnswer`） | `estimatedSpeechEndAt ?? userStoppedAt → firstAudioPlayedAt`。Energy 测量轮必须使用非 `nil` 的 `estimatedSpeechEndAt`，表示 M4 门槛所需的用户体验总延迟并包含本地静音拖尾；字段缺失时的 `userStoppedAt` 回退仅作非 Energy / 兼容路径下限，不得当作完整测量口径。 |
| `turn_endpoint`（`endpointLatency`） | Manual Energy 主路径：`estimatedSpeechEndAt → userStoppedAt`，含义是“本地静音拖尾 + close 后指令核查延迟”，**不是服务端端点耗时**。`estimatedSpeechEndAt` 为 `nil` 时本指标必须保持 `nil`；不得用 `userStoppedAt → serverSpeechEndAt` 或相等时间戳伪造成 `0 ms` 样本污染统计。 |
| `turn_manual_commit`（`manualCommitLatency`） | `manualCommitStartedAt → manualCommitFinishedAt`；新增静态 key `TurnMetrics.manualCommitMetricKey = "turn_manual_commit"`。 |
| `turn_first_text`（`firstTextLatency`） | `manualCommitStartedAt ?? serverSpeechEndAt ?? userStoppedAt → firstTextAt`，表示从 Manual commit/create 客户端提交开始到首个文字增量。为避免 output 事件与 `finishUserTurn` continuation 的 actor 调度竞态产生负值/丢样本，该指标明确包含 `turn_manual_commit`；分析服务端 commit 后耗时时可按 `turn_first_text - turn_manual_commit` 估算，严禁把各分段当作严格无重叠加总。 |
| `turn_first_sentence` / `turn_tts_first_chunk` / `M_bargein` | 沿用现有属性（`firstSentenceLatency` / `ttsFirstChunkLatency` / `mBargeIn`）与定义，不改变。 |
| 百分位与单位 | 内部秒、面板/文档毫秒；`LatencyRecorder` nearest-rank p50/p90；CSV 一位小数。 |

#### 5.2 真机测量事实口径（用户配合，实施方不得伪造）

**测量通用前置**：

1. 使用同一台参考 iPhone、同一家庭 Wi-Fi/5G 状态、同一代理/VPN 状态；测量记录必须写明日期、开始/结束时间、网络类型、代理/VPN 状态、Git commit、Release build。
2. 人声闸门类型必须保持默认 **Energy**（在调试面板“闸门模式”确认 `Energy`、`ConversationDebugPanel.swift:25,140-141`），严禁切换到 SpeechDetector。`closeSilenceDuration` 保持默认 `0.80 s`，不拖动任何调参滑杆；首句分句参数保持现状。
3. 手机支架外放、音量保持日常使用大小、App 前台、用户看向屏幕；测量过程中不打开全屏调试面板。
4. 每场开始前必须确认**无进行中轮次且已回到稳定待命态**：上一回答已播完、无思考/说话/重连/暂停/静音状态、主界面形象处于稳定待命（`Attending`，面板“闸门状态”为 `关闭（normal）`）；然后在“对话调试面板”执行一次“清空指标与字节计数”，退出面板后开始。绝不能在上一轮尚未归档时清空，否则上一场轮次会延迟归档进新场污染计数。
5. 每场结束后才重新打开面板抄录/导出。所有延迟数值只抄“对话调试面板”的引擎 recorder；不得混用形象调试面板中的独立反馈 recorder。
6. 有效轮定义：用户有意发起的一轮普通问答；未主动打断；未触发静音/唤醒补发/暂停/路由变化/重连；连接无错误；助手首个实质回答音频开始播放。N1/P1 中必须等本轮回答播完、界面回到稳定待命态（`Attending`）后才开始下一轮。无意触发、设备中断或用户说错重来的一轮不得计入口径。
7. 因 CSV 只有聚合行，无法事后删除异常样本：若异常轮已经污染 N1/P1 延迟聚合（样本数异常、误触发轮产生了 M_answer、用户误操作打断），该场必须清空并重测；若异常轮完全没有产生任何指标，可继续但必须在测量记录写明异常次数与原因。
8. SC-003 失败事件采用**不可擦除流水账**：N0 中只要出现一次自问自答或误打断，就先记为 SC-003 失败事件；不得通过清空、重测或换一场把它抹掉。只有用户操作失误（说错、主动打断、接电话等）才不计入产品失败，但该轮也不计入 10 轮。

**固定测量矩阵与 artifact 文件名（统一 `debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv`）**：

| 场次 | 用户操作 | 必须记录 | 成功门槛/用途 |
| :--- | :--- | :--- | :--- |
| N0 SC-003 外放 10 轮 | 支架外放、注视屏幕，连续完成 10 轮前后相关的普通问答；该场只评估回声/误打断，不并入延迟 baseline | 自问自答次数、误打断次数、用户操作失误说明；导出 `debug/m2b-N0-<YYYYMMDD>.csv` | SC-003 要求产品原因自问自答 0、误打断 0；失败事件一经出现即不可擦除 |
| N1 常态 baseline | N0 结束后确认无进行中轮次并清空，在非 20:00–22:00 时段连续完成 ≥20 个有效问答轮 | `M_feedback`、`M_answer`、`turn_endpoint`、`turn_manual_commit`、`turn_first_text`、`turn_first_sentence`、`turn_tts_first_chunk` 的 p50/p90/count；导出 `debug/m2b-N1-<YYYYMMDD>.csv` | SC-004 要求 `M_feedback p50 < 100 ms`（本地端点确认口径）；SC-005 常态样本数 ≥20 |
| N2 插话 | 清空后单独进行 10 次注视插话；问长回答问题，在说话前中段开口 | `M_bargein` p50/p90/count，10 次中成功停播次数；导出 `debug/m2b-N2-<YYYYMMDD>.csv` | SC-006 要求 10/10 停止且 `p50 < 300 ms`；该场其他指标不并入 baseline |
| N3 静默隐私 | **前置核查**：进入面板确认 `连接状态 = 已连接`、`闸门模式 = Energy`、`闸门状态 = 关闭（normal）`（非 `paused` / `muted`，亦非 `open`）、`视线软闸门决策 = 正常（normal）`、`注视状态 = 注视中`、无进行中轮次/播放；清空指标与字节计数后退出面板，在主界面持续监听待命态（`Attending`）下**全程保持注视屏幕**、安静环境不说话计时 1 分钟（避免离屏 >30 s 进 `paused` 断连使 0 B 失效）；1 分钟结束后进入面板复核仍为 `已连接` 且非 `paused`/`muted` | 前置与结束后状态确认（连接/非 paused/非 muted/注视中）、`已上传音频` 字节数、是否出现 gate open；导出 `debug/m2b-N3-<YYYYMMDD>.csv`（即使只有表头也保留） | SC-008 必须严格为 `0 B`；前置或结束状态不满足不得判定通过，任何非 `0 B` 属 PV-1 硬停异常 |
| P1 高峰 baseline | 清空后，在本地 20:00–22:00 内完成 ≥20 个有效问答轮；建议 20:00 开始，避免跨出 22:00 后污染聚合 | 同 N1 的延迟指标 p50/p90/count；导出 `debug/m2b-P1-<YYYYMMDD>.csv` | SC-005 高峰样本数 ≥20；与常态共同用于 T060/M4 判断 |

**测量回传与落盘**：用户必须把每场 CSV 通过 AirDrop/文件共享保存为仓库本机 `debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv`（`/debug/` 已在 `.gitignore:22` 忽略，严禁提交），再把面板摘要与下表元数据交给实施方；不要粘贴任何密钥、Keychain 内容或私有配置。缺失 artifact 等同于缺失证据。

```text
测量日期 / 设备 / iOS 版本 / Git commit / build configuration：
网络类型 / 代理或 VPN 状态 / 闸门类型（必须默认 Energy） / closeSilenceDuration（必须 0.80 s）：
N0 SC-003：开始-结束时间、有效轮数/10、自问自答次数、误打断次数、CSV（debug/m2b-N0-<YYYYMMDD>.csv）、异常说明
N1 常态：开始-结束时间、有效轮数、CSV（debug/m2b-N1-<YYYYMMDD>.csv）、异常说明
N2 插话：成功停播次数/10、CSV（debug/m2b-N2-<YYYYMMDD>.csv）、异常说明
N3 静默：前置与结束后状态确认（已连接 / 闸门关闭 normal / 非 paused / 非 muted / 全程注视）、上传字节数、是否 gate open、CSV（debug/m2b-N3-<YYYYMMDD>.csv）、异常说明
P1 高峰：开始-结束时间、有效轮数、CSV（debug/m2b-P1-<YYYYMMDD>.csv）、异常说明
```

#### 5.3 T060 门禁终态（本单不做优化）

- 实施方只根据修正后的 `M_answer` 计算事实：分别记录常态 p50、高峰 p50 与样本数。
- 本单的固定终态是“完成 measurement report、密钥扫描与文档回写，并写明是否超过 1.5 s”；**不实施任何首句下限、关闭拖尾或 Manual commit 行为优化**。
- 只要常态或高峰 `M_answer p50 > 1.5 s`，T060 即被触发。触发不是硬停：实施方仍按 Step 9–11 如实完成 evidence report 与文档回写，但不得改参数；最终状态固定为 `tasks.md` 中 T060 保持未勾、research/汇报注明“已触发、优化另行立项”，Phase 10 不完整收口，由用户决定是否另开任务。
- 只有两个 p50 均 ≤ 1.5 s 时，T060 才能在 research 中记录为“未触发优化”；不得把缺失样本写成未触发。

#### 5.4 T061 密钥扫描安全边界与事实口径

- 扫描范围：仓库内 `App/`、`Packages/`、`specs/`、`docs/`（按相对路径前缀排除历史 `docs/handoffs/` 的正则残影）、`scripts/`、`debug/` 中按 §5.2 落盘的全部 `debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv`、TTS probe JSONL 与文本 artifact，以及 `Packages/MiniMateKit/Tests/MMConversationTests/Fixtures/*.jsonl`。
- 必须排除：`.git/`、`.build/`、`DerivedData/`、`Assets/voice-samples/`、`Assets/avatar/reference/`、`.env*`、`Secrets*.plist`、Keychain、App 设置、shell 环境、二进制资产。测试 Swift 源码允许含拼接构造的合成假密钥，扫描时跳过 `Packages/*/Tests/**/*.swift`，但 fixture 必须扫描。
- 命中类别仅限：Bearer token、`sk-` token、敏感 JSON 字段非空值、`x-api-(key|access-key|app-key|app-id)` 赋值（大小写不敏感，兼容单/双/无引号）。输出只含 `path:line: type`，严禁输出匹配文本或整行。
- **唯一密钥门禁**：删除独立的 `git grep` 门禁，统一以 §7.2 的 Python 文件系统扫描（`candidate_hits=0`）为唯一门禁（同时覆盖 tracked 与 untracked 文件含 `debug/` artifact，自动排除 `docs/handoffs/` 且永不打印原文；满足并严于 T061 的静态+运行时抽查要求）。扫描器**严禁**使用“整行像正则即跳过（`regex_literal`）”启发式，避免同行真实密钥被绕过（已实测无该启发式时当前仓库 `candidate_hits=0`）。
- 命中即硬停：实施方不得自行打开原文判断真伪；向用户报告脱敏命中位置，由用户本地核验并指示下一步。
- 运行时日志抽查的固定方式：测量结束后用 Debug build 运行一次“TTS 网络探针”，导出 JSONL 并保存到本机 `debug/m2b-runtime-tts-probe-<YYYYMMDD>.jsonl`（或用户指定的本机路径）；实施方只用扫描命令检查该文件，不要求用户把原文粘进聊天。

#### 5.5 文档回写事实口径

- `research.md` 只能填写用户真实测量与实施方真实扫描的结果；每个数值必须有样本数、场次与 artifact 文件名（`debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv`），严禁把“待填”伪造成“通过”。
- `research.md` 的 M2b 表（`:131-149`）需改为能同时表达常态/高峰样本数的口径（例如“常态 n / 高峰 n”），增补 `其中：Manual commit（turn_manual_commit）` 行，并补充测量日期、build commit、网络状态、Energy/0.80 s 闸门前提、异常轮处理说明。`turn_endpoint` 行必须注明其含义是“Manual 主路径 ≈ 本地静音拖尾 + close 后指令核查，非服务端端点”。
- `research.md` 必须在表注中同时写明两点：(1) **SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking**（`M_feedback` 起点为本地端点确认 / E-1）；(2) 分段指标不是严格加总——`turn_first_text` 包含 `turn_manual_commit`，且分段未覆盖 `userStoppedAt → manualCommitStartedAt` 与 `firstAudioChunkAt → firstAudioPlayedAt` 两段（叠加独立分位数不可相加），因此各分段之和 ≠ `M_answer`。
- Step 9 必须同步修订 `research.md:95` 标题与 `research.md:101` 的验收状态：移除/更新“完整 SC-003/SC-004/SC-008 矩阵、V8/V3 与高峰补测尚未完成”的过期表述；V3 已受系统能力阻断并回退 `EnergyVoiceGate` 的事实须原样保留，不得改写成本任务新结论。
- `spec.md` 按决策 4A 仅澄清 SC-004：在 `spec.md:40`（及 `:200` 补充括注）明确 `M_feedback` 起点为本地端点确认 / E-1 `userSpeechEnded`（非用户声学停声），用户实际停声到回答由 `M_answer` 衡量；不得顺手改其他需求或验收数值。
- `quickstart.md` 可补测量步骤与口径说明，但验收勾选态只能在用户明确确认后更新。当前状态固定为：SC-001–SC-006、SC-008 未勾；SC-007、SC-009 已勾。实施完成但未获用户验收前必须保持该状态。
- SC-001 / SC-002 不需要本任务重测：收口时可依据 `research.md:73-81`（含第 76 行声学优先 instructions 3/3 达 SC-002 与第 81 行选型结论）、`research.md:103-113`（US3 三轮真机语气验收），在用户明确确认后勾选。
- `docs/tech-selection.md` 只有在 N0/N1/N2/N3/P1 与密钥扫描数据齐全后才能回写；至少同步：版本头（`:1-5`，升级至 `v3.10`）、4.3 M2b 实测段、§6.1 指标定义（`:349-359`，修订标题不再写“起点均为用户实际停止发声”，拆分 `M_feedback` 的 E-1 本地端点确认起点与 `M_answer` 的估算实际停声起点，并明文注明 **“SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking”**）、§6.2 延迟预算（`:361-371`）、第 7 章 M2b 行（`:382`）、§9.2 V8/V9 状态（`:439-440`）及已完成实测结论摘要（`:445-459` 新增 M2b 段）、附录 B（`:512-526` 补齐修订版本记录）。V4–V7 已有 M2a 结论不得无依据改写。
- V8 的证据来源固定为 N0（SC-003 支架外放 10 轮）+ N2（注视插话 10 次）；V9 的证据来源固定为既有 US5 / SC-007（2026-12-04，`research.md:115-121,146`）真机验收，不得写成依赖本任务新测。
- SC-003、SC-004、SC-006 未达标或 T060 被触发时也必须如实写“未达标/已触发/待后续”与数据，不得为了收口改成通过；这类结果按 §9 的“记录后继续”处理。

### 6. 原子化施工步骤（自底向上）

- **Step 0：开工前冻结核验**
  - 改动文件：无
  - 改动要点：确认用户已拍板定稿；执行 `git rev-parse --abbrev-ref HEAD`、`git rev-parse --short HEAD`、`git status --short --branch`。当前基线必须是 `main @ 9f48b83` 且除本执行单外无意外工作区改动；若基线漂移、存在他人未说明改动或本单仍未定稿，立即停工请用户确认，不得擅自 rebase/merge/覆盖。
  - 最小验证命令：`git status --short --branch`

- **Step 1：先写指标测试（test-first）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift`、`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
  - 改动要点：
    1. 在 `TurnMetricsTests.swift` 更新 `completeMetricsAndRecorder()` 为无 barge-in 的正常完整时间链：`estimatedSpeechEndAt = 99.20`、`userStoppedAt = 100.00`、`manualCommitStartedAt = 100.02`、`manualCommitFinishedAt = 100.12`、`firstTextAt = 100.45`、`firstSentenceAt = 100.60`、`firstAudioChunkAt = 100.90`、`firstAudioPlayedAt = 101.00`、`thinkingShownAt = 100.08`；强断言 `endpointLatency == 0.80`、`manualCommitLatency == 0.10`、`firstTextLatency == 0.43`、`firstSentenceLatency == 0.15`、`ttsFirstChunkLatency == 0.30`、`mFeedback == 0.08`、`mAnswer == 1.80`（容差 `≤ 1e-9`），上述 7 项 recorder `count == 1` 且 **`M_bargein` `count == 0`**，CSV 含 `turn_manual_commit,100.0,100.0,1`，`includeFeedback: false` 仅跳过 `M_feedback`；并保留独立 barge-in 用例覆盖 `mBargeIn == 0.15` 与 `bargeInMetricKey count == 1`（不丢失既有覆盖）。
    2. 在 `TurnMetricsTests.swift` 增加边界与异常用例：逆序/NaN/缺字段仍不写入负值；单独覆盖“无法推断停声点 / 服务端兼容边界”（`estimatedSpeechEndAt == nil` 且 `serverSpeechEndAt != nil`），强断言 `endpointLatency == nil`、recorder `turn_endpoint count == 0`（绝不写入 0）、`mAnswer` 回退 `userStoppedAt` 起点。
    3. 在 `RealtimeTextEngineTests.swift`：
       - **直接复用现有 `StopSuspendingPhraseRecognizer`（`:4397-4467`，无需改动该桩）**：启动引擎后先调用 `await engine.setUserLookingAtScreenForTesting(true)`，喂 6 块人声 + 39 块静音（每块 0.02 s），等待 `processedInputChunkCount() >= 45` 且 `await stopRecognizer.status == .listening`，记录 `closeEdge = clock.nowSeconds`；再喂第 40 块静音触发 `.close` → `interceptVoiceCommandOnGateCloseIfNeeded()` → `stopStopPhraseWindow()` → `stopListening()` 挂起；等待 `stopRecognizer.isStopSuspended` 后推进 `clock.advance(by: 0.05)` 再调用 `stopRecognizer.releaseStop()`。强断言 `finishUserTurnCount == 1`、`estimatedSpeechEndAt == closeEdge - 0.8`、`userStoppedAt == closeEdge + 0.05`、`userStoppedAt - estimatedSpeechEndAt == 0.85`、`endpointLatency == 0.85`（容差 `≤ 1e-9`），彻底杜绝用指令核查完成后的 `clock.now` 反推 close edge。
       - **为测试专用 `ControlledRealtimeSession`（`:108-295`）新增挂起钩子**：添加 `suspendsFinishUserTurn: Bool = false`、`isFinishUserTurnSuspended: Bool`、`releaseFinishUserTurn()`（镜像 `suspendsConnect`/`releaseConnect` 并在 `deinit` 中唤醒残留 continuation，禁止真实 sleep）。在 `finishUserTurn()` 挂起期间调用 `clock.advance(by: 0.12)` 再释放，强断言 `manualCommitLatency == 0.12`（容差 `≤ 1e-9`）；在 `finishUserTurnError` 失败路径断言 `manualCommitStartedAt != nil`、`manualCommitFinishedAt == nil`、`manualCommitLatency == nil`。
       - **边界用例**：通过 `await engine.updateVoiceGateKind(.speechDetector)`（`:1614`）触发 SpeechDetector 路径 close，强断言 `estimatedSpeechEndAt == nil` 且 `turn_endpoint count == 0`；在唤醒连说触发 `maxWakeReplayDuration` 上限路径，强断言 `estimatedSpeechEndAt == nil` 且 `turn_endpoint count == 0`。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter TurnMetricsTests`（此步允许因生产符号未实现而失败，失败信息必须只指向尚未实现的新符号/断言）

- **Step 2：实现 TurnMetrics 口径**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift`
  - 改动要点：按 §5.1 增加存储属性、静态 `manualCommitMetricKey`、派生属性 `manualCommitLatency` 与更新后的 `mAnswer` / `endpointLatency` / `firstTextLatency`，以及 `record(into:includeFeedback:)` 写入；保留所有非有限/负值防御；不改 `LatencyRecorder`。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter TurnMetricsTests`

- **Step 3：实现引擎埋点**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：
    1. 新增私有 helper `estimatedSpeechEndAtForEnergyGateClose(closeEdge: TimeInterval) -> TimeInterval?`：仅当 `config.voiceGateKind == .energy` 且 `config.voiceGateParams.closeSilenceDuration.isFinite && config.voiceGateParams.closeSilenceDuration >= 0` 时返回 `closeEdge - config.voiceGateParams.closeSilenceDuration`，否则一律返回 `nil`（注意严禁以 `!(voiceGate as? SpeechDetectorGate)?.isAnalyzerActive` 替代 `config.voiceGateKind == .energy`，否则 SpeechDetector 降级态会被误当 Energy）。
    2. `endUserSpeechLocally(estimatedSpeechEndAt: TimeInterval? = nil)`（`:2136-2147`）：仅在 `metrics.userStoppedAt == nil` 的同一分支内同步写入 `metrics.userStoppedAt = now` 与（若非 nil 且有限的）`metrics.estimatedSpeechEndAt = estimatedSpeechEndAt`，保证后续兜底调用或服务端兼容事件绝不会覆写或回填 `estimatedSpeechEndAt`。
    3. 引擎均通过 `voiceGate.process(chunk, threshold:)` 驱动闸门；**close edge 写死为 `processInputChunk` 顶部第 773 行局部变量 `now`**，并传给三条 Energy close 路径：
       - 唤醒连说 close（`:842` `voiceGate.process` → `:855-859` `case .close`）：`endUserSpeechLocally(estimatedSpeechEndAt: estimatedSpeechEndAtForEnergyGateClose(closeEdge: now))`；
       - flush 期间 close（`:870` `voiceGate.process` → `:874-876` `case .close`）：`endUserSpeechLocally(estimatedSpeechEndAt: estimatedSpeechEndAtForEnergyGateClose(closeEdge: now))`；
       - 普通路径 close（`:954` `voiceGate.process` → `:1033-1040` `case .close`）：在 `:1035` `await interceptVoiceCommandOnGateCloseIfNeeded()` 之后，仍使用第 773 行捕获的 `now` 调用 `endUserSpeechLocally(estimatedSpeechEndAt: estimatedSpeechEndAtForEnergyGateClose(closeEdge: now))`，**严禁**用 `await` 后的 `clock.now` 反推 close edge。
    4. 非推断路径一律不传参数（保持 `estimatedSpeechEndAt == nil`）：唤醒补发达到 `maxWakeReplayDuration` 上限（`:847-852`）、`flushPendingWakeTurnIfNeeded` 完结兜底（`:1650-1654`）、`handleServerSpeechEnded()` 服务端兼容边界（`:2291-2303`）、以及所有 `config.voiceGateKind != .energy` 路径。
    5. `finishUserTurnIfConnected`（`:2027-2045`）：捕获 active `turnID`，在调用 `session.finishUserTurn()` 前写 `manualCommitStartedAt`，成功返回后写 `manualCommitFinishedAt`；失败不写完成时间，错误仍走现有脱敏诊断与断线处理。
    6. 不改 send/clear/commit/create 顺序，不改重连/暂停/静音/打断行为。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter RealtimeTextEngineTests`

- **Step 4：更新面板展示**
  - 改动文件：`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：`metricKeys`（`:10-18`）在 `endpointMetricKey` 与 `firstTextMetricKey` 之间加入 `TurnMetrics.manualCommitMetricKey`；轮次明细（`:329-339`）新增 `Manual commit` 行展示 `turn.metrics.manualCommitLatency`；将“端点耗时”文案改为“端点拖尾/提交前”或同等准确文案。不得新增持久化或改调参行为。
  - 最小验证命令：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`

- **Step 5：同步指标契约文档草稿**
  - 改动文件：`specs/003-m2-voice-conversation/spec.md`、`specs/003-m2-voice-conversation/data-model.md`、`specs/003-m2-voice-conversation/quickstart.md`
  - 改动要点：`spec.md:40`（及 `:200`）仅按 §5.5 澄清 SC-004 起点；`data-model.md:99-112` 按 §5.1 更新；`quickstart.md` 第七节补成 §5.2 的 N0/N1/N2/N3/P1 测量口径、`debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv` 落盘命名与 Energy/0.80 s 前置，第八节保留 Mac 测试命令并补明 Release/Debug 分工；验收清单勾选态一律不动。
  - 最小验证命令：`git diff --check`

- **Step 6：运行静态密钥扫描**
  - 改动文件：无
  - 改动要点：执行 §7.2 的 Python 文件系统扫描（唯一密钥门禁）；若命中，立即停工上报，不得继续真机测量或文档回写。
  - 最小验证命令：扫描输出必须为 `candidate_hits=0`；否则只报告 `path:line: type` 脱敏命中并硬停。

- **Step 7：部署 Release 并请用户执行 N0/N1/N2/N3**
  - 改动文件：无
  - 用户配合：连接/解锁真机后运行 `./scripts/deploy-ios.sh --configuration Release`；按 §5.2 确认默认 Energy / 0.80 s，完成独立 N0 SC-003 外放 10 轮（失败流水账不可擦除）、N1 常态 baseline、N2 插话、N3 静默（严格核对前置与结束后状态），把 CSV 保存为 `debug/m2b-<N0|N1|N2|N3>-<YYYYMMDD>.csv` 并回传元数据。
  - 实施方动作：核对 artifact 文件是否存在且文件名/场次一一对应；不得代替用户“想象”数据；收到数据前停工等待。
  - 最小验证命令：`ls debug/m2b-*.csv`；以用户回传的场次 CSV/计数为准。

- **Step 8：请用户执行 P1 高峰与 Debug runtime probe**
  - 改动文件：无
  - 用户配合：在 20:00–22:00 内用同一 Release build 完成 ≥20 高峰有效轮并保存 `debug/m2b-P1-<YYYYMMDD>.csv`；随后部署/切换 Debug build，运行一次 TTS 网络探针并把导出 JSONL 保存到 `debug/m2b-runtime-tts-probe-<YYYYMMDD>.jsonl`。
  - 实施方动作：运行 §7.2 Python 扫描覆盖 `debug/` 中全部测量 CSV 与 runtime JSONL，仍只输出命中计数或脱敏位置。
  - 最小验证命令：safe secret scan 覆盖 `debug/` 后 `candidate_hits=0`。

- **Step 9：回写 research 与 T060 measurement report**
  - 改动文件：`specs/003-m2-voice-conversation/research.md`
  - 改动要点：按 §5.5 填 M2b 表（含 `turn_endpoint` 非服务端端点说明、`turn_manual_commit` 行、分段之和≠`M_answer` 与 `SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking` 表注）、N0 SC-003、SC-008、样本数、artifact 文件名、异常说明、密钥扫描结果与 T060 门禁结论；同步修订 `research.md:95` 与 `research.md:101` 中“完整 SC-003/SC-004/SC-008 矩阵、V8/V3 与高峰补测尚未完成”的过期验收状态（保留 V3 受阻回退 Energy 的事实）。任一数据缺失属硬停，不得填“通过”。若出现 `M_answer p50 > 1.5 s`，只记录事实和瓶颈，不实施优化，按 §5.3 写明 T060 已触发/另行立项。
  - 最小验证命令：`git diff --check`；人工核对所有“待填”要么被真实数据替代，要么确认缺失并触发硬停。

- **Step 10：数据齐全后回写 tech-selection**
  - 改动文件：`docs/tech-selection.md`
  - 改动要点：按 §5.5 更新版本头（`:1-5` 升 `v3.10`）、M2b 实测、§6.1 指标定义（`:349-359`，明文写“SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking”）、§6.2 延迟预算（`:361-371`）、第 7 章 M2b 行（`:382`）、§9.2 V8/V9（`:439-440`）与已完成实测摘要（`:445-459`）、附录 B（`:512-526`）；V8 只引用 N0+N2，V9 只引用既有 US5/SC-007（2026-12-04）证据。保持 V4–V7 的 M2a 已测结论与现有厂商/方案措辞一致，不读取任何用户私有配置。
  - 最小验证命令：`git diff --check`

- **Step 11：最终门禁与汇报**
  - 改动文件：无
  - 改动要点：执行 §7.2 全部门禁；汇总修改文件、artifact 清单、测量结论、T060 是否触发、SC-003/004/006/008 是否达标，并列出待用户确认后方可执行的收口动作（SC-001/SC-002 据 `research.md:73-81,103-113` 现有证据勾选、`tasks.md` T056–T058 保持未勾并标注“不适用：T024 已确认方案 B，方案 C 跳过”、T060 若触发则保持未勾并注明“已触发、优化另行立项”且 Phase 10 不完整收口）。不得自行勾选任务或提交。
  - 最小验证命令：`git status --short --branch`

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift` | 正例 | §6 Step 1 无 barge-in 完整时间链 + 独立 barge-in 用例 | 正常链各派生值精确等于 `0.80/0.10/0.43/0.15/0.30/0.08/1.80`（容差 `≤ 1e-9`），7 项 recorder `count == 1` 且 **`M_bargein` `count == 0`**，CSV 含 `turn_manual_commit,100.0,100.0,1`，`includeFeedback: false` 仅跳过 `M_feedback`；独立 barge-in 用例 `mBargeIn == 0.15` 且 `M_bargein count == 1` |
| `Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift` | 边界 | 缺 `estimatedSpeechEndAt` 或服务端兼容边界 | 缺估算点不得被伪写；即使存在 `serverSpeechEndAt`，`endpointLatency` 也必须为 `nil` 且 recorder `turn_endpoint count == 0`；`mAnswer` 回退 `userStoppedAt`；不会产生负数或 NaN；空 recorder CSV 仍为表头 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift` | 异常反例 | 逆序时间戳、NaN | 对应派生值为 `nil`，且不写入 recorder |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 | 复用 `StopSuspendingPhraseRecognizer`（`:4397-4467`）：设注视为 true，喂 6 块人声 + 39 块静音消费完并确认 `.listening` 后记 `closeEdge`；第 40 块触发 close，在 `stopListening()` 挂起点推进 manual clock `0.05 s` 再释放 | `finishUserTurnCount == 1`；`estimatedSpeechEndAt == closeEdge - 0.8`；`userStoppedAt == closeEdge + 0.05`；`userStoppedAt - estimatedSpeechEndAt == 0.85`；`endpointLatency == 0.85`；`manualCommitStartedAt` 与 `manualCommitFinishedAt` 非空且有序（容差 `≤ 1e-9`） |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 边界 | `updateVoiceGateKind(.speechDetector)` 路径 close | `estimatedSpeechEndAt == nil`；`endpointLatency == nil` 且 recorder `turn_endpoint count == 0` |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 边界 | wake replay 达到 `maxWakeReplayDuration` 上限 | `estimatedSpeechEndAt == nil`；`endpointLatency == nil` 且 recorder `turn_endpoint count == 0` |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 / 异常反例 | `ControlledRealtimeSession` `finishUserTurn` 挂起推进 0.12 s；以及 `finishUserTurnError` 抛错 | 挂起释放后 `manualCommitLatency == 0.12`（容差 `≤ 1e-9`；禁止真实 sleep）；抛错时 `manualCommitStartedAt != nil`、`manualCommitFinishedAt == nil`、`manualCommitLatency == nil` |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 兼容回归 | disconnected/paused/muted close | 不产生 `finishUserTurn`，不写 manual commit 完成时间；既有 PV-1/E-6 断言不放宽 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 兼容回归 | 打断/重连既有测试 | 不修改既有事件顺序与调用顺序断言；若必须改预期，立即停工上报 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift` | 安全回归 | bundled fixture 扫描测试 | 继续断言无 `Bearer` / `sk-` / `Authorization`，outbound 无原始音频 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit
swift test --filter TurnMetricsTests
swift test --filter RealtimeTextEngineTests

# 2. 全量测试（若沙盒报 Clang Module Cache 权限，按 §3.2 加两个缓存环境变量并追加 --disable-sandbox）
swift test

# 3. App 模拟器编译
cd /Users/hzjconan/workspace/mini-mate
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 4. MMConversation 按 iOS 条件编译
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit
xcodebuild -scheme MMConversation \
  -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 5. 格式/空白检查
cd /Users/hzjconan/workspace/mini-mate
git diff --check
```

safe secret scan（唯一密钥门禁；不设 `git grep` 门禁，禁止 `regex_literal` 整行跳过；只输出计数或 `path:line: type`，绝不输出原文）：

```bash
cd /Users/hzjconan/workspace/mini-mate

# 6. 文件系统扫描（唯一密钥门禁；覆盖 tracked/untracked 文本与 debug/ artifact；按精确相对路径前缀排除 docs/handoffs 与隐私目录）。
python3 - <<'PY'
import os, re
root='.'
scan_roots=['App','Packages','specs','docs','scripts','debug']
skip_dirs={'.git','.build','DerivedData','xcuserdata'}
skip_rel_prefixes=('docs/handoffs/','Assets/voice-samples/','Assets/avatar/reference/')
skip_file_re=re.compile(r'(^|/)(\.env[^/]*|Secrets[^/]*\.plist)$', re.I)
patterns=[
 ('bearer-token', re.compile(r'Bearer\s+([A-Za-z0-9._\-]{8,})', re.I)),
 ('sk-token', re.compile(r'\bsk-[A-Za-z0-9_\-]{8,}\b')),
 ('sensitive-json-field', re.compile(r'"(authorization|x-api-key|x-api-access-key|x-api-app-id|x-api-app-key|api_key|access_key|secret|token)"\s*:\s*"([^"]{4,})"', re.I)),
 ('x-api-header-assignment', re.compile(r'x-api-(?:key|access-key|app-key|app-id)["\']?\s*[:=]\s*["\']?([A-Za-z0-9._\-/+]{8,})', re.I)),
]
placeholder=re.compile(r'(REDACTED|<[^>]+>|\$\{|\$\(|\\\(|unit[-_]?test|example|dummy|placeholder|your[-_ ]?(api[-_ ]?)?key|xxxx|primarySecret|realtimeTestSecret|ttsTestSecret)', re.I)
hits=[]
for base in scan_roots:
    if not os.path.isdir(base):
        continue
    for dirpath, dirnames, filenames in os.walk(base):
        rel_dir=os.path.relpath(dirpath,root).replace(os.sep,'/')
        if rel_dir!='.' and any((rel_dir+'/').startswith(p) for p in skip_rel_prefixes):
            dirnames[:] = []
            continue
        dirnames[:] = [d for d in dirnames if d not in skip_dirs and not d.endswith('.xcodeproj')]
        for fn in filenames:
            path=os.path.join(dirpath,fn)
            rel=os.path.relpath(path,root).replace(os.sep,'/')
            if any(rel.startswith(p) for p in skip_rel_prefixes):
                continue
            if skip_file_re.search(rel):
                continue
            if '/Tests/' in rel and rel.endswith('.swift'):
                continue
            try:
                if os.path.getsize(path) > 5_000_000:
                    continue
                with open(path,'r',encoding='utf-8') as fh:
                    for lineno,line in enumerate(fh,1):
                        for kind,rx in patterns:
                            for match in rx.finditer(line):
                                value=match.group(match.lastindex or 1)
                                if placeholder.search(value):
                                    continue
                                hits.append((rel,lineno,kind))
            except (UnicodeDecodeError,OSError):
                continue
print(f'candidate_hits={len(hits)}')
for rel,lineno,kind in hits[:100]:
    print(f'{rel}:{lineno}: {kind}')
raise SystemExit(1 if hits else 0)
PY

# 7. 仓库状态与只读基线校验
git status --short --branch
```

#### 7.3 真机验收门禁（用户配合，不可替代）

- Release build 部署成功且场次记录元数据完整（含明确确认人声闸门类型为默认 `Energy`、`closeSilenceDuration = 0.80 s`）；`debug/` 下必须存在按 `debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv` 命名的 5 份 CSV artifact 与 `debug/m2b-runtime-tts-probe-<YYYYMMDD>.jsonl`，且文件名、场次、时间能互相印证。
- N0 必须有 10 轮前后相关外放对话观察记录；产品原因自问自答/误打断一旦记录不得被重测擦除。只有两项均为 0 才可判 SC-003 通过。
- N1 常态有效样本数 ≥20；P1 高峰有效样本数 ≥20；两场均未混入口径外轮次。每场 `M_answer` 的 recorder `count` 必须与用户报告的有效轮数一致；`M_feedback`、`turn_endpoint`、`turn_manual_commit`、首字/首句/TTS 首包 count 若低于该数，视为埋点或场次污染并硬停核查，不得用残缺样本补填表格。
- N2 插话样本数 ≥10，成功停止次数必须人工记录为 `10/10` 才可判 SC-006 通过；`M_bargein p50 < 300 ms` 且 recorder count 不得少于成功停止次数。
- N3 开始前与计时 1 分钟结束后均须确认 `连接状态 = 已连接`、`闸门模式 = Energy`、`闸门状态 = 关闭（normal）`（非 `paused`/`muted`）、`视线软闸门决策 = 正常（normal）`、用户全程注视屏幕且无进行中轮次/播放；计时 1 分钟后面板显示 `已上传音频` 严格 `0 B`。
- TTS probe runtime JSONL 与全部 `debug/m2b-*.csv` 测量 artifact 经 §7.2 Python 扫描，`candidate_hits=0`。
- 以上数据由用户确认后，才允许进入 quickstart/tasks 勾选与台账收口；实施方不得代用户确认。

### 8. 项目附加产出要求

- `specs/003-m2-voice-conversation/spec.md`：只按决策 4A 澄清 SC-004 起点（`:40` / `:200`），不扩大需求范围。
- `specs/003-m2-voice-conversation/research.md`：必须包含本任务最终测量表（含 `turn_endpoint` 本地拖尾+核查说明、`turn_manual_commit` 行、分段之和≠`M_answer` 说明与 `SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking` 说明）、样本数、artifact 文件名、异常处理、T060 门禁结论与 T061 扫描结论，并更新 `:95` 与 `:101` 的过期验收状态。
- `docs/tech-selection.md`：数据齐全后回写（含版本头升 `v3.10`、§6.1 指标定义修订与 SC-004 说明、§6.2 预算、第 7 章 M2b 行、§9.2 V8/V9 与已完成实测摘要、附录 B 新增版本记录）；若实测推翻现有估算，必须明确写明推翻点；V9 只能引用既有 US5/SC-007（2026-12-04）证据，V8 只能引用 N0+N2。
- `specs/003-m2-voice-conversation/quickstart.md`：只更新测量步骤/口径说明；验收勾选等待用户确认。用户确认收口时，SC-001 可依据 `research.md:73-81` 的 V4–V7/厂商结论勾选，SC-002 可依据 `research.md:76` 声学优先 instructions 与 `research.md:103-113` US3 真机验收勾选，无需补测。
- `docs/CODEBASE_MAP.md`：本任务不预期改变模块边界、生产入口或公共设施；若实施中发现必须改公共签名/入口，先停工上报。收口阶段再根据实际差异决定是否同步。
- `docs/HANDOFF_LEDGER.md`：实施阶段不更新；用户确认验收进入收口时，须把“Manual 模式下指标口径/埋点陷阱”和最终单测基线按台账格式一并落盘后再提交。
- `specs/003-m2-voice-conversation/tasks.md`：T059–T062 勾选与 quickstart SC 勾选均属用户验收后的收口动作，实施中严禁提前执行。T056–T058 固定处理为：**不勾 `[x]`、不伪造成已实施**；仅在用户确认收口时于各条目末尾追加“（不适用：T024 已确认方案 B，方案 C 跳过）”。T060 若被触发则保持未勾，并注明“已触发、优化另立项”，Phase 10 不完整收口。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：私有测试辅助类型命名、局部 helper 拆分、注释与格式调整；前提是不改变 §5.1 对外字段名、指标 key、行为语义与测试强断言。
- **硬停（停止当前实施，不继续 Step 9–11，严禁擅自绕过）**：
  1. 发现本执行单的字段/指标口径与仓库现状或既有契约冲突，或需要修改 `RealtimeTextSession` / `ConversationEngine` 公共协议；
  2. 需要修改文件改动表之外的文件，或需要改写本执行单未授权调整的既有测试断言/放宽既有事件顺序（本单仅授权按 Step 1 更新 `TurnMetricsTests.swift` 的口径断言）；
  3. 密钥扫描出现任何 `candidate_hits > 0`，或运行日志/夹具中疑似包含真实 secret；
  4. N3 前置或结束后状态不满足仍被测量、N3 上传字节数非 `0 B`，或出现任何 PV-1 隐私疑点；
  5. 用户测量样本不足、场次混杂、artifact 缺失/无法对应、关键计数不一致，或产品缺陷严重到无法取得完整 baseline；这意味着证据链不完整，不得用残缺数据收口；
  6. 需要读取 Keychain、`.env*`、App 用户配置、其他模型厂商私有信息、语音样本，或需要放宽只读/隐私红线；
  7. 实测发现新的系统库、网络或部署阻断问题。
- **记录后继续（不属于硬停；仍完成 Step 9–11，再在最终汇报中让用户拍板后续）**：
  1. N0 记录到产品原因自问自答或误打断，即 SC-003 未达标；失败流水账不得擦除，但只要后续 baseline 证据仍可完整取得，就继续测量与文档回写；
  2. SC-004、SC-006 未达标，或 V8 证据不支持“外放回声/误打断表现可接受”；
  3. 常态或高峰 `M_answer p50 > 1.5 s`，即 T060 被触发；实施方只记录分段证据，严禁优化，终态为 `tasks.md` 中 T060 保持未勾并注明“已触发、优化另立项”、Phase 10 不完整收口；
  4. 其他单项 SC 未达标但证据链完整；必须如实写未达标，不得为了验收伪造成通过。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **实现通道**：隔离单节点 `implementer`（模型：`gemini-4-neon-medium` / Gemini 4 Neon Medium）
- **审查通道**：隔离只读高思考 `reviewer`（模型：`gemini-4-neon-high` / Gemini 4 Neon High）
- **闭环结果**：Round 1 一致通过（阻断项 = 0，无未决异议）；送审前后只读整树指纹字节级零修改（`DIFF_HASH=483bf9b5466dbd54b715c482b20b32f03fce389b`、`CACHED_HASH=e69de29bb2d1d6434b8b29ae775ad8c2e48c5391`、`UNTRACKED_HANDOFF_HASH=351506fee6a9eca42ebb20714463f70c633ae2cd`）；`implementer` 与 `reviewer` 均已回收。
- **Round 1 非阻断建议（留作后续可选优化）**：
  1. `RealtimeTextConversationEngine.swift:1033-1039`：`estimatedSpeechEndAtForEnergyGateClose(closeEdge: now)` 可提前至 `await interceptVoiceCommandOnGateCloseIfNeeded()` 之前求值，避免挂起窗口内并发修改 gate 配置的极端 actor 重入。
  2. `RealtimeTextEngineTests.swift:4668-4894`：后续可按需补 1 条唤醒连说静音 close（`:859`）或 flush 期间 close（`:876`）正向写入 `estimatedSpeechEndAt` 的回归用例。
  3. 收口时同步更新 `docs/HANDOFF_LEDGER.md` 单测基线至 `384/384（42 suites）` 并记录 Manual 指标埋点陷阱。
- **最终全量门禁实测证据**：
  - `swift test --disable-sandbox --filter TurnMetricsTests`：5/5 passed（1 suite）
  - `swift test --disable-sandbox --filter RealtimeTextEngineTests`：52/52 passed（1 suite）
  - 全量 `swift test --disable-sandbox`：**384/384 passed（42 suites, 0 skipped/failed）**
  - App iOS Simulator build：`BUILD SUCCEEDED`
  - `MMConversation` iOS build：`BUILD SUCCEEDED`
  - `git diff --check`：exit 0
  - §7.2 Python 全量脱敏密钥扫描（含 `debug/` 全部 6 份真机产物）：`scanned_debug_files=6, candidate_hits=0`
- **验收收口待办（待用户明确确认验收后执行）**：
  - `docs/HANDOFF_LEDGER.md`：更新全量单测基线为 **384/384（42 suites）**；登记 Manual 模式指标口径与埋点陷阱（`M_answer` 含 800 ms 估算拖尾、`M_feedback` 起点为本地端点确认且“达标 ≠ 说完 100 ms 内见 Thinking”、`turn_endpoint` 仅在 Energy 本地 close 可推断、非推断路径保持 `nil`）；登记遗留非阻断项（T060 已触发另立项、SC-004 N1 常态 `108.4 ms` 略超 100 ms 线、P1 为 23:00–23:12 晚间对比场次）。
  - `docs/CODEBASE_MAP.md`：本任务未改变模块边界或公共入口，无需改动。
  - `specs/003-m2-voice-conversation/tasks.md`：勾选 T059、T061、T062；**T060 保持未勾**并注明“已触发（常态 1541.4 ms / 晚间对比 1532.5 ms > 1500 ms），优化另行立项”；T056–T058 保持未勾并追加“（不适用：T024 已确认方案 B，方案 C 跳过）”。
  - `specs/003-m2-voice-conversation/quickstart.md`：勾选 SC-001、SC-002、SC-003、SC-005、SC-006、SC-008（SC-007/SC-009 已勾）；**SC-004 由用户确认是否保持未勾**（N1 常态 `108.4 ms` 略超 100 ms、P1 晚间对比 `98.9 ms`）。
