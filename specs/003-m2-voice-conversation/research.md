# Research: M2 语音对话

**Feature**: `003-m2-voice-conversation` | **Date**: 2026-11-20

## 决策

### D1. 对话架构：方案 B，C 备选

- **Decision**：实时语音模型输入音频、只输出文字（含标签）+ 情感 TTS（可与实时模型跨厂商组合）。
- **Rationale**：同时满足"听得出语气""同一音色 + 情绪变化""标签驱动表情""免唤醒"（tech-selection 4.3）。
- **Alternatives considered**：方案 C（直接出语音：最自然但音色与情绪标签不可控）；方案 A（级联 + ASR 情绪识别：语气理解粗）。

### D2. 轮次提交以本地闸门 + Manual commit 为准（2026-12 真机修订）

- **Decision**：本地人声闸门决定何时开始/停止推送音频，也以 800 ms 静音拖尾后的本地 close 边作为“用户说完了”的轮次边界； realtime session 使用 Manual 模式，由客户端显式提交输入并创建回答。
- **Rationale**：阿里文档中 `server_vad` 适用于客户端持续发送音频的场景；本项目 PV-1 隐私闸门在闸门关闭后立即停发，服务端经常拿不到完整静音尾，真机出现过长时间不 commit/不回答。Manual 模式只在本地确认说完后提交，既符合隐私闸门，又能确定性触发回答。
- **代价与风险**：端点成本包含本地闸门固定拖尾（当前 800 ms）；闸门过早关闭会截断尾音，因此 commit 前必须 flush 重采样尾音。打断、路由变化、重连等丢弃边界必须显式 clear 未提交输入，避免残音污染下一轮。
- **Supersedes**：取代初版“端点检测以服务端 VAD 为准”的决策。

### D3. 标签写在文字流里，而不是用 function call / JSON

- **Decision**：`<user:…>` `<emo:…>` `<act:…>` 行内标签（contracts/tag-protocol.md）。
- **Rationale**：流式下可边收边解析；对所有厂商通用；不依赖 tool calling 的实时支持。
- **Alternatives considered**：tool calling（各家实时接口支持度不一，且会打断文字流）；JSON（无法流式播放）。

### D4. TTS 按句串行，预取 1 句

- **Decision**：句子队列串行合成，当前句播放时预取下一句。
- **Rationale**：保证顺序与情感参数逐句切换；预取掩盖合成延迟；打断时最多浪费 1 句。

### D5. 回声消除：系统语音处理 + 同一引擎播放

- **Decision**：`inputNode.setVoiceProcessingEnabled(true)`，TTS 经 `AVAudioPlayerNode` 在同一 `AVAudioEngine` 播放。
- **Rationale**：系统级 AEC 需要参考信号；同一引擎最稳妥。
- **需确认（V8）**：外放音量较大时的残留回声水平；必要时降低默认音量或在播放期间提高闸门阈值。

## 候选厂商（M2a 验证）

| 厂商 | 实时语音（只出文字） | 情感 TTS（同音色） | 备注 |
|---|---|---|---|
| 阿里百炼 | Qwen-Omni realtime（据了解支持只输出文字，需确认） | CosyVoice（支持情感 / 指令控制，需确认参数） | 首选候选 |
| 火山引擎 | 豆包实时语音（是否支持只出文字需确认） | 豆包"多情感"音色（需确认） | 候选 |
| OpenAI | Realtime（支持只输出文字） | `gpt-4o-mini-tts`（指令控制语气） | 海外网络，备选 |

具体接口地址、消息格式、音频格式以各家最新文档为准，写入 `contracts/realtime-session.md` 的厂商附录。

## 待实测项

