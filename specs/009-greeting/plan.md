# Implementation Plan: 小瓜自我介绍问候

**Branch**: `009-greeting` | **Date**: 2026-12-06 | **Spec**: [spec.md](./spec.md)

**Input**: `/specs/009-greeting/spec.md` 的功能规格

**Note**: 本计划按 spec→plan 模板编写；尚不代表已经开工。实施前仍须按项目工作流走 task-handoff / implement / review-loop。

## Summary

为小瓜增加“自我介绍问候”：在实时语音理解（对话大脑）与情感语音合成（小瓜声音）两类必需模型配置有效、实时会话 `.connected` 且形象页前台空闲时，首次自动播放一次固定三句自我介绍（首次自动播放期间在语音层面不可打断，所有语音类插话 / 停口令 / 语音指令都被忽略）；之后用户注视小瓜并用语音要求介绍时，复用注视期端侧语音命令通道，在云端 commit 前拦截并播放同一份固定脚本。脚本由 `MMConversation` 单源维护，结尾问题从内置候选池随机选择并避免连续重复；播放复用现有 TTS / 口型 / 情绪 / 动作管线；`.userRequest` / `.debugPreview` 复用普通打断规则，`.firstSetup` 使用用户拍板的保护播放例外。播放前通过实时会话 `session.update` 完整替换 instructions，把脚本文本作为“小瓜刚刚说过”的上下文提供给后续短答；该上下文在用户第一轮后续回应完成后失效。

主要技术路径：**固定脚本 + 当前 Active TTS + 统一 playback pipeline + 端侧命令拦截 + instructions 上下文同步**。不让大模型临时生成自我介绍，不新增第三方依赖，不新增音频上传路径，也不绕过现有收音 / 注视 / 静音隐私闸门。

## Technical Context

**Language/Version**: Swift 6（strict concurrency），SwiftPM tools-version 6.2

**Primary Dependencies**: Apple 平台框架（AVFoundation / Speech / Network / RealityKit / SwiftUI）；既有 `MMCore`、`MMAudio`、`MMConversation`、`MMSecurity`；无第三方依赖

**Storage**: `UserDefaults` 仅保存 `hasConsumedFirstGreeting` 与 `lastGreetingQuestionID`；长期记忆 SQLite 不保存 greeting 伪轮；API Key 仍只在 Keychain

**Testing**: `swift test`（macOS，Swift Testing）覆盖纯逻辑与 Loopback/Fake 会话；真机 iPhone 16 Pro Max 按 quickstart 验收音频、打断、上下文与首次触发

**Target Platform**: iOS 26 真机为主；macOS 26 跑 Package 测试

**Project Type**: iOS App + 本地 Swift Package 模块化单体

**Performance Goals**: 首次从 `.connected` 且空闲到首个 greeting 音频块 < 3.0 s；注视插话 M_bargein p50 < 300 ms（沿用 003）；不增加用户未说话时的上传音频字节数

**Constraints**: 无第三方依赖；开发 / Debug 期间不得擅自读取用户配置的其他模型厂商信息；日志 / 诊断不得包含 API Key；遵守 003 静音、注视暂停、打断与后台规则；`.firstSetup` 仅按用户拍板例外保护播放；离线模式不新增自我介绍路径

**Scale/Scope**: 单用户本地陪伴 App；一个问候脚本、5 个初版候选问题、2 个触发来源（首次 / 用户）+ DEBUG 预览

## Constitution Check

*GATE: 在 Phase 0 research 前必须通过；Phase 1 design 后复查。*

| 原则 | 结果 | 说明 |
|---|---|---|
| I. 陪伴而非镜像 | PASS | greeting 不读取或镜像用户表情系数；只用既有情绪 / 动作事件驱动小瓜自己的形象。 |
| II. 感知在本地，永不经过 LLM | PASS | 本 feature 不上传摄像头帧、表情系数、手势或视线；`session.update` 只包含固定脚本与问题 ID。用户语音仍走 003 既有本地闸门 / 实时语音路径，主动拦截复用强制端侧识别副本，不新增上传。 |
| III. 度量先于假设 | PASS（有条件） | `session.update` 时序、端侧命中率和首块延迟均列为 R1–R5 门禁；验收要求记录 p50 / p90 或明确样本数，未实测不得宣称通过。 |
| IV. 可替换边界 | PASS | 新增能力挂在 `ConversationEngine` / `RealtimeTextSession` / `TTSProvider` 抽象上；厂商协议细节收敛在 Bailian session 适配器。 |
| V. 纯逻辑可测（Test-First） | PASS | planner、matcher、auto policy、state store、协议帧、上下文拼接、伪轮指标排除均先在 Package 写测试；设备相关音频 / 识别按 quickstart 真机验收。 |
| VI. 简单优先 | PASS | 不新增第三方依赖、不自建后端、不做多厂商路由；MVP 不做云 `<cmd:selfIntro>` fallback、不做离线自我介绍、不新增用户 UI 入口。 |
| VII. 隐私与密钥 | PASS（有条件） | API Key 不出 Keychain；持久化仅布尔与问题 ID；日志 / 诊断必须脱敏。greeting 不绕过本地人声闸门、静音或注视暂停。 |

