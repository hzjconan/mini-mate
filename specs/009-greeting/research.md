# Research: 小瓜自我介绍问候

**Feature**: `009-greeting` | **Date**: 2026-12-06

## 现状（代码走查，2026-12-06）

| 主题 | 现状锚点 | 对 greeting 的影响 |
|---|---|---|
| 必需配置 | `AppComposition.makeConversationEngine` 要求 `.realtimeBrain` 与 `.emotionalTTS` 两个 Active Profile，并加载 Keychain 凭证、按驱动校验（`App/MiniMate/AppComposition.swift:306-316`） | “全部模型配置”可直接复用这条边界；可选记忆模型不参与 |
| 配置预校验 | Realtime / TTS 构造在真正连接前预校验（`AppComposition.swift:318-334`） | Profile / Endpoint / voiceID 明显非法时不会进入 greeting |
| 连接成功 | `RealtimeTextConversationEngine.start` 建立 session 后把 `connectionState` 置为 `.connected`（`RealtimeTextConversationEngine.swift:538-569`） | 这是在线“连接成功”的权威信号；TTS 没有常连状态 |
| App 启动对话 | 形象页 `.task` 调 `startPerception` 后 `startConversation`（`AvatarScreen.swift:1771-1777`）；`startConversation` 成功后启动事件 / 诊断流（`AvatarScreen.swift:800-855`） | 首次触发应以 `start` 成功与 diagnostics 为准，不能只依赖可能早于监听器的首个 `.connected` 事件 |
| 主动开口禁令 | persona 规则含“只在用户说话后回应，不主动挑起长篇话题”（`Resources/persona.md:20`） | 本 feature 是明确产品例外；脚本不走模型，也不需要改 persona 的一般禁令 |
| 端侧命令通道 | 在线 Listening 轮在注视时启动 `OnDeviceStopPhraseRecognizer`；gate close 先 `interceptVoiceCommandOnGateCloseIfNeeded`，命中静音 / 停口令则不 commit（`RealtimeTextConversationEngine.swift:1089-1201`, `1888-2007`） | 自我介绍拦截可复用同一 PCM 副本与 clear-input 边界，不新增上传路径 |
| 脚本化播放雏形 | `playSwitchCue` / `beginSwitchCue` 已能创建伪轮并经统一 sentence playback pipeline 播放（`RealtimeTextConversationEngine.swift:4461-4480`） | greeting 应泛化该路径，但使用在线 Active TTS 与普通情绪 / 动作事件，而不是 switch cue 的 held cue 语义 |
| 播放事件 | `playSentence` 在首个非空音频块前触发口型 / 情绪 / 动作排程并入队音频（`RealtimeTextConversationEngine.swift:2800-3006`） | `.started` 可按“第一行脚本首个非空音频块入队”精确定义 |
| 伪轮记录 | `createTurnArtifacts` 以 `local` 控制是否写入普通记忆 / 指标（`RealtimeTextConversationEngine.swift:2696-2737`） | greeting 需要独立的“排除云端指标与长期记忆但保留 DEBUG 记录”口径，避免污染 M_answer |

## 外部协议事实

- 阿里 Qwen-Omni-Realtime 公开文档说明：`session.update` 可在连接后更新配置；`instructions` 更新时会**完整替换**原 instructions（https://help.aliyun.com/zh/model-studio/client-events，2026-12-06 查阅）。
- 文档中的 `conversation.item.create` 当前只规定 Function Calling 工具结果与 MCP 审批回复，不能作为通用“插入 assistant 文本历史”的能力。
- 因而脚本上下文同步的可行通道是：由客户端重新拼装完整 instructions（人格 + 记忆上下文 + greeting note），用 `session.update` 替换；不能依赖 conversation item 注入。

## 决策

### D1. 固定脚本 + 当前 TTS，不让模型写自我介绍