| # | 问题 | 验证方式 | 通过标准 |
|---|---|---|---|
| V4 | 实时接口能否只输出文字 | `mm-probe realtime` | 能稳定得到文字流，且无音频输出计费 |
| V5 | 只出文字时是否理解语气 | `mm-probe tone-suite`，3 组 × 3 语气 | ≥ 2 组的 `<user>` 与回答可辨识不同 |
| V6 | 情感 TTS 是否有同一音色多情感、首包耗时、是否有时间戳 | `mm-probe tts --all-emotions` | 至少 4 种情绪可辨；首包 < 500 ms |
| V7 | 实时接口是否提供用户输入转写 | 查文档 + 试接 | 有（004 记忆需要）；无则 004 用端侧转写 |
| V8 | 外放下 AEC 效果 | quickstart 第三节 | SC-003 |
| V9 | 视线软闸门过滤电视声 | quickstart 第五节 | SC-007 |
| V3 | `SpeechDetector` 作为人声闸门的误开率 | 安静 / 噪音 / 电视背景各 1 分钟 | **实测受限**：macOS/iOS 26–27 `Speech.framework` 不支持纯 `SpeechDetector`-only worker（`prepareToAnalyze` 必现不可捕获 `SIGTRAP` 且 `bestAvailableAudioFormat` 返回 `0 ch, 0 Hz`），须搭配端侧 Transcriber；当前安全阻断并回退 `EnergyVoiceGate` |

## 语音样本（自录，放在 `Assets/voice-samples/`）

| 文件 | 内容 | 语气 |
|---|---|---|
| `fine-happy.wav` / `fine-flat.wav` / `fine-sad.wav` | "我今天还行吧" | 开心 / 平淡 / 低落 |
| `ok-happy.wav` / `ok-flat.wav` / `ok-sad.wav` | "我没事" | 同上 |
| `done-happy.wav` / `done-tired.wav` / `done-angry.wav` | "终于弄完了" | 开心 / 疲惫 / 生气 |

16 kHz 或 24 kHz、16-bit、单声道。样本含个人声音，`.gitignore` 排除，不提交。

## 实测结果

### M2a 厂商对比

| 厂商 / 组合 | V4 只出文字 | V5 语气组通过数 | 首个文字耗时 p50 | V6 情绪可辨数 | TTS 首包 p50 | V7 用户转写 | 结论 |
|---|---|---|---|---|---|---|---|
| 阿里百炼 realtime（真人样本，旧 instructions） | PASS，意外音频事件 0 | 1/3（两轮稳定） | 224.6 / 263.0 ms | — | — | 9/9 | 转写与延迟很好，但模型主要按文字语义猜情绪 |
| 阿里百炼 realtime（真人样本，声学优先 instructions） | PASS，意外音频事件 0 | 3/3（连续两轮） | 277.8 / 260.3 ms | — | — | 9/9 | 达到 SC-002；“可区分”不等于每个标签都准确，开心/生气细分仍可能误标 |
| 阿里百炼 realtime（doubao 合成情绪诊断样本） | PASS，意外音频事件 0 | 3/3 | 225.8 ms | — | — | 9/9 | 受控样本支持“真人录音情绪强度会影响识别”；但 angry 仍被误标 happy，flat/sad 也不是全准确 |
| 火山 doubao TTS | — | — | — | 用户最终确认 8 种情绪均可接受：happy / sad / surprised / shy / playful / concerned / neutral 在 final 样本中“很好”，gentle 经候选对比后拍板回退 round2 的 `whispering` | 439.3 ms（8 情绪总体 p50；首条冷连接 1587.4 ms，后续多为 236.9–490.3 ms，sad 单批 682.0 ms） | — | 达到 TTS 首包 p50 < 500 ms；8/8 情绪字级 marks 17/17 |
| 智谱 / MiniMax / OpenAI 备选 | 未接入 | 未接入 | 未接入 | 未接入 | 未接入 | 未接入 | 主力组合达到门禁，按执行单不再实现备选 |

**选型结论**：采用方案 B 的跨厂商主力组合：阿里百炼 `qwen3.8-omni-flash-realtime` 只输出文字 + 火山豆包 `doubao-seed-tts-3.0` 情感 TTS。方案 C 与备选厂商不启用；若后续真人长期使用中语气理解不稳定，再评估 ASR emotion 辅助信号、放宽细分情绪目标或启用备选。

本次 TTS 情绪校准使用的 voiceID 为 `multi_female_peiqi_v3_uranus_bigtts`；该值只是实测记录，运行时仍以 `ProviderProfile.voiceID` 为唯一事实源，不进入 emotion mapping schema。

