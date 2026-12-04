# MiniMate 技术选型文档（v3.10）

| 项目 | 内容 |
|---|---|
| 文档状态 | v3.10。已确定对话架构为方案 B（实时语音模型只出文字 + 情感 TTS），方案 C 为备选；v3.10 回写 M2b 真机完整实测与 §6.1/§6.2 指标口径校准（V8/V9 已测通过，SC-003/006/007/008/009 通过，N1 `M_feedback` 108.4 ms 略超 100 ms，`M_answer` p50 约 1.53–1.54 s 触发 T060 优化立项）；v3.9 回写 M2b 真机链路修订（Manual turn commit 与 Doubao TTS 半死连接重试）；v3.8 回写 M2a 主力云端组合实测结论；v3.3–v3.5 回写 M0 能力探测实测结论；v3.7 回写 M1（002）真机实测与 V10 验证结论；剩余未决项集中在第 9 章「待验证项」 |
| 适用阶段 | MVP / 个人自用 |
| 目标平台 | iOS 26+（仅 iPhone） |
| 参考设备 | iPhone 16 Pro Max（A18 Pro / 8GB / TrueDepth） |
| 编写日期 | 2026-11-20 |

> 标注「需确认」的条目来自经验判断或文档阅读，尚未在真机实测，第 9 章列出了对应的验证方式与时间点。
>
> 本文档是选型依据；按里程碑拆分的规格、计划与任务见 `specs/`（索引：`specs/README.md`），项目原则见 `.specify/memory/constitution.md`。两者冲突时，以实测后更新的一方为准，并同步修订另一方。

---

## 1. 结论摘要

1. **产品定位是陪伴，不是镜像。** 用户的表情不直接贴到形象上；感知结果与对话输出汇入**情绪状态机**，由它决定形象"如何、何时"回应——"你笑了，它稍后用它自己的方式回应你"。
2. **架构分四块**：感知层（ARKit/Vision）→ 情绪状态机 → 形象渲染；对话引擎（云端）作为状态机的另一路输入。**感知层永远不经过 LLM。**
3. **语音对话的使用方式**：手机立在支架上外放、每次短聊几分钟；**免唤醒，一直听**；要**听得出用户的语气**；回答用**同一个预置音色，并随情绪变化语气**。
4. **对话架构选方案 B**：实时语音模型直接听原始音频（因此能理解语气），**只输出带标签的文字**；标签同时驱动形象表情、动作和情感 TTS 的语气。**方案 C**（实时语音模型直接输出语音）为备选。纯级联（ASR → 文字 → LLM）听不出语气，不作为主方案。
5. **云端选型原则：实时语音模型必须可只出文字，情感 TTS 必须同音色且支持情感参数；二者可以跨厂商组合**。在满足条件的厂商/组合中按 M2 的延迟实测定夺，不按价格。
6. **第一版不自建端侧 LLM。** 端侧小脑推迟到 M4，且是否启动由量化指标决定；届时首选 Apple Foundation Models，MLX 为备选。
7. **一直听靠两道闸门控制**：本地人声检测（不说话就不上传）+ 视线软闸门（不看屏幕就提高阈值或暂停）；realtime 轮次提交采用与隐私闸门一致的 Manual 模式，而不是依赖服务端持续音频流 VAD。
8. 现实门槛排序：**真机签名** > **外放下的回声消除与打断**（免唤醒能否成立取决于它）> **方案 B 的厂商能力验证** > **形象素材管线（VRM→USDZ）**。

---

## 2. 前提与约束

### 2.1 项目前提

- 个人自用，不上架、不对外提供服务，因此不需要生成式 AI 备案，也不需要后端代理服务器（上架前为必须项，见第 10 章备注）。
- API Key 存 iOS Keychain，不上传、不硬编码进仓库。
- 暂不考虑多用户、配额、计费、后台常驻。
- 典型使用：支架外放、单次几分钟。发热、耗电、成本不做专门设计。

### 2.2 硬约束

| 约束 | 具体限制 | 对设计的影响 |
|---|---|---|
| 内存 | 8GB 机型单 App 实际可用约 3–4GB，超出会被 jetsam 杀进程 | 自建端侧 3B 4bit（约 2GB 权重 + KV cache）逼近警戒线 |
| entitlement | 自建 3B 模型大概率需要 `increased-memory-limit`；付费账号可申请（M4 时实测上限） | 优先 Foundation Models 的理由之一 |
| 热 | 持续 LLM 推理 2–3 分钟后降频；M1 纯视觉负载（ARKit 60 fps + Vision 12 Hz + RealityKit）实测 10 分钟全程 `nominal`（avg 59.95 fps / max 518.2 MiB，见 `specs/002-m1-presence/research.md`） | 不设计长时间连续端侧 LLM 推理；视觉任务保留热降频策略（`ThermalGesturePolicy`） |
| 后台 | 锁屏/切后台后摄像头、麦克风与推理均停止 | 不做"后台陪伴"；切后台即断开实时会话 |
| 签名 | 付费个人会员约 1 年有效期，到期 Xcode 一键续签；免费账号仅 7 天且设备注册名额受限、无法在线删除 | 2026-11-20 已购入付费会员（免费账号设备名额实测打满） |
| 网络 | 云端调用依赖公网；实时语音为长连接 WebSocket | 必须有断网/弱网降级与重连路径 |
| 摄像头 | ARKit 运行时独占摄像头 | 所有视觉任务都跑在 `ARFrame` 上，不另开 `AVCaptureSession` |
| 外放回声 | 支架外放，扬声器声音会被麦克风拾取 | 回声消除是免唤醒的前提（4.7） |

---

## 3. 总体架构

```
 摄像头 ─▶ 感知层 (ARKit 人脸/视线 + Vision 手势) ─▶ 感知特征 ─────────┬──────────────┐
                                                      (视线软闸门) │              ▼
                                                                   ▼    ┌──────────────────┐
 麦克风 ─▶ 回声消除 ─▶ 本地人声闸门 ─▶ 实时语音模型（只出文字）─▶ 标签解析 ─▶│    情绪状态机     │─▶ 形象渲染
                                       │ 听原始音频，理解语气            │    │ (本地、规则、无模型) │
                                       └─ 回答文字 + 标签 ───────────────┤    └──────────────────┘
                                                                         ▼
                                                     分句 ─▶ 情感 TTS（同一音色）─▶ 扬声器
                                                                         （同一音频引擎，供回声消除参考）
```

| 模块 | 职责 | 时间预算 | 依赖 |
|---|---|---|---|
| 感知层 | 人脸表情系数、视线/距离、手势 → 感知特征；提供视线软闸门信号 | 30–50 ms | 无网络、无模型下载 |
| 情绪状态机 | 汇总感知特征、用户语气、助手情绪与动作，决定形象的表情、动作、视线与回应时机 | < 16 ms（每帧） | 本地规则 |
| 对话引擎 | 收音闸门、听懂（含语气）、回答、说（含语气） | 见第 6 章 | 网络 + 云 API |
| 形象渲染 | 把状态机输出的"形象自己的"表情权重、动作、口型播放出来 | 60 fps | 本地 |

---

## 4. 分模块选型

### 4.1 感知层（视觉）