- **Decision**：三句 greeting 由 Package 单源维护；大模型不参与生成。
- **Rationale**：名字、陪伴定位、长度与随机问题必须稳定可测；模型生成会引入重复、跑题、标签泄漏与不可控长度。
- **Alternatives considered**：让模型按 persona 自由回答（上下文天然连贯但不可控）；预合成全部问题音频（音色变更后要重建缓存，且仍要解决上下文）。

### D2. 用户主动触发优先走端侧拦截

- **Decision**：复用现有注视期端侧语音识别副本，在 gate close、cloud commit 前用其最新可用转写匹配自我介绍意图；命中则 clear 未提交输入并播放固定脚本。
- **Rationale**：避免云端重复回答，响应路径确定，且不新增音频上传。识别器本来就是现有静音 / 停口令通道。
- **Alternatives considered**：新增 `<cmd:selfIntro>` 让云端标记。它能覆盖更多语义变体，但依赖模型服从、可能先吐正文、延迟更高，且仍无法避免不合规时的重复播放；不作为 MVP。
- **范围**：只承诺现有“有效注视小瓜”命令检查窗；静音唤醒连说当前没有该窗口，MVP 不承诺拦截，避免把唤醒 / 回放状态机进一步扩大。

### D3. 用 session.update 同步脚本上下文

- **Decision**：播放前把本次实际脚本文本合并进完整 instructions，通过 `session.update` 同步；第一轮后续用户回应完成前，重连时保留该 note，完成后丢弃。
- **Rationale**：否则模型看不到脚本问题，用户说“好呀”会缺少上下文。阿里文档支持 mid-session instructions 替换。
- **Alternatives considered**：`conversation.item.create` 插入 assistant 消息（公开文档不支持通用文本 item）；每次 greeting 后重建连接（成本高、 audible gap、复杂度更大）。
- **降级**：更新失败不阻断播放，但 DEBUG 标记；SC-006 不能以失败样本验收。若播放在第三句问题首次出声前结束，应撤销 note，避免后续无关对话继承用户未听到的问题。

### D4. 首次状态在第一行首个音频块入队时消费

- **Decision**：只有 greeting 第一行真正开始出声（第一行首个非空音频块成功入队）才持久化 `hasConsumedFirstGreeting`。
- **Rationale**：连接成功但 TTS 失败时不能误判用户已经听过；一旦用户听到或明确接管 / 静音，则即使中断 / 崩溃也不重复自动播放。
- **Alternatives considered**：播放完成后才消费。用户故意打断会导致反复自动补播，更烦。

### D5. 统一 playback pipeline，不新建音频旁路

- **Decision**：泛化 `playSwitchCue` 的伪轮机制，沿用 sentence queue、TTS、`AudioIO.enqueue`、口型电平、情绪 / 动作事件；打断规则按 trigger 分为首次保护播放与用户触发普通打断。
- **Rationale**：避免第二套音频设备 / 打断逻辑；满足宪章 IV 可替换边界。
- **注意**：switch cue 的 `cue != nil` 会改变事件与 TTS 选择语义；greeting 需拆分“本地脚本 / 不入长期记忆”与“使用在线 TTS / 普通情绪事件”两个维度。

### D6. 避免连续重复问题，并跨启动保存上次问题 ID

- **Decision**：每次从候选集中排除 `lastQuestionID` 后均匀随机；第一行首个音频块开始后保存新问题 ID。
- **Rationale**：用户可反复触发，连续同一句最容易显得死板；只保存一个 ID 成本低、无隐私风险。

### D7. greeting 不计入云端指标与长期记忆

- **Decision**：保留 DEBUG 轮次记录与触发来源，但不进入 M_answer / M_feedback，也不写入 004 普通记忆轮次。
- **Rationale**：它是本地脚本播放，不代表云端回答延迟；内容固定，没有长期记忆价值。
- **例外**：greeting 后用户的下一轮真实回应仍是普通在线轮次，照常记录与统计。

### D8. 用户抢先触发合并消费首次状态，DEBUG 不消费