**Post-design 复查（Phase 1 后）**：设计仍满足以上各点；主要受控风险是 R1（`session.update` mid-session 时序）与 R2（端侧转写命中率），已放入研究实测与 quickstart 门槛，不通过则不得宣称验收。

## Project Structure

### Documentation (this feature)

```text
specs/009-greeting/
├── plan.md                    # 本文件
├── research.md                # 现状锚点、协议事实、决策、待实测
├── data-model.md              # 纯逻辑与公共 API 模型
├── quickstart.md              # 纯逻辑 + 真机验收步骤
├── spec.md                    # 需求规格
└── contracts/
    ├── greeting-script.md     # 脚本、随机问题、匹配器、自动触发策略
    └── greeting-playback.md   # 播放、上下文同步、指标记忆排除
```

### Source Code (repository root)

```text
Packages/MiniMateKit/Sources/
├── MMAudio/
│   └── SelfIntroCommandMatcher.swift              # 新增：主动要求介绍匹配器
├── MMEmotion/
│   └── RuleBasedEmotionStateMachine.swift          # 增补：idle 直接接收 assistantSpeechStarted
├── MMConversation/
│   ├── Greeting.swift                             # 新增：脚本、候选问题、Planner、auto policy、state store 协议
│   ├── GreetingStateStore.swift                   # 新增：UserDefaults / InMemory 实现（若拆分）
│   ├── ConversationEngine.swift                   # 增补 performGreeting、诊断字段、类型
│   ├── Realtime/RealtimeTextSession.swift         # 增补 updateInstructions（默认 unsupported）
│   ├── Realtime/BailianRealtimeSession.swift      # 实现 session.update + ack
│   ├── Realtime/FakeRealtimeTextSession.swift     # fake/mock 支持 updateInstructions
│   ├── RealtimeTextConversationEngine.swift       # greeting 伪轮、播放、上下文、端侧拦截
│   └── OfflineConversationEngine.swift            # 转发 performGreeting
└── MMConversation/Resources/persona.md            # 本 feature 原则上不改；除非文案验收要求微调

Packages/MiniMateKit/Tests/
├── MMAudioTests/SelfIntroCommandMatcherTests.swift
├── MMEmotionTests/ConversationTransitionTests.swift # 增补 idle→speaking 主动发言入口
└── MMConversationTests/
    ├── GreetingPlannerTests.swift
    ├── GreetingAutoTriggerPolicyTests.swift
    ├── GreetingStateStoreTests.swift
    ├── RealtimeTextEngineTests.swift              # 增补 greeting / session update / 拦截回归
    └── RealtimeDecodingTests.swift                # 增补 session.update 帧 / ack 处理

App/MiniMate/
├── AppComposition.swift                           # 注入 greeting state store
├── Screens/AvatarScreen.swift                     # 首次自动触发协调、DEBUG 预览/重置接入口
└── Screens/Debug/ConversationDebugPanel.swift     # DEBUG 触发与诊断展示
```

**Structure Decision**: 纯脚本、匹配、触发策略和持久化协议放入 Package；首次问候的实际消费由引擎在首行出声后原子写入 store，App 的 `AvatarScene` 只负责 UI 生命周期、触发评估与失败节流；网络协议细节只放 `Realtime` 适配层。这样既满足纯逻辑可测，也不让引擎感知 SwiftUI。

## Phase 0: Research

研究结论已写入 [research.md](./research.md)。核心结论：