### M2a 关键实测补充

- **realtime prompt 影响**：把 instructions 从“语气（不只是文字）”强化为“必须优先依据音高、语速、停顿、音量、颤抖等声学表现；开心地说‘我没事’不得只因文字否定就标 sad；听不出明显负面情绪标 calm”后，V5 从两轮稳定 1/3 提升为连续两轮 3/3。
- **realtime 情绪识别边界**：当前验收口径是“3 组中至少 2 组可辨识不同”，不是分类准确率。即使达标，细粒度情绪（尤其 angry/happy、tired/angry）仍可能误标；不能把 `<user:…>` 当作高置信心理判断。
- **doubao 合成诊断样本**：用明确 inline tag 合成同一文本的不同情绪，能作为受控诊断集区分“模型能力”与“真人录音情绪不显著”。它不能替代真人样本验收，因为合成语音更规整、更表演化。
- **TTS 网络环境**：macOS 系统代理曾使 `URLSessionWebSocketTask` 超时；在 VPN bypass `aliyuncs.com` / `volces.com` 后实测达标。`doubao-ttfb-probe` 直连诊断显示 connect median 160.7 ms、warm first-audio median 197.5 ms；代理/VPN 状态会显著影响建连。
- **TTS 长会话与 alignment**：doubao 双向流式支持同一条长 WebSocket 上多次 `text + flush`。alignment 经常晚于第一批 `FLUSHED` final；当前实现补空 `flush` 作为 alignment barrier，并等待覆盖完整，最终 8/8 情绪字级 marks 完整。
- **TTS 情绪映射**：最终采用 inline 控制标签为主；非 neutral 的 per-sentence speed/volume/pitch/instructions 在长会话架构下不可安全随句变化，已从 bundled mapping 中移除。shy 采用用户确认的保守版 `[trembling] [stammering]` + `hesitantEllipses`（只做长度保持的句中标点替换，不额外插入字符）；gentle 最终采用用户拍板的 round2 `[whispering]`。
- **密钥与隐私**：个人语音样本不提交；协议夹具只记录脱敏后的服务端事件，不包含 outbound append、Bearer 或密钥明文。

### M2b 真机链路修订（2026-12-02 初步真机验证；2026-12-04 已补齐 M2b 实测矩阵）

- **Manual realtime 轮次链路**：阿里 realtime 改为 `turn_detection = null`。本地闸门 close 后，适配器先 flush PCM 重采样尾音并 append，再发送 `input_audio_buffer.commit` → `response.create`；空音频不 commit。interrupt/route-change/reconnect 边界显式 clear/reset，输入 append、commit/create、clear 通过 FIFO/epoch 线性化，避免残音、空 commit 与跨断线孤儿 commit。
- **输入转写修正**：Qwen-Omni partial 使用 `text + stash` 累积快照，final 优先 `transcript` 再回退 `text`；修复了调试面板只保留第一个 partial 字的问题。
- **Doubao TTS 半死连接**：真机曾出现 `Socket is not connected`。独立 TTS probe 显示网络/首包链路健康后，生产 provider 增加同一 FIFO job 内“未产出任何音频前的一次性安全重试”；已产出音频、fresh timeout、HTTP/server/protocol/cancel/alignment grace 不重试，避免重复播报。
- **调试 UI**：语音状态胶囊从形象页顶部移至底部，并由调试面板“主界面语音状态胶囊”开关控制；默认关闭、会话内生效、不持久化。DEBUG TTS 网络探针仍是临时诊断功能，根因稳定后应移除。
- **验收状态**：2026-12-02 初步真机验证后，已于 2026-12-04 补齐 M2b 分场实测矩阵（N0/N1/N2/N3/P1 与 Debug TTS 探针脱敏扫描，见下节「M2b 真机指标」）；V3（`SpeechDetector` 独立用作人声闸门）因系统禁止纯 `SpeechDetector`-only worker 已安全阻断并维持 `EnergyVoiceGate` 默认主力方案。

### US3 语气真机验收（T041，2026-12-03）

用户按 quickstart 第四节在真机外放链路中，分别用开心、平淡、低落三种语气说“我没事”，并确认本轮验收通过。三轮调试面板实际 `<user>` 值如下：