| 能力 | 方案 | 频率 | 说明 |
|---|---|---|---|
| 人脸表情 | **ARKit `ARFaceAnchor.blendShapes`** | 60 fps | 52 维表情系数，作为**情绪状态机的输入**，不直接映射到形象 |
| 视线 / 注视 | `ARFaceAnchor.lookAtPoint`、人脸是否在画面中 | 60 fps | 两个用途：形象视线跟随用户（"它在看我"）；为收音提供**视线软闸门**（4.4） |
| 距离（靠近/后退） | `ARFaceAnchor.transform` 的 z 分量 | 60 fps | 随人脸追踪免费获得 |
| 手势 | Vision `VNDetectHumanHandPoseRequest`，跑在 `ARFrame.capturedImage` 上 | 10–15 fps | 21 个关节点；挥手/比心/点赞等语义自行判断。iOS 上 ARKit 无手部关节 API |
| 场景/物品 | 不在端侧做 | — | 后续走云端多模态（见 4.12） |

- **为什么是 ARKit 而不是 Vision**：Vision 的 `VNFaceObservation` 只有关键点、roll/yaw/pitch 与 captureQuality，没有表情语义；ARKit 直接给出 52 维系数（实测真机 `BlendShapeLocation.rawValue` 返回 `_L`/`_R` 后缀，已在 `ARKitPerceptionSource` 规范化映射为 camelCase `Left`/`Right`）。
- **负载与手势规则**：ARKit 人脸追踪由系统完成；真正跑 Vision 推理的只有手部一路（12 Hz 抽帧 + 热降频）。基于 21 关节点的规则法已实测覆盖挥手、双手/单手比心与点赞并达成 SC-005（无需启用 CreateML 退路）。
- **session 封装**：ARKit 配置集中在一个可替换的 `PerceptionSource` 实现里。未来"看物品"可能改用 `ARWorldTrackingConfiguration` + `userFaceTrackingEnabled`（前后摄同时开），但**M1 不实现**，只保证可替换。

### 4.2 情绪状态机

整个产品体验的核心，纯本地规则，不用模型。

**输入**

- 感知特征：平滑后的表情强度（笑、皱眉、惊讶等由 blendShape 组合规则得出）、是否在看、距离变化、手势事件。
- 对话事件：用户开始/结束说话、**用户语气**（`<user:…>` 标签，见 4.5）、助手情绪与动作（`<emo:…>` / `<act:…>` 标签）、助手开始/结束说话、TTS 音频电平（口型）。
- 时间：空闲时长、上次反应时间。

**状态（初版）**

| 状态 | 进入条件 | 形象表现 |
|---|---|---|
| Idle | 无人脸 / 长时间无交互 | 呼吸、眨眼、四处看 |
| Attending | 检测到用户看向屏幕 | 视线跟随、轻微点头 |
| Listening | 本地人声闸门打开 | 专注表情、偶尔点头 |
| Thinking | 用户说完、等待回答 | 思考表情/动作（0 ms 进入）；收到 `<user:…>` 时先切换到对应神情（如用户低落 → 关切） |
| Speaking(emotion) | 助手开始说话 | 按 `<emo:…>` 切换表情，口型由音频驱动 |
| Reacting | 感知到用户表情/手势事件，或收到 `<act:…>` | 播放对应回应/动作，结束后回到前一状态 |

**行为原则**

1. **回应而非复制**：用户笑 → 形象 300–800 ms 后用它自己的表情集回应，幅度与样式不同于用户。
2. **语气优先于表情**：用户脸上平静、语气低落时，以语气为准；两者一致时增强反应幅度。
3. **去抖**：blendShape 做时间平滑 + 阈值滞回，避免表情抖动。
4. **冷却**：同一类反应设冷却时间，避免连续重复。
5. **优先级**：Speaking 中的情绪标签 > 动作标签 > 感知反应 > Idle 微动作；眨眼、呼吸始终叠加。
6. **视线是唯一允许"跟随"的通道**：形象看向用户脸部位置。

**口型**：第一版用 TTS 输出音频的电平驱动 `jawOpen` 等口部形变；若所选 TTS 返回音素/字级时间戳，再升级为按音素对口型。

**输出**：`AvatarPose`——形象**自己的** blendShape 权重 + 头部/视线朝向 + 动作片段 ID。

> M1 实测调参注记（2026-11-26 / 2026-11-27）：`FaceSignalDeriver` 进入/退出阈值已按真机实测调整为 `smile 0.50/0.30`、`frown 0.38/0.22`、`surprise 0.38/0.22`；App 反应冷却默认 `5 s`（`3–8 s` 可调，源码默认 `8 s`）；快速靠近后仰收紧为 `0.6 s` 内缩短 `>14 cm` 且最终距离 `≤0.38 m`；005 增补的非对话形象提示 `assistantCue`（EM-1–EM-5）已在 M1 US5 落地。

### 4.3 对话引擎：方案 B 为主，C 为备选

| 方案 | 组成 | 能听语气 | 回答声音 | 能出情绪标签 | 定位 |
|---|---|---|---|---|---|
| **B** | 实时语音模型（输入音频，**只输出文字**）→ 标签解析 → 分句 → 情感 TTS | 是（模型直接听原始音频） | 情感 TTS，同一音色，可控 | 是 | **主方案** |
| **C** | 实时语音模型（输入音频，直接输出语音 + 文字转写） | 是 | 模型自带音色，语气最自然但不可控 | 难：文字里的标签会被念出来 | **备选**：B 的厂商条件不满足时启用 |
| A | 流式 ASR（带情绪识别）→ LLM → 情感 TTS | 依赖 ASR 的情绪识别，较粗 | 情感 TTS | 是 | 仅在 B、C 都不可用时考虑 |

**选 B 的理由**：同时满足"听得出语气"（模型直接听音频）、"同一音色 + 情绪变化"（情感 TTS）、"标签驱动表情"（输出是文字）、"免唤醒"（实时链路可流式输入/输出并支持打断）。代价是比 C 多一跳 TTS，约 0.2–0.5 s。

**B 的关键前提（M2 第一周验证，见 V4–V6）**

1. 厂商的实时语音接口可设置为**只输出文字**（输出模态仅 text）。
2. 只输出文字时，模型**仍会理解并利用用户的语气**——在回答内容和 `<user:…>` 标签中体现出来，而不是只基于转写文字作答。
3. 可选用**支持情感参数、且有同一音色**的流式 TTS；TTS 不必与实时模型同厂商，跨厂商组合是方案 B 的合法退路。

M2a 实测结论：阿里百炼 `qwen3.8-omni-flash-realtime` 可配置为只输出文字，且在强化“声学优先”的 instructions 后，9 条真人语气样本连续两轮达到 SC-002（3/3 组可区分）；火山豆包 `doubao-seed-tts-3.0` 支持同一音色的 inline 情绪控制与字级 alignment，长会话复用后首包 p50 达标。因此当前主力组合为**阿里百炼 realtime + 火山豆包 TTS** 的跨厂商方案 B。细分情绪识别仍非高置信分类，尤其 angry/happy 可能混淆；详见 `specs/003-m2-voice-conversation/research.md`。

