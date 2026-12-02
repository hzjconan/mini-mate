# 003 M2 Doubao TTS 半死连接安全重试执行单

- **状态**：已完成（已验收收口）
- **Git 基线**：`main` @ `19e1f9e`（工作区含 Phase 4、Manual realtime 修复等未提交改动）
- **触发证据**：真机 Debug 面板出现 `synthesisFailed("doubao-tts transport failure: ... Socket is not connected ...")`；同一会话前期对话已可用，说明长连接在闲置/使用一段时间后可能半死。
- **拍板决议摘要**：用户确认按推荐项 **1A + 2A** 实施：为 Doubao TTS 加「无音频产出前的一次性安全重试」，避免半死连接导致整句被 skipped；暂不引入 prewarm/idle reset/ping，不引入第三方依赖、不改实时对话 Manual 逻辑。追加已确认的 UI 调整：语音状态胶囊从顶部挪到底部，并仅在调试面板开关打开时显示；开关为会话内状态、默认关闭、不跨启动持久化。

> **红线声明**
> - API Key 只存 Keychain/环境变量；不得写入仓库、日志、测试夹具；禁止读取 `Assets/voice-samples/`、用户 Keychain 或用户私有配置。
> - 未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/*/tasks.md`，不提前更新 `HANDOFF_LEDGER.md` / `CODEBASE_MAP.md`。
> - 本单允许修改原 Phase 4 禁区 `DoubaoTTSProvider.swift`，这是用户针对 TTS 半死连接问题明确批准的范围；不得因此扩大修改其他禁区。
> - 工作区已有大量未提交改动；严禁还原、覆盖或顺手重构无关文件。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：修复 Doubao TTS 长连接半死后，当前句子直接 `synthesisFailed/skipped` 的问题。
- **选择理由**：真机错误 `Socket is not connected` 是典型半死 WebSocket 复用失败。当前 `DoubaoTTSSessionCoordinator` 只在失败后为下一句重置连接，不重试当前句，因此用户可能丢一句语音并在调试面板看到错误。
- **摸底关键发现**：
  1. `ensureReadyConnection` 对 `connection != nil && sessionReady` 直接复用，无法提前发现半死 socket（`DoubaoTTSProvider.swift`）。
  2. `perform` 中 transport failure 会通过 `mapStreamingError` 终结当前 stream；随后只 conservative reset connection，下一句才重连。
  3. 若失败发生在任何音频 chunk 产出前，重试整句不会导致用户听到重复音频，因此可以安全重试一次。
  4. 若已经产出音频，不能重试整句，否则会重复播报；仍应保留当前失败/跳过语义。

### 2. 用户拍板决议（已冻结）

1. **TTS 重试策略：1A**。仅在当前 job 尚未向 stream 产出任何音频 chunk 时，对 retryable transport failure/closed 重试一次；response timeout 只在复用既有 ready connection 时重试一次。鉴权/HTTP 4xx/服务端明确错误/协议 malformed/cancel 不重试。
2. **半死连接预防：2A**。本单只做安全重试；prewarm、idle reset、WebSocket ping 留待根据真机频率另开任务。
3. **语音状态胶囊 UI：按用户追加要求实施**。将形象页顶部“待机监听 / 正在收音 / 连接中 / 重连中 / 网络不太好”等语音状态胶囊挪到底部；在调试面板增加开关，只有开关打开时才显示。开关默认关闭，作为会话内调试状态处理，不跨 App 启动持久化。

---

## 下篇：面向实施方的零歧义施工图（按推荐项 1A + 2A）

### 3. 现状锚点与环境陷阱

| 模块/符号 | 精确位置 | 职责与约束 |
| :--- | :--- | :--- |
| `DoubaoTTSSessionCoordinator` | `Packages/MiniMateKit/Sources/MMConversation/TTS/DoubaoTTSProvider.swift` 约 746–1423 | actor 持有长连接、FIFO job、watchdog、alignment barrier |
| `ensureReadyConnection` | 同文件约 897–973 | `connection != nil && sessionReady` 时直接复用；无法探测半死 socket |
| `perform(_ job:)` | 同文件约 1138–1400 | 每个 batch 的发送、接收、alignment barrier、错误终结与 reset 都在这里 |
| response timeout watchdog | 同文件约 978–1020 | timeout 后关闭连接，当前 job 以 response timeout 失败 |
| alignment grace watchdog | 同文件约 1022–1136 | alignment 不完整时保守废弃连接；不得错误重试导致重复播报 |
| `DoubaoTTSProvider.synthesize` | 同文件约 1540–1593 | stream/registry/enqueue 入口；本单尽量不改外层 API |
| TTS 测试 helper | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift` 约 1–520 与 1680–2050 | `ScriptedWebSocketTransport`、内部 provider init、timeout/alignment 测试均在此 |
| `RealtimeTextConversationEngine` TTS 错误处理 | `RealtimeTextConversationEngine.swift` 约 880–1045 | 当前 TTS stream throw 会 `recordSkippedSentence`，错误出现在调试面板 |
| `AvatarScene.showConversationOverlay` | `App/MiniMate/Screens/AvatarScreen.swift` 约 47–50 | 既有调试开关均为会话内状态、默认关闭；新增语音状态胶囊开关应沿用该模式 |
| 形象页顶部 overlay | `App/MiniMate/Screens/AvatarScreen.swift` 约 1481–1554 | 当前语音状态胶囊与感知错误、镜像检测、稳定性胶囊同在顶部；本单只移动语音状态胶囊，不移动其他调试/错误提示 |
| 形象页底部 overlay | `App/MiniMate/Screens/AvatarScreen.swift` 约 1592–1599 | 现有 `ConversationDebugOverlay` 位于底部且 `.padding(.bottom, 72)`；语音状态胶囊可放在更靠底部的中心位置 |
| 语音状态文案/颜色 | `App/MiniMate/Screens/AvatarScreen.swift` 约 1603–1634 | `conversationCapsuleText` / `conversationCapsuleColor` 语义保持不变 |
| 调试面板语音对话分区 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` 约 287–302 | 新增“主界面语音状态胶囊”开关的最自然位置 |

关键行为约束：
- Doubao 长连接 FIFO 一次只能处理一批 text；retry 必须保持在同一 job 内，不得让后续 job 插队。
- 已完成 batch 的正常复用仍要求完整 alignment coverage + 至少两个 flushed final；本单不得削弱该 barrier。
- cancellation / user interrupt 不得被 retry 重新激活。
- 语音状态胶囊只改变展示位置与显隐，不改变对话状态机、连接状态或调试面板既有诊断数据。

### 4. 文件改动表与不做清单

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMConversation/TTS/DoubaoTTSProvider.swift` | 修改 | 在 coordinator job 内实现一次性安全重试、retryable error 分类、无音频产出追踪、必要的状态/看门狗清理 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift` | 修改 | 增加 retry 正例/反例/不重复音频/不 retry 非网络错误/不 retry cancel 的确定性测试；按需扩展 scripted transport |
| `Packages/MiniMateKit/Tests/MMConversationTests/TTSNetworkProbeTests.swift` | 不应需要修改 | 仅在编译受影响时做最小兼容更新 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | 新增 `showConversationStatusCapsule` 会话内开关状态；把语音状态胶囊从顶部 overlay 移到底部 overlay；其他顶部提示保持不动 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | 在“语音对话（M2）”分区新增“主界面语音状态胶囊”开关 |

#### 4.2 明确不做清单

- 不修改 `RealtimeTextSession` / `BailianRealtimeSession` / Manual realtime 逻辑。
- 不修改 `Package.swift`、`project.pbxproj`、`SettingsView.swift`、`RuleBasedEmotionStateMachine.swift`。
- 不移动感知错误、镜像检测、稳定性测试、动作预览或既有底部 `ConversationDebugOverlay`；不为它们新增显隐开关。
- 不把语音状态胶囊开关持久化到 `UserDefaults` / `AppStorage`；本单按既有调试开关惯例仅保留会话内状态。
- 不实现 TTS prewarm、idle reset、WebSocket ping、跨句并发或改 TTS 协议。
- 不降低 alignment coverage + double flushed final barrier。
- 不在本单提交、勾选 tasks 或更新 ledger/map/tech-selection。

### 5. 精确接口与行为契约

#### 5.1 一次性安全重试总规则

在 `DoubaoTTSSessionCoordinator.perform` 内部实现 retry，不改变 `TTSProvider.synthesize` 对外签名：

1. 每个 `QueuedDoubaoTTSJob` 最多自动重试 **1 次**（总尝试次数最多 2 次）。
2. retry 必须发生在同一 job 内、同一 FIFO 位置；后续 queued job 不得插队。
3. 只有同时满足以下条件才允许 retry：
   - 当前 stream 仍 active；
   - 这是第 0 次失败；
   - 当前尝试尚未成功 `registry.yield` 任何含音频样本的 chunk；
   - 错误属于 §5.2 的 retryable 类别。
4. retry 前必须：
   - 保守 reset/废弃当前 connection（若尚未被 watchdog reset）；
   - 停止/重挂当前 job 相关 response/alignment watchdog，避免旧 watchdog 误杀新尝试；
   - 使用全新 connect+init 建立第二次尝试；
   - 重新发送完整 text + double flush。
5. 第二次尝试失败时，按现有错误路径终结 stream；不得无限 retry。
6. 若第一次错误前已经产出任何音频样本，不得 retry；按现有逻辑失败/ skipped，避免重复播报。

#### 5.2 retryable 分类

允许 retry：
- `WebSocketTransportError.transportFailure`（包括真机 `Socket is not connected` 类错误）；
- `WebSocketTransportError.connectionClosed`；
- response timeout **仅当本次尝试使用的是复用的既有 ready connection**，且尚未产出音频。新连接首次 response timeout 不 retry，避免服务端故障时把 10 s 放大成约 20 s。

禁止 retry：
- `CancellationError` / `TTSError.cancelled`；
- HTTP handshake failure（尤其 401/403/429/其他 HTTP rejected）；
- 上游 server error frame；
- malformed protocol frame；
- alignment grace 路径（该路径已有保守完成/废弃语义，且通常已产出音频）；
- 任何已产出音频后的错误。

#### 5.3 复用连接判定

在调用 `ensureReadyConnection` 前记录：

```swift
let startedWithReusedConnection = (connection != nil && sessionReady)
```

该值只用于 response-timeout retry 判定；不得改变 ensureReadyConnection 正常连接/init 逻辑。

#### 5.4 语音状态胶囊 UI 契约

1. 在 `AvatarScene` 中新增会话内可观察状态：

```swift
/// 调试选项：主界面底部语音状态胶囊，默认关闭。
var showConversationStatusCapsule: Bool = false
```

2. `AvatarScreen` 顶部 overlay 中不再渲染语音状态胶囊；感知错误、镜像检测、稳定性测试等其他顶部内容保持原位置与原逻辑。
3. 在底部新增居中语音状态胶囊，显隐条件必须是：

```swift
scene.showConversationStatusCapsule &&
    (scene.isConversationRunning || scene.conversationStatusMessage != nil)
```

4. 底部胶囊复用现有 `conversationCapsuleText` / `conversationCapsuleColor` 与 accessibility label，不改变文案、颜色或状态判断。建议提取私有 `conversationStatusCapsule` view helper，避免复制圆形点 + 文案 + material capsule 结构。
5. 底部胶囊建议 `.padding(.bottom, 18)`（可在 12–24 pt 内微调），避免压住 Home indicator；不得遮挡右下角调试入口或左下角动作预览胶囊。既有 `ConversationDebugOverlay` 仍保持 `.padding(.bottom, 72)`，两者垂直错开。
6. `AvatarDebugPanel` 的“语音对话（M2）”分区新增：

```swift
Toggle(
    "主界面语音状态胶囊",
    isOn: Binding(
        get: { scene.showConversationStatusCapsule },
        set: { scene.showConversationStatusCapsule = $0 }
    )
)
```

7. 开关默认关闭；返回/进入调试页不重置；App 重启后恢复默认关闭。不要持久化。

#### 5.5 实现形态建议（非强制但优先）

优先通过在 `perform` 内增加私有 `retryCount` 参数或等价值语义实现一次性递归/循环重试；不要改 public API。无论采用循环还是递归，必须满足：

- 每次尝试都有独立的 byte aligner、pending marks、alignment coverage、final count、runtime watchdog state；
- 外层 `defer` 不得误停 retry 后新尝试仍在使用的 watchdog；
- 如果 retry 分支把 stream 交给下一次尝试，当前尝试不得重复 `registry.finish`；
- cancel/reset generation 与 `performEpoch == connectionEpoch` 的既有保护不得削弱。

### 6. 原子化施工步骤

1. **实现 retry 分类与无音频追踪**
   - 修改 `DoubaoTTSProvider.swift`。
   - 最小验证：`swift test --disable-sandbox --filter DoubaoTTS`（若过滤名无匹配，用 `RealtimeDecodingTests`）。
2. **补 scripted/failing transport 确定性测试**
   - 修改 `RealtimeDecodingTests.swift`。
   - 最小验证：`swift test --disable-sandbox --filter RealtimeDecodingTests`。
3. **实现语音状态胶囊 UI**
   - 修改 `AvatarScreen.swift` 与 `AvatarDebugPanel.swift`。
   - 最小验证：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`。
4. **全量门禁与独立 review-loop**。

### 7. 测试矩阵与门禁

#### 7.1 必须新增/调整的确定性测试

| 目标测试文件 | 类别 | 场景 | 强断言底线 |
| :--- | :--- | :--- | :--- |
| `RealtimeDecodingTests.swift` | 正例 | reused ready connection 第一批 text send 即 transportFailure | 同一 stream 自动第二次 connect+init 并成功产出音频；`connectCount == 2`；第一连接 close/reset；stream 无 error |
| `RealtimeDecodingTests.swift` | 正例 | reused connection response timeout 且无音频 | 自动 retry 一次并复用第二连接成功；原句只产出一次音频 |
| `RealtimeDecodingTests.swift` | 边界 | 第二次尝试仍 transport failure | stream 最终 throw synthesisFailed；恰好 2 次 connect，不发生第 3 次 |
| `RealtimeDecodingTests.swift` | 反例 | 已产出音频后 connectionClosed/transportFailure | 不 retry；`connectCount == 1`；stream 失败，避免重复播报 |
| `RealtimeDecodingTests.swift` | 反例 | HTTP 401/403/429 或 server error/malformed/cancel | 不 retry；错误语义不被吞掉 |
| `RealtimeDecodingTests.swift` | 兼容回归 | 新连接首次 response timeout | 不 retry；现有 timeout 语义保持；下一 job 仍可重连（既有测试可保留/微调） |
| `RealtimeDecodingTests.swift` | 兼容回归 | alignment grace / double flush barrier | 既有 alignment tests 全绿，不降低 coverage 断言 |
| 既有全套 | 兼容回归 | FIFO/cancel/reuse | 全量测试不许退化 |
| App 真机/模拟器手测 | UI 正例 | 开关关闭 | 形象页顶部和底部均不显示“待机监听/正在收音”等语音状态胶囊；感知错误、镜像检测、稳定性胶囊位置不受影响 |
| App 真机/模拟器手测 | UI 正例 | 开关打开且对话运行 | 语音状态胶囊只出现在底部居中，文案/颜色与连接/闸门状态一致；顶部不再出现该胶囊 |
| App 真机/模拟器手测 | UI 边界 | 开关打开但对话未运行且无 status message | 不显示语音状态胶囊；若显示“未配置语音/麦克风未授权”，必须符合既有 `conversationStatusMessage != nil` 条件 |
| App 真机/模拟器手测 | UI 会话状态 | App 重启 | 开关恢复关闭；不做持久化 |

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

### 8. 验收后的收口要求

用户明确确认验收后：
- `CODEBASE_MAP.md` 补充 Doubao TTS 半死连接 retry 行为，以及语音状态胶囊改为调试开关控制、底部显示的 UI 入口；
- `HANDOFF_LEDGER.md` 记录“长连接 reuse 前无法探活；无音频前一次性重试是当前安全边界”；并记录“形象页语音状态胶囊属于调试 UI，默认关闭且会话内生效”；
- 若该行为影响 `specs/003-m2-voice-conversation` 中 TTS 契约/验收，可在收口阶段同步更新；
- 本单与 Manual realtime 收口可合并提交，也可以在用户批准后分开提交。

### 9. 实施方偏差止损规则

- **可自决微调**：retry 循环/递归私有实现形态、helper 命名、测试 helper 组织。
- **必须立即停工上报**：
  1. 需要修改 §4.1 之外文件（尤其 engine/realtime/TTS probe production 文件、Package、Xcode project）；
  2. 为满足测试需要削弱 alignment barrier、删除既有断言或放宽错误语义；
  3. 发现 retry 可能重复播报已产出音频；
  4. 发现 Doubao 协议/测试 transport 不支持所需确定性故障注入；
  5. 需要引入第三方依赖或真实云服务验证。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

### Round 1（独立只读复审）— 通过

- **复审通道**：隔离 `subagent_general` reviewer；继承当前会话可用模型，未手动升/降档。
- **送审快照**：`T_CUR=ef6b134f5461526c95ca33cb24776ee80a940f44`；复审后重算快照、status hash 与 cached hash 均一致，确认 reviewer 零修改。
- **结论**：通过，阻断项 = 0，无需进入 Round 2。
- **独立复验证据**：
  - `swift test --filter RealtimeDecodingTests`：45/45 passed，exit 0；
  - 全量 `swift test --disable-sandbox`：7 个 target 合计 281/281 tests passed；
  - `MMAudio` iOS build、`MMConversation` iOS build、App iOS Simulator build 均 `BUILD SUCCEEDED`；
  - `git diff --check` exit 0；密钥扫描无匹配。
- **重点核验结论**：
  - retry 封闭在 `DoubaoTTSSessionCoordinator` FIFO job 内，后续 job 不插队；最多 2 次尝试；
  - retry 仅在未 yield 音频样本前发生；`didEmitAudioSamples` 不被 alignment、空 chunk 或 metadata-only chunk 误置位；
  - response timeout retry 严格限定 reused ready connection；fresh timeout 不 retry；
  - HTTP rejected/server error/malformed/cancel/alignment grace 均不 retry；
  - epoch/watchdog/reset/cancel 竞态有确定性测试覆盖；cancel-during-retry-close 不会重连；
  - UI 开关默认关闭、会话内、不持久化；顶部胶囊已移除，底部显隐条件、padding、accessibility label 与既有文案/颜色语义符合契约。
- **非阻断建议**：
  1. server-error 不重试测试目前依赖隐式反证，后续可补显式 `connectCount == 1` 断言；
  2. retry 递归会保留第一次尝试的局部状态至第二次结束，内存影响可忽略；
  3. 超时测试仍沿用 50ms 真实睡眠，属于既有低概率 CI 假阳性窗口；
  4. Map/Ledger 未更新属验收前预期。
