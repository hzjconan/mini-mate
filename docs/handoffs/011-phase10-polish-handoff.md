# 011-singing Phase 10 Polish Handoff

- **Feature**: `011-singing`（小瓜唱歌）
- **Phase**: Phase 10（Polish：`T058`–`T063`）
- **Date**: 2026-12-11
- **Base Commit**: `050448a`（`feat(011): Phase 9 US4 songbook UI, singAgain replay, and handoff docs sync (T054-T057)`）

## 1. 本阶段已完成项

- **T058（全量单测与严格并发告警检查）**：
  - 用户本机已确认 `cd Packages/MiniMateKit && swift test` 全量通过；
  - 沙盒内 `swift build --disable-sandbox --scratch-path /tmp/minimate-build3` 确认 `MiniMateKit` 0 条 strict concurrency / `Sendable` 警告。
- **T060（`specs/011-singing/research.md` 全量回填）**：
  - 更新 R2、R3、R5、R6、R7、R8 实测状态，如实区分探针量化数据（R1/R4 与单次真机诊断截图样本）与真机定性验收（未补写未采集的 10 次原始数组）；
  - 汇总 Phases 6–9 真机实测驱动的修订（异步保活与 `readyToPerform` 顺延、`.voiceChat` 兼容与演唱期明确打断、按歌词字数动态估算时长、规则第 7 条作用域与 6 轮唱后上下文保留、歌本手动完整回听自动清「没唱完」标记）及 `SC-001`–`SC-013` 验收总表。
- **T061（`docs/tech-selection.md` 升级至 `v3.14`）**：
  - 新增 `§4.13 歌声生成（011-singing）`，记录选定路线（`qwen3.8-flash` 词曲编创 + 火山豆包音乐大模型 `v5.0` + `FileSongBookStore`）、R1 否决路线、实测数据、真机异步等待/明确打断/6 轮上下文结论（未推翻既有 TTS 与实时协议结论）与上架前置要求；同步更新头部文档状态与附录 B `v3.14` 修订记录。
- **T062（`docs/HANDOFF_LEDGER.md` 记账）**：
  - 在 §1 记账 `[011-singing 上架前置]`（音色商用授权、生成内容商用条款、后端代理、AIGC 标识）与 `[011-singing 后续迭代]`（主动提议唱歌、前后呼应、标志性旋律、农历节日及按需补采 T045/T046 10 次量化数组）；
  - 按 ≤ 100 行滚动预算裁剪 §3 早期 `[011-phase1-2]` / `[011-phase3]` 历史条。

## 2. 最终验收与构建状态

- **T059（iOS Simulator Debug / Release 构建）**：已由用户在本机终端执行并通过 Debug 与 Release 两条 `xcodebuild` 构建。
- **T063（最终收尾提交）**：已勾选 `T059` / `T063`，将 `specs/README.md` 的 `011-singing` 状态更新为 `Done` 并同步简介与产品决策记录，完成 Phase 10 收尾提交（`docs/CODEBASE_MAP.md` 已于 Phase 9 `050448a` 同步完毕，本阶段无代码结构变更）。

## 3. 修改文件清单

- `specs/011-singing/research.md`
- `docs/tech-selection.md`
- `docs/HANDOFF_LEDGER.md`
- `specs/011-singing/tasks.md`
- `specs/README.md`
- `docs/handoffs/011-phase10-polish-handoff.md`