M2b 真机修订与完整实测（2026-12-02 链路修订；2026-12-04 Release 分场实测）：阿里 realtime 不再使用 `server_vad`，改为 `turn_detection = null` 的 Manual 模式。原因是 `server_vad` 适用于客户端持续发送音频的场景，而本项目 PV-1 本地人声闸门在闸门关闭后立即停发，服务端经常拿不到完整静音尾，真机曾出现长时间不 commit/不回答。当前本地闸门 800 ms 拖尾关闭后，由 App 显式 commit 输入并创建回答；commit 前 flush 重采样尾音，interrupt/route-change/reconnect 边界显式丢弃未提交输入。Doubao TTS 另增加半死长连接安全重试：仅当当前句尚未产出任何音频时，在同一 FIFO job 内最多重试一次；已产出音频后不重试，避免重复播报。2026-12-04 Release 真机（iPhone 16 Pro Max / iOS 27.2.1，家庭 Wi-Fi 无代理，默认 `Energy` / `0.80 s` 拖尾）实测：N0 支架外放 12 轮自问自答 0 / 误打断 0（SC-003 通过）；N2 注视插话 10/10 停播且 `M_bargein` p50 `2.2 ms`（SC-006 通过）；N3 静默 1 分钟严格 `0 B` 上传（SC-008 通过）；N1 常态 `M_answer` p50 `1541.4 ms`（n=27）、P1 晚间对比场（23:00–23:12，非严格 20:00–22:00 高峰窗，含 1 次插话）`M_answer` p50 `1532.5 ms`（n=27），均略超 1.5 s 线已触发 T060（Manual commit 仅 `1.8–2.0 ms`，最大瓶颈为 800 ms 本地关闭拖尾），优化另行立项；详见第 6 章与 `specs/003-m2-voice-conversation/research.md`。

**方案 C 的补偿措施**（若启用）

- 形象情绪：用本地分类器（`NLEmbedding` / Foundation Models）从回答转写文字中推断，或从模型输出音频的电平/语速粗略推断。
- 音色一致：预合成短句改用该模型自身的音色录制缓存（若厂商提供同音色 TTS），否则取消预合成短句，只保留非语言反馈。

**厂商选型原则**

1. 必须同时满足上面三个前提（选 C 时只需实时语音模型）。
2. 在满足条件的厂商中，以 M2 的 M_answer 实测定夺（常态/高峰）；成本不构成决策因素（第 8 章）。
3. 优先国内厂商（阿里百炼、火山引擎豆包）；OpenAI 依赖海外网络，作为备选。
4. 接入方式：`URLSessionWebSocketTask` + 厂商实时协议；TTS 走厂商 WebSocket/HTTP 流式接口；不引入重型 SDK。

### 4.4 收音：一直听的两道闸门

免唤醒一直听，但不能把所有声音都送上云端。

| 闸门 | 方案 | 作用 |
|---|---|---|
| **本地人声闸门（硬）** | 当前主力与默认实现为本地能量阈值 + 过零率（`EnergyVoiceGate`）；iOS 26 `SpeechDetector` 实测不支持独立 worker（须搭配端侧 Transcriber），当前安全阻断并回退能量方案 | 只有检测到人声才开始向实时会话推送音频；静音、环境噪音不上传，控制计费与隐私 |
| **视线软闸门** | 感知层"是否在看屏幕" | 用户在看：正常阈值；离开视线超过数秒：提高人声阈值；无人脸超过 30 s：暂停收音并断开实时会话，人脸重新出现时自动恢复 |
| **Manual 轮次提交** | realtime 会话 `turn_detection = null`；本地闸门关闭后调用 `finishUserTurn()` | 本地闸门用 800 ms 静音拖尾判断一句话说完，随后客户端显式 `input_audio_buffer.commit` + `response.create`；比 server VAD 更符合“只在人声时上传”的隐私模型 |

- 闸门打开前保留 300–500 ms 的音频预缓冲一起送出，避免句首被截掉。
- **收音状态始终可见**：形象的倾听姿态即是提示；另提供一个静音手势或按钮，静音时形象做出"捂耳朵"等明确姿态。
- **电视、旁人说话**：视线软闸门是主要手段；仍误触发时，M3 可评估说话人确认（个人声纹），首版不做。

**独立 ASR 的位置**：方案 B/C 下不需要单独的 ASR。端侧 `SpeechTranscriber`（需确认支持 zh-CN）只用于两处：断网时的本地指令识别（4.8），以及可选的本地快速指令通道。WhisperKit 不采用（非原生流式、静音段易编造内容、中文简繁混出、增加 100–200 MB）。

### 4.5 模型输出契约（标签）

实时语音模型只输出文字，文字中携带三类句首/行内标签，全部是固定枚举（完整枚举以 `specs/002-m1-presence/data-model.md` 为准，语法与解析规则见 `specs/003-m2-voice-conversation/contracts/tag-protocol.md`）：

| 标签 | 含义 | 示例枚举 | 消费方 |
|---|---|---|---|
| `<user:…>` | 模型从语气中听出的用户情绪，每轮回答开头输出一次 | `happy` / `calm` / `sad` / `tired` / `angry` / `anxious` | 情绪状态机（Thinking 阶段先切换神情）、会话记忆 |
| `<emo:…>` | 形象说这句话时的情绪 | `happy` / `gentle` / `sad` / `surprised` / `shy` / `playful` / `concerned` / `neutral` | 情绪状态机（表情）、TTS（情感参数） |
| `<act:…>` | 形象执行的动作 | `nod` / `spin` / `wave` / `heart` 等，与动作片段库一一对应 | 情绪状态机（动作） |

- 示例：`<user:tired><emo:gentle>今天累坏了吧？<act:nod>先歇会儿，我陪着你。`
- **不用 JSON**：流式输出下 JSON 无法边收边播。
- **解析**：流式接收 → 标签解析器剥离标签并发出事件 → 剩余文本进入分句器（按 `。！？…` 切分，并设长度上限）→ TTS。
- **对齐**：`<emo:…>` 作用于其后的句子，在该句音频开始播放时生效，同时作为该句 TTS 的情感参数；`<act:…>` 在其所在位置对应的音频播放时触发。
- **容错**：缺失或非法标签时沿用上一个值；system prompt 中给出枚举与示例。
- **`<emo>` → TTS 情感参数映射表**：按所选厂商的情感枚举建立一张映射表，厂商不支持的情绪就近映射（如 `shy` → 温柔）。

### 4.6 语音合成（TTS）

| 要求 | 说明 |
|---|---|
| **同一音色 + 情感参数** | 厂商选型硬条件（4.3）。每句按 `<emo:…>` 设置情感参数 |
| 流式 | 分句流式合成，首包越快越好 |
| 预合成短句 | 附和、问候、垫场语等用**同一音色、多种情感**预合成，缓存在本地，播放 0 延迟 |
| 时间戳（加分项） | 返回音素/字级时间戳可用于精确口型（4.2） |
| 长连接可靠性 | Doubao TTS 半死连接只允许在“尚未产出任何音频”前同一 FIFO job 内最多重试一次；已产出音频后不重试，避免重复播报 |
| 断网兜底 | `AVSpeechSynthesizer`，仅断网时使用 |

### 4.7 音频会话：回声消除与打断

支架外放时扬声器的声音会被麦克风拾取。回声消除做不好，本地人声闸门会被形象自己的声音打开，造成"自问自答"——**免唤醒能否成立取决于这一节**。