- **Decision**：`.firstSetup` 或 `.userRequest` 在第一行真正出声后、返回 `.started` 前由引擎写入首次消费；这既缩小进程崩溃导致的重复窗口，也防止用户抢先触发后紧接自动重播。DEBUG 预览只用于验收，不消费首次状态。
- **Rationale**：首次状态的产品含义是“用户已经听过这次固定自我介绍”，而不是“某个触发源名字被用过”。

### D9. 三句脚本严格顺序，失败句不得跳过

- **Decision**：任一句在产生音频前合成失败时，不跳过该句继续播后续句；第一行未出声则本次 `.rejected(.synthesisUnavailable)`，后续行失败则提前结束并记录部分失败。
- **Rationale**：固定脚本的信息顺序有语义依赖；跳过第一句可能丢掉“小瓜”名字，跳过第二句可能丢掉陪伴定位，继续播第三句会显得莫名其妙。
- **Trade-off**：首句一旦出声，首次状态仍消费；极端情况下用户可能听到不完整脚本，但比下次重复完整自动补播更少打扰。

### D10. 首次自动问候在语音层面不可打断，用户主动触发不保护

- **Decision**：`.firstSetup` 播放期间忽略所有语音类打断与语音指令：普通 1a 插话、普通 1b 停口令、语音静音指令都不生效；这些语音不得开启云端轮次或上传。非语音全局控制与系统边界（`setMuted`、后台、系统音频中断、收音暂停）仍按既有规则处理。`.userRequest` 与 `.debugPreview` 继续使用普通 003 打断规则。
- **Rationale**：首次问候短且只有一次；用户最终拍板“首次介绍就是不能被打断”，比保留语音静音例外更简单、更一致，也避免为几秒钟脚本引入复杂的整句静音识别窗口。
- **Implementation consequence**：保护播放只需抑制播放期语音输入的 turn/barge-in/command 路径，不需要扩展 `StopPhraseRecognizer`，也不需要识别语音静音指令；被忽略语音保持本地、不上传。

## 待实测项

| # | 问题 | 验证方式 | 时间点 | 状态 |
|---|---|---|---|---|
| R1 | 阿里百炼已连接 Manual session 中再次 `session.update` 替换 instructions：是否被接受、是否影响在途 / 后续 response、是否导致连接或转写状态异常 | `mm-probe` 或真机 DEBUG：连接后 update，再完成 3 轮普通对话；记录服务端 error / session.updated / 回答质量 | 引擎上下文同步实施前 | 真机通过（用户确认 3+ 轮普通对话正常）；未做 mm-probe ack/error 专项采样 |
| R2 | 现有 `OnDeviceStopPhraseRecognizer` 对 10 条自我介绍正向说法、10 条负向说法的端侧转写与匹配准确率；contextualStrings 是否提升命中 | 真机 quickstart 第二节 | 主动触发验收前 | 通过（用户验收；未逐条回报原始计数） |
| R3 | 三句固定脚本在当前 Active 情感 TTS 下的自然度、`happy/gentle/playful` 与开头 `wave` 的观感 | 真机听测 5 次，必要时只改文案 / 情绪，不改架构 | 文案验收时 | 通过（用户真机验收） |
| R4 | 首次触发到首个音频块的延迟分布（含 session.update 与 TTS 首包） | DEBUG 重置后测 5 次，记录 p50 / p90 | SC-001 | 通过：398/303/320/342/407 ms，nearest-rank p50=342 ms、p90=407 ms |
| R5 | 保护播放中普通插话、普通停口令与语音静音指令是否稳定被忽略且不产生云端轮次 / 上传 | 真机 quickstart 第 6 节 | 保护播放验收前 | 通过（用户真机验收） |

## 实测结果

> 设备：用户真机（`mm-deploy` Debug 构建）；DEBUG 用于重置 / 触发辅助。以下是用户验收反馈与已提供原始样本的如实记录；用户未逐项转录的原始计数不补写或虚构。