| 语气 | 实际 `<user>` | 开口前 Thinking 神情 | 回答内容是否贴合语气 | 是否口播标签 | 备注 |
|---|---|---|---|---|---|
| 开心 | `happy` | 用户确认符合预期 | 用户确认贴合 | 用户确认无口播标签 | 符合开心语气预期 |
| 平淡 | `calm` | 用户确认符合预期 | 用户确认贴合 | 用户确认无口播标签 | 符合“听不出明显负面情绪时标 calm”口径 |
| 低落 | `sad` | 用户确认符合预期 | 用户确认贴合 | 用户确认无口播标签 | 符合低落语气预期 |

结论：US3 真机验收通过；本轮未调整 instructions。该结果说明当前声学优先 prompt 在用户现场三组“我没事”样本上达到预期，但仍沿用 M2a 的限制口径：`<user>` 不能当作高置信心理判断，细粒度情绪分类仍需在长期真实使用中观察。

### US5 视线软闸门、静音与姿态真机验收（T052，2026-12-04）

用户按 quickstart 第五节及 12 项 US5 需求用例完成真机逐条验收，**12/12 全部一次通过**：
- **视线软闸门与电视声（V9 / SC-007）**：不看屏幕 ≥ 3 s 自动切 `raised`（+6 dB，调试面板可调），电视背景声下误触发 0 次；离开画面 ≥ 30 s 自动 `paused` 断会话，回看 ≥ 200 ms 自动恢复。
- **静音进入与姿态**：“嘘”手势（带人脸嘴部 ROI 约束，远离脸部不误触）及注视期语音静音指令（“安静 / 别说话 / 闭嘴”等，混合正常句不误杀）均立即断会话、0 上传并持续保持「嘟嘴 + 猫耳耷拉」姿态；主界面无常驻静音按钮；静音期再做“嘘”手势不解除、感知表情/社交手势反应与 `lookAround` 暂抑。
- **静音解除与连说不丢话**：未注视喊“小瓜”不解除；注视连说“小瓜，给我讲个笑话”（不停顿）即时解除静音、猫耳弹回并完整回答；单说“小瓜”正常应答。
- **词表分流与 `shyCover` 修复**：注视播放期说“停一下 / 好了好了 / 别说了”仅打断不进静音，未注视 1b 喊“安静”仅停播防误锁；`shyCover` 害羞捂嘴已修正为手背朝外、掌心朝内轻贴嘴前且无下巴穿模。

### US6 口型、表情、动作联动与嘴部过渡真机验收（T055 / SC-009，2026-12-04）

用户按 quickstart 第六节及 10 项 US6 真机用例完成验收，并基于真机录屏迭代完成 006 嘴部连续过渡与零无嘴死区联合修复，最终确认全部通过：
- **口型联动（FR-016 / T054）**：`AVAudioEngineIO` 移除受 iOS 100 ms 钳制的 `playbackMixerNode` tap，改为预增益 20 ms 对数包络（`-42..-10 dBFS`）+ 40 Hz 硬件进度定时器采样 + 短停顿小口托底（默认 `350 ms` / 14 帧，调试面板 `0–800 ms` 实时可调）；常规音量、轻声 `gentle` 与低 `playbackGain`（0.45）下口型均平滑开合，非播报态零串扰，播完/打断/静音瞬间归零无残留。
- **表情与动作时序（FR-017 / T053）**：`ActionTimingResolver` + `SentenceActionSchedule` 接入字级 `AudioTimeMark` 匹配、词内单调插值、无时间戳字数比例回退及首句流式晚到 `marks` 动态校准；“笑一个”“转个圈”“挥挥手”及多句情绪切换在对应语境位置同步触发且与口型并行不中断；插话/静音/暂停首个 `await` 前同步作废调度与播报态，零泄漏。
- **006 嘴部过渡与无嘴死区联合修复**：真机首轮验收发现开闭嘴瞬间嘴角双黑线、慢速数数反复 `ω ↔ O` 硬切及对话后偶发嘴巴消失（`jawOpen ∈ [0.045, 0.065]` 死区 + `baseEmotion` `0.3` 乘以 `happy.jawOpen` + `.assistantAudioLevel(> 0)` 缺状态守卫）；通过 Route 1 精确 BVH 皮肤采样 Z4b 配方（1,240 帧门禁 `max_dead=0, max_body_dead=0, whiskers=0, closed_leak=0`）、状态机 `.speaking || isCueActive` 守卫与 Step 1 底色过滤 `jawOpen`、以及 `OutputLevelSmoother` 350 ms 托底与调试滑杆彻底收敛，用户真机复验确认通过。
- **SC-009**：10 轮多情绪连续对话中表情与语气一致性通过（不一致 `≤ 1` 句）。

