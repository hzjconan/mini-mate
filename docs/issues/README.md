# MiniMate 潜在问题与偶发故障追踪（Known / Potential Issues）

本目录用于沉淀开发与真机验证期间发现的**偶发、暂未复现或留待后续观察的潜在问题**，避免上下文随会话丢失，方便后续复现时直接顺藤摸瓜。

## 问题索引

| 编号 | 标题 | 关联里程碑 / 任务 | 状态 | 首次发现 | 复现性 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| [001](./001-periodic-bottom-left-head-drop.md) | 静止注视时偶发约每 14–15 秒向左下方低头约 3 秒后回平视 | `002-m1-presence` US4（T039–T043） | 观察中（暂未复现） | 2026-11-26 | 偶发 |
| [002](./002-glb-lite-right-eye-baking-artifact.md) | `mini-mate-avatar-lite.glb` 原生右眼睫毛偏厚及上方浅褐色折痕 | `006-avatar-glb-upgrade` | 已归档待修复 | 2026-11-30 | 必现 |
| [003](./003-m2b-latency-threshold-overshoot.md) | M2b 实测 `M_answer`（~1533–1541 ms）与常态 `M_feedback`（108.4 ms）略超预期阈值 | `003-m2-voice-conversation` Phase 10（T059–T062 / SC-004 / SC-005） | 已归档待优化 | 2026-12-04 | 必现 |
| [004](./004-avaudioengine-voice-processing-crash.md) | 频繁切页重启对话时 `AVAudioEngineIO.start()` 调用 `setVoiceProcessingEnabled(true)` 偶发 `SIGABRT` 闪退 | `MMAudio` / `AvatarScreen`（`004` US4 验收期间发现） | 已修复 | 2026-12-06 | 偶发 |
| [006](./006-treasure-stop-last-reference.md) | “这个笑话以后别讲了”误查收藏，刚播完的新作未禁讲 | `014-treasure-box` FR-10 / R05–R06 | R 系列真机通过 | 2026-12-15 | 两句原话均已脚本复现 |
| [007](./007-treasure-retelling-duplicates.md) | 同一作品换个说法后可能重复收藏 | `014-treasure-box` FR-06 / P02 | 已知问题，个人版暂缓修复 | 2026-12-16 | 真机观察到三条变体 |
| [008](./008-memory-facts-obsolete.md) | 多个类别的普通记忆同时显示「已过时」 | `004-m3-memory-offline` | 观察中，已提供 Debug 手动恢复 | 2026-12-18 | 偶发，暂未复现 |
| [009](./009-treasure-version-invalidation.md) | 无关收藏写入可能取消待播作品 | `014-treasure-box` 重温 | 后续单独处理 | 2026-12-19 | 代码推演，未真机复现 |
| [010](./010-treasure-empty-quiz.md) | 缺少可用库存题时无法出题 | `014-treasure-box` 猜谜 | 后续单独处理 | 2026-12-19 | 当前版本行为 |

---

## 新建记录模板（`NNN-short-slug.md`）

后续遇到类似偶发/待观察问题，按编号递增新建文件并补充到上方索引表，建议沿用以下结构：

```markdown
# Issue NNN：<一句话描述现象>

- **状态**：观察中（暂未复现） / 已复现待修复 / 已修复（附 commit）
- **严重程度**：低 / 中 / 高
- **首次发现**：YYYY-MM-DD（设备型号 / iOS 版本）
- **关联任务**：`<spec-dir>` / `<Task IDs>` / [执行单](../handoffs/xxx.md)
- **相关源码锚点**：`path/to/file.swift:L1-L20`

## 1. 现象描述与现场线索
- 用户观察到的具体行为、触发条件、持续时长、周期与截图/数值证据。

## 2. 排查过程与已排除项
- 按时间线记录已经做过的验证、核查过的文件、确认无关的模块，避免以后重复排查。

## 3. 当前核心假设
- 列出剩余尚未被推翻的候选根因与对应的判别特征。

## 4. 复现与取证指南（零改代码优先）
- 写清下次复现时如何用内置调试面板 / 录制工具 / 日志采集决定性证据。

## 5. 后续处置记录
- 日期 + 新线索 / 最终根因 / 修复 commit。
```
