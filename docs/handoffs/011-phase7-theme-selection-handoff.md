# Handoff: 011-singing Phase 7 — 无主题选题、去重强化、动态时长与中文校验

**Status**: 已完成并获真机验收（Phase 7 `T047`–`T049` 全部通过并提交）  
**Feature**: `011-singing` | **Phase**: Phase 7（US2: `T047`–`T049`）  
**Commit**: `main` @ `f3ba86e`（基于 Phase 6 `7f0f7d0`）

---

## 1. 本阶段交付目标

打通 **US2（没说唱什么时的选题）** 的完整端到端验收：
- 无主题点歌时按 `mood → memory → ambient → preference` 优先级选题（`calm` 情绪不抢占 `mood`，落到下一级并附带轻松温暖方向）；
- 敏感记忆过滤（3 敏感 + 2 普通夹具记忆注入验证，不写真实记忆库）；
- 连续无主题点歌不重复题材（`SC-005`）；
- 根据真机实测暴露的问题同步修复尾字截断、连续同情绪误拦截与中英文字符校验边界。

---

## 2. 模块与文件变更清单

| 任务 | 文件路径 | 核心变更 |
|---|---|---|
| `T047` | `Packages/MiniMateKit/Tests/MMConversationTests/SongBriefBuilderTests.swift`、`SongCoordinatorTests.swift`、`SongRendererTests.swift`、`TextLLMSongComposerTests.swift` | 补齐 `recentThemes` 由歌本自动提供、敏感过滤、`calm` 降落、连续无主题去重、连续同情绪不误杀、动态时长估算与中文校验单测 |
| `T048` | `App/MiniMate/AppComposition.swift`、`AvatarScreen.swift`、`ConversationDebugPanel.swift` | 新增 DEBUG 专用「注入情绪（仅内存态）」与「注入夹具记忆（3 敏感 + 2 普通，不写库）」入口 |
| `T049` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongBriefBuilder.swift`、`SongCoordinator.swift`、`SongTypes.swift` | 候选携带标准 `themeKey`；`SongCoordinator` 将模型自由生成的非标准 `themeKey` 归一到候选标准键，并把歌本近期歌名与已引用记忆 ID 合并进去重上下文；同非 `calm` 情绪连续点歌不再把 `mood.<emotion>` 误塞进候选标准键导致二连点歌在构思阶段失败 |
| `T049` | `Packages/MiniMateKit/Sources/MMConversation/Song/VolcMusicProtocol.swift`、`VolcMusicSongRenderer.swift` | 按歌词字数动态估算目标时长（替代固定过短时长），解决部分歌曲快结束时播放突然截断听不到最后几个字的问题 |
| `T049` | `Packages/MiniMateKit/Sources/MMConversation/Song/TextLLMSongComposer.swift` | 强化作曲 prompt（禁止重复近期歌名与题材、强制纯中文）与校验边界，避免合理表达被误判 `nonChinese` |
| 清单同步 | `specs/011-singing/tasks.md` | 勾选 `T047`–`T049` |

---

## 3. 真机验收与问题闭环记录

1. **4.1 心情对症（SC-003）**：通过。
2. **4.2 敏感过滤（SC-004）**：通过（3 敏感 + 2 普通夹具仅写内存，歌词/唱前一句/缘由均不涉及敏感内容）。
3. **4.3 不重复与连唱回归（SC-005）**：
   - 首轮实测发现三类问题：(a) 模型每次编造不同字面 `themeKey` 但实际题材雷同；(b) 部分歌曲结尾前提前截断；(c) 第一次完整唱完后同情绪再点歌在「正在构思歌词」阶段退出（候选 `mood.<emotion>` 与 `excludedThemeKeys` 冲突）以及首轮 `nonChinese` 误判。
   - 全部根因定位修复并补齐回归单测后，用户真机复测全部通过，提交于 `f3ba86e`。
