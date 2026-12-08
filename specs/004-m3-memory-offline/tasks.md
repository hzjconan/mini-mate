---
description: "M3 记忆、离线与预置短句的任务列表"
---

# Tasks: M3 记忆、离线与预置短句

**Input**: Design documents from `/specs/004-m3-memory-offline/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md；003 已完成

**Tests**: 纯逻辑模块测试先行（宪章 V）。

## Format: `[ID] [P?] [Story] Description`

`Kit/` 为 `Packages/MiniMateKit/` 的简写。

## Phase 1: Setup

- [x] T001 `Kit/Package.swift` 新增 target `MMMemory` 与 `MMMemoryTests`；`MMConversation` 增加资源 `preset-phrases.json`、`offline-intents.json`
- [x] T002 [P] 在 Xcode 工程的 Debug / Release 设置中补充生成的 `Info.plist` 的 `NSSpeechRecognitionUsageDescription`（端侧转写）
- [x] T003 [P] 在 `AppComposition` 中创建生产 SwiftData 存储，由 `MemoryStore` 持有唯一磁盘 `ModelContainer`

---

## Phase 2: Foundational

### Tests（先写）

- [x] T004 [P] `Kit/Tests/MMMemoryTests/MemoryFoundationTests.swift` 的 `TokenEstimatorTests` 覆盖中文 / ASCII / 混合及 10% 余量
- [x] T005 [P] 同文件的 `MemoryStoreTests` 覆盖内存容器的增删查、级联删除、清空及磁盘重开

### Implementation

- [x] T006 [P] `Kit/Sources/MMMemory/Models/*.swift`：`ConversationSession`、`Turn`、`SessionSummary`、`MemoryFact`（data-model.md）
- [x] T007 [P] `Kit/Sources/MMMemory/TokenEstimator.swift`
- [x] T008 `Kit/Sources/MMMemory/MemoryStore.swift`
- [x] T009 `Kit/Sources/MMMemory/TurnRecorder.swift` 消费引擎专用 `ConversationRecordingEvent`，每轮结束落盘，冷启动补齐 `endedAt`

**Checkpoint**：对话轮次可持久化，用户真机验收通过。见 [T002–T009 执行单](../../docs/handoffs/004-m3-t002-t009-memory-foundation-handoff.md)。

---

## Phase 3: User Story 1 - 它记得我 (P1) 🎯

**Goal**：跨会话记忆、事实更新、情绪趋势、会话重建。

**Independent Test**：quickstart 第二节。

### Tests（先写）

- [x] T010 [P] [US1] `Kit/Tests/MMMemoryTests/SessionContextBuilderTests.swift`：contracts/session-context.md C-1–C-6 与预算边界
- [x] T011 [P] [US1] `Kit/Tests/MMMemoryTests/FactMergerTests.swift`：data-model.md 合并规则四种情况
- [x] T012 [P] [US1] `Kit/Tests/MMMemoryTests/MoodTrendTests.swift`
- [x] T013 [P] [US1] `Kit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift`：用假 `TextLLMProvider` 验证 M-1–M-5（重试、未知类别、触发时机、rolling 不抽取）

### Implementation

- [x] T014 [P] [US1] `Kit/Sources/MMMemory/SessionContextBuilder.swift`
- [x] T015 [P] [US1] `Kit/Sources/MMMemory/FactMerger.swift`
- [x] T016 [P] [US1] `Kit/Sources/MMMemory/MoodTrend.swift`
- [x] T017 [US1] `TextLLMProvider` 协议与真实百炼生产适配器（`BailianTextLLMProvider` + `HTTPDataTransport` + `RealtimeTextLLMCapableDriver` + `ProviderProfile.memoryModelName` 同域推导）已完成，旧 Mock 记忆实现已删除
- [x] T018 [US1] `Kit/Sources/MMMemory/MemoryMaintenance.swift`：contracts/memory-extraction.md 的 `compact-contract-v12` 单源请求组装、边界加固解析、重试、触发时机与 `recoverPending` 早停
- [x] T019 [US1] 对话引擎接入：建立会话时调用 `SessionContextBuilder`；会话内 ≥ 20 轮与断线重连时做 rolling 摘要并重建（contracts/session-context.md "会话重建"）
- [x] T020 [US1] 条件不触发：003 V7 已验证实时接口提供用户转写（9/9），现有引擎已写入 `Turn.userText`，不需端侧转写
- [x] T021 [US1] 真实生产记忆链路与真机验收矩阵 #1–#6 全部通过（SC-001 跨会话记住/更新/过时、SC-002 在线整理 ~1.73 s ≤ 60 s 与前后台/断网恢复、SC-003 分段预算零超窗与 `L=1184 / T=1010 (L-T=+174) / C=106 / reasoning=no` 校准、Release 构建回归）；详见 [执行单](../../docs/handoffs/004-m3-us1-memory-production-handoff.md) 与 `research.md`

**Checkpoint**：US1 生产适配与真机 SC-001 / SC-002 / SC-003 验收全部通过

---

## Phase 4: User Story 2 - 断网不傻 (P1)

**Goal**：离线引擎、意图匹配、在线 / 离线自动切换。

**Independent Test**：quickstart 第四节。

### Tests（先写）

- [x] T022 [P] [US2] `Kit/Tests/MMConversationTests/IntentMatcherTests.swift`：关键词层全部初版意图 × 2 种说法；I-3 预处理；负样本 → `fallback`
- [x] T023 [P] [US2] `Kit/Tests/MMConversationTests/EngineSwitcherTests.swift`：切换表全部转换、SW-2、SW-3（假时钟）
- [x] T024 [P] [US2] `Kit/Tests/MMConversationTests/OfflineEngineTests.swift`：事件顺序、O-1、O-3 回退

### Implementation

- [x] T025 [P] [US2] `Kit/Sources/MMConversation/Resources/offline-intents.json`（contracts/offline-intents.md 初版意图）
- [x] T026 [US2] `Kit/Sources/MMConversation/Offline/IntentMatcher.swift`：关键词层 + `NLEmbedding` 层（依 001 结论；真机校准未通过启用门槛，生产保持词表）
- [x] T027 [US2] `Kit/Sources/MMConversation/Offline/LocalTranscriber.swift`：`SpeechTranscriber` 或 `SFSpeechRecognizer`（research.md D5；旧版识别器待飞行模式验证且生产关闭）
- [x] T028 [P] [US2] `Kit/Sources/MMConversation/TTS/SystemTTSProvider.swift`（`AVSpeechSynthesizer`，输出到同一 `AudioIO`）
- [x] T029 [US2] `Kit/Sources/MMConversation/OfflineConversationEngine.swift`
- [x] T030 [US2] `Kit/Sources/MMConversation/EngineSwitcher.swift` + `NWPathMonitor` 适配；`AppComposition` 改为经由切换器提供引擎
- [x] T031 [US2] 真机调参 `NLEmbedding` 阈值：iPhone 16 Pro Max（iOS 27.2.1）盲验 0/16，生产阈值保持空值，详见 `research.md`
- [x] T032 [US2] 按用户确认的当前真机结果收口：SC-004 报告 9/10、SC-005 目测约 5 秒，混合延迟已记录。该收口接受现有部分量化证据，未声称完整执行两批指令与五次逐次计时矩阵；详见 `research.md`

**Checkpoint**：用户按当前结果确认收口。SC-004/SC-005 报告值满足单次目标，完整两轮/五次分布及在线离线分组数据未采集，详见 `research.md`。

---

## Phase 5: User Story 3 - 预置短句与垫场 (P2)

**Goal**：同音色预合成、低延迟播放、按阈值垫场。

**Independent Test**：quickstart 第一、五节。

### Tests（先写）

- [x] T033 [P] [US3] `Kit/Tests/MMConversationTests/FillerPolicyTests.swift`：F-1、F-2
- [x] T034 [P] [US3] `Kit/Tests/MMConversationTests/PresetCacheTests.swift`：manifest 失效判定（P-3）、原子替换（P-2，临时目录）
- [x] T035 [P] [US3] `RealtimeTextEngineTests` 增加：垫场后实质回答排队（F-3）

### Implementation

- [x] T036 [P] [US3] `Kit/Sources/MMConversation/Resources/preset-phrases.json`（contracts/preset-phrases.md 初版清单，扩充至 43 条）
- [x] T037 [US3] `Kit/Sources/MMConversation/Presets/PresetCatalog.swift`、`PresetSynthesizer.swift`、`PresetPlayer.swift`
- [x] T038 [US3] `Kit/Sources/MMConversation/Filler/FillerPolicy.swift`；在线引擎接入垫场（离线引擎同步复用共享 `PresetCacheStore`）
- [x] T039 [US3] `App/MiniMate/Screens/Settings/PresetPhrasesView.swift`：状态、生成进度、试听；`.stale` 时在首页提示；默认支持冷启动与激活情感语音变更后自动静默生成（保留手工触发/取消）
- [x] T040 [US3] 用户真机功能验收通过（2026-12-07），收口说明见 [执行单](../../docs/handoffs/004-m3-us3-preset-phrases-filler-handoff.md) 与 `research.md`

**Checkpoint**：US3 预置短句、在线垫场、离线同音色复用与自动静默生成已由用户真机功能验收收口

---

## Phase 6: User Story 4 - 记忆管理 (P2)

**Goal**：查看、删除、清空。

**Independent Test**：quickstart 第三节。

- [x] T041 [US4] `App/MiniMate/Screens/Settings/MemoryView.swift`：按类别列出事实（含过时标记与来源时间）、滑动删除、"清空全部"二次确认（含近期会话摘要分区单删、四表计数与清空并发世代守卫）
- [x] T042 [US4] 真机执行 quickstart 第三节，记录 SC-008（2026-12-06 真机功能验收通过，详见 [执行单](../../docs/handoffs/004-m3-us4-memory-management-handoff.md) 与 `research.md`）

---

## Phase 7: User Story 5 - 本地快速指令 (P3，可选，已跳过)

**Goal**：在线时闭集指令 < 500 ms。（用户明确确认跳过不实施，不纳入 004 交付范围。）

**Independent Test**：quickstart 第六节。

- [ ] T043 [P] [US5] `Kit/Tests/MMConversationTests/QuickCommandDedupTests.swift`：本地已执行动作后，同轮云端 `<act>` 去重（已跳过，用户确认不实施）
- [ ] T044 [US5] 在线引擎并行运行 `LocalTranscriber` + `IntentMatcher`（仅关键词层，避免误触发），命中即发出 `assistantAction`；本轮去重（已跳过，用户确认不实施）
- [ ] T045 [US5] 设置中增加开关；真机执行 quickstart 第六节，记录 SC-009（已跳过，用户确认不实施）

---

## Phase 8: Polish

- [x] T046 [P] 冷启动补摘要、App 被杀后数据完整性测试（2026-12-07 真机对话中强杀实测通过：`HTTP 200 · 1286 ms · reasoning=no`，已完成轮次零丢失、自动补摘要且新会话准确回忆，见 `research.md`）
- [x] T047 [P] 实测结论写入 `research.md`；已同步修订 `docs/tech-selection.md` 至 `v3.11`（推翻 `NLEmbedding` 离线辅助与默认开思考记忆模型假设，修订 §4.4/§4.6/§4.8/§4.9/§6.2/§7/§9）
- [x] T048 根据 003 与本 feature 的 `M_answer` 数据，已在 `docs/tech-selection.md`（§4.10 / §6.2 / §7 / §9.1）与 `research.md` 给出结论：**暂缓启动 M4**（并写明 3 条客观重评估触发条件）

---

## Dependencies & Execution Order

- Phase 1 → Phase 2 → US1、US2、US3 可并行（均依赖 Phase 2 与 003）
- US2 的离线话术依赖 US3 的预合成短句；US3 未完成时 US2 使用 `SystemTTSProvider` 兜底
- US4 依赖 US1 的数据
- US5 依赖 US2 的 `LocalTranscriber` 与 `IntentMatcher`

## Implementation Strategy

1. 先 Phase 2 + US1（陪伴连续性收益最大）
2. US3 与 US2 并行（US3 简单，可先给 US2 提供短句）
3. US4 随 US1 一起收尾
4. US5 视 003 中闭集指令的体感延迟决定是否实施
