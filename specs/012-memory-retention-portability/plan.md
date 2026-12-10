# Implementation Plan: 记忆保留策略与导出 / 导入

**Branch**: `012-memory-retention-portability` | **Date**: 2026-12-10 | **Spec**: [spec.md](./spec.md)

**Input**: `/specs/012-memory-retention-portability/spec.md`

**Note**: 本计划尚不代表已经开工。实施前仍须按项目工作流走 task-handoff / implement / review-loop。

## Summary

在 004 记忆存储之上补齐数据生命周期，并新增用户可见的备份能力：

1. **保留策略**：纯函数 `MemoryRetentionPolicy` 根据会话 / 摘要快照算出删除计划；`MemoryStore` 在 `final` 提交事务、导入事务和冷启动时执行。规则：已整理会话的 `rolling` 删除；全局只留最新 2 条 `final`；会话保留 active、pending、最近 3 个已结束本地会话及持有保留 `final` 者，其余整体级联删除。长期事实不动。
2. **导出 / 导入**：`MemoryArchiveCodec` 定义 `minimate.memory` v1 JSON 格式与严格校验；`MemoryStore.exportArchive` 只导出有效事实与 `final` 摘要；`MemoryStore.importArchive` 以单事务合并导入（时间戳胜出、新 ID、摘要挂占位会话），完成后在同一事务内执行保留策略。设置 > 记忆新增导出 / 导入入口，使用系统 `.fileExporter` / `.fileImporter`。

不新增 SwiftData schema、不引入第三方依赖、不改动对话引擎与上下文组装规则。

## Technical Context

**Language/Version**: Swift 6（strict concurrency），SwiftPM tools-version 6.2

**Primary Dependencies**: Foundation、SwiftData、SwiftUI、UniformTypeIdentifiers；既有 `MMCore`、`MMMemory`；无第三方依赖

**Storage**: 004 生产 SwiftData 库（schema 不变）；导出文件由用户经系统文件界面保存，App 不留副本

**Testing**: `swift test`（Swift Testing）覆盖保留策略、编解码校验、导入合并、事务回滚与一致性；真机按 quickstart 验证文件导出 / 导入与升级清理

**Target Platform**: iOS 26 真机；macOS 26 跑 Package 测试

**Project Type**: iOS App + 本地 Swift Package

**Performance Goals**: 保留策略与导入在 2000 条事实 / 100 个会话规模下 MainActor 单次 < 100 ms（单测以数据量断言正确性，不做性能门禁）

**Constraints**: 不改 schema；导入导出为同步 MainActor 调用；导出不含原文与任何厂商 / 密钥信息；开发 / Debug 期间不得读取用户真实记忆库内容与其他模型厂商信息

**Scale/Scope**: 单用户；1 个纯函数策略、1 个编解码器、`MemoryStore` 3 个新入口、设置页 2 个按钮

## Constitution Check

*GATE: Phase 0 前必须通过；Phase 1 后复查。*

| 原则 | 结果 | 说明 |
|---|---|---|
| I. 陪伴而非镜像 | PASS | 不涉及形象与感知 |
| II. 感知在本地，永不经过 LLM | PASS | 不新增任何上传；导出由用户主动保存到其选择的位置 |
| III. 度量先于假设 | PASS | 无设备不确定项；保留结果与注入一致性以确定性测试证明 |
| IV. 可替换边界 | PASS | 逻辑集中在 `MMMemory`；App 只做组合与 UI |
| V. 纯逻辑可测（Test-First） | PASS | 策略、编解码、合并均为 Package 纯逻辑，先写失败测试 |
| VI. 简单优先 | PASS | 不改 schema、不加依赖、不做加密 / 覆盖导入 / 完整备份 / 云同步 |
| VII. 隐私与密钥 | PASS | 数据最小化（自动清理旧原文与摘要）；导出明文警示；导出内容不含密钥、厂商、模型与原文 |

**Post-design 复查**：仍满足。主要风险为首次升级清理不可逆（已在 spec Edge Cases 与 quickstart 标注）与未配置记忆模型时 pending 原文不清理（已列为已知限制）。

