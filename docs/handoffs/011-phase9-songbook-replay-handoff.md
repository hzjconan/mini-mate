# Handoff: 011-singing Phase 9 — 小瓜的歌本与再唱一遍

**Status**: 已完成并获真机验收（Phase 9 `T054`–`T057` 全部通过并提交）  
**Feature**: `011-singing` | **Phase**: Phase 9（US4: `T054`–`T057`）  
**Baseline**: `main` @ `842cd55`（Phase 8 已验收提交）

---

## 1. 本阶段交付目标

实现 **US4（歌本与再唱一遍）** 的完整闭环：
- 用户在形象页说「再唱一遍」触发 `<cmd:singAgain>`：空歌本时播报固定说明 `SongNotice.songBookEmpty`；有记录时从本地歌本直接加载最近一首音频重放，不新增条目，更新 `lastPerformedAt` 与 `completedOnce`，并同步唱后上下文 note；
- 在设置页提供「小瓜的歌本」入口与列表/详情页（`SongBookView`），支持离线回听、未唱完标记、引用记忆删除联动、左滑单删、二次确认清空、存储占用页脚与 `#if DEBUG` 哈希溯源校验。

---

## 2. 模块与文件变更清单

| 任务 | 文件路径 | 变更类型 | 核心职责 |
|---|---|---|---|
| `T055` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongBookStore.swift` | 修改 | 协议新增 `loadAudio(for:) throws -> AudioChunk`（默认经 `WAVCodec.decodePCM16MonoWAV` 解码，同时为 `InMemorySongBookStore` 提供内存直解实现） |
| `T055` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongCoordinator.swift` | 修改 | 接入 `.singAgain` → `handleSingAgainCommand()` / `runReplayPipeline` / `runEmptySongBookNotice`：空歌本播 `songBookEmpty`；有记录时经 `performSong(origin: .replay, introLine: nil)` 播放，等待引擎答应句空闲后起唱，`.started` 后立即 `markPerformed(at: now, completed: false)`、自然完成置 `completed: true`、不新增条目 |
| `T054` | `Packages/MiniMateKit/Tests/MMConversationTests/SongCoordinatorTests.swift` | 修改 | 新增 4 条 CO-8 单测：重放最近一首更新时间戳与完成标记且条目数不变、中途打断保持 `completedOnce == false`、空歌本播 `songBookEmpty`、引擎说完答应句后自动顺延重放 |
| `T056` | `App/MiniMate/Screens/Settings/AudioFileAuditionPlayer.swift` | 新增 | 从 `PresetAuditionPlayer` 抽取的共享轻量只播试听播放器（`.playback` 会话，不碰 VPIO/麦克风，同一时刻只播一首，离页自动停止） |
| `T056` | `App/MiniMate/Screens/Settings/PresetPhrasesView.swift` | 修改 | 同步改用共享 `AudioFileAuditionPlayer`，行为保持不变 |
| `T056` | `App/MiniMate/Screens/Settings/SongBookView.swift` | 新增 | 实现 UI-2–UI-7：列表按最近演唱倒序（标题、缘由首行、首次日期、「没唱完」标记、空状态文案）、列表/详情回听、详情页（首次/最近时间、灵感来源人话描述、逐句歌词、作曲缘由、引用记忆及删除后显示「相关记忆已删除」）、左滑删除、二次确认清空、页脚数量与 MB 占用、`#if DEBUG` 折叠技术溯源与文件 SHA-256 实测校验 |
| `T056` | `App/MiniMate/AppComposition.swift` | 修改 | 新增 `existingMemoryFactIDs() -> Set<UUID>` 供歌本详情判断引用记忆是否已被删除 |
| `T056` | `App/MiniMate/Screens/SettingsView.swift` | 修改 | 新增「小瓜的歌本」`NavigationLink` 入口与歌曲数量摘要刷新（UI-1） |
| 清单同步 | `specs/011-singing/tasks.md` | 修改 | 勾选 `T054`–`T057` |

---

## 3. 验证记录

- **SwiftPM 单元测试**：
  - `SongCoordinatorTests` + `SongBookStoreTests`：2 个套件 22 项测试全部通过；
  - `SongEngineTests`：12 项测试全部通过。
- **App Swift 语法检查**：`xcrun swiftc -parse` 检查 5 个新增/修改的 App Swift 文件通过（退出码 0）。
- **全量 `swift test`**：用户本地全量通过。
- **真机验收（`T057`）**：`quickstart.md` 第 6 节 6 项全部通过；首轮复测发现带「没唱完」标记的歌在歌本中手动完整回听后未自动取消标签，已通过 `AudioFileAuditionPlayer.onDidFinishPlaying` + `completionCount` 与 `SongBookView`/`SongDetailView` 自动调用 `markPerformed(completed: true)` 修复并复测通过。
