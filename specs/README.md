# MiniMate Specs

按 GitHub Spec Kit 流程组织：`spec.md`（要什么）→ `plan.md` + `research.md` / `data-model.md` / `contracts/` / `quickstart.md`（怎么做）→ `tasks.md`（做哪些）。项目原则见 [`.specify/memory/constitution.md`](../.specify/memory/constitution.md)，选型依据见 [`docs/tech-selection.md`](../docs/tech-selection.md)。

有实验的功能，在任务入口直链已确认的历史决策和现行契约，方便交接与复审区分实验建议和实施约束。

## 里程碑

| Feature | 里程碑 | 目标 | 状态 | 依赖 |
|---|---|---|---|---|
| [001-m0-foundation](./001-m0-foundation/spec.md) | M0 | 工程基座、签名与重签、能力探测（V1–V3）、Keychain | Done | — |
| [002-m1-presence](./002-m1-presence/spec.md) | M1 | 感知层 + 情绪状态机 + RealityKit 形象："它在看我，且在回应我" | Done | 001 |
| [003-m2-voice-conversation](./003-m2-voice-conversation/spec.md) | M2 | M2a 厂商验证（方案 B / C）+ M2b 免唤醒语音对话、语气理解、情感 TTS、回声消除与打断 | Done | 001；US6 依赖 002 |
| [004-m3-memory-offline](./004-m3-memory-offline/spec.md) | M3 | 跨会话记忆、离线模式、预合成短句与垫场、记忆管理（US5 可选已跳过） | Done | 003 |
| — | M4 | 端侧小脑（条件启动：M_answer p50 > 1.5 s 或离线成为痛点） | 暂缓启动（003/004 实测见 tech-selection.md §4.10） | 003、004 的实测数据 |
| [005-voice-photo](./005-voice-photo/spec.md) | — | 语音拍照：说一句话，小瓜倒数后给你拍前置自拍，另存合影版到相册 | In Progress | US1 依赖 002 US1–US4；US2 起依赖 002 US5 与 003；004 US3 可选 |
| [006-avatar-glb-upgrade](./006-avatar-glb-upgrade/spec.md) | M1 形象升级 | 基于 Q 版 GLB 素体的方案 1 形象升级：原装脸 + 2D 卡通嘴部/闭眼形变 + 25 骨 8 动作，零改动 Swift 契约 | Done | 002 |
| [007-avatar-thinking-pose](./007-avatar-thinking-pose/spec.md) | M1 姿态升级 | `thinking` 思考姿态升级：28 骨含右手 3 指骨、食指轻点下巴 + 微歪头动作（9 动作 / 388 帧）并锁定静息 `ω` 嘴形 | Done | 006、002 |
| [008-always-on-power](./008-always-on-power/spec.md) | 常驻优化 | 常亮陪伴下的能耗优化：功耗基线、在场 / 无人两档（无人时调暗 + 深色背景 + 感知降档）、在场档去重计算、热与低电量降档、渲染降负载（条件启动） | Done | 002、003；与 005 共享约束 |
| [009-greeting](./009-greeting/spec.md) | — | 小瓜自我介绍问候：首次完成必需语音模型配置并成功连接后主动介绍一次；用户之后可语音要求再介绍；固定三句脚本 + 随机互动问题 | Done | 003；离线边界参考 004 |
| [011-singing](./011-singing/spec.md) | — | 小瓜唱歌：用户要求时即兴创作原创短歌（选题优先级：明确要求 > 心情对症 > 记忆推测 > 环境 > 偏好兜底，细节织入、敏感过滤、不重复），经火山豆包音乐大模型 `v5.0`（极简原声钢琴轻伴奏）异步生成并演唱；唱过的歌连同作曲缘由存入本机歌本可回听，“再唱一遍”重放 | Done | 003、004、009；R1 已拍板 `volc-music v5.0` |
| [012-memory-retention-portability](./012-memory-retention-portability/spec.md) | — | 记忆保留策略（`rolling` 随 `final` 清理、只留最新 2 条 `final`、原文只留 pending 与最近 3 次会话）+ 记忆导出 / 合并导入（JSON 明文，仅有效事实与会话摘要） | Done | 004 |
| [014-treasure-box](./014-treasure-box/spec.md) | — | 小瓜的百宝箱 · [任务清单](./014-treasure-box/tasks.md) · [现行架构决策](./014-treasure-box/contracts/capabilities.md#现行架构决策) · [证据索引](./014-treasure-box/research.md#按问题查证据) · [历史决策](./014-treasure-box/experiment-closeout.md#已确认的架构决策) | [个人版 Phase 6 已交付](./014-treasure-box/research.md#phase-6-个人版交付) · 使用观察中，正式验收待办 | 002、003、004、009、011、012 |

> 编号说明：`010` 已被 `docs/handoffs/010-debug-panel-organization-handoff.md`（无 spec 的调试面板整理任务）占用，唱歌功能使用 `011`。`013` 已用于发布自动化执行单，百宝箱使用 `014`。

002 与 003 可并行（003 的 US1–US5 不依赖形象）。005 的 US1（技术验证）只依赖 002，可与 003 并行。

## 已确认的产品决策（2026-11-20）

| 位置 | 问题 | 结论 |
|---|---|---|
| 002 spec Assumptions | 形象风格 | 3D 二次元（VRoid Perfect Sync） |
| 003 spec Assumptions | 形象的名字、性格、说话风格、对你的称呼 | "小瓜"，呆萌俏皮，话不多，称呼"你"；日常闲聊每次 1–3 句，用户要求或接受讲笑话、讲故事、编内容时完整讲完 |
| 003 spec Assumptions | 它是否主动开口 | 不主动开口，只有表情与动作反应（2026-12-08 修订，见下方 011 条目） |
| 004 spec Edge Cases | 是否支持用语音让它"忘掉"某事 | 不支持；删除记忆只能在设置 > 记忆中手动操作 |
| 005 spec Input（2026-11-26） | 语音拍照的范围 | 前置自拍；真实版 + 合影版（小瓜在角落）；经 003 云端对话触发；拍前检查人脸；先问"准备好了吗"（App 预置短句），确认后才倒数，没确认每 5 秒再问、最多 5 次；取景小窗从确认环节开始显示，小瓜说"3、2、1、茄子"；倒数"3、2、1"时需同时检测到人声与画面内有人做说话口型才停止并回到确认环节（否则视为环境声），"茄子"不可打断；支持多人（任意人确认 / 喊停，合影避开所有人脸）；可语音取消；只存系统相册；拍后固定反应 + 缩略图，不上传、不评价 |
| 008 spec Input（2026-12-06） | 常亮与能耗 | 屏幕常亮是需求（小瓜要一直都在），在不熄屏、随时能互动的前提下降低能耗；"无人"时可以调暗亮度、可以改变背景色；"无人"判定时长默认 2 分钟，调试面板提供可调滑块 |
| 009 spec Input（2026-12-06） | 小瓜自我介绍问候 | 作为“不主动开口”的明确产品例外：首次完成必需语音模型配置并成功连接后，只在形象页前台空闲时主动介绍一次；之后用户可语音要求再介绍。介绍为固定三句脚本（名字 + 陪伴定位 + 随机互动问题），用当前情感 TTS 播放；首次自动介绍在语音层面不可打断，普通插话 / 停口令 / 语音指令均忽略；用户后续主动触发的介绍仍按普通打断规则；主动触发 MVP 只保证有效注视小瓜时的端侧拦截 |
| 011 spec Input（2026-12-08） | 主动开口口径修订 | 取代“不主动开口”的逐功能例外做法：小瓜默认不主动闲聊；只有在**有明确由头**（用户提过的重要事件、察觉到的强情绪、纪念日等）、**低频**（有每日上限）且**提议可被忽略**（用户不回应即视为拒绝）时可以主动提议。009 首次问候属于此类。首个计划落地的主动提议是“主动唱歌”，不在 011 实施，后续迭代复用 009 主动发言管线 + 提前创作缓存 + 频控；`persona.md` 中“只在用户说话后回应”在该迭代落地前保持不变 |
| 011 spec Input（2026-12-08） | 小瓜唱歌的范围 | 只唱 AI 原创歌词与旋律的短歌、不翻唱；用户点名现有歌曲时提议写新歌，口述歌词只取主题；2026-12-11 R1 实测拍板锁定火山豆包音乐大模型 `v5.0`（接受异音色与极简原声钢琴轻伴奏），商用授权与合规在上架前核实；选题优先级与横切规则见 011 spec；唱过的歌连同作曲缘由存入本机歌本，可回听、可删除 |

目前没有待澄清的问题。

## 跨 feature 的共享契约

| 契约 | 定义位置 | 使用方 |
|---|---|---|
| `EmotionTag` / `ActionTag` / `UserEmotion` / `ConversationEvent` | 002 `data-model.md` | 002、003、004 |
| `EmotionStateMachine` | 002 `contracts/emotion-state-machine.md` | 002、003 |
| 标签协议 `<user>` `<emo>` `<act>` | 003 `contracts/tag-protocol.md` | 003、004 |
| `ConversationEngine` / `SessionContext` | 003 `contracts/conversation-engine.md` | 003、004 |
| `TTSProvider` / 情感映射 | 003 `contracts/tts-provider.md` | 003、004（预合成短句） |
| `AudioIO` / 收音闸门 / 打断 | 003 `contracts/audio-gating.md` | 003、004（离线引擎）、005（不可打断播放 AF-1） |
| 指令标签 `<cmd>` / `AssistantCommand` | 003 `contracts/tag-protocol.md`（来源：005 `contracts/command-tag.md`） | 003、005 |
| `AvatarCue` / 形象提示规则 | 002 `data-model.md`、`contracts/emotion-state-machine.md` EM-1–EM-5 | 002、005 |
| 暂缓回应 `holdReplies` / `releaseReplies` | 003 `contracts/conversation-engine.md` RH-1–RH-5 | 003、005 |
| `PhotoCaptureSource` | 005 `contracts/photo-capture.md`（由 002 的 `ARKitPerceptionSource` 实现） | 002、005 |
| `PresenceTier` / `PowerProfile` / `PerceptionSource` 能耗增补（`setGestureRates`、`setFaceTrackingRate`） | 008 `contracts/presence-power.md`、`contracts/perception-power.md` | 002、005（拍照期间锁定在场档）、008 |
| `performGreeting` / `GreetingScript` / `GreetingStateStore` | 009 `contracts/greeting-playback.md`、`contracts/greeting-script.md` | 003、009 |
| `RealtimeTextSession.updateInstructions` | 009 `contracts/greeting-playback.md`（增补 003 实时会话契约） | 003、009、011 |
| 指令值 `sing` / `singAgain`、`performSong` / `waitForSongEnd` / `setSongComposing` / `performSongNotice` | 011 `contracts/song-performance.md`（增补 003 标签协议与对话引擎契约） | 003、011 |
| `ScriptedContextTracker`（greeting / song 上下文说明互斥） | 011 `plan.md` §5、`contracts/song-performance.md` CX-S | 009、011 |
| `TextLLMProvider`（歌曲创作复用） | 004 `contracts/memory-extraction.md`；011 `contracts/song-composition.md` | 004、011 |
| `SongBookStore` / `SongRecord` | 011 `contracts/song-book.md` | 011 |