- **会话配置**：`AVAudioSession` 使用 `.playAndRecord` + `.voiceChat`，选项含 `.defaultToSpeaker`（否则默认走听筒）与蓝牙；`AVAudioEngine.inputNode.setVoiceProcessingEnabled(true)` 开启系统级回声消除。
- **播放走同一个 `AVAudioEngine`**（`AVAudioPlayerNode`），让回声消除拿到参考信号。
- **打断（barge-in）**：播放期间持续检测人声；确认插话后立即停播、丢弃剩余音频与未完成的文字流，并通知实时会话取消当前回答，转入新一轮收听。若厂商/当前配置提供服务端“用户开始说话”事件，则与本地检测取先到者；当前 Manual 配置以本地检测为准。
- **防误打断**：开了回声消除仍有残留回声。播放期间提高本地人声阈值，并要求连续检测到人声 200–300 ms 才判定为插话。
- **音频格式**：按厂商要求重采样（通常 16 kHz / 24 kHz、16-bit PCM 单声道）后推送。
- 注意：语音处理开启后系统会压低其他音频音量（ducking），属预期行为。

### 4.8 指令、离线与垫场

方案 B 下，闭集指令（"笑一个""转个圈""打招呼"）由模型直接输出 `<act:…>` 标签完成，不需要本地意图路由。本地只保留两条通道：

| 通道 | 何时启用 | 方案 |
|---|---|---|
| 离线模式 | 断网 / 实时会话不可用 | 端侧 `SpeechTranscriber` 转写 → 关键词 / `NLEmbedding` 意图匹配 → 动作 + 预置话术（随机变体 + 情绪槽位）+ `AVSpeechSynthesizer` |
| 本地快速指令（M3 可选） | 在线时，闭集指令经云端约 1 s 才响应、体感偏慢时 | 端侧 `SpeechTranscriber` 与实时会话并行运行，命中闭集指令时立即执行动作；云端回答到达后去重 |

覆盖率等数字全部待测，不预设。

**垫场短句**：只在预计较慢时触发（如 TTFT 超过阈值仍无输出），取自预合成缓存，0 ms 播放；**不是每轮都播**。Thinking 状态的非语言反馈则每轮都有。

### 4.9 会话与记忆

实时语音接口在一次 WebSocket 连接内由服务端保存对话状态。因此：

- **会话内**：上下文由服务端会话持有；客户端同步记录每轮的用户转写（取实时接口的输入转写事件，需确认可用）、模型回答与 `<user:…>` 标签。
- **会话外（客户端是唯一事实来源）**：每次建立实时会话时，由客户端注入人格设定 + 长期事实 + 最近摘要；会话结束或断线重连时，由客户端重建上下文。云端不长期保存会话。
- **注入上限（初值）**：人格 ≤ 800、长期事实 ≤ 500、摘要 ≤ 500 token；短聊场景下会话内历史不额外截断，超过约 20 轮时由客户端发起摘要并重建会话。
- **更新**：会话结束后异步调用一次文本模型生成摘要、抽取长期事实（含用户近期的情绪趋势）；不阻塞对话。
- **存储**：本地 SwiftData。

### 4.10 端侧小脑（M4，条件启动）

**启动条件**：第 6 章 M_answer 在完成所有低成本优化后 p50 仍 > 1.5 s，或离线体验成为实际痛点。

**端侧模型只解决延迟与离线，不解决能力，也听不出语气。** 它只能接管闭集与浅层闲聊；若目标是"聊得更深"，投入应放在云端。

| 项 | 首选 | 备选 |
|---|---|---|
| 运行时 | **Apple Foundation Models**（系统自带约 3B 模型）：零下载；跑在系统进程，不占 App 内存额度（需确认）；流式、`@Generable` 结构化输出、tool calling、`prewarm()` | MLX Swift（再备选 llama.cpp/Metal）：需自行处理分词、KV cache、采样；3B 逼近内存警戒线 |
| 模型 | 不可选 | Qwen3-1.7B / 4B（**必须关闭思考模式**）、Gemma 3n E2B/E4B；M4 时再看当时最新版本 |
| 限制 | 上下文约 4k、拿不到 logprob、不能换模型 | 付费账号可申请 `increased-memory-limit`（M4 时实测上限） |
| 量化 | — | 4bit（1B ≈ 0.7 GB，3B ≈ 2 GB 权重） |

**硬门槛**：Foundation Models 依赖 Apple Intelligence。实测（2026-11-20，001 M0）：国行 iPhone 16 Pro Max 返回 `deviceNotEligible`——区域硬屏蔽，无法通过设置开启 → 本机 FM 不可用，M4 若启动只能走 MLX。

### 4.11 形象渲染

| 方案 | 定位 | 说明 |
|---|---|---|
| **RealityKit + USDZ（52 blendShape）** | 首选（M1 已验证） | 用 `BlendShapeWeightsComponent` 驱动（iOS 18+，真机 52/52 实测通过）；表现力强 |
| Live2D（Cubism SDK for Native） | 备选 | 若走二次元 2D 路线；需第三方引擎集成 |
| 序列帧 | 仅占位 | 只能播离散状态，**无法被连续系数驱动**；可在素材未就绪时用于调试状态机 |
| SceneKit | 不采用 | 已进入弃用流程 |

**素材管线验证结论（V10，2026-11-25 已通过）**：

- 已选定带 Perfect Sync（52 个 ARKit blendShape）的 VRoid 模型（`VRoid_V110_Female_v1.1.3.vrm`），由 `Assets/avatar/auto-build/` 的 Blender 无头脚本自动完成重绘、8 动作生成与 USDZ 导出，52/52 形态键与 8/8 动作在真机全部验证通过，无需回退自建模型或 Live2D。
- **M1 实测修正了三项早期假设**：
  1. **多动作打包**：USDZ 多条独立 `SkelAnimation` 绑定易失真，实测改为合并为单条 `SkelAnimation` 时间线 + `minimate.actions.json` 清单 + 运行时 `trimmed` 裁剪；
  2. **头部骨骼驱动**：`FromToByAnimation` 与动作 `SampledAnimation` 切换会产生跨类型混合闪烁，实测改为 `ModelEntity.jointTransforms` + 60 Hz 指数平滑直驱脖子（35%）与头部（65%），消除闪烁；
  3. **MToon 材质**：USDZ 中 MToon 退化为 PBR 后，通过调整场景灯光（5000→2000）与拉大贴图渐变对比度已满足观感，暂无需自写 `ShaderGraphMaterial`。

### 4.12 云端多模态"看图"（不进 MVP）

- 触发：用户主动说"看看这个"时拍单帧、压缩上传，不做持续视频流。
- 隐私：个人自用不构成问题。
- 摄像头：看物品通常需后置摄像头；4.1 的 session 封装已为此预留。
- 注：005 语音拍照（前置自拍、照片只存本地相册、不上传、不进模型）不属于"看图"；其取帧方式以 `specs/005-voice-photo/research.md` 的实测结论为准。

---

## 5. 接口设计

> 说明：本章为选型期概念接口草图；现行准确契约（含跨平台 `rawBlendShapes` 字典、`pose(at:)` 按时间求值及 005 `assistantCue` 扩展）以 `specs/002-m1-presence/contracts/` 与 `data-model.md` 为准。