### M2b 真机指标（2026-12-04）

- **测量环境与前置**：iPhone 16 Pro Max / iOS 27.2.1；Release build（基于 `main @ 9f48b83` + Phase 10 指标埋点修正）；家庭 Wi-Fi，无代理/无 VPN；人声闸门模式默认 `Energy`、`closeSilenceDuration = 0.80 s`（未拖动任何调参滑杆）；支架外放、日常音量、对话期间不打开全屏调试面板；每场开始前于稳定 `Attending` / `关闭（normal）` 态清空指标与字节计数。
- **落盘产物（本地 `debug/`，已 gitignore，不提交）**：
  - N0（SC-003 外放 12 轮）：`debug/m2b-N0-202601204-1.csv`
  - N1（常态 baseline，约 22:29–22:35，27 轮全部有效无异常）：`debug/m2b-N1-202601204-1.csv`
  - N2（注视插话 10 次）：`debug/m2b-N2-202601204-1.csv`
  - N3（静默隐私 1 分钟）：`debug/m2b-N3-202601204-1.csv`
  - P1（晚间对比场次，约 23:00–23:12，未落入严格 20:00–22:00 高峰窗；场内含 1 次插话 `M_bargein` 3.4 ms n=1，有效回答 n=27、端点/反馈/commit n=28；用户已明确拍板按此数据收口）：`debug/m2b-P1-202601204-1.csv`
  - T061 运行时探针日志（Debug build 导出）：`debug/m2b-runtime-tts-probe-20261204.csv`

| 指标 | 常态 N1 p50 / p90 (样本数) | 晚间对比 P1 p50 / p90 (样本数) | 口径与说明 |
|---|---|---|---|
| `M_feedback` | 108.4 / 133.7 ms (n=27) | 98.9 / 130.5 ms (n=28) | 本地端点确认 / E-1 `userSpeechEnded` → Thinking 首次实际应用；N1 略超 100 ms 线（+8.4 ms），P1 低于 100 ms |
| `M_answer` | 1541.4 / 1700.9 ms (n=27) | 1532.5 / 1736.3 ms (n=27) | 估算实际停声点（`close edge - 0.80 s`）→ 首个实质回答音频播放；两场 p50 均 > 1500 ms，触发 T060 |
| 其中：端点拖尾/提交前（`turn_endpoint`） | 800.2 / 801.5 ms (n=27) | 800.3 / 800.7 ms (n=28) | Manual Energy 主路径 ≈ 本地 800 ms 静音拖尾 + close 后指令核查，**非服务端端点**；占 `M_answer` > 50% |
| 其中：Manual commit（`turn_manual_commit`） | 1.8 / 2.7 ms (n=27) | 2.0 / 5.0 ms (n=28) | 客户端 `finishUserTurn()` flush/commit/create 调用耗时，非瓶颈 |
| 其中：首个文字（`turn_first_text`） | 367.6 / 419.9 ms (n=27) | 354.7 / 410.8 ms (n=27) | `manualCommitStartedAt → firstTextAt`（包含 `turn_manual_commit`） |
| 其中：首句完成（`turn_first_sentence`） | 135.8 / 215.4 ms (n=27) | 157.3 / 207.1 ms (n=27) | `firstTextAt → firstSentenceAt` |
| 其中：TTS 首包（`turn_tts_first_chunk`） | 230.2 / 306.8 ms (n=27) | 207.3 / 363.5 ms (n=27) | `firstSentenceAt → firstAudioChunkAt` |
| `M_bargein` | 2.2 / 4.7 ms (独立 N2, n=10) | —（P1 场内偶发 1 次：3.4 ms, n=1） | N2 独立 10 次注视插话，10/10 全部成功停播，远低于 300 ms 门槛 |

