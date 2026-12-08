# Contract: 小瓜的歌本（SongBookStore 与设置页）

**Feature**: `011-singing` | **Modules**: `MMConversation/Song`（存储）、`App/MiniMate/Screens/Settings`（UI）

## 存储布局

```text
Application Support/SongBook/
├── index.json            # { "schemaVersion": 1, "songs": [SongRecord, ...] }
└── audio/
    └── <songID>.wav      # 24 kHz mono Int16 PCM WAV
```

## 存储行为（SB）

| ID | 规则 |
|---|---|
| SB-1 | `insert` 先把 WAV 写入 `audio/.staging-<uuid>.wav` 并计算 SHA-256，必须与 `record.provenance.audioSHA256` 一致；再写新 index 到临时文件，最后依次原子 rename 录音与 index。任一步失败回滚：删除 staging，不留下孤儿条目或孤儿录音。 |
| SB-2 | 同 ID 重复 `insert` 抛错；`list()` 按 `lastPerformedAt` 倒序；`mostRecent()` 即 `list().first`。 |
| SB-3 | `markPerformed(id, at, completed)`：更新 `lastPerformedAt`；`completed == true` 时置 `completedOnce = true`（不回退为 false）；ID 不存在时抛错。 |
| SB-4 | `delete(id)`：删除 index 条目与对应录音；`deleteAll()`：删除整个 `SongBook` 目录后重建空 index。 |
| SB-5 | 启动加载时：index 中录音缺失的条目在 `list()` 中剔除并记诊断；`audio/` 中无条目引用的孤儿文件与 staging 文件清理。index 损坏时备份为 `index.corrupt-<timestamp>.json` 并以空歌本继续，不崩溃。 |
| SB-6 | 所有方法线程安全（内部串行），可在后台调用；不阻塞主线程 UI。 |
| SB-7 | 歌本只存本机，App 不上传、不做云同步、不进入 004 记忆上下文；系统级设备备份行为保持 Application Support 默认值，不额外设置。 |
| SB-8 | `SongProvenance` 与 `SongRecord` 任何字段不得包含 API Key、Authorization、Endpoint 查询参数或用户原始语音。 |
| SB-9 | `schemaVersion` 初版为 1；未来升级须提供迁移并保留旧录音。 |
| SB-10 | 清空 004 记忆不影响歌本；删除歌本不影响 004 记忆。记忆被删除后，`memoryReferences.contentSnapshot` 仍保留在歌本中（用户可通过删除歌曲移除）。 |

## 设置页「小瓜的歌本」（UI）

| ID | 规则 |
|---|---|
| UI-1 | 入口：设置页，与「记忆」「预置短句」同组，`NavigationLink` 进入 `SongBookView`。 |
| UI-2 | 列表按最近演唱倒序；每行显示标题、首次演唱日期、作曲缘由首行；被打断且从未完整唱完的歌显示“没唱完”标记。空状态文案：“小瓜还没给你唱过歌，跟她说‘给我唱首歌’试试吧”。 |
| UI-3 | 详情：标题、首次 / 最近演唱时间、完整歌词（逐句换行）、作曲缘由、选题来源的人话描述（如“你说想听”“你那天有点累”“想起你说过的事”“今天是特别的日子”“随手为你写的”）；有记忆引用时列出快照，记忆已被删除时显示“相关记忆已删除”。 |
| UI-4 | 回听：使用独立 `AVAudioPlayer`（沿用 `PresetAuditionPlayer` 先例，`.playback` 会话），播放 / 停止切换；离开页面自动停止；同一时刻只播一首。 |
| UI-5 | 删除：单首左滑删除；“清空歌本”需二次确认，文案说明录音与歌词将永久删除。 |
| UI-6 | 页脚显示歌曲数与总占用（`totalBytes()`，按 MB 一位小数）。 |
| UI-7 | 不显示溯源技术字段（模型名、路线、哈希）；DEBUG 构建可在详情底部折叠显示。 |

## 测试要求

- `FileSongBookStore`（临时目录）：插入 / 列表排序 / 哈希不一致拒绝 / 中途失败回滚无孤儿 / 重复 ID / markPerformed 单调 / 删除 / 清空 / 录音缺失剔除 / 孤儿清理 / index 损坏备份 / 跨实例持久化 / 并发调用串行。
- `InMemorySongBookStore` 与文件实现行为一致（共享参数化用例）。
- UI 按 quickstart 真机验收。