1. “全部模型配置”复用 `AppComposition.makeConversationEngine` 对 `.realtimeBrain` 与 `.emotionalTTS` Active Profile、Keychain 凭证和构造预校验的现有边界；可选记忆模型不参与。
2. “连接成功”以实时 session `.connected` 为准；TTS 无常连通道，首个 greeting 音频块即首次真实可用性证明。
3. 阿里公开文档支持 mid-session `session.update`，且 instructions 完整替换；通用 `conversation.item.create` 文本注入不可用。
4. 现有 switch cue 已证明伪轮 + 统一 playback pipeline 可行，但 greeting 必须拆分“本地脚本 / 不计指标记忆”与“在线 TTS / 普通情绪事件”两个维度。
5. 主动触发 MVP 复用注视期端侧命令窗；识别不可用或未命中时退回普通在线对话。未注视时说出的自我介绍请求不在本 MVP 保证拦截范围内，按普通在线对话处理。

Remaining research gates（实施期间必须先验证，不属于未知阻塞）：

| Gate | 需要回答 | 不通过时处理 |
|---|---|---|
| R1 | 百炼 mid-session `session.update` 是否稳定接受并影响后续 response | 不得验收 SC-006；可选择降级为“播放正常但短答上下文不保证”，或重估重建连接方案 |
| R2 | 端侧识别对 10 正 / 10 负契约样本是否达到 SC-004 | 先调整 matcher / contextualStrings；仍不达标则缩小 MVP 说法集合并更新 spec，不得硬撑 |
| R3 | 固定三句文案与情绪 / 动作听感 | 只改文案 / 情绪，不改架构；必要时用户拍板 |
| R4 | 首个音频块延迟是否 < 3 s | 若仅因 session.update 串行等待过长，可并行预取 TTS 或改为发送后不等待 ack（需保留诊断状态），不得牺牲上下文正确性 |

## Phase 1: Design & Contracts

设计产物已写入：

- [data-model.md](./data-model.md)
- [contracts/greeting-script.md](./contracts/greeting-script.md)
- [contracts/greeting-playback.md](./contracts/greeting-playback.md)

关键实现设计如下。

### 1. 固定脚本与状态

- `GreetingQuestion.defaultBank` 初版 5 题；`GreetingPlanner` 每次以 store 中“上一次实际播放”的 `lastQuestionID` 为输入，从排除该 ID 的候选中选择，bank > 1 时避免连续重复。
- `GreetingScript` 固定 3 行：第 1 句 `happy` + `wave`，第 2 句 `gentle`，第 3 句 `playful`。
- `GreetingStateStore` 由组合根注入引擎：引擎维护 `lastQuestionID`，并在 `.firstSetup` / `.userRequest` 真正出声后、返回 `.started` 前写入首次消费；`AvatarScene` 只读取状态控制触发 / 重试；DEBUG 可 reset 且 DEBUG 预览不消费。
- 持久化实现用 `UserDefaults(suiteName:)` 可注入 suite，测试使用独立 suite 并清理； keys 带 `minimate.greeting.` 前缀。

### 2. Realtime session instructions 更新

- `RealtimeTextSession` 增加 `updateInstructions(_:) async throws`；为兼容测试假实现，可在 protocol extension 默认抛 `RealtimeError.unsupportedConfiguration`。
- `BailianRealtimeSession` 复用 `BailianRealtimeProtocol.makeSessionUpdateFrame` 发送 mid-session 更新。
- 需要补 inbound ack 协调：`session.updated` 当前在 receive loop 被忽略。实现时给 session state 增加“最多一个 pending instructions update”的 waiter；receive loop 收到 `session.updated` 时完成它，收到 error / close / epoch 失效时以脱敏错误完成。所有 outbound update 经现有 FIFO serializer，保证与 append / clear / commit 的线性化顺序。
- `updateInstructions` 不承诺服务端逐字回显；只以 `session.updated` / error / timeout 判断同步状态。初版 ack timeout 固定 3 s，可先等待 ack / timeout 再播放；等待结束后、创建伪轮前必须在 actor 内重新校验连接 / 空闲 / 静音暂停 / offline，避免等待期间用户已开始说话却被 greeting 抢插；若 R4 实测导致 SC-001 不达标，再改为并行预取并回写契约。
- Loopback / Fake session 记录 updates，供引擎测试断言完整 instructions 而不是 note-only。

### 3. Greeting 伪轮与首个音频块回执

