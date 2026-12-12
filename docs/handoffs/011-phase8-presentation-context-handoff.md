# Handoff: 011-singing Phase 8 — 呈现、打断与唱后多轮上下文保持

**Status**: 已完成并获真机验收（Phase 8 `T050`–`T053` 全部通过并提交）  
**Feature**: `011-singing` | **Phase**: Phase 8（US3: `T050`–`T053`）  
**Commit**: `main` @ `842cd55`（基于 Phase 7 `f3ba86e`）

---

## 1. 本阶段交付目标

完成 **US3（呈现、打断与上下文）** 在真机上的全部验收（`quickstart.md` 第 5 节 5.1–5.4）：
- **5.1 呈现（`T050`）**：口型随歌声开合、情绪表情一致、开闭幕动作与唱前一句衔接自然；
- **5.2 打断与退场（`T051`）**：遵循 Phase 6 拍板策略（演唱期普通说话不误断，仅明确停口令/取消词、静音、切后台、来电停止）；
- **5.3 唱后上下文追问（`T052`）**：唱完后连续追问歌名、歌词第一句、创作原因等自然接续；
- **5.4 隐私与指标（`T053`）**：演唱全程上传音频字节增量为 0、不污染 `M_answer`/`M_feedback` 样本数与设置 > 记忆、导出诊断与歌本溯源不含 API Key。

---

## 2. 5.3 真机失败根因与修复方案

首轮真机测 5.3 时，调试面板确认 `上下文同步: 已同步` 且 `唱歌上下文 note: 活跃（重连会携带）`，但用户追问「歌词第一句是什么」「这首歌叫什么」时模型回答不出来。排查出三个根因并一次性修复：

1. **指令规则冲突（`SongInstructions.swift`）**：
   - 第 7 条原为无条件禁止「不要自己把歌词说出来，歌由 App 帮你写好再唱」，导致唱后追问歌词时模型刻意回避。
   - **修复**：限定为「答应唱歌时不要自己把歌词说出来」，并明确例外——唱完后若下文【刚刚唱过的歌】中有歌词，追问歌名、歌词或创作原因时直接如实回答。
2. **上下文 note 约束偏弱且歌词未分行编号（`SongInstructions.swift`、`SongCoordinator.swift`）**：
   - 原 note 未说明歌曲由 App 唱出、不在对话历史中，且 `SongCoordinator` 用逗号拼合歌词，模型难以定位「第 1 句」。
   - **修复**：强化 `SongContextNote.instructionsSuffix()`（明确告知歌由 App 帮自己唱完、不在对话历史里但确实刚唱完、禁止说不知道/记不清/还没唱、不受第 7 条限制），将多行歌词按 `第1句：…；第2句：…` 编号输出；`SongCoordinator` 改为 `\n` 拼接 `lyricsPlainText`。
3. **单轮即清空 note（`ScriptedContextTracker.swift`、`RealtimeTextConversationEngine.swift`）**：
   - 原逻辑沿用 009 问候的 1 轮清空策略，第 1 轮追问结束即发清空 `session.update`，导致 5.3 连续追问的第 2 轮起丢失歌曲上下文。
   - **修复**：`ScriptedContextTracker` 拆分 `defaultGreetingFollowupTurnLimit = 1`（009 零回归）与 `defaultSongFollowupTurnLimit = 6`，引入 `remainingFollowupTurns` 计数；`RealtimeTextConversationEngine` 仅在 `activeNote == nil` 时才触发清空 `session.update`。

---

## 3. 模块与文件变更清单

| 文件路径 | 核心变更 |
|---|---|
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongInstructions.swift` | 修订第 7 条作用域；强化 `SongContextNote.instructionsSuffix()` 与分句编号 |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongCoordinator.swift` | `lyricsPlainText` 改为 `\n` 分行拼接 |
| `Packages/MiniMateKit/Sources/MMConversation/ScriptedContextTracker.swift` | 区分问候（1 轮）与唱歌（6 轮）的 `remainingFollowupTurns` 生命周期 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | `completeScriptedContextAfterFollowupTurnIfNeeded` 仅在 `activeNote == nil` 时清理同步 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongInstructionsTests.swift`、`ScriptedContextTrackerTests.swift`、`SongEngineTests.swift` | 补齐新 note 模板、编号歌词与多轮追问保留/耗尽清空单测 |
| `specs/011-singing/tasks.md` | 勾选 `T050`–`T053` |

---

## 4. 验证记录

- **单元测试**：`SongInstructionsTests`、`ScriptedContextTrackerTests`、`SongEngineTests`、`SongCoordinatorTests`、`GreetingContextTrackerTests` 共 5 个套件 41 项测试全部通过（009 问候零回归）。
- **真机验收**：5.1、5.2、5.3（复测通过）、5.4（含上传字节 0、指标隔离、记忆无伪轮、诊断日志导出无 API Key）全部确认通过，提交于 `842cd55`。