## Project Structure

### Documentation

```text
specs/012-memory-retention-portability/
├── spec.md
├── plan.md                         # 本文件
├── research.md                     # 现状锚点与决策
├── data-model.md
├── contracts/
│   ├── memory-retention.md         # RT-1–RT-8
│   └── memory-archive.md           # 格式、AV/EX/IM/UI 规则
├── quickstart.md
└── tasks.md
```

### Source Code

```text
Packages/MiniMateKit/Sources/MMMemory/
├── MemoryRetentionPolicy.swift     # 新增：快照类型 + 纯函数策略
├── MemoryArchive.swift             # 新增：格式类型、Codec、错误、导入结果
└── MemoryStore.swift               # 修改：retention 执行、export/import、moodSessions 排除 imported、commitMemory 接入

Packages/MiniMateKit/Tests/MMMemoryTests/
├── MemoryRetentionPolicyTests.swift   # 新增
├── MemoryArchiveCodecTests.swift      # 新增
├── MemoryPortabilityTests.swift       # 新增：export/import/回滚/幂等/一致性
└── MemoryMaintenanceTests.swift       # 增补：final 提交后的清理与回滚

App/MiniMate/
├── AppComposition.swift                       # 冷启动 applyRetention；exportMemoryArchive / importMemoryArchive
└── Screens/Settings/
    ├── MemoryView.swift                       # 导出 / 导入入口、确认与结果 alert、脚注
    └── MemoryArchiveDocument.swift            # 新增：FileDocument
```

**Structure Decision**：全部纯逻辑放 `MMMemory`；App 层只做文件选择、确认交互和错误映射。

## 设计要点

### 1. 保留策略执行

- `MemoryStore.retentionSnapshots()`（private）从 `ConversationSession` 构造 `RetentionSessionSnapshot`（含 `turns.count` 与摘要 kind / createdAt）。
- `applyRetentionInTransaction()` 计算 `RetentionPlan` 后：先删 `deletedSummaryIDs` 中的摘要，再删 `deletedSessionIDs` 中的会话（级联）。只在调用方的 `write` 闭包内调用。
- `commitMemory(kind: "final")`：在既有事实合并、`session.isSummarized = true` 之后调用；`committed = true` 前完成。
- 冷启动：`AppComposition` 在 `try store.recoverOpenSessions()` 之后 `try? store.applyRetention()`，失败仅写入 `memoryMaintenanceStatus` 不阻断。

### 2. 导出

- `exportArchive(now:)` 读取 `memoryFacts()` / `memorySummaries()`，按契约过滤排序，返回 `MemoryArchive`；`MemoryArchiveCodec.encode` 生成 `Data`。
- App：确认 alert → 构造 `MemoryArchiveDocument(data:)` → `.fileExporter(defaultFilename:)`。

### 3. 导入

- App：`.fileImporter` 得到 URL → security-scoped 读取 `Data`（先检查文件大小）→ `MemoryArchiveCodec.decode(data, now:)` → 确认 alert（显示条数）→ `composition.importMemoryArchive(archive)` → 结果 alert。
- `importArchive(_:at:)` 在单个 `write` 内：生成批次 UUID → 按 IM-1–IM-4 处理事实 → 按 IM-5/IM-6 处理摘要（记录本次插入的摘要 ID）→ `applyRetentionInTransaction()` → 依据计划把被删的新摘要计入 `summariesNotRetained`。
- `AppComposition.importMemoryArchive` 成功后 `memoryRevision &+= 1`。

### 4. 其他改动

- `moodSessions()` 过滤 `mode == "imported"`。
- `MemoryView` 脚注改为保留口径（UI-6）。
- 004 文档同步（实施收口时）：`specs/004-m3-memory-offline/data-model.md` 增加“保留策略见 012”引用；`contracts/memory-extraction.md` 在 final 提交事务说明中注明会执行 012 RT 规则。

## Complexity Tracking

无违反项。