- `ConversationEngine` 增加 `performGreeting(trigger:) async -> GreetingPlaybackResult`，默认 `.rejected(.unsupported)`；`OfflineConversationEngine` 转发内部引擎。
- `RealtimeTextConversationEngine` 内部把 switch cue 的伪轮机制泛化：
  - 不发送假 `.userSpeechStarted/Ended`；
  - `turnCoordinator.beginUserSpeech()` 后立即 `markUserSpeechEnded`；
  - `createTurnArtifacts` 增加显式 scripted-greeting 模式：`cue == nil`（因此走普通 `.assistantSpeechStarted`、`.assistantEmotion`、动作调度与口型），但不创建 `recordingTurns` / `metricsByTurn`，同时仍创建 DEBUG `TurnDebugRecord`；
  - 逐句 enqueue 三行 script 并 finish queue；严格顺序播放，合成失败句不得被跳过后继续播后续句；
  - `RuleBasedEmotionStateMachine` 增补主动发言入口：`.assistantSpeechStarted` 可从 idle 进入 speaking，不伪造用户说话事件；
  - `.firstSetup` 标记 `protectedFirstSetup` interruption policy：抑制所有语音类 1a / 1b / 语音指令行为，被忽略语音不开启云端轮次、不上传；`.userRequest` / `.debugPreview` 保持 standard。
- 保护播放不需要语音命令识别窗口：播放期输入仅做必要的电平 / 系统状态观测，不启动 `StopPhraseRecognizer`、不创建云端 turn、不执行语音静音命令；非语音 `setMuted`、后台、系统音频中断、路由变化与收音暂停仍走既有全局路径。
- `TurnRuntime` 增加内部 greeting start waiter（或等价一次性回调）：在第一行脚本的首个非空音频块实际 `audioIO.enqueue` 后 resume success；在取消、第一行失败 / 跳过、queue 空尽无音频、TTS 失败导致无首块时 resume failure，确保 `performGreeting` 不泄漏 continuation。
- 在第一行出声后、`.started` 返回前，engine 将本次 `questionID` 写入 `saveLastQuestionID`；`.firstSetup` / `.userRequest` 同时写入首次消费，缩小崩溃重复窗口并防止用户抢先触发后紧接重播。DEBUG 预览不写首次状态。

### 4. 主动触发拦截

- `SelfIntroCommandMatcher` 放 `MMAudio`，与 `MuteCommandMatcher` / `StopPhraseMatcher` 同级；纯规则，先 normalize 再整句判断。
- 在 `interceptVoiceCommandOnGateCloseIfNeeded` 现有顺序后追加：
  1. 静音指令（保持最高优先级）；
  2. 纯停播词（保持 1a 语义）；
  3. 自我介绍请求。
- 命中后沿用静音 / 停口令的边界：`turnCoordinator.cancelActiveTurn`、移除本轮 recording、`inputDiscardDepth` 包裹、`session.clearInputBuffer()`、取消旧轮资源，然后调用 `performGreeting(trigger: .userRequest)`。
- 启动 `listeningMuteCheck` / `postBargeIn1a` 端侧窗口时，把自我介绍常见说法加入 `contextualStrings`（只作识别偏置，不作为关键词命中本身）。
- 若识别器不可用或转写为空，保持现有普通在线路径；不新增权限申请逻辑。

### 5. 上下文 tracker 与重连

- `GreetingContextTracker.begin(script)` 在状态校验通过、准备发送 update 前记录 note；若第一行未出声，或播放在第三句问题首次出声前结束，必须调用 `discardActiveNote()` 撤销，避免用户从未听到的脚本 / 问题污染后续普通对话。mid-session update 失败不得取消播放，成败写 DEBUG。
- `makeCurrentInstructions()` 统一组合 `persona + extraInstructions + greeting note`；初始 connect、断线重连、rolling memory reconnect、adaptive probe 都改走这个 helper，避免漏带。
- 在 greeting 后第一轮**非 greeting 轮** `finishTurnPlayback` 或被用户打断并完成资源清理时调用 `completeFirstFollowupTurn()`；此后的 reconnect 不再携带 note。
- 若 `.userRequest` / `.debugPreview` greeting 被普通打断，用户的打断轮本身就是第一轮后续回应；不能等到下一轮无关对话才清。若播放在第三句问题首次出声前结束（包括非语音静音、系统中断或后续句失败），应撤销 note，避免让下一轮无关对话误继承用户从未听到的问题。

### 6. 首次自动触发协调（App）

`AvatarScene` 增加轻量协调状态：

- `isAvatarScreenVisible`（`.onAppear/.onDisappear` 维护；debug panel 的特殊保活不自动视为可见）；
- `firstGreetingTask` / `firstGreetingInFlight` 防重入；
- `firstGreetingFailureCount`、`lastFirstGreetingFailureAt`、connection generation；
- `greetingStateStore` 从 composition 注入或共享同一实例。