```swift
// 感知
protocol PerceptionSource {
    var features: AsyncStream<PerceptionFeatures> { get }
}

struct PerceptionFeatures {
    var blendShapes: [ARFaceAnchor.BlendShapeLocation: Float]
    var lookAt: SIMD3<Float>?
    var isLookingAtScreen: Bool
    var faceDistance: Float?
    var gesture: GestureEvent?
    var timestamp: TimeInterval
}

// 对话：方案 B / C（以及离线模式）各一个实现，上层无感
protocol ConversationEngine {
    var events: AsyncStream<ConversationEvent> { get }
    func start(context: SessionContext) async throws   // 注入人格、长期事实、摘要
    func setListeningGate(_ gate: ListeningGate)       // 正常 / 提高阈值 / 暂停
    func interrupt()
    func stop()
}

enum ConversationEvent {
    case userSpeechStarted, userSpeechEnded
    case userTranscript(String, isFinal: Bool)
    case userEmotion(UserEmotion)          // <user:…>
    case assistantEmotion(EmotionTag)      // <emo:…>
    case assistantAction(ActionTag)        // <act:…>
    case assistantText(String)
    case assistantSpeechStarted, assistantSpeechEnded
    case assistantAudioLevel(Float)        // 口型
}

// 方案 B 内部的可替换组件
protocol RealtimeTextSession {
    func send(_ audio: AudioChunk)
    func finishUserTurn() async throws   // Manual：提交输入并创建回答；空输入 no-op
    func clearInputBuffer() async        // 丢弃未 commit 残音
    var output: AsyncThrowingStream<RealtimeOutput, Error> { get }
}
protocol TTSProvider         { func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> }
protocol VoiceActivityGate   { func process(_ audio: AudioChunk) -> GateDecision }

// 状态机与渲染
protocol EmotionStateMachine {
    func handle(_ features: PerceptionFeatures)
    func handle(_ event: ConversationEvent)
    var poses: AsyncStream<AvatarPose> { get }
}

protocol AvatarRenderer {
    func apply(_ pose: AvatarPose)   // 形象自己的表情权重 + 朝向 + 动作片段
}
```

对应实现：`ARKitPerceptionSource`；`RealtimeTextConversationEngine`（方案 B，组合 `RealtimeTextSession`、`TagParser`、`SentenceSplitter`、`TTSProvider`、`VoiceActivityGate`）/ `RealtimeVoiceConversationEngine`（方案 C）/ `OfflineConversationEngine`；`RuleBasedEmotionStateMachine`；`RealityKitAvatarRenderer`。

云端 URL、Key、鉴权全部收敛在 Session / Provider 实现内部，不散落在业务代码中（为第 10 章的后端代理迁移预留）。

---

## 6. 延迟指标与预算

### 6.1 指标定义

| 指标 | 起点与含义 | 目标 |
|---|---|---|
| **M_feedback** | **本地端点确认 / E-1 `userSpeechEnded`** → 形象首次实际进入 Thinking | < 100 ms，每轮都有（SC-004 口径） |
| **M_answer** | **估算用户实际停止发声**（Energy 闸门 `close edge - 0.80 s`）→ **实质回答**的第一个音节开始播放（不含垫场短句） | M2 测基准；p50 < 1.5 s 是 M4 是否启动的门槛 |
| M_reflex | 用户表情/手势 → 形象开始回应 | 300–800 ms（刻意延迟，见 4.2） |
| M_track | 视线跟随延迟 | < 100 ms |
| M_bargein | 用户插话 → 形象停止发声 | < 300 ms |

> **口径澄清**：在 Manual + 固定 800 ms 本地静音拖尾架构下，**SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking**。`M_feedback` 衡量本地端点确认（E-1）到界面进入 Thinking 的链路反应，而用户实际感知的 ~0.8 s 本地静音拖尾与 close 后指令核查耗时由 `M_answer` 与 `turn_endpoint` 如实暴露。垫场短句不计入 `M_answer`，否则该指标形同虚设。

### 6.2 预算与 M2b 真机实测校准（2026-12-04）

| 环节 | 方案 B（原估算） | 方案 B（M2b 真机实测 p50 / p90） | 方案 C（估算） | 备注 |
|---|---|---|---|---|
| 本地端点拖尾 + 指令核查（`turn_endpoint`） | 约 800 ms | 常态 `800.2 / 801.5 ms` (n=27)；晚间对比 `800.3 / 800.7 ms` (n=28) | 300–600 ms | Manual Energy 主路径含固定 800 ms 静音关闭拖尾，占 `M_answer` > 50%，**非服务端端点** |
| Manual commit（`turn_manual_commit`） | 含网络 commit 耗时 | 常态 `1.8 / 2.7 ms` (n=27)；晚间对比 `2.0 / 5.0 ms` (n=28) | — | 客户端 `finishUserTurn()` 写入返回，非延迟瓶颈 |
| 模型首个输出（`turn_first_text`） | 300–800 ms | 常态 `367.6 / 419.9 ms` (n=27)；晚间对比 `354.7 / 410.8 ms` (n=27) | 300–800 ms | `manualCommitStartedAt → firstTextAt`（含 `turn_manual_commit`） |
| 攒够第一句（`turn_first_sentence`） | 150–400 ms | 常态 `135.8 / 215.4 ms` (n=27)；晚间对比 `157.3 / 207.1 ms` (n=27) | — | 取决于输出速度与首句分句下限（当前 6 字） |
| TTS 首包（`turn_tts_first_chunk`） | 200–500 ms | 常态 `230.2 / 306.8 ms` (n=27)；晚间对比 `207.3 / 363.5 ms` (n=27) | — | 豆包长会话流式情感 TTS |
| **M_answer 合计** | **≈ 1.3–2.5 s** | **常态 `1541.4 / 1700.9 ms` (n=27)；晚间对比 `1532.5 / 1736.3 ms` (n=27)** | **≈ 0.6–1.4 s** | 实测两场 p50 均略超 `1.5 s` 门槛，已触发 T060（另立项优化） |

注：上述实测来自 2026-12-04 iPhone 16 Pro Max / iOS 27.2.1 Release build（Wi-Fi 无代理，Energy / 0.80 s）；晚间对比场（P1）测于 23:00–23:12（未落入严格 20:00–22:00 高峰窗，且场内含 1 次插话致端点/反馈/commit n=28、有效回答 n=27）。各分段分位数并非严格无重叠加总（`turn_first_text` 含 `turn_manual_commit`，且未覆盖 `userStoppedAt → manualCommitStartedAt` 与 `firstAudioChunkAt → firstAudioPlayedAt`），因此分段之和 ≠ `M_answer`。实测印证方案 B 的最大延迟来源是 800 ms 固定本地关闭拖尾（>50%），而非 Manual commit（~2 ms）；后续 T060 优化另行立项评估拖尾收紧与首句切分，并作为 M4 是否启动的判断依据。

---

## 7. 实施顺序