> **表注**：
> 1. **SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking**：`M_feedback` 起点为本地端点确认 / E-1 `userSpeechEnded`（非用户声学停声），用户实际感知的 ~0.8 s 本地静音拖尾与 close 后指令核查成本由 `M_answer` 与 `turn_endpoint` 如实暴露。同时如实记录：N1 常态场 `M_feedback p50 = 108.4 ms` 略高于 100 ms、P1 晚间对比场 `98.9 ms` 低于 100 ms，故 SC-004 未全面达标，不得写成全面通过。
> 2. **分段指标非严格加总**：`turn_first_text` 已包含 `turn_manual_commit`，且分段未覆盖 `userStoppedAt → manualCommitStartedAt` 与 `firstAudioChunkAt → firstAudioPlayedAt` 两段（叠加独立分位数不可相加），因此各分段之和 ≠ `M_answer`。
> 3. **P1 时段与样本说明**：P1 实测于 2026-12-04 约 23:00–23:12，未落入严格 20:00–22:00 晚间高峰窗，且场内含 1 次插话导致端点/反馈/commit 为 n=28、有效回答为 n=27；经用户明确拍板按此数据收口，本文档如实标注为“晚间对比场次”，不伪装为严格 20:00–22:00 零插话高峰。

| 验收项 | 结果 |
|---|---|
| SC-003 自问自答 / 误打断 | 通过（N0 `debug/m2b-N0-202601204-1.csv`，支架外放连续 12 轮前后相关对话，自问自答 0 次、误打断 0 次；不并入延迟 baseline；与 N2 共同构成 V8 通过证据） |
| SC-004 M_feedback p50 < 100 ms | **未全面达标**（本地端点确认 / E-1 口径；N1 常态 `108.4 ms` n=27 略超 100 ms 线，P1 晚间对比 `98.9 ms` n=28 低于 100 ms） |
| SC-005 M_answer 基准记录 | 已记录（N1 n=27、P1 晚间对比 23:00–23:12 n=27；P1 时段与 n=27/28 事实已如实注明） |
| SC-006 插话 10/10 停止且 M_bargein p50 < 300 ms | 通过（N2 `debug/m2b-N2-202601204-1.csv`，10/10 成功停播，`M_bargein` 2.2 / 4.7 ms, n=10） |
| SC-007 电视背景误触发 | 通过（2026-12-04 真机 US5 12/12 验收通过，V9 达成） |
| SC-008 静默上传字节数 | 通过（N3 `debug/m2b-N3-202601204-1.csv`，前置与结束后均确认 `已连接` + `Energy` + `关闭（normal）` 非 `paused`/`muted` + 全程注视屏幕，静默 1 分钟 `已上传音频 = 0 B`，无 gate open） |
| SC-009 表情与语气一致性 | 通过（2026-12-04 真机 US6 Case 1–10 及嘴部过渡联合复验通过） |
| M_answer p50 是否 > 1.5 s（M4 / T060 判断依据） | **是，T060 已触发**（N1 `1541.4 ms`、P1 晚间对比 `1532.5 ms`，均 > `1500 ms`）。最大瓶颈为 800 ms 固定本地静音拖尾（`turn_endpoint` p50 `800.2–800.3 ms`，占比 > 50%），其次为模型首字（`354.7–367.6 ms`）、TTS 首包（`207.3–230.2 ms`）与首句攒字（`135.8–157.3 ms`）；Manual commit 仅 `1.8–2.0 ms`，非瓶颈。按拍板策略 3A，本单不做参数优化，T060 保持未勾并另行立项，Phase 10 不完整收口。 |
| T061 密钥与日志脱敏扫描 | 通过（仓库静态扫描 + `debug/` 全部 6 份产物含 `debug/m2b-runtime-tts-probe-20261204.csv`，安全扫描器输出 `candidate_hits=0`） |