评估入口：

1. `startConversation` 成功拿到 initial diagnostics 后立即评估一次（解决 `.connected` 早于 stream listener）；
2. diagnostics stream 每次更新后评估；
3. 回到 foreground / 形象页 visible 后评估；
4. DEBUG reset 后评估。

用 `GreetingAutoTriggerPolicy.evaluate` 判断。只有 `.ready` 才调用 `performGreeting(.firstSetup)`；`.started` 后确认 store 已消费并结束本次触发。失败节流按 contracts MT-4：同一连接最多 3 次、每次间隔 ≥ 10 s；连接断开 / 重建或离开再回前台重置计数。

### 7. DEBUG 面板

- 增加“播放自我介绍”按钮：调用 `performGreeting(.debugPreview)`，不消费 first 状态。
- 增加“重置首次问候”按钮（DEBUG only）：store reset，重新评估。
- 显示 trigger、questionID、context sync 状态、主动拦截状态；不显示完整密钥或厂商私密信息。

### 8. 测试先行清单

先写失败测试，再实现：

- `GreetingPlannerTests`：GP-1–GP-7，固定文本文本 / 情绪 / wave / catalogVersion。
- `GreetingAutoTriggerPolicyTests`：AT-1–AT-7 优先级矩阵。
- `SelfIntroCommandMatcherTests`：SI-P1–P10、SI-N1–N10、空串、长句附加任务。
- `GreetingStateStoreTests`：默认值、保存、跨实例读取、reset、非法 lastQuestionID 的容错。
- realtime protocol tests：mid-session frame 与初始 frame 结构一致；`session.updated` ack、server error、close 唤醒 waiter；FIFO 不颠倒 commit/clear/update。
- engine tests（Loopback/FakeAudioIO/FakeTTS/FakeSession）：首次 playback started 才回；busy rejection；不重进；metric recorder 样本不增加；recording event 不产生普通 turn；context instructions 包含 note；第一轮后续完成后重连不再带 note；命中 matcher 时 clearInputBuffer 且不 finishUserTurn；未命中保持普通 commit；`.firstSetup` 保护播放忽略普通插话 / 停口令 / 语音静音指令且不上传，`.userRequest` 仍走普通 1a/1b。
- App 层逻辑如果可以抽成纯 coordinator，则放 Package 测；否则按真机 quickstart 验收。

## Phase 2: Implementation Sequencing

> 详细任务拆分见 tasks.md。这里只列依赖顺序：

1. 纯逻辑类型 + 测试（planner / matcher / policy / store）。
2. Realtime session protocol 与 Bailian mid-session update + Loopback/Fake。
3. Engine 伪轮 / playback start waiter / context tracker / metrics-memory exclusion。
4. 首次自动保护播放输入模式。
5. 主动触发 interception。
6. App 首次触发协调 + DEBUG UI。
7. macOS `swift test` 与 iOS build。
8. R1–R5 真机 / probe 实测与 quickstart 验收；必要时回填 research.md。

## Risks / Mitigations

| 风险 | 等级 | 缓解 |
|---|---|---|
| `session.update` 在实际生产驱动中不生效或影响后续 response | 高 | R1 先做最小 probe；失败不得验收 SC-006；保留诊断降级，必要时改方案并重开 spec 决策 |
| 端侧识别对“你是谁 / 你能做什么”识别不稳 | 中高 | contextualStrings 偏置；契约正负例回归；真机 corpus 验收；不确定宁 false |
| 首次触发依赖 diagnostics 流错过早期 `.connected` | 中 | start 成功后先取 currentDiagnostics 并立即评估；状态变化再评估 |
| 首块回执 continuation 泄漏或 interrupt 竞态 | 中 | 所有取消 / finish / stop 路径统一 complete waiter；engine actor 测试覆盖 interrupt-before-first-audio |
| greeting 污染云端延迟 / 记忆 | 中 | scripted-greeting 显式排除 metricsByTurn / recordingTurns；DEBUG 记录单独标记 trigger |
| 用户打断后仍补播 / 自动重试烦人 | 中 | 首块出声即消费 first；用户主动接管不重播；failure 自动重试节流 |
| 固定文案听起来不像小瓜 | 低 | R3 听测；文案集中单源，修改成本小 |

## Complexity Tracking

无宪法违规；无新增第三方依赖；无需 Complexity Tracking 豁免。