| 项 | 结果 | 备注 |
|---|---|---|
| R1 session.update 时序 | 通过 | 用户确认真机 T019 正常：mid-session update 后已完成 3+ 轮普通对话，未出现连接、转写或回答异常；强化固定问候上下文 note 后，对互动问题回答“好的”能按上下文继续。未单独做 mm-probe ack/error 采样。 |
| R2 正向命中 / 负向误命中 | 通过（用户验收） | 2026-12-06 用户部署后确认 quickstart 4.1–4.3 测试通过；未逐条回报原始命中计数，因此不补写未经提供的具体 x/10 数字。 |
| R3 文案与情绪主观验收 | 通过（用户验收） | 2026-12-07 用户确认 quickstart 6.3 角色呈现主观检查通过：音色、口型、开心/温柔/俏皮情绪、开头 wave 与动作表现无阻断问题。 |
| SC-001 首次触发延迟 p50 / p90 | 通过 | 2026-12-06 真机 DEBUG「首块延迟」5 次样本：398/303/320/342/407 ms；按项目 nearest-rank 口径 p50=342 ms、p90=407 ms，均 < 3000 ms。 |
| SC-002 固定三句脚本 | 通过 | 真机 3.1/3.2 验收期间用户确认 greeting 主流程正常；固定脚本纯逻辑测试逐字锁定前两句话、第三句来自 5 题候选池，且无标签文本进入脚本。 |
| SC-003 首次问候不重复 | 通过 | 用户确认 quickstart 3.2：出声后重启 App、手动重连、切换再切回有效 Profile、离开并返回形象页均不自动重播。 |
| US1 未出声不消费首次状态 | 通过 | 用户确认 quickstart 3.3：TTS 不可用导致未真正出声时首次状态未消费，恢复后仍可触发。 |
| US1 推迟而非乱播 | 通过 | 用户确认 quickstart 3.4：静音、暂停、普通回答进行中、后台/不在形象页等场景不乱播，恢复空闲后再触发。 |
| SC-004 主动介绍正负命中 | 通过（用户验收） | 2026-12-06 用户确认真机 quickstart 4.1/4.2 通过：正向说法可命中固定脚本，负向说法未观察到误命中；未逐条回报原始计数。 |
| SC-005 主动触发无重复回答 / 叠放 | 通过（用户验收） | 2026-12-06 用户确认成功拦截样本中无云端重复回答、无固定脚本叠放；识别不可用降级按普通在线对话处理且不崩溃。 |
| SC-006 短答接续成功 | 通过（用户验收） | 2026-12-07 用户确认 quickstart 5.2 通过：定向“笑话题 / 今天题”短答上下文样本达到验收标准，`sync != synced` 样本未计入；未逐样本转录原始回复。 |
| SC-006 重连上下文窗口 | 通过（用户验收） | 2026-12-07 用户确认 quickstart 5.3 通过：note active 窗口内重连仍能接续；第一轮后续回应完成后的后续重连不再携带 greeting note。 |
| SC-007 随机问题分布 | 通过 | 2026-12-07 用户提供 10 次 questionID：`riddle today chat joke chat mood riddle mood chat mood`；相邻重复 0 次，出现 5 种问题，满足相邻不重复且至少 3 种。 |
| SC-008 首次语音不可打断 / 主动 greeting 普通打断 | 通过（用户验收） | 2026-12-07 用户确认 quickstart 6.1/6.2 通过：用户主动 / DEBUG greeting 的注视插话与未注视停口令按预期打断；首次自动 greeting 中普通插话、普通停口令与语音静音指令均被忽略。M_bargein 原始 count/p50 未逐字回报，不补写未经提供的数字。 |
| SC-009 上传字节与诊断脱敏 | 通过（用户验收） | 2026-12-07 用户确认 quickstart 第 7 节 SC-009 正常：未说话 greeting 上传字节与诊断脱敏检查无异常；原始字节数未逐字回报。 |
| SC-010 指标与长期记忆排除 | 通过（用户验收） | 2026-12-07 用户确认 quickstart 第 7 节 SC-010 正常：greeting 不增加 M_answer/M_feedback 样本，也不作为普通脚本轮次写入长期记忆；原始计数未逐字回报。 |
