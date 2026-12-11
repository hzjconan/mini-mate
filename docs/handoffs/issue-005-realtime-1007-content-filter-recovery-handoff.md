# Task Handoff: 修复 Realtime `1007` 内容审核断连后小瓜失联（无法再回应）

- **状态**：已收口并提交（2026-12-10，已采纳方案 `1A + 2A`，真机复测未再复现失联）
- **关联问题**：真机测试 `012-memory-retention-portability` 期间复现两例服务端断连：
  - `network(underlying: "connectionClosed(code: 1007, reason: \"Input data may contain inappropriate content.\")")`
  - `network(underlying: "connectionClosed(code: 1007, reason: \"Output data may contain inappropriate content.\")")`
  - 现象：错误出现后，调试面板显示 `连接状态: 已连接`、`闸门状态: 关闭 (normal)`、`已上传音频` 持续增长，但小瓜对后续说话完全无回应。
- **基线**：`main @ b90eaec`
- **工作流**：`task-handoff`（方案确认）→ `task-implement`（TDD）→ `task-review-loop`（独立复审）→ 真机验收 → 收口。

---

## 1. 根因定位（已逐行核实代码）

问题与 `012` 改动无关，是 `MMConversation` 既有重连与记忆刷新闭环中的**记忆上下文投毒死循环（Context Poisoning Loop）**，叠加错误分类缺失导致：

1. **协议层未区分 `1007` 内容审核断连**：
   - `WebSocketTransport.swift:103,155` 在服务端以 Close Code `1007` 断开时抛出 `WebSocketTransportError.connectionClosed(code: 1007, reason: ...)`。
   - `BailianRealtimeSession.swift:1255-1293`（`finishAfterReceiveError`）仅将 `1000` 视为正常关闭，其余全部映射为 `RealtimeError.network(underlying: ...)`。
2. **断连时把触发 `1007` 的敏感轮次持久化进了 `MemoryStore`**：
   - `RealtimeTextConversationEngine.swift:4610-4624`（`handleOutputStreamFailure`）在收到流失败时，立即调用 `finishRecordingTurn(turnID, interrupted: true)`。
   - 只要本轮已收到部分/最终用户转写（`!userText.isEmpty`，对应 `Input data...` 截图）或模型已吐出部分文字（`!assistantText.isEmpty || hasAssistantResponse`，对应 `Output data...` 截图），该轮就会被写入 `TurnRecorder` 并提交到 `MemoryStore`。
3. **自动重连立即把“投毒轮次”重新注入新会话的 `instructions`**：
   - `performReconnectLoop`（`RealtimeTextConversationEngine.swift:4712-4726`）在重建连接前调用 `refreshMemoryContext(sessionID: logicalSessionID, reason: .reconnect)`。
   - `AppComposition.swift:795-822` 先 `recorder.flush()`（把刚触发 `1007` 的轮次落库），再做 `rolling` 整理，最后调用 `buildMemoryContext(persona:, currentSessionID:)` 把包含该轮的 `recentTurns`（及可能的 `rolling` 摘要）塞回 `context.extraInstructions`。
   - 新 WebSocket 握手（`session.update`）通常仍会返回 `session.updated`，因此 UI 显示 `连接状态: 已连接`。
4. **后续每次说话立即再次触发 `1007` → 500 ms 静默重连死循环**：
   - 用户再次开口 → 闸门打开上传音频 → 闸门关闭 `finishUserTurn()` 发 `commit + response.create` → 服务端校验含投毒 `instructions` 的上下文 → 立刻再以 `1007` 断连 → 引擎 500 ms 后静默重连回 `已连接`，`lastErrorMessage` 一直停留在橙色 `1007` → 用户体感就是“明明显示已连接，但小瓜再也不回应说话”。

---

## 2. 修复方案与关键设计决策

### 核心修复（零外部行为破坏、不改 `MemoryModels.swift` / SwiftData Schema）

