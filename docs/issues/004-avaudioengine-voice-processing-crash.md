# Issue 004：频繁切页重启对话时 `AVAudioEngineIO.start()` 调用 `setVoiceProcessingEnabled(true)` 偶发 `SIGABRT` 闪退

- **状态**：已修复（2026-12-06 真机验收通过）
- **严重程度**：高（前台直接闪退）
- **首次发现**：2026-12-06（`iPhone17,2` / iPhone OS 27.2.1 (24B156)，Debug 构建）
- **关联任务**：在 `004-m3-memory-offline` US4 真机验收期间频繁切页触发，根因归属 `MMAudio` / `AvatarScreen` 对话生命周期（与 US4 记忆管理改动无关）
- **相关源码锚点**：
  - `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:680-735`（`AVAudioEngineIO.start()` / `stop()`，崩溃点 `L699`）
  - `App/MiniMate/Screens/AvatarScreen.swift`（`AvatarScene.startConversation()` / `handleScreenDisappear()` 异步 `stopConversation()`）

## 1. 现象描述与现场线索
- 2026-12-06 真机 Debug 模式验收 US4 记忆管理期间，频繁在「形象页 ↔ 设置 > 记忆」之间切换并重启对话，出现多次前台直接闪退。
- 崩溃日志：`MiniMate-2026-12-06-175924.ips`（`incident_id: 79FD10A4-331D-4633-8DC1-AF920D5E19B0`，`EXC_CRASH / SIGABRT`，`Abort trap: 6`）。
- 关键 `lastExceptionBacktrace`：
  ```text
  objc_exception_throw
  _AVAE_CheckAndReturnErr(...)
  AVAudioEngineGraph::_Connect(...)
  AVAudioEngineImpl::Connect(...)
  -[AVAudioIONode setVoiceProcessingEnabled:error:]
  closure #3 in AVAudioEngineIO.start()
  OSAllocatedUnfairLock.withLock(...)
  AVAudioEngineIO.start()
  EngineActor.start(context:)
  RealtimeTextConversationEngine.start(context:)
  AvatarScene.startConversation()
  closure #2 in AvatarScreen.body.getter
  ```

## 2. 排查过程与已排除项
- 已逐一核对 US4（记忆管理）全部 10 个改动文件，均不涉及 `MMAudio`、`AVAudioEngine` 或 `AVAudioSession`。
- 崩溃点确认为 `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:699`：`try engine.inputNode.setVoiceProcessingEnabled(true)`。尽管该调用被包在 Swift `do { ... } catch` 中，但底层 `AVAudioEngineGraph::_Connect` 抛出的是未捕获 Objective-C `NSException`，Swift `catch` 无法拦截，进程直接 `abort()`。

## 3. 当前核心假设
1. **切页停启交错竞态（首要嫌疑）**：离开 `AvatarScreen` 时 `handleScreenDisappear()` 启动未等待的异步 `Task { await stopConversation() }`，调用旧 `AVAudioEngineIO.stop()`（`engine.stop()` + `sessionController.deactivate()`）；用户很快返回 `AvatarScreen` 后立即创建新 `AVAudioEngineIO` 并调用 `start()` → `configureAndActivate()` → `setVoiceProcessingEnabled(true)`，与旧实例的 `deactivate()` / `stop()` 在全局 `AVAudioSession` 或系统音频硬件上交错。
2. **输入节点格式未就绪或重复启用状态**：路由/会话刚切换瞬间 `inputNode` 硬件格式可能短暂为 0 ch / 0 Hz，此时直接调用 `setVoiceProcessingEnabled(true)` 触发内部 `_Connect` 断言抛 `NSException`。

## 4. 后续修复方向参考
- 串行化 `AvatarScene` 跨页 `stopConversation()` 与下一次 `startConversation()`（确保旧引擎彻底停完并释放后再启动新引擎）。
- 核查 `AVAudioEngineIO.start()` 在调用 `setVoiceProcessingEnabled(true)` 前的 `AVAudioSession` 激活与输入格式前置条件（必要时在安全边界下隔离或重试，避免直接裸抛未捕获 ObjC `NSException`）。

## 5. 后续处置记录
- 2026-12-06：归档崩溃日志与根因定位，待单开专项修复任务处理。
- 2026-12-06：依据 [issue-004-avaudioengine-voice-processing-crash-handoff.md](../handoffs/issue-004-avaudioengine-voice-processing-crash-handoff.md) 完成三层根因修复（① 新增零第三方依赖内部 ObjC target `MMAudioObjC` 兜底 `AVAudioEngine` `NSException` 并实现独立隔离 `teardownEngineSafely`；② `AVAudioEngineIO` 移出 `init()` 构图、加进程级硬件锁与 `AudioSessionLeaseCoordinator` 租约守卫、经 `AudioEngineStartOrchestrator` 严格按「激活会话 → 开启 VPIO → 校验格式 → 构图 → 装 tap → 启动」执行并支持瞬态退避重试 1 次；③ `MMCore` 新增 `ConversationLifecycleCoordinator` 由 `AppComposition` 持有，彻底消除 `AvatarScene.handleScreenDisappear()` `[weak self]` 丢清理导致的旧 `AURemoteIO::IOThread` 泄漏），全量单测 **530/530（58 suites）**、Round 2 独立复审零阻断通过，用户真机高频切页验证确认修复并关闭。