| 阶段 | 内容 | 验收标准 |
|---|---|---|
| **M0** | 开发者账号签名、真机跑通空工程；一次性能力探测 | ① 安装到设备，并走通一次签名到期后的重签（可删除描述文件模拟）；② 打印并记录：`SystemLanguageModel.default.availability`、`SpeechTranscriber.supportedLocales` 是否含 zh-CN、`SpeechDetector` 是否可用、`NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)` 是否非 nil |
| **M1** | 感知层 + 情绪状态机 v0 + 形象渲染 | ① 素材管线打通：一个 52 blendShape 模型在 RealityKit 中可被逐个系数驱动，并能播放动作片段；② 状态机 6 个状态可切换，用户笑时形象以自己的方式回应（非复制）；③ M_track < 100 ms，主观"它在看我，且在回应我" |
| **M2a**（M2 第一周） | 方案 B 厂商能力验证（不接形象，命令行/简单 UI 即可） | ① 至少一个实时/TTS 组合满足 4.3 的三个前提；② 语气测试：同一句话用不同语气说，`<user:…>` 与回答内容有可辨识差异；③ 输出 `<emo>` → TTS 情感映射表；不满足则切到方案 C |
| **M2b** | 对话引擎全链路：两道收音闸门、回声消除、打断、标签解析、分句、情感 TTS、口型 | ① 支架外放连续 10 轮，无一轮把自己的声音当输入，无误打断（✅ N0 12 轮 0/0）；② 播放中插话可打断，M_bargein < 300 ms（✅ N2 10/10，p50 2.2 ms）；③ 电视背景声下 5 分钟不看屏幕，不产生误触发对话（✅ US5 / SC-007 0 次）；④ 产出 M_feedback / M_answer 基准（已产出：N1 M_feedback 108.4 ms 略超 100 ms、P1 23:00–23:12 晚间对比 98.9 ms；M_answer p50 1541.4 / 1532.5 ms > 1.5 s 已触发 T060 另立项） |
| **M3** | 会话记忆 + 离线模式 + 预置短句 +（可选）本地快速指令 | ① 会话注入不超过 4.9 的上限，断线重连后人格与上下文延续；② 断网有兜底（本地指令 + 预置话术 + 系统 TTS）；③ 人格与音色跨轮一致 |
| **M4** | 端侧小脑（条件启动，见 4.10） | 本地命中率 > 60%，命中时 M_answer < 1.0 s |

M1 与 M2 可以并行；M1 不应跳过，它是产品体验的地基。

---

## 8. 成本估算（个人用量）

实时语音模型按音频输入时长/音频 token 计费，单价高于纯文本，但两道收音闸门保证只有说话的部分才上传。

按一天 20 轮、每轮用户说话约 10 s、模型输出 100 字估算，月音频输入约 100 分钟，另加每次会话注入的上下文与 TTS 合成约 6 万字：

| 项 | 月成本量级 |
|---|---|
| 国内实时语音模型（只出文字） | 几元至几十元 |
| 国内情感 TTS | 几元至十几元 |
| OpenAI Realtime | 几十至一百余元 |

**结论：成本不构成决策因素，因此也不是厂商选型标准。** 唯一要防的是"一直听"把环境声持续上传，由 4.4 的闸门解决。

---

## 9. 决议与待验证项

### 9.1 已决议

| 议题 | 结论 |
|---|---|
| 表情识别用 Vision 还是 ARKit | ARKit。Vision 无表情语义字段 |
| 表情 + 手势 + 姿态能否同时 60 fps | 不需要：人脸 60 fps（ARKit），手势 10–15 fps，人体姿态移除，距离用人脸 z 分量 |
| 语音对话架构 | 方案 B（实时语音模型只出文字 + 情感 TTS），方案 C 备选；纯级联听不出语气，不作为主方案 |
| 开始说话的方式 | 免唤醒一直听，由本地人声闸门 + 视线软闸门控制 |
| realtime 轮次提交方式 | 阿里 Qwen-Omni realtime 采用 Manual 模式（`turn_detection = null`），本地闸门 close 后显式 commit + response.create；`server_vad` 因要求持续音频流、与 PV-1 本地闸门冲突而弃用 |
| 语气理解 | 由实时语音模型直接听音频完成，通过 `<user:…>` 回传；不单独做语音情绪识别 |
| 回答的声音 | 同一预置音色 + 按 `<emo:…>` 变化语气；预合成短句同音色 |
| 使用场景 | 支架外放、短聊；回声消除为 M2 第一优先级 |
| ASR 是否引入 Whisper | 不引入；方案 B/C 下不需要独立 ASR，端侧系统识别只用于离线与快速指令 |
| 第一版是否做端侧 LLM | 不做。由 M_answer 指标决定 M4 是否启动 |
| MediaPipe LLM Inference | 移出选型（已向 LiteRT-LM 迁移，且 Foundation Models + MLX 已覆盖） |
| 端侧模型型号 | 推迟至 M4；候选 Qwen3、Gemma 3n（Foundation Models 在本机实测不可用——国行屏蔽，见 9.2 V1） |
| 云端看图 | 不进 MVP；session 封装预留前后摄 |
| 形象定位 | 陪伴而非镜像；引入情绪状态机 |
| 闭集指令 | 方案 B 下由模型输出 `<act:…>`；本地意图匹配只用于离线与可选快速通道 |

### 9.2 待验证项

| # | 问题 | 验证方式 | 时间点 | 失败时的退路 |
|---|---|---|---|---|
| V1 | Foundation Models 在本机/本地区是否可用、是否支持中文 | `SystemLanguageModel.default.availability` + 中文对话试跑 | M0（✅ 已测） | M4 走 MLX；离线意图匹配以关键词 + CreateML 为主，`NLEmbedding` 简体句向量可用但区分度弱，仅作辅助层（v3.4 复核） |
| V2 | `SpeechTranscriber` 是否支持 zh-CN | 打印 `supportedLocales` | M0（✅ 已测） | `SFSpeechRecognizer`（on-device） |
| V3 | `SpeechDetector` 能否独立用作人声闸门、效果如何 | 真机安静/噪音/电视背景下对比误开率 | M2b 实测不可独立运行（需搭配 Transcriber） | 能量阈值 + 过零率（已启用） |
| V4 | 候选厂商实时接口能否只输出文字 | 阿里百炼 realtime 实测：`modalities=["text"]`，意外音频事件 0 | M2a（✅ 已测） | 方案 C |
| V5 | 只出文字时模型是否仍理解语气 | 真人 9 样本两轮；声学优先 instructions 后连续两轮 3/3 组可区分 | M2a（✅ 已测） | 方案 C（直接出语音时语气理解通常更充分）或方案 A |
| V6 | 情感 TTS 是否有同一音色、支持哪些情感参数、是否返回时间戳 | 豆包 TTS 8 情绪实测：同一 voiceID，inline 情绪标签可辨，字级 marks 完整，首包 p50 < 500 ms | M2a（✅ 已测） | 换厂商组合（实时模型与 TTS 分属两家） |
| V7 | 实时接口是否提供用户输入转写事件（用于记忆与离线一致性） | 阿里百炼实测有 transcription delta/completed，9/9 样本命中 | M2a（✅ 已测） | 端侧 `SpeechTranscriber` 并行转写 |
| V8 | 外放下回声消除效果；误打断率 | N0 支架外放连续 12 轮（自问自答 0、误打断 0）+ N2 播放中注视插话 10/10 停播（`M_bargein` p50 `2.2 ms` / p90 `4.7 ms`） | M2b（✅ 已测） | 降低外放音量 / 半双工（无需启用） |
| V9 | 视线软闸门对电视/旁人说话的过滤效果 | US5 / SC-007 真机验收（2026-12-04）：电视背景声下 5 分钟不看屏幕误触发 0 次，12/12 全部通过 | M2b（✅ 已测） | 提高阈值 / M3 评估个人声纹确认（无需启用） |
| V10 | VRM → USDZ 后 52 个 blendShape 与动作能否在 RealityKit 中驱动 | 选一个 Perfect Sync 模型走完整管线 | M1（✅ 已测） | 自建简化模型 / Live2D（无需启用） |
| V11 | `userFaceTrackingEnabled` 下前置人脸追踪的质量与帧率 | 与 `ARFaceTrackingConfiguration` 对比 | 进入看图功能前 | 看图时短暂切换 session |
| V12 | 付费账号 `increased-memory-limit` 的实际可用内存上限（会员已购，前提解决） | 在 Xcode 中添加该能力并签名 | M4 启动时（仅走 MLX 时） | 只用 ≤ 1.7B 模型 |

