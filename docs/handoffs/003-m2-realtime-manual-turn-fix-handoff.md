# 003 M2 Realtime Manual Turn 修复执行单

- **状态**：已完成（已验收收口）
- **Git 基线**：`main` @ `19e1f9e`（工作区含 Phase 4 与 follow-up 未提交改动）
- **关键基线**：阿里 Qwen-Omni-Realtime WebSocket 官方文档（2026-12-01 查阅）
- **拍板决议摘要**：用户已明确同意按 Manual 模式根修，并在执行单确认中选择“先只修 Manual”。本单只按「Realtime Manual commit/response.create + 转写/尾音修复」写死；视线软闸门接线另开任务，无待折叠分支。

> **红线声明**
> - API Key 只存 Keychain/环境变量；不得写入仓库、日志、测试夹具；禁止读取 `Assets/voice-samples/`、用户 Keychain 或用户私有配置。
> - PV-1 隐私底线：不因本修复改成持续上传环境静音；Manual 模式的意义正是由本地闸门控制上传边界。
> - 未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/*/tasks.md`，不提前更新 `HANDOFF_LEDGER.md` / `CODEBASE_MAP.md`。
> - 本单允许修改原 Phase 4 禁区中的 `RealtimeTextSession.swift` / `BailianRealtimeSession.swift`，这是用户刚拍板的架构性偏差；除此之外不得扩大禁区。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：修复真机上“小瓜说完话不回话”和“用户转写概率缺头/缺尾”的实时轮次链路问题。
- **选择理由**：阿里文档明确 `server_vad` 适用于客户端持续发送音频；本项目 PV-1 闸门只在人声打开时上传，二者架构冲突。Manual 模式由 App 在本地闸门关闭时显式 `input_audio_buffer.commit` + `response.create`，是官方支持且与隐私闸门一致的轮次提交方式。
- **摸底关键发现**：
  1. 真机 TTS probe 显示独立 Doubao 链路健康：connect median 约 194 ms、ready 约 75 ms、first audio 约 224–244 ms；当前“不回话”优先怀疑 realtime 端点/轮次提交，而非 TTS 网络。
  2. 当前 `server_vad` 下本地闸门关闭即停发，且 `.close` 触发块不上传，服务端常拿不到完整 800 ms 静音尾，可能永不自动 commit。
  3. Qwen-Omni 输入转写 partial 官方口径是 `text + stash`；当前解码器优先 `delta` 可能丢前缀。
  4. 48 kHz → 16 kHz 流式重采样器尾部当前没有在一轮结束时 flush，可能丢尾音。

### 2. 已拍板决策

1. **Realtime 轮次提交**
   - **采用（已拍板）**：`turn_detection = null` Manual 模式；本地闸门关闭时自动 commit + response.create。
   - 不采用：继续 `server_vad` 并上传额外真实/合成静音。理由：增加上传、端点慢且仍是绕过式兼容。
2. **视线软闸门**
   - **本单不做（用户已拍板）**：用户补充“注视时宽松些，反之收紧一点”后，在确认项中选择“先只修 Manual”。因此本单不接 `GazeGateDecision`、不改 `AvatarScreen`；该方向留待后续独立任务。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱

| 模块/符号 | 精确位置 | 职责与约束 |
| :--- | :--- | :--- |
| `RealtimeTextSession` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift:24-36` | 当前只有 connect/send/cancelResponse/clearInputBuffer/output/close；需新增 Manual 完成轮次方法 |
| `BailianRealtimeProtocol.makeSessionUpdateFrame` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift:95-124` | 当前 `turn_detection.type=server_vad`；需改为 null |
| `BailianRealtimeSession.send` | `BailianRealtimeSession.swift:520-548` | PCM 转换并按 100 ms 分包发送；commit 前必须 flush converter tail |
| transcription decode | `BailianRealtimeSession.swift:192-204` | 当前 partial 优先 `delta`；Qwen-Omni 应优先 `text + stash` |
| `RealtimeTextConversationEngine.processInputChunk` | `RealtimeTextConversationEngine.swift:500-537` | `.close` 分支当前只本地 end turn，不触发服务端提交 |
| `VoiceGateStateMachine` | `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:70-117` | G-2 满 800 ms 返 `.close`；调用方不上传 close 块是 PV-1 约定，本单不改变 |
| `FakeRealtimeTextSession` | `Realtime/FakeRealtimeTextSession.swift:307-509` | 必须同步实现新协议方法并记录调用/帧，供引擎测试 |

阿里文档事实约束：
- `turn_detection` 设为 `null` 可禁用 VAD，由客户端手动触发响应。
- Manual 模式必须显式发送 `input_audio_buffer.commit`；commit 只创建用户消息，不触发回答；随后发送 `response.create` 才触发模型回答。
- 输入转写在 Manual 模式仍可用；commit 后会按配置转写音频。

### 4. 改动范围表与不做清单

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift` | 修改 | 新增 `finishUserTurn()` 协议方法及注释 |
| `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift` | 修改 | Manual session.update、commit/response.create frame、转写 text+stash 修正、commit 前 PCM tail flush、未提交音频跟踪 |
| `Packages/MiniMateKit/Sources/MMConversation/Realtime/FakeRealtimeTextSession.swift` | 修改 | 实现 `finishUserTurn()`，记录 finish 次数/帧顺序 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 本地闸门 `.close` 时在 connected session 上调用 `finishUserTurn()`；失败只记录脱敏错误并走既有诊断/重连逻辑 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift` | 修改 | session.update turn_detection null、commit/create frame、text+stash 优先测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | 引擎本地 close 触发 finishUserTurn、只在连接时触发、断开/暂停不误触发的确定性测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TTSNetworkProbeTests.swift` | 不应需要修改 | 若因编译协议变化受影响，仅做最小兼容更新 |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift` | 修改（Round 1 后用户批准扩范围） | realtime/tone-suite/record-fixture 在音频发送结束后显式调用 `finishUserTurn()`，使 mm-probe 与 Manual 模式一致 |
| `Packages/MiniMateKit/Tests/MMConversationTests/ProviderInfrastructureTests.swift` | 修改（Round 1 后用户批准扩范围） | 更新/新增 probe Manual 路径与 mock 不假阳性自动回话的确定性测试 |

#### 4.2 明确不做清单

- 不修改 `DoubaoTTSProvider.swift` / `TTSProvider.swift` / TTS 网络探针逻辑。
- 不修改 `Package.swift`、`project.pbxproj`、`RuleBasedEmotionStateMachine.swift`、`SettingsView.swift`、`AvatarScreen.swift`。
- 不上传 `.close` 触发块；不持续上传静音；不降低 PV-1。
- 不在本单实现 TTS prewarm、生产 TTS 连接重试或视线软闸门接线；这些是后续独立问题。
- 不在本单提交、勾选 tasks 或更新 ledger/map；`docs/tech-selection.md` 与相关 spec 文档只在用户验收后的收口阶段更新。

### 5. 精确接口与行为契约

#### 5.1 `RealtimeTextSession.finishUserTurn`

在 `RealtimeTextSession` 增加：

```swift
/// Manual 模式下提交当前未提交输入音频并请求生成回答。
/// 若本轮没有任何已成功 append 的音频，应保持空操作，不得向服务端发送空 commit。
func finishUserTurn() async throws
```

约束：
- `BailianRealtimeSession` 在 connected 状态下：
  1. 先 `pcmConverter.flush()` 并把非空 tail 按与 `send(_:)` 相同的 ≤100 ms 分包规则 append；
  2. 只有本轮确实成功 append 过至少一帧音频（含 tail）才发送 `{"type":"input_audio_buffer.commit"}`；
  3. commit 发送成功后立刻发送 `{"type":"response.create"}`；
  4. commit/response.create 中不得包含 API Key 以外无关鉴权信息；错误继续脱敏。
- `hasUncommittedAudio` 在 `send` 至少成功发出一个 append frame 后置 true；commit 后或 `clearInputBuffer()` 后清 false。
- `clearInputBuffer()` 仍直接 reset converter，不 flush（语义是丢弃）。
- 未连接时可抛 `RealtimeError.notConnected`；引擎应避免在正常断开状态下调用。

#### 5.2 Manual session 配置与帧

- `makeSessionUpdateFrame(instructions:)` 中 `session.turn_detection` 必须为 JSON null（`NSNull()`），不是省略、不是空对象。
- 新增纯 frame builder（internal 或 public 按现有风格）：
  - `makeInputAudioBufferCommitFrame()` → exact type `input_audio_buffer.commit`
  - `makeResponseCreateFrame()` → exact type `response.create`
- 转写 decode：`conversation.item.input_audio_transcription.delta/text` 若存在 `text` 或 `stash` 键，必须用 `text + stash`；只有两者都不存在时才允许 fallback 到 `delta`。final `completed` 仍优先 `transcript` 再 `text`。

#### 5.3 引擎触发时机

在 `processInputChunk` 的 `.close` 分支：
1. 保持现有顺序：更新 gate closed、`endUserSpeechLocally()`（E-1 本地端点）。
2. 若 `connectionState == .connected` 且 `session != nil`，`try await session.finishUserTurn()`。
3. 失败不得崩溃；写入 `lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)` 并发出诊断。若错误意味着连接损坏，可复用既有 output failure/reconnect 逻辑，但不得把一次 commit 失败静默吞掉。
4. paused/muted/stop/reconnect 主动关闭会话路径不得 commit；这些路径是丢弃/隐私保护，不是正常完成用户轮次。
5. 同一 session 的主动丢弃路径（尤其 interrupt 与 route change）必须 `clearInputBuffer()`，避免未 commit 残音污染下一轮。
6. reconnect/connection loss 必须 reset voice gate 并回到 closed；重连后不得在旧 gate open 状态下把无 active turn 的孤儿音频 forward/commit。`finishUserTurnIfConnected` 应仅在仍存在 active turn 时调用，作为防御性边界。


#### 5.4 Round 1 复审后追加契约（用户已批准扩范围）

- `ProbeRunner.executeRealtimeTurn` 在音频与既有 trailing silence 发送完成后、等待 response 前，必须 `try await session.finishUserTurn()`；不得继续依赖 server VAD 自动提交。`silenceMs` 可保留为探测输入尾部时长的兼容选项，但不再是触发回答的机制。
- Fake/mock loopback 必须模拟 Manual 语义：audio 只进入 buffer；`input_audio_buffer.commit` 只完结用户消息/转写；`response.create` 才生成 assistant reply。严禁 trailing silence 自动产生完整回答，否则 probe 与引擎测试会形成假阳性。
- `response.cancel` 不得清空输入 buffer；输入清空只由 clear 帧负责。
- route change 若发生在 gate open/uploading 期间，按主动打断/丢弃处理：清 input buffer、取消 active turn、reset gate；不得留下永久 thinking 且无 response 的轮次。


#### 5.5 Round 2 复审后追加契约（仍在已批准全修范围内）

- `BailianRealtimeSession` 必须为未提交输入建立 discard epoch/generation 或等价线性化机制：`clearInputBuffer()` / `close()` 之后，任何在 clear 前已经开始但尚未完成的 append 不得再把 `hasUncommittedAudio` 置回 true，也不得继续发送同一被丢弃输入 epoch 的后续 append frame。`finishUserTurn()` 若发现输入 epoch 已被 discard，必须按空操作/丢弃处理，不得发 orphan commit。
- engine 在 `connectionState != .connected`（含 `.connecting`、`.reconnecting`、`.lost`）时不得用输入音频打开本地 gate或创建本地 turn；此期间输入只测量/诊断并丢弃。这样 backoff 期间说话不会形成永久 thinking，也不会在 replacement session 上 commit 跨断线残轮。
- 必须用可悬挂/可控完成顺序的 fake 或 transport 测试并发 append-vs-clear，不得只用同步 fake 证明该竞态已修。


#### 5.6 Round 3 复审后追加契约（仍在已批准全修范围内）

- reconnect 的输入丢弃边界必须在第一个 cleanup/close 悬挂点之前生效；不能只等 retry loop 设置 `.reconnecting(attempt:)`。`processInputChunk`、`sendIfAllowed` 与 `finishUserTurnIfConnected` 均应在 `isReconnecting == true` 时拒绝创建/上传/提交输入。
- 更根因的实现应在调度 reconnect task 的同步 actor 片段内就建立输入丢弃边界（例如先设置 `isReconnecting` 再创建 task），避免 output failure 到 reconnect task 实际启动之间的调度窗口。
- 必须有确定性测试覆盖 reconnect cleanup/close 悬挂过渡期注入人声：不得开 gate、不得创建 turn、不得向旧 session append/commit。

### 6. 原子化施工步骤

1. **协议与 Bailian Manual 基础**
   - 修改 `RealtimeTextSession` / `BailianRealtimeSession` / `FakeRealtimeTextSession`。
   - 最小验证：`swift test --disable-sandbox --filter RealtimeDecodingTests`
2. **引擎 close → finishUserTurn**
   - 修改 `RealtimeTextConversationEngine` 与 fake/test。
   - 最小验证：`swift test --disable-sandbox --filter RealtimeTextConversationEngine`
3. **Round 1 返工：ProbeRunner + Fake Manual 语义 + discard/reconnect 生命周期**
   - 修改 `ProbeRunner`、fake loopback、engine interrupt/route/reconnect 边界与测试。
4. **全量门禁与独立 review-loop**。

### 7. 测试矩阵与门禁

#### 7.1 必须新增/调整的确定性测试

| 目标测试文件 | 类别 | 场景 | 强断言底线 |
| :--- | :--- | :--- | :--- |
| `RealtimeDecodingTests.swift` | 正例 | session.update | JSON 中 `turn_detection` 存在且为 NSNull；modalities 仍 `["text"]` |
| `RealtimeDecodingTests.swift` | 正例 | transcription partial | 有 `text/stash` 时输出精确 `text+stash`；即使有 `delta` 也不优先 delta |
| `RealtimeDecodingTests.swift` | 正例 | commit/create | Bailian finishUserTurn outbound 顺序含 append tail（如有）→ commit → response.create |
| `RealtimeDecodingTests.swift` | 边界 | 空音频 finish | 未 append 任何音频时 outbound 无 commit/response.create |
| `RealtimeDecodingTests.swift` | 正例 | PCM tail | 48 kHz 输入最后一轮 finish 时 tail 被 flush 并 append 在 commit 前 |
| `RealtimeTextEngineTests.swift` | 正例 | 本地 gate close | close 后 fake `finishUserTurn` 恰好调用 1 次，且 turn 进入 thinking |
| `RealtimeTextEngineTests.swift` | 异常/边界 | disconnected/paused | 无 connected session 或 paused/muted 关闭时不调用/不发送 commit |
| `ProviderInfrastructureTests.swift` | 正例/防假阳性 | mock probe Manual | 不 finish 时不得自动完整回话；finish 后 commit→response.create 恰好一轮回答 |
| `RealtimeTextEngineTests.swift` | 异常/边界 | interrupt/route clear | gate open 未 commit 音频在 interrupt/route change 后 clear，下一轮不被残音污染 |
| `RealtimeTextEngineTests.swift` | 异常/边界 | reconnect while open/backoff speech | connection loss 后 gate reset；重连/backoff 期间继续说话不创建本地 turn、不产生无 active turn 的孤儿 commit |
| `RealtimeTextEngineTests.swift` | 并发边界 | reconnect cleanup 悬挂过渡 | output failure 已触发 reconnect 但 cleanup/close 尚未完成时注入人声；不开 gate、不建 turn、不向旧 session append/commit |
| `RealtimeDecodingTests.swift` / engine 测试 | 并发反例 | hanging append vs clear | append send 悬挂期间 clear；append completion 后到也不得恢复 `hasUncommittedAudio` 或产生空 commit |
| 既有全套 | 兼容回归 | PV-1 / interrupt / reconnect | 既有 259 tests 不许退化；尤其 PV-1 连续静音零上传仍通过 |

#### 7.2 完整门禁命令

```bash
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
git diff --check
grep -rnE "sk-[A-Za-z0-9_-]{8,}|Bearer [A-Za-z0-9._-]{10,}" App/ Packages/MiniMateKit/Sources/ Packages/MiniMateKit/Tests/ || true
git status
```

### 8. 验收后的文档收口要求（用户已明确要求）

用户明确说“vad模式和manual模式的技术选型，在这个问题解决后请把它记录到文档”。验收确认后收口时必须：
- 更新 `docs/tech-selection.md`：记录 `server_vad` 适合持续音频流、与 PV-1 本地闸门冲突；本项目改用 Manual 模式，由本地闸门显式 commit + response.create。
- 更新 `specs/003-m2-voice-conversation/contracts/realtime-session.md` 厂商附录与行为约定：加入 Manual 模式、`finishUserTurn`、commit/response.create、text+stash 转写口径。
- 按需更新 `specs/003-m2-voice-conversation/research.md` / `data-model.md` / `tasks.md`（任务勾选仍须等用户明确验收）。
- `CODEBASE_MAP.md` 补充 realtime Manual 提交流程；`HANDOFF_LEDGER.md` 记录本轮陷阱。

### 9. 实施方偏差止损规则

- **可自决微调**：内部私有变量名、辅助函数拆分、测试 helper 组织、comments/format。
- **必须立即停工上报**：
  1. `turn_detection=null` 或 commit/response.create 与现有录制夹具/厂商文档事实冲突；
  2. 需要改 §4.1 之外文件（尤其 Doubao TTS、Package、Xcode project、Settings、情绪状态机）；
  3. 需要放宽 PV-1、持续上传静音或上传 `.close` 触发块；
  4. 需要删除/放宽既有测试断言；
  5. 发现 SpeechDetector/AVAudioEngine/厂商行为的新阻断。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

### Round 1（需修改 → 已返工）

阻断项：
1. `ProbeRunner` realtime/tone-suite/record-fixture 仍按 server VAD 等待回答，未调用 `finishUserTurn()`。
2. Fake/Mock loopback 仍 trailing silence 自动完整回话，造成 probe/引擎测试假阳性或重复回复。
3. interrupt/route-change 等同 session 丢弃路径未 clear 未 commit 输入，残音可能污染下一轮。
4. reconnect 发生在 gate open 时可能在新 session commit 无 active turn 的孤儿音频。

处置：用户批准扩大范围，一次性修复 ProbeRunner、Fake/Mock、engine discard/reconnect 生命周期；返工后全量 270/270 tests 通过。

### Round 2（需修改 → 已返工）

阻断项：
1. interrupt/route 的 clear 未与 in-flight audio append 建立线性化点，迟到 completion 可能恢复 `hasUncommittedAudio` 并造成空 commit。
2. reconnect backoff 期间输入仍可重新打开本地 gate/创建 turn，导致永久 thinking 或跨断线残轮。

处置：新增 outbound FIFO 串行化与 input epoch 丢弃代际；非 connected/session 缺失时输入不进入 gate；新增可悬挂 append-vs-clear 与 backoff speech 确定性测试；返工后全量 272/272 tests 通过。

### Round 3（需修改 → 已返工）

阻断项：
1. `.connected → .reconnecting` 过渡窗口内，cleanup/close 悬挂时输入仍可依旧 `.connected` 状态重新开 gate/建 turn/向旧 session append。

处置：统一 reconnect 调度入口，在 child task 创建前的同步 actor 片段内建立 `isReconnecting` 输入丢弃边界；输入、上传、finish 三处均拒绝 reconnect 期间操作；新增 close 悬挂过渡窗口确定性测试；返工后全量 273/273 tests 通过。

### Round 4（通过）

独立 reviewer 精确增量复审结论：**通过，阻断项清零**。确认：
- reconnect 输入边界在调度同步片段内建立，cleanup/close/backoff/success 路径语义一致；
- 新增过渡窗口测试精确命中 `.connected + isReconnecting + close 悬挂`，不是假阳性；
- 未发现新的跨模块回归或 PV-1 回退；
- 独立复跑全量 **273/273 tests passed**，MMAudio/MMConversation iOS build 与 App simulator build 均 `BUILD SUCCEEDED`，`git diff --check` clean，secret grep 无匹配。

剩余非阻断建议：
1. reconnect 因 pause/system interruption 早退时 diagnostics 的 connectionState 可进一步规范化。
2. 极端自定义 session close 永久悬挂时理论上仍可能影响 reconnect 清理；生产 URLSession close 当前不构成阻断。
3. public API 层面的多帧 append 与并发 finish 原子性可在后续契约中进一步明确；当前 engine/probe 调用路径串行安全。
4. ProbeRunner finish 尚未纳入 response timeout 总 deadline；`inputDiscardDepth` 可做 defer 风格 hardening。