1. **协议与错误分类（`RealtimeTextSession.swift` + `BailianRealtimeSession.swift`）**：
   - `RealtimeError` 新增 `case contentFiltered(reason: String)`。
   - `BailianRealtimeSession` 在 `finishAfterReceiveError` 与 `mapTransportError` 中，将 `WebSocketTransportError.connectionClosed(code: 1007, reason: ...)` 映射为 `.contentFiltered(reason: sanitizedReason)`（严格走 `SecretRedactor` 脱敏，不泄露敏感凭据）。
   - `RealtimeTextConversationEngine` 中：
     - `isConnectionCompromised(.contentFiltered)` 返回 `true`（服务端已断开连接，必须重连）；
     - `isNonRetryable(.contentFiltered)` 返回 `false`（允许自动重连恢复）。

2. **阻断“敏感轮次”入库（第一道防线，`RealtimeTextConversationEngine.swift`）**：
   - `handleOutputStreamFailure` 与 `cleanupTurnAfterConnectionLoss` 在错误为 `.contentFiltered` 时，**直接丢弃** `recordingTurns.removeValue(forKey: turnID)`，**禁止**调用 `finishRecordingTurn(turnID, interrupted: true)`。
   - 如此触发 `1007` 的当前轮次既不会落入 `MemoryStore`，也不会在重连时被 `recentTurns` / `rolling` 重新注入。

3. **连续 `1007` 熔断降级（第二道防线，`RealtimeTextConversationEngine.swift`）**：
   - 维护 `consecutiveContentFilterCount: Int`（每次常规云端轮次正常完成 `finishTurnPlayback` 或 `start()`/`stop()` 时归零）。
   - **第 1 次** `.contentFiltered`：丢弃本轮录制，保留正常记忆上下文重连。
   - **连续第 2 次及以上** `.contentFiltered`（或 `establishConnectedSession()` 握手阶段直接遭遇 `.contentFiltered`）：说明已有历史上下文（如更早轮次 / rolling 摘要 / 已有记忆）触发了服务端风控，本次重连跳过 `refreshMemoryContext` 并临时置 `context?.extraInstructions = nil`（回退纯 `persona` 指令），100% 打破死循环让小瓜立刻恢复响应。

4. **诊断信息自愈（可选，待决策）**：
   - 正常云端轮次成功收到并完成答复（`finishTurnPlayback` 且非离线/非 cue/非被抑制）时，若 `lastErrorMessage` 非空则自动清空，避免恢复后调试面板长期残留旧的橙色 `1007` 报错；既有测试在报错/重连瞬间断言 `lastErrorMessage != nil` 不受影响。

---

## 3. 待用户确认的决策点

1. **连续 `1007` 熔断策略**：
   - **1A（推荐）**：第 1 次 `1007` 仅丢弃当前敏感轮次并保留记忆重连；连续第 2 次 `1007`（或握手期即 `1007`）临时降级为纯人格指令（`extraInstructions = nil`）强制破环，直到下一次正常对话恢复后再重新携带记忆。改动集中在 `MMConversation`，不扩 `MemoryContextRefresh` 公开接口。
   - **1B**：第 2 次先仅剔除当前会话 `recentTurns`（需给 `MemoryContextRefresh` 加开关并改 `AppComposition`），第 3 次再退纯人格指令。
2. **恢复后的诊断错误提示清理**：
   - **2A（推荐）**：下一次正常云端轮次成功答复后自动清空 `lastErrorMessage`，让调试面板如实反映“已自愈”；断连瞬间与重连完成瞬间仍保留便于排障（不破坏既有单测）。
   - **2B**：保持现状，仅在手动点击“清空指标与字节计数”时清除 `lastErrorMessage`。

---

## 4. 验收与测试计划（TDD）