#### 已完成实测结论摘要

**M0 探测（2026-11-20，001 M0；iPhone 16 Pro Max 国行 CH/A / iOS 27.2）**：

- **V1 ✅ 已测**：`deviceNotEligible`——国行型号硬屏蔽 Apple Intelligence，M0 结论为本机 FM 不可用（退路生效）。
- **V2 ✅ 已测**：zh_CN 支持且资源已安装（zh_TW/zh_HK/zh_CN 均支持，已装 zh_TW、zh_CN）。
- **V3 实测推翻独立用法（2026-12-02）**：虽然 `SpeechDetector` 可构造，但 macOS/iOS 26–27 `Speech.framework` 禁止纯 `SpeechDetector`-only worker（`SpeechAnalyzer(modules: [detector]).prepareToAnalyze(in:)` 直接触发不可捕获 `SIGTRAP`：`Cannot create SpeechDetector-only worker; use with a transcriber module`，且 `bestAvailableAudioFormat(compatibleWith: [detector])` 返回无效 `0 ch, 0 Hz`）。当前已安全阻断独立启动，默认以 `EnergyVoiceGate`（能量 + ZCR）作为主力与回退方案。
- **NLEmbedding 简体句向量**（非 V 表条目，但属 V1 退路依赖项）：**可用**（v3.4 复核推翻 v3.3 的"返回 nil"）。iOS 27.2 上同一进程内首次 `sentenceEmbedding(for:)` 会返回 nil，需重试或改用 `sentenceEmbedding(for:revision:)`。区分度弱：3 组近/远义句只有 2 组排序正确（"我有点难过"离"明天要开会"比离"心情不太好"更近），且近义句距离 0.37–0.49 → 离线意图匹配仍以关键词 + CreateML 为主，embedding 只作辅助层，阈值须实测。`NLContextualEmbedding` 中文模型（512 维）**可用**：进程内首次 `load()` 会失败（`hasAvailableAssets` 同时误报 false），但**不是固定延迟**——先等 300 ms 再首次调用仍 5/5 失败，首次失败后 50–100 ms 重试即成功（5/5）；`requestAssets()` 首次可达 5.5 s，诊断不使用。详见 001 research.md。
- **ARKit 人脸追踪**：`isSupported = true`（预期）。

**M1 实测（2026-11-25–2026-11-27，002 M1；iPhone 16 Pro Max / iOS 27.2）**：

- **V10 ✅ 已测**：52/52 ARKit 形态键与 8/8 动作片段在真机全部验证通过（采用单条 `SkelAnimation` 时间线 + `actions.json` + 运行时 `trimmed` 裁剪、头部 `ModelEntity.jointTransforms` 直驱、PBR 灯光/贴图调优），无需启用自建模型或 Live2D 退路。
- **M1 稳定性（SC-006）✅ 已测**：独立 `ARSession` + 12 Hz Vision 手势 + `RealityView` 连续运行 10 分钟（Release），实测 `avg 59.95 fps`、`max 518.2 MiB`、全程 `nominal` 零升温、`ARSession` 中断 `0` 次。详见 `specs/002-m1-presence/research.md`。

**M2b 实测（2026-12-04，003 M2；iPhone 16 Pro Max / iOS 27.2.1 / Release，Wi-Fi 无代理，默认 `Energy` / `0.80 s`）**：

- **V8 ✅ 已测**：N0 支架外放连续 12 轮对话自问自答 `0` 次、误打断 `0` 次（SC-003 通过）；N2 注视插话 `10/10` 全部成功停播，`M_bargein` p50 `2.2 ms` / p90 `4.7 ms`（SC-006 通过），无需启用半双工退路。
- **V9 ✅ 已测**：沿用 2026-12-04 US5 / SC-007 12/12 真机验收证据，电视背景声下不看屏幕 5 分钟误触发 `0` 次。
- **SC-008 ✅ 已测**：N3 在线待命注视屏幕静默 1 分钟，`已上传音频 = 0 B`（前置与结束后均确认 `已连接` + `Energy` + `关闭（normal）` 非 `paused`/`muted`）。
- **延迟基准与 T060 / SC-004**：N1 常态（n=27）`M_answer` p50 `1541.4 ms` / p90 `1700.9 ms`、`M_feedback` p50 `108.4 ms` / p90 `133.7 ms`；P1 晚间对比场（23:00–23:12，非严格 20:00–22:00 高峰窗，含 1 次插话，有效回答 n=27、端点/反馈/commit n=28）`M_answer` p50 `1532.5 ms` / p90 `1736.3 ms`、`M_feedback` p50 `98.9 ms` / p90 `130.5 ms`。两场 `M_answer` p50 均 > `1500 ms`，已触发 T060（最大瓶颈为 800 ms 本地静音关闭拖尾，Manual commit 仅 `1.8–2.0 ms`），优化另行立项；N1 `M_feedback` 略超 100 ms 线（SC-004 未全面达标，且口径为 E-1 本地端点确认，不代表说完 100 ms 内见 Thinking）。仓库与 `debug/` 全部 6 份产物（含 Debug TTS 探针日志）密钥扫描 `candidate_hits=0`。详见 `specs/003-m2-voice-conversation/research.md`。

---

## 10. 明确不做的事

| 项 | 原因 |
|---|---|
| 把用户表情直接映射到形象（镜像） | 与陪伴定位冲突；视线跟随除外 |
| 唤醒词 / 按住说话 | 已选免唤醒；iOS 无系统唤醒词 API，自研成本高 |
| 纯级联作为主方案 | 听不出语气 |
| 独立的语音情绪识别模型 | 由实时语音模型直接听音频完成 |
| 声音克隆 | 已选预置音色 |
| 说话人确认（声纹） | 首版靠视线软闸门；M3 视误触发情况再评估 |
| 端侧多模态 VLM | 参数量与内存不允许 |
| 人体姿态检测 | 前置摄像头基本只拍到上半身；距离用人脸 z 分量 |
| 端侧情绪分类模型 | 表情用 blendShape 组合规则，语气由云端模型给出 |
| MediaPipe LLM Inference、WhisperKit | 见 9.1 |
| 实时云端视频流理解 | 流量与延迟成本过高 |
| 后台/锁屏常驻 | 系统限制 |
| 主动推送提醒 | 产品定位不需要主动打扰（付费账号已解锁 Push，将来需要时可加） |
| 自建后端代理 | 个人自用无必要；**正式上架前为必须项**，见下方备注 |

