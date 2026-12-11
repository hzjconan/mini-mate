---
description: "012 记忆保留策略与导出 / 导入的任务列表"
---

# Tasks: 记忆保留策略与导出 / 导入

**Input**: Design documents from `/specs/012-memory-retention-portability/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md；004 已完成

**Tests**: `MMMemory` 纯逻辑与 `MemoryStore` 集成测试先行（宪章 V）；文件导出 / 导入与升级清理按 quickstart 真机验收。

## Format: `[ID] [P?] [Story] Description`

路径均相对仓库根；`Kit/` 为 `Packages/MiniMateKit/` 的简写。

## Phase 1: Setup

- [x] T001 重新核对 `spec.md` 顶部 7 项已确认决策与 `contracts/` 规则无冲突；若用户改口径，先修订文档再开工

**Checkpoint**：口径冻结

---

## Phase 2: Foundational（保留策略纯逻辑，测试先行）

- [x] T002 [P] `Kit/Tests/MMMemoryTests/MemoryRetentionPolicyTests.swift`：RT-1–RT-8（先写失败测试），含边界：恰好 2/3 条 `final`、恰好 3/4 个已结束会话、`createdAt` 相同按 ID 决胜、空会话占近期名额、imported 不占近期名额、旧 pending 保留、active 保留、未知 kind 随会话、幂等空计划
- [x] T003 `Kit/Sources/MMMemory/MemoryRetentionPolicy.swift`：实现 `RetentionSessionSnapshot`、`RetentionSummarySnapshot`、`RetentionPlan`、`MemoryRetentionPolicy`

**Checkpoint**：T002 全绿

---

## Phase 3: User Story 1 - 记忆不会无限堆积 (P1)

- [x] T004 [P] [US1] `Kit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift` 增补（先写失败测试）：`final` 提交后同会话 `rolling` 被删；第 3 条 `final` 提交后最早 `final` 被删；超出近期集合的已整理会话被级联删除；`beforeSave` 注入失败时摘要 / 事实 / `isSummarized` / 删除全部回滚；`rolling` 提交不触发清理
- [x] T005 [P] [US1] `Kit/Tests/MMMemoryTests/MemoryPortabilityTests.swift`（新建，本阶段先放一致性用例）：同一数据集 `applyRetention()` 前后 `SessionContextBuilder.build(currentSessionID: nil)` 与 `MoodTrend.calculate(moodSessions())` 结果相等；事实表不变；`applyRetention()` 二次执行返回空计划
- [x] T006 [US1] `Kit/Sources/MMMemory/MemoryStore.swift`：新增 private `retentionSnapshots()`、internal `applyRetentionInTransaction()`、public `applyRetention()`；`commitMemory` 在 `final` 分支 `isSummarized = true` 之后调用 `applyRetentionInTransaction()`
- [x] T007 [US1] `Kit/Sources/MMMemory/MemoryStore.swift`：`moodSessions()` 排除 `mode == "imported"`；补对应单测到 `MoodTrendTests.swift` 或 T005 文件
- [x] T008 [US1] `App/MiniMate/AppComposition.swift`：在 `MemoryStore()` + `recoverOpenSessions()`（约 `:222-223`）之后调用 `try? store.applyRetention()`，失败只更新诊断状态
- [x] T009 [US1] `App/MiniMate/Screens/Settings/MemoryView.swift`：“近期会话摘要”脚注改为 UI-6 文案

**Checkpoint**：US1 测试全绿；App 模拟器编译通过

---

## Phase 4: User Story 2 - 导出 (P1)

- [x] T010 [P] [US2] `Kit/Tests/MMMemoryTests/MemoryArchiveCodecTests.swift`（先写失败测试）：编码确定性（固定 `exportedAt` 字节相等）、`sortedKeys`、ISO 8601 日期、隐私字段名不出现；AV-1–AV-7 全部错误分支与规范化（key 小写、content 换行转空格、非法类别 → other）、未知字段忽略
- [x] T011 [US2] `Kit/Sources/MMMemory/MemoryArchive.swift`：`MemoryArchive`、`ArchivedFact`、`ArchivedSummary`、`MemoryArchiveError`、`MemoryArchiveCodec`、`MemoryImportResult`
- [x] T012 [P] [US2] `MemoryPortabilityTests.swift` 增补 EX-1–EX-4：过时事实 / 空内容 / `rolling` / 未知 kind 不导出；排序固定；空库得到空数组
- [x] T013 [US2] `MemoryStore.swift`：`exportArchive(now:)`
- [x] T014 [US2] `App/MiniMate/Screens/Settings/MemoryArchiveDocument.swift`：只读内存 `FileDocument`
- [x] T015 [US2] `AppComposition.swift`：`exportMemoryArchive() throws -> (data: Data, filename: String)`；`MemoryView.swift`：「导出记忆」行、明文确认 alert、`.fileExporter`、成功 / 失败提示、空数据禁用（UI-1、UI-2、EX-4）

**Checkpoint**：US2 测试全绿；App 编译通过

---

## Phase 5: User Story 3 - 导入 (P1)

- [x] T016 [P] [US3] `MemoryPortabilityTests.swift` 增补（先写失败测试）：IM-1–IM-8 每条正反例；往返（export → encode → decode → 导入空库）；同文件两次导入幂等；导入事实总是新 ID；导入摘要每条独立占位会话且 `mode == "imported"`；导入旧摘要计入 `summariesNotRetained`；`beforeSave` 失败回滚四表与快照；导入后 `moodSessions()` 无占位会话、`pendingMemorySessionIDs()` 不变
- [x] T017 [US3] `MemoryStore.swift`：`importArchive(_:at:)`，单 `write` 事务，末尾 `applyRetentionInTransaction()`
- [x] T018 [US3] `AppComposition.swift`：`importMemoryArchive(_:) throws -> MemoryImportResult`（成功后 `memoryRevision &+= 1`）；`MemoryManagementError` 增加归档相关 case 与中文描述
- [x] T019 [US3] `MemoryView.swift`：「导入记忆」行、`.fileImporter([.json])`、security-scoped 读取与大小预检、`MemoryArchiveCodec.decode`、确认 alert、结果 alert、错误映射（UI-3–UI-5）

**Checkpoint**：US3 测试全绿；App 编译通过

---

## Phase 6: Polish & 验收

- [x] T020 [P] 全量门禁：`cd Packages/MiniMateKit && swift test`；`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`；`cd Packages/MiniMateKit && xcodebuild -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`
- [x] T021 [P] 隐私静态扫描：`MMMemory` 新文件与 `MemoryView` 不含日志输出记忆内容；导出路径不写沙盒文件
- [x] T022 真机按 `quickstart.md` §2–§6 验收 SC-002–SC-006，结果追加到 `research.md`
- [x] T023 文档同步：004 `data-model.md` 与 `contracts/memory-extraction.md` 增加指向 012 保留规则的说明；`specs/README.md` 状态更新；按需同步 `docs/CODEBASE_MAP.md` 与 `docs/HANDOFF_LEDGER.md`

## Dependencies

- Phase 2 → Phase 3（US1）→ Phase 5（US3 的 IM-7 依赖保留策略）
- Phase 4（US2）可在 Phase 2 后与 US1 并行；T011 是 US3 的前置
- T020–T023 在全部 US 完成后执行