- **新增单测（`MMConversationTests`）**：
  1. `BailianRealtimeSession`：收到 `WebSocketTransportError.connectionClosed(code: 1007, reason: "Input data may contain inappropriate content.")` / `"Output data..."` 时，映射为 `RealtimeError.contentFiltered(reason:)`（且不泄露密钥）。
  2. `RealtimeTextConversationEngine`：单次 `1007`（含已有 `userTranscript` 或部分 `textDelta`）断连重连时，**不**发出 `.turnFinished` 录制事件，且重连后下一轮正常对话可收到答复并完成。
  3. `RealtimeTextConversationEngine`：连续 2 次 `1007`（或握手即 `1007`）触发熔断降级，自动剥离 `extraInstructions` 用纯人格指令重连成功，下一轮正常答复后 `consecutiveContentFilterCount` 归零。
  4. （若选 2A）正常答复完成后 `lastErrorMessage` 自动清空；报错及重连完成瞬间仍保留。
- **回归门禁**：
  - `MMConversationTests` 全量通过；
  - 全量 `swift test`（除沙盒 Metal 限制的 `MMPhotoTests`）通过；
  - `swiftc -typecheck` 验证 App 层零编译回归。
- **真机验收**：用户在本机复测正常对话 + 偶发 `1007` 后小瓜能自动恢复回应。

---

## 5. 实施与复审记录（2026-12-10）

- **已修改源码**：
  - `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift`：新增 `RealtimeError.contentFiltered(reason: String)`。
  - `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift`：新增 `contentFilteredReason(_:secrets:)`，在 `finishAfterReceiveError` 与 `mapTransportError` 中将 WebSocket close code `1007` 映射为 `.contentFiltered(reason:)` 并经 `SecretRedactor.redact` 脱敏。
  - `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：
    - `isConnectionCompromised` / `isNonRetryable` 纳入 `.contentFiltered`（判定连接受损且允许自动重连）；
    - `handleOutputStreamFailure`（同代去重计数）与 `cleanupTurnAfterConnectionLoss(discardRecordingTurn:)` 在 `1007` 时直接丢弃 `recordingTurns[turnID]`，阻断敏感轮次入库；
    - `performReconnectLoop` 实现 `1A` 熔断：连续第 2 次 `1007` 跳过 `refreshMemoryContext` 并清空 `context?.extraInstructions`，握手期 `1007` 立即清空 `extraInstructions` 供下次重试；同步覆盖 rolling 刷新并发遭遇 `1007` 的竞态；
    - `finishTurnPlayback` 在正常云端轮次完成后归零 `consecutiveContentFilterCount`，并在 `skippedSentenceCount == 0` 时自动清空 `lastErrorMessage`（`2A`）；`start()` / `startAdaptive()` / `stop()` 重置计数。
- **新增单元测试（6 项全绿）**：
  - `RealtimeDecodingTests.swift`：运行期 `1007` 映射与密钥脱敏、握手期 `1007` 映射、挂起 `updateInstructions` 收到 `1007`。
  - `RealtimeTextEngineTests.swift`：单次 `1007` 丢弃轮次 + 保留记忆重连 + 下轮自愈诊断；连续 2 次 `1007` 熔断纯人设 + 正常轮次后重置计数；建连期 `1007` 下次重试自动剥离 `extraInstructions`。
- **测试验证结果**：
  - `MMConversationTests`：**399 tests / 23 suites 全部通过**（0 失败）。
  - 其余非 Metal SwiftPM 测试（`MMAudioTests`、`MMAvatarTests`、`MMCoreTests`、`MMDiagnosticsTests`、`MMEmotionTests`、`MMMemoryTests`、`MMSecurityTests`）全部通过；仅沙盒无 Metal/GPU 导致的 `MMPhotoTests` 与 `MMPerceptionTests` 中 `PhotoImageConversionTests.orientationSwapsDimensionsAndPreviewScalesToExactWidth` 1 项受限（与本次改动无关）。
- **复审结论**：已检查 actor 重入、同代重复报错计数防护、rolling 刷新与 `1007` 竞态、`SecretRedactor` 脱敏、范围边界（仅 `MMConversation`）及隐私红线，未发现阻塞项；暂未 `git commit`，待真机验收后收口。