> **备注：自建后端代理**
>
> 当前跳过是因为本 App 只有自己一台设备在用，Key 泄露不构成实际风险。但**一旦决定正式上架 App Store（或分发给任何第三方），这件事是 must，不能延期，也不能用"先这样发出去再说"的方式绕过**，理由有三条，且都是不可协商的：
>
> 1. **API Key 必然泄露**：客户端包的字符串可被反编译提取，Key 一旦公开，任何人可用你的额度，成本不可控。
> 2. **平台审核要求**：含生成式 AI 能力的应用需要可追溯的调用链路与内容安全措施，直连第三方 API 通常无法满足审核与备案要求。
> 3. **无法止损**：直连架构下，出问题时只能靠发新版，而审核周期通常以天计；有服务端才能即时关闭入口、限流、封禁。
>
> 迁移成本不高（客户端只需把 base URL 指向自己的域名；实时语音的 WebSocket 需由服务端中转或签发临时令牌），但**必须在架构上预留**：云端调用全部收敛在第 5 章的 Session / Provider 实现内部，届时只需替换实现，不动业务层。

---

## 附录 A：术语

| 术语 | 含义 |
|---|---|
| blendShape | 面部形变系数，ARKit 提供 52 维 |
| 情绪状态机 | 汇总感知与对话事件、决定形象行为的本地规则模块 |
| 实时语音模型 | 通过长连接直接接收音频、流式输出文字和/或语音的云端模型 |
| 方案 B / C | B：实时语音模型只出文字 + 情感 TTS；C：实时语音模型直接出语音 |
| 情感 TTS | 支持按情感参数（开心、温柔等）调整语气的语音合成 |
| 人声闸门 | 本地判断是否有人在说话，决定是否向云端推送音频 |
| 视线软闸门 | 根据用户是否在看屏幕调整人声闸门阈值或暂停收音 |
| server VAD | 实时语音接口在服务端做的端点检测 |
| TTFT | Time To First Token，首字延迟 |
| barge-in | 打断：TTS 播放中用户插话，须立即停播转入收听 |
| jetsam | iOS 内存压力下杀进程的机制 |
| p50 / p90 | 中位数 / 90 分位延迟 |
| Perfect Sync | VRoid 生态中预绑定 52 个 ARKit blendShape 的模型规范 |
| VRM | 基于 glTF 的 3D 虚拟形象格式 |

## 附录 B：修订记录

| 版本 | 主要变更 |
|---|---|
| v1 | 两轮技术咨询合并初稿 |
| v2 | 吸收第一轮研判：ARKit 定案、Q2 算术勘误、人体姿态移除、补 Foundation Models / 回声消除 / 实时语音模型、TTS 统一音色、路由去掉 logprob、引入"陪伴而非镜像" |
| v3 | 重写：情绪状态机独立成节；对话引擎抽象为可替换实现；新增标签契约、会话记忆上限；延迟指标拆为 M_feedback / M_answer，M_answer 1.5 s 改为 M4 门槛；形象素材管线列为 M1 首要风险；能力探测前移到 M0；待验证项统一成表 |
| v3.1 | 明确语音对话需求（免唤醒、听得出语气、预置音色 + 情绪变化、支架外放短聊）。对话架构定为方案 B，C 备选，纯级联降为末位；新增收音两道闸门（4.4）；标签扩展为 `<user>` / `<emo>` / `<act>`，`<emo>` 同时驱动 TTS 情感参数；状态机加入用户语气与口型；会话记忆改为适配实时会话（服务端会话内持有、客户端注入与重建）；M2 拆为 M2a 厂商能力验证与 M2b 全链路；厂商选型条件与待验证项相应更新 |
| v3.2 | 签名约束更新：2026-11-20 真机安装时免费账号 iPhone 注册名额打满（跨项目共享、无法在线删除），购入付费个人会员。签名 7 天改为约一年，`increased-memory-limit` 可用（V12 前提解决），Push 技术障碍消除（产品定位仍不主动推送） |
| v3.3 | M0 能力探测实测回写：V1 国行设备 `deviceNotEligible`（FM 本机不可用，M4 只剩 MLX）；V2 zh_CN 支持+已安装；V3 可构造；NLEmbedding 简体句向量实测 nil → 离线意图匹配降级关键词 + CreateML；ARKit 人脸追踪支持 |
| v3.4 | 复核 NLEmbedding：v3.3 的"返回 nil"是首次调用的系统怪癖（重试或指定 revision 即可加载），简体句向量可用；但区分度弱（3 组中 1 组排序颠倒），离线意图匹配仍以关键词 + CreateML 为主、embedding 降为辅助层；新增 `NLContextualEmbedding` 探测（模型已在设备上；进程早期首次加载失败，延迟约 300 ms 重试即可）；修复文档状态行的表格断裂 |
| v3.5 | 真机 A/B 复核 `NLContextualEmbedding` 的"延迟重试"：首次 `load()` 失败是进程内首次查询触发资源初始化的一次性状态，先等 300 ms 再首次调用仍 5/5 失败；首次失败后 50–100 ms 重试即成功（5/5），无需固定 300 ms。`requestAssets()` 首次实测 5.5 s（可能触发资源检查/下载），诊断不使用；探测器改为 100 ms 退避、2 s 截止。详见 001 research.md |
| v3.6 | 新增 005 语音拍照：在 4.12 注明前置自拍不属于"看图"（不上传、不进模型）；取帧方式待 005 US1 实测后回写 |
| v3.7 | M1（002）收尾实测回写：修复 §9.2 表格断裂；回写 V10 通过与三项实测修正（单条时间线 + `actions.json`、`jointTransforms` 直驱、PBR 调优暂无需 `ShaderGraphMaterial`）；补充 ARKit `_L`/`_R` 键名规范化、手势规则法达标、D5/快速靠近调参、SC-006 10 分钟实测（59.95 fps / 518.2 MiB / 全程 `nominal`）与第 5 章现行契约指引 |
| v3.8 | M2a 主力云端组合实测回写：方案 B 继续成立，但实时模型与 TTS 采用跨厂商组合（阿里百炼 realtime + 火山豆包 TTS）；V4–V7 标记为已测；明确 TTS 不要求与实时模型同厂商；记录细粒度情绪识别仍非高置信分类，angry/happy 等类别可能混淆 |
| v3.9 | M2b 真机链路修订：阿里 realtime 改用 `turn_detection = null` 的 Manual turn commit（本地闸门 800 ms 拖尾关闭后显式 commit/create），Doubao TTS 增加未产出音频前的一次性半死连接安全重试；记录 V3 `SpeechDetector` 独立 worker 系统阻断并维持 `EnergyVoiceGate` 默认方案 |
| v3.10 | M2b 真机完整分场实测回写（2026-12-04）：§6.1 拆清 `M_feedback`（本地端点确认/E-1）与 `M_answer`（估算实际停声）起点并明文注明“SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking”；§6.2 用 N1 常态与 P1 23:00–23:12 晚间对比场实测校准延迟预算（`M_answer` p50 `1541.4 / 1532.5 ms` > 1.5 s 触发 T060 另立项，确认 800 ms 本地拖尾占 >50% 且 Manual commit 仅 ~2 ms）；§9.2 标记 V8（N0+N2）与 V9（US5/SC-007）已测通过并记录 N1 `M_feedback` 108.4 ms 与 N3 0 B 事实 |
