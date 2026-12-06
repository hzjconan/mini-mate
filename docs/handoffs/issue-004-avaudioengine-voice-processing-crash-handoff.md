# Issue 004：`AVAudioEngineIO.start()` 启用 Voice Processing 偶发 `SIGABRT` 闪退专项修复 执行单

- **状态**：已完成（已验收收口）
- **Git 基线**：`main` @ `37cb167`
- **关键基线**：Swift 6.4（`swiftlang-6.4.0.34.1`）/ Xcode 27.0（`27A266a`）/ SwiftPM `swift-tools-version: 6.2`（`.iOS(.v26)` / `.macOS(.v26)`）；全量单测基线 **512/512（56 suites）**；无第三方依赖
- **拍板决议摘要**：用户全按推荐项拍板定稿（`1A 2A 3A`）：1A 在 `Packages/MiniMateKit` 新增零第三方依赖内部 ObjC target `MMAudioObjC` 桥接 Swift `throws` 兜底 `AVAudioEngine` `NSException`；2A 在 `MMCore` 新增 `@MainActor ConversationLifecycleCoordinator` 由 `AppComposition` 持有，实现跨 `AvatarScene` 全局单一对话槽位与 FIFO 清理串行化；3A `AVAudioEngineIO.start()` 遇可恢复瞬态错误销毁引擎、释放租约、锁外退避 `120 ms` 后以全新 `AVAudioEngine` 自动重试 1 次（`.microphonePermissionDenied` 不重试）。

> **红线声明**
> - 完整继承 `AGENTS.md` 与 `.specify/memory/constitution.md` 全部硬性红线：Swift 6 严格并发、Swift Testing、零第三方依赖、不碰 `Assets/voice-samples/` 与只读 3D 参考素材、API Key 仅存 Keychain / 环境变量不得入仓/入日志/入夹具；**开发 / Debug 隐私红线**：严禁擅自读取用户配置的其他模型厂商的任何信息（含厂商名称）；严禁将个人设备名、设备 UDID 等个人标识写入仓库或执行单。
> - 设计阶段仅创建/更新本执行单，严禁改动任何业务代码、测试、配置或历史产物。
> - 未经用户明确确认验收，不得勾选项目任务清单、不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：专项根修 [docs/issues/004-avaudioengine-voice-processing-crash.md](file:///Users/hzjconan/workspace/mini-mate/docs/issues/004-avaudioengine-voice-processing-crash.md) 记录的真机前台 `SIGABRT` 闪退——频繁在「形象页 ↔ 设置 > 记忆」间切页重启对话时，`AVAudioEngineIO.start()` 调用 `engine.inputNode.setVoiceProcessingEnabled(true)` 触发底层 `AVAudioEngineGraph::_Connect` 抛出未捕获 Objective-C `NSException` 导致进程 `abort()`。
- **选择理由**：`004-m3-memory-offline` US4 已验收收口（`main @ 37cb167`），用户明确指示优先专项根修该高频切页闪退后再推进后续里程碑；前置依赖已核验（工作树干净、无在途冲突改动）。
- **摸底关键发现（崩溃日志全线程取证 + 源码逐行核验）**：
  1. **直接触发根因 — `AVAudioEngine` 构图顺序违规**：崩溃栈（Thread 3）为 `AVAudioEngineIO.start()` → `-[AVAudioIONode setVoiceProcessingEnabled:error:]` → `AVAudioEngineImpl::Connect` → `AVAudioEngineGraph::_Connect` → `_AVAE_CheckAndReturnErr` → `+[NSException raise:format:]` → `SIGABRT`。源码核实 `AVAudioEngineIO.init()`（`AudioIO.swift:671-677`）在 `AVAudioSession` 未激活且未开启 voice processing 之前就访问 `engine.mainMixerNode` 并连接了 `playbackMixerNode → mainMixerNode`（隐式建立非 VP `RemoteIO` 的 `mainMixerNode → outputNode` 连接）；随后 `start()` 才调用 `setVoiceProcessingEnabled(true)`，迫使 `AVFAudio` 切换 `RemoteIO → VPIO` 并内部重连既有图边（`_Connect`），一旦硬件/路由格式短暂未就绪（0 Hz / 0 ch），`_AVAE_CheckAndReturnErr` 直接抛出 Swift `do/catch` 无法拦截的 Objective-C `NSException`。
  2. **隐藏泄漏根因 — 离页 `[weak self]` 丢清理导致旧音频引擎永久残留**：全线程分析显示崩溃瞬间虽然没有其他线程正在执行 `AVAudioEngineIO.stop()`，但 **Thread 20（`AURemoteIO::IOThread`，线程 ID 接近进程启动期）仍然存活**。源码核实 `HomeView` 每次进入均构造新 `AvatarScreen` / `AvatarScene`，而 `AvatarScene.handleScreenDisappear()`（`AvatarScreen.swift:596-598`）用 `Task { [weak self] in await self?.stopConversation() }` 异步停止；离页瞬间 SwiftUI 释放 `@State scene`，`[weak self]` 归零直接跳过 `stopConversation()`，叠加 `conversationStreamTask` / `conversationDiagnosticsTask`（`AvatarScreen.swift:877,884`）强持有 `engine` 且无 `deinit` 取消，导致旧 `RealtimeTextConversationEngine` 与旧 `AVAudioEngineIO`（含运行中 VPIO `AURemoteIO::IOThread`）在后台永久泄漏并与新引擎争抢硬件。
  3. **跨实例与全局资源竞态**：即使 `stopConversation()` 未被丢弃，`conversationStopTask` 仅为 `AvatarScene` 实例属性，且 `AudioSessionController.deactivate()` 无进程级租约守卫、`AVAudioEngineIO.stop()` 未 `engine.reset()` 与立即释放旧 `AVAudioEngine`、`AVAudioEngineConfigurationChange` 回调在通知线程同步重入锁存在潜在自锁风险。四层问题叠加导致频繁切页必现高危闪退。

### 2. 待用户拍板的决策清单

1. **Objective-C `NSException` 兜底边界选型**
   - **1A（推荐）**：在 `Packages/MiniMateKit` 新增零第三方依赖的轻量内部 ObjC 目标 `MMAudioObjC`（约 30 行，仅导入系统 `Foundation`，不改动 `App/MiniMate.xcodeproj/project.pbxproj`），通过类方法 `+perform:error:` 桥接为 Swift `throws`，在根修构图顺序、消除离页泄漏与跨实例串行化的基础上，为所有 `AVAudioEngine` 图/VPIO/tap/启停调用加上防 `NSException` 安全网，并可在 macOS `swift test` 下确定性单测真实 `NSException` 捕获。
   - **1B**：纯 Swift 方案（不新增 `MMAudioObjC` 目标），仅通过延迟构图（先激活会话并启用 VPIO、校验输入输出格式后再连接播放图）+ 跨实例串行化 + 进程级会话租约修复已知触发路径；缺点是若 iOS `mediaserverd` / 蓝牙 HFP / 来电瞬态仍从 `AVFAudio` 抛出 `NSException`，Swift 侧无法捕获仍可能闪退。*差量：若选 1B，需从下篇 §4.1、§5.2、§6 Step 2、§7.1 中移除 `MMAudioObjC` 目标与 `ObjCExceptionBridge` 包装及对应 `NSException` 捕获单测，将 `AVAudioEngineIO` 中 `ObjCExceptionBridge.catching` 调用改为直接调用，并在 §8 移除 `MMAudioObjC` 地图条目。*
2. **跨切页对话生命周期串行化归属**
   - **2A（推荐）**：保持 `AvatarScene` 与 `AvatarScreen` 视图同生命周期（不触碰 RealityKit 场景/实体单归属约束），在 `MMCore` 新增纯逻辑 `@MainActor ConversationLifecycleCoordinator` 由 `AppComposition` 持有；离页时 `AvatarScene.handleScreenDisappear()` 同步取消事件流任务并将旧引擎退出交由 `AppComposition` 串行队列执行，新页面 `startConversation()` 自动等待旧清理完成（且能在 SwiftUI 动画期新页先 appear、旧页后 disappear 时主动驱逐旧会话）。
   - **2B**：不在 `AppComposition` 引入跨实例对话协调器，仅将 `AvatarScene.handleScreenDisappear()` 的异步 `Task` 改为强捕获 `self` 并仅依靠 `MMAudio` 进程级锁串行底层音频；缺点是旧 `AvatarScene` 及 RealityKit 实体被迫延迟释放直至旧会话/记忆 flush 完毕，且 SwiftUI 动画重叠期无法阻止新旧两套 WebSocket/对话引擎短暂双活。*差量：若选 2B，需从下篇 §4.1、§5.1、§6 Step 1、§7.1 中移除 `ConversationLifecycleCoordinator` 及其单测，§5.5 与 §6 Step 5 改为仅在 `AvatarScene.handleScreenDisappear()` 中移除 `[weak self]`（保留 `conversationStopTask`）并取消流任务，不改动 `AppComposition.swift`。*
3. **`AVAudioEngineIO.start()` 瞬态失败（格式 0 Hz/0 ch 或瞬态 VPIO/配置错误）的恢复策略**
   - **3A（推荐）**：对可恢复的瞬态硬件错误（`invalidInputFormat`、`audioSessionConfigurationFailed`、caught `NSException` 或 `engineStartFailed`）先彻底销毁失败的 `AVAudioEngine` 并释放本次租约，锁外短退避 `120 ms`（响应取消与 `stop()`）后用全新 `AVAudioEngine` 自动重试 **1 次**；麦克风拒绝（`.microphonePermissionDenied`）绝不重试，二次仍失败则干净回滚并上报 `AudioIOError` 展示状态文案而不闪退。
   - **3B**：不自动重试（Fail-Fast），首次失败即回滚并直接抛出 `AudioIOError`，由用户重进或手动点击重启对话；实现更简单，但在蓝牙/高速切页音频路由刚切换的 ~100 ms 窗口内用户会看到一次“语音对话启动失败”。*差量：若选 3B，需将下篇 §5.4 与 §6 Step 4 中的 `AudioEngineStartOrchestrator` 简化为单次执行（`maxAttempts = 1`，移除退避 `sleep` 注入），并相应裁剪 §7.1 中的重试成功/重试期取消用例。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `AVAudioEngineIO.init` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:630-678` | **缺陷点**：持有 `private let engine = AVAudioEngine()` 并在 `init()` 中直接 `attach` / `connect(..., to: engine.mainMixerNode, format: nil)`，在 `AVAudioSession` 激活与 `setVoiceProcessingEnabled(true)` 前即隐式绑定非 VP `outputNode`。 |
| `AVAudioEngineIO.start()` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:680-715` | **崩溃点 `L699`**：调用 `try engine.inputNode.setVoiceProcessingEnabled(true)` 触发 `AVAudioEngineGraph::_Connect` `NSException`；锁仅为实例级 `lifecycleLock`；`requestMicrophonePermission()` 挂起后未检 `Task.isCancelled` / 代际。 |
| `AVAudioEngineIO.stop()` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:717-750` | 调用 `engine.stop()` 与 `sessionController.deactivate()`，但未 `engine.reset()` 也未释放 `AVAudioEngine` 实例，导致 VPIO 资源滞留至 `deinit`。 |
| `AVAudioEngineIO.setPlaybackGain` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:864-870` | `L869` 写 `playbackMixerNode.outputVolume` 未受 `lifecycleLock` 保护。 |
| `AVAudioEngineIO.rollbackStartLocked` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:881-906` | `L891` 无条件调用 `engine.inputNode.removeTap(onBus: 0)`，若 `inputNode` 处于异常态可能二次触发 `NSException`。 |
| `AVAudioEngineIO` 配置变更与恢复 | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:1082-1127` | `AVAudioEngineConfigurationChange` 观察者闭包内同步调用 `recoverEngineAfterRouteOrInterruption()`，有通知线程重入锁死风险，且未受 `NSException` 保护。 |
| `AVAudioEngineIO.deinit` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:1129-1143` | 未调用 `sessionController.stopObserving()` / 租约守卫 `deactivate()`，也未 `engine.reset()`。 |
| `AudioSessionController` | `Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift:23-155` | 封装全局单例 `AVAudioSession.sharedInstance()`，但 `configureAndActivate()` / `deactivate()` 无进程级互斥与所有权令牌，旧实例 `deactivate()` 会误关新实例的活跃会话。 |
| `AudioIOError` | `Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift:11-16` | 公共错误枚举（4 case），既有调用方 `AvatarScreen.swift:912` 仅匹配 `.microphonePermissionDenied`，其余走 `SecretRedactor.sanitizedErrorMessage`。保持枚举 case 不变。 |
| `SceneLifecycle` | `Packages/MiniMateKit/Sources/MMCore/SceneLifecycle.swift:1-18` | `MMCore` 既有纯逻辑场景生命周期守卫范式（配合 `MMCoreTests/SceneLifecycleTests.swift`），新增 `ConversationLifecycleCoordinator` 沿用同目录与同测试风格。 |
| `AppComposition` | `App/MiniMate/AppComposition.swift:37-71, 287-421, 619-630` | 应用级 `@MainActor @Observable` 组合根；`makeConversationEngine`（`L343`）每次构造新 `AVAudioEngineIO()`；`finishRecording(_:)` 负责排空 `TurnRecorder` 并触发记忆收尾。 |
| `AvatarScene.handleScreenDisappear()` | `App/MiniMate/Screens/AvatarScreen.swift:590-600` | **泄漏点 `L596-598`**：`Task { [weak self] in await self?.stopConversation() }` 在视图销毁释放 `scene` 后丢弃清理。 |
| `AvatarScene.startConversation()` / `stopConversation()` | `App/MiniMate/Screens/AvatarScreen.swift:135-140, 735-846, 871-891` | `conversationStopTask` 仅为实例局部；`startConversationStreamTasks`（`L877, 884`）强捕获 `engine` 导致离页未取消时 `RealtimeTextConversationEngine` 与 `AVAudioEngineIO` 永久泄漏。 |
| `AvatarScreen.body` | `App/MiniMate/Screens/AvatarScreen.swift:1707-1748` | `@State private var scene = AvatarScene()` 随 `HomeView` 每次 `NavigationLink` 推入新建；`.task` 启动感知与对话，`.onDisappear` 调 `handleScreenDisappear()`，`.onChange(of: scenePhase)` 调 `handleBackground()`/`handleForeground()`。 |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:59-80` | 既有调用方，调用 `scene.stopConversation()` / `scene.startConversation()` / `scene.restartConversation()`；签名保持不变，零改动兼容。 |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:432-603` | `EngineActor.start`/`stop` 已有 `startAttemptID` 与 `isStopping`/`stopWaiters` 守卫；`stop()` 可安全中止在途 `start()` 并确保 `audioIO.stop()` 执行，本次无需修改。 |

#### 3.2 环境与第三方依赖实测陷阱
- **Swift 6.4 Objective-C `NSError **` 桥接陷阱**：Clang Importer **仅**将 Objective-C **类/实例方法**（`+ (BOOL)perform:... error:(NSError **)error;`）自动桥接为 Swift `throws`；裸 C 函数即使带 `NSError **` 参数也会被导入为 `AutoreleasingUnsafeMutablePointer<NSError?>?` 而非 `throws` → `MMAudioObjC` **必须**使用 `@interface MMObjCExceptionCatcher : NSObject` 暴露类方法 `+ (BOOL)perform:(void (NS_NOESCAPE ^)(void))block error:(NSError * _Nullable * _Nullable)error;`。
- **SwiftPM 单目标禁混编与 Xcode 联动**：SwiftPM 禁止在同一 target 内混放 `.m` 与 `.swift` → 必须独立为 `.target(name: "MMAudioObjC")` 并由 `MMAudio` 依赖；`App/MiniMate.xcodeproj` 链接的是 `MMAudio` library product，SwiftPM 会自动传递链接内部依赖 `MMAudioObjC`，**严禁**修改 `project.pbxproj`。
- **Swift 6.4 沙盒内 `swift test` 缓存路径**：沙盒环境下运行 `swift test` 须传 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；常规终端直接 `swift test`。
- **Swift 6.4 `Swift.Clock` 命名冲突**：任何引用 `MMCore` 时钟协议处必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **严禁在 `AVAudioEngineConfigurationChange` 通知回调线程同步拿引擎锁**：系统可能在音频图内部状态变更线程投递该通知，回调内必须 `recoveryQueue.async` 异步派发恢复逻辑，禁止同步调用 `recoverEngineAfterRouteOrInterruption()`。
- **严禁在 `@MainActor` 类的 `deinit` 中访问 `UIApplication.shared` 或隔离存储属性**：`AvatarScene` 的同步退场清理必须全部在 `handleScreenDisappear()` / `stopConversation()` / `handleBackground()` 中完成，不依赖 `deinit` 做异步清理。
- **零第三方依赖**：`MMAudioObjC` 仅 `#import <Foundation/Foundation.h>`，不引入任何外部包。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Package.swift` | 修改 | 新增内部 ObjC target `.target(name: "MMAudioObjC")`，并将 `MMAudio` 的 `dependencies` 更新为 `["MMCore", "MMAudioObjC"]`。 |
| `Packages/MiniMateKit/Sources/MMCore/ConversationLifecycleCoordinator.swift` | 新增 | 实现 `@MainActor public final class ConversationLifecycleCoordinator`，提供跨 `AvatarScene` 实例的全局单一对话槽位、自动驱逐、FIFO 异步清理串行化与代际防重入仲裁。 |
| `Packages/MiniMateKit/Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 新增 | 覆盖跨实例交错停启、离页同步接管、SwiftUI 动画新页先 appear 后旧页 disappear、并发等待抢占、停止中途取消与启动失败回滚的确定性单测。 |
| `Packages/MiniMateKit/Sources/MMAudioObjC/include/MMObjCExceptionCatcher.h` | 新增 | 声明 `MMObjCExceptionErrorDomain` 与 `MMObjCExceptionCatcher.+perform:error:`（`NS_NOESCAPE`，桥接 Swift `throws`）。 |
| `Packages/MiniMateKit/Sources/MMAudioObjC/MMObjCExceptionCatcher.m` | 新增 | 实现 `@try / @catch (NSException *)` 捕获并转换为携带 `NSLocalizedDescriptionKey`、异常名与原因的 `NSError`（不含任何敏感凭证）。 |
| `Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift` | 修改 | 新增跨平台内部 `AudioSessionLeaseCoordinator`（进程级互斥 + 所有权令牌防旧实例误停新会话）；更新 `#if os(iOS)` `AudioSessionController` 接入租约协调器并保持全部既有 `public` API 签名零破坏。 |
| `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 修改 | 新增跨平台内部 `ObjCExceptionBridge` 与 `AudioEngineStartOrchestrator`（封装延迟构图顺序、格式校验、安全回滚与 1 次 `120 ms` 瞬态重试）；重构 `#if os(iOS)` `AVAudioEngineIO`：移除 `init()` 构图、接入进程级 `hardwareLock`、先激活会话与启用 VPIO 再建播放图、`stop()` 先 `reset` 并置空释放引擎再停会话、配置变更改 `recoveryQueue.async` 且受 `ObjCExceptionBridge` 保护、`setPlaybackGain` 纳入 `lifecycleLock`。 |
| `Packages/MiniMateKit/Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 新增 | 跨平台（macOS 直跑）确定性单测：真实 `NSException` 捕获转 `NSError`、Swift 错误原样透传、`AudioSessionLeaseCoordinator` 跨实例并发租约互斥、`AudioEngineStartOrchestrator` 严格构图顺序 / 1 次瞬态重试 / 权限拒绝零重试 / 退避期取消或停止中止 / 双次失败完整回滚。 |
| `App/MiniMate/AppComposition.swift` | 修改 | 持有 `@ObservationIgnored let conversationLifecycle = ConversationLifecycleCoordinator()`；其余方法与签名零改动。 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | `AvatarScene` 接入 `composition.conversationLifecycle`（引入 `conversationOwnerID` 与 `isStartingConversation`，移除实例级 `conversationStopTask`）；`handleScreenDisappear()` 改为同步取消流任务并移交 `AppComposition` 清理（彻底消除 `[weak self]` 丢清理泄漏）；`startConversation()` / `stopConversation()` 按租约契约接入；`startConversationStreamTasks` 仅捕获流句柄而不强捕获 `engine`。 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改**：`App/MiniMate.xcodeproj/project.pbxproj`（SwiftPM 自动传递链接 `MMAudioObjC`）。
- **严禁修改**：`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` 及任何云端会话/TTS 适配器。
- **严禁修改**：`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`、`Packages/MiniMateKit/Sources/MMAvatar/`、`Packages/MiniMateKit/Sources/MMEmotion/`、`Packages/MiniMateKit/Sources/MMMemory/`、`Packages/MiniMateKit/Sources/MMProbeCore/`、`Packages/MiniMateKit/Sources/MMProbeCLI/`。
- **严禁修改**：`App/MiniMate/Screens/HomeView.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`、`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`、`App/MiniMate/Screens/SettingsView.swift`、`App/MiniMate/Screens/Settings/MemoryView.swift`。
- **严禁修改**：`AudioIO` 协议签名、`AudioIOError` 枚举 case、`FakeAudioIO` 行为、`AudioSessionController` 既有 `public` API 签名，以及任何既有测试文件中的断言预期。
- **严禁在验收确认前修改**：`docs/issues/004-avaudioengine-voice-processing-crash.md`、`docs/CODEBASE_MAP.md`、`docs/HANDOFF_LEDGER.md`（见 §8 收口时机）。

---

### 5. 精确接口与行为契约

#### 5.1 `MMCore/ConversationLifecycleCoordinator`
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMCore/ConversationLifecycleCoordinator.swift`
  ```swift
  import Foundation

  /// 跨页面实例的全局单一对话生命周期协调器（运行在 `@MainActor`）。
  /// 保证任意时刻全进程最多只有 1 个活跃对话引擎槽位，且新启动必先等待前序异步清理彻底完成。
  @MainActor
  public final class ConversationLifecycleCoordinator {
      public struct Lease: Sendable, Equatable {
          public let ownerID: UUID
          public let generation: UInt64
      }

      public init()

      public var activeOwnerID: UUID? { get }
      public var hasPendingTeardown: Bool { get }

      /// 申请全局唯一对话槽位：
      /// 1. 递增请求代际，记录待获租请求；
      /// 2. 若当前已存在活跃槽位（含另一页面未触发 onDisappear 的旧引擎），立即摘除并将其 teardown 串联入队；
      /// 3. 循环等待 `pendingTeardownTask` 彻底排空；
      /// 4. 若等待期间未被更新请求抢占、未被 `beginStop(for: ownerID)` 取消且 `!Task.isCancelled`，颁发新 `Lease`，否则返回 `nil`。
      public func acquireLease(for ownerID: UUID) async -> Lease?

      /// 为已颁发的 `lease` 绑定异步停止闭包（在 `engine.start()` 前调用）。
      /// 仅当 `lease` 仍为当前活跃槽位时绑定并返回 `true`；否则返回 `false`（不执行副作用）。
      @discardableResult
      public func attachTeardown(
          for lease: Lease,
          teardown: @escaping @MainActor () async -> Void
      ) -> Bool

      /// 校验 `lease` 是否仍为当前活跃槽位。
      public func isCurrent(_ lease: Lease) -> Bool

      /// 同步发起指定 `ownerID` 的停止（供 `onDisappear` 等同步回调直接调用，不依赖调用方 `self` 存活）：
      /// - 若 `ownerID` 正在 `acquireLease` 等待，立即失效该待获租请求；
      /// - 若 `ownerID` 是当前活跃槽位，立即摘除槽位；若已绑定 teardown，立即串联至 FIFO `pendingTeardownTask` 尾部并登记到 `ownerTeardownTasks[ownerID]`；
      /// - 返回属于该 `ownerID` 的在途清理任务（若已提前开始仍在运行，返回既有任务；若 `ownerID` 非当前所有者且无在途清理，返回 `nil`，绝不干扰新所有者）。
      @discardableResult
      public func beginStop(for ownerID: UUID) -> Task<Void, Never>?

      /// 异步停止指定 `ownerID` 并等待其清理彻底完成。
      public func stop(for ownerID: UUID) async

      /// 仅当 `lease` 仍是当前活跃槽位时释放槽位，并可选将清理闭包串行入队（用于 `start()` 失败或中途取消回滚）。
      /// 若 `lease` 已失效（已被 `beginStop` 或新启动方驱逐），返回 `nil` 且绝不重复入队 `teardown`。
      @discardableResult
      public func release(
          lease: Lease,
          teardown: (@MainActor () async -> Void)? = nil
      ) -> Task<Void, Never>?
  }
  ```
- **核心状态机与边界口径**：
  - 内部维护：`nextGeneration: UInt64 = 0`、`pendingClaim: (ownerID: UUID, generation: UInt64)?`、`activeSlot: (lease: Lease, teardown: (@MainActor () async -> Void)?)?`、`pendingTeardownTask: Task<Void, Never>?`、`pendingTeardownID: UUID?`、`ownerTeardownTasks: [UUID: (id: UUID, task: Task<Void, Never>)]`。
  - FIFO 串联规则：`enqueueTeardown(for ownerID: UUID, _ teardown: @escaping @MainActor () async -> Void) -> Task<Void, Never>` 必须先 `await previous.value` 再 `await teardown()`；结束时仅当 `pendingTeardownID == id` 才清空 `pendingTeardownTask = nil`、`pendingTeardownID = nil`；仅当 `ownerTeardownTasks[ownerID]?.id == id` 才移除该 owner 记录。
  - `acquireLease` 轮询循环：
    1. 分配 `nextGeneration &+= 1; let gen = nextGeneration; pendingClaim = (ownerID, gen)`；
    2. 若 `let existing = activeSlot`：置 `activeSlot = nil`，若 `let td = existing.teardown` 则 `enqueueTeardown(for: existing.lease.ownerID, td)`；
    3. `while let task = pendingTeardownTask`: `await task.value`，恢复后立刻校验 `guard !Task.isCancelled, pendingClaim?.ownerID == ownerID, pendingClaim?.generation == gen else { if pendingClaim?.generation == gen { pendingClaim = nil }; return nil }`；同时若等待期间有其他方意外占据 `activeSlot`（理论上因 `pendingClaim` 已被覆盖不会发生，兜底仍检查 `activeSlot == nil`）；
    4. 循环退出后确认 `!Task.isCancelled, pendingClaim?.ownerID == ownerID, pendingClaim?.generation == gen, activeSlot == nil`；清空 `pendingClaim = nil`，创建 `lease = Lease(ownerID: ownerID, generation: gen)`，设 `activeSlot = (lease, nil)` 并返回 `lease`。
  - `beginStop(for ownerID: UUID)` 边界：
    - 若 `pendingClaim?.ownerID == ownerID`：置 `pendingClaim = nil`（令等待中的 `acquireLease` 唤醒后返回 `nil`）。
    - 若 `activeSlot?.lease.ownerID == ownerID`：摘除 `activeSlot`；若存在 `teardown`，调用 `enqueueTeardown(for: ownerID, teardown)` 并返回该 task。
    - 否则若 `let existingTask = ownerTeardownTasks[ownerID]?.task`：返回 `existingTask`（支持 `handleScreenDisappear()` 后再调 `stopConversation()` 也能等到同一清理完成）。
    - 否则返回 `nil`（绝不干涉当前其他 `ownerID`）。

#### 5.2 `MMAudioObjC/MMObjCExceptionCatcher` 与 `MMAudio/ObjCExceptionBridge`
- **ObjC 头文件**：`Packages/MiniMateKit/Sources/MMAudioObjC/include/MMObjCExceptionCatcher.h`
  ```objc
  #import <Foundation/Foundation.h>

  NS_ASSUME_NONNULL_BEGIN

  FOUNDATION_EXPORT NSErrorDomain const MMObjCExceptionErrorDomain;

  @interface MMObjCExceptionCatcher : NSObject
  - (instancetype)init NS_UNAVAILABLE;
  + (BOOL)perform:(void (NS_NOESCAPE ^)(void))block
            error:(NSError * _Nullable * _Nullable)error;
  @end

  NS_ASSUME_NONNULL_END
  ```
- **ObjC 实现**：`Packages/MiniMateKit/Sources/MMAudioObjC/MMObjCExceptionCatcher.m`
  - `MMObjCExceptionErrorDomain = @"ai.minimate.mmaudio.objc-exception"`。
  - `@try { block(); return YES; } @catch (NSException *exception) { ... *error = [NSError errorWithDomain:MMObjCExceptionErrorDomain code:-1 userInfo:@{ NSLocalizedDescriptionKey: description, @"MMObjCExceptionName": name, @"MMObjCExceptionReason": reason }]; return NO; }`。
  - 若 `exception.name` 为 `nil` 回退 `@"NSException"`；若 `exception.reason` 为 `nil` 回退 `@"Unknown Objective-C exception"`；`description = [NSString stringWithFormat:@"%@: %@", name, reason]`。
- **Swift 内部桥接**：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`（位于 `#if os(iOS)` **之外**，macOS / iOS 共用并可直接单测）
  ```swift
  import MMAudioObjC

  enum ObjCExceptionBridge {
      static let errorDomain: String = MMObjCExceptionErrorDomain

      static func catching<T>(_ body: () throws -> T) throws -> T {
          var outcome: Result<T, any Error>?
          try MMObjCExceptionCatcher.perform {
              do {
                  outcome = .success(try body())
              } catch {
                  outcome = .failure(error)
              }
          }
          guard let outcome else {
              throw AudioIOError.engineStartFailed("Unexpected empty ObjC bridge outcome")
          }
          return try outcome.get()
      }
  }
  ```
- **边界与异常口径**：
  - 闭包正常返回 → 原样返回值 `T`。
  - 闭包抛出任意 Swift `Error`（含 `AudioIOError`）→ `MMObjCExceptionCatcher.perform` 返回 `YES`，`outcome.get()` 原样重抛该 Swift `Error`（类型不丢失）。
  - 闭包触发 Objective-C `NSException` → `@catch` 转为 `NSError(domain: MMObjCExceptionErrorDomain, code: -1, ...)` 并抛出，绝不触发 `SIGABRT`。

#### 5.3 `AudioSessionLeaseCoordinator` 与 `AudioSessionController`
- **位置**：`Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift`
- **跨平台纯逻辑租约协调器**（置于 `#if os(iOS)` **之外**，供 macOS 单测直接验证）：
  ```swift
  import os

  /// 进程级 `AVAudioSession` 启停串行锁与所有权租约协调器：
  /// 保证新旧实例的 `activate`/`deactivate` 严格互斥，且旧实例停用绝不会误关已被新实例接管的活跃会话。
  final class AudioSessionLeaseCoordinator: @unchecked Sendable {
      static let shared = AudioSessionLeaseCoordinator()
      private let activeToken = OSAllocatedUnfairLock<UUID?>(initialState: nil)

      init() {}

      /// 串行执行激活回调并在成功后颁发新租约令牌；若 `body` 抛错则不覆盖现有租约。
      func activate(_ body: () throws -> Void) rethrows -> UUID {
          try activeToken.withLock { current in
              try body()
              let token = UUID()
              current = token
              return token
          }
      }

      /// 仅当 `token` 仍是当前活跃租约时，串行清空租约并执行停用回调；返回是否实际执行了停用。
      @discardableResult
      func deactivate(token: UUID, _ body: () -> Void) -> Bool {
          activeToken.withLock { current in
              guard current == token else { return false }
              current = nil
              body()
              return true
          }
      }

      var hasActiveLease: Bool {
          activeToken.withLock { $0 != nil }
      }
  }
  ```
- **`AudioSessionController`（`#if os(iOS)`）更新契约**：
  - 保留全部既有 `public` 签名：
    - `public convenience init(session: AVAudioSession = .sharedInstance())` → 调用 `internal init(session: AVAudioSession, leaseCoordinator: AudioSessionLeaseCoordinator)`（默认 `.shared`）。
    - `public func configureAndActivate() throws`：通过 `leaseCoordinator.activate { ... }` 串行执行 `setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])` + `setPreferredIOBufferDuration(0.02)` + `setActive(true)`，并将返回的 `UUID` 存入实例锁保护的 `activeLeaseToken`；异常包装为 `AudioIOError.audioSessionConfigurationFailed(error.localizedDescription)`。
    - `public func deactivate()`：从实例锁原子取出并清空 `activeLeaseToken`；若非空则调用 `leaseCoordinator.deactivate(token: token) { try? session.setActive(false, options: .notifyOthersOnDeactivation) }`。
    - `deinit`：除移除 `observers` 与 `eventsContinuation.finish()` 外，额外调用 `deactivate()`（因有租约守卫，仅当自身仍是当前会话所有者时才会停用，绝不误伤新实例）。
  - 锁序约束：`AudioSessionController` 内先释放实例 `observerState` 锁再调用 `leaseCoordinator.deactivate`，严禁在持有 `leaseCoordinator.activeToken` 期间反向加锁。

#### 5.4 `AudioEngineStartOrchestrator` 与 `AVAudioEngineIO`
- **位置**：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
- **跨平台纯逻辑启动编排器**（置于 `#if os(iOS)` **之外**，支持 macOS 确定性测试）：
  ```swift
  enum AudioEngineFormatValidation {
      static func isValid(sampleRate: Double, channelCount: UInt32) -> Bool {
          sampleRate.isFinite && sampleRate > 0 && channelCount > 0
      }
  }

  /// 跨平台启动编排器：强制固定构图顺序（会话激活 → 启用 VPIO → 校验硬件格式 → 连接播放图 → 安装输入 tap → 启动引擎），
  /// 并在可恢复瞬态错误下执行至多 1 次退避重试（失败必先完整回滚，退避期响应取消与 stop）。
  struct AudioEngineStartOrchestrator: Sendable {
      static let defaultMaxAttempts = 2
      static let defaultRetryBackoff: Duration = .milliseconds(120)

      let maxAttempts: Int
      let retryBackoff: Duration

      init(
          maxAttempts: Int = defaultMaxAttempts,
          retryBackoff: Duration = defaultRetryBackoff
      ) {
          self.maxAttempts = max(1, maxAttempts)
          self.retryBackoff = retryBackoff
      }

      static func isRetryable(_ error: any Error) -> Bool {
          if let audioError = error as? AudioIOError {
              switch audioError {
              case .microphonePermissionDenied:
                  return false
              case .invalidInputFormat, .audioSessionConfigurationFailed, .engineStartFailed:
                  return true
              }
          }
          return true
      }

      static func mapError(_ error: any Error) -> AudioIOError {
          if let audioError = error as? AudioIOError {
              return audioError
          }
          return .engineStartFailed(error.localizedDescription)
      }

      /// 执行一次完整启动（含至多 `maxAttempts - 1` 次退避重试）。
      /// - `shouldContinue`: 每次尝试前与退避唤醒后检查是否仍允许继续（未取消且未被 `stop()`）。
      /// - `runAttempt`: 单次同步/锁定尝试，内部必须先激活会话、启用 VPIO、验格式、再连播放图与启动；失败须已彻底回滚后再抛错。
      /// - `sleep`: 锁外退避函数（生产传 `Task.sleep(for:)`，测试注入可控假睡眠）。
      /// - 返回：`true` 表示成功启动；`false` 表示因中途 `stop()` 或取消而安全中止（不抛错）。
      func execute(
          shouldContinue: @Sendable () -> Bool,
          runAttempt: @Sendable () throws -> Void,
          sleep: @Sendable (Duration) async throws -> Void
      ) async throws -> Bool {
          var lastError: AudioIOError?
          for attempt in 1...maxAttempts {
              if Task.isCancelled || !shouldContinue() {
                  return false
              }
              do {
                  try runAttempt()
                  return true
              } catch {
                  let mapped = Self.mapError(error)
                  lastError = mapped
                  guard attempt < maxAttempts,
                        Self.isRetryable(mapped),
                        !Task.isCancelled,
                        shouldContinue()
                  else {
                      throw mapped
                  }
                  do {
                      try await sleep(retryBackoff)
                  } catch {
                      return false
                  }
              }
          }
          throw lastError ?? .engineStartFailed("Audio engine start failed")
      }
  }
  ```
- **`AVAudioEngineIO`（`#if os(iOS)`）重构契约**：
  1. **惰性引擎图结构**（替代原 `private let engine` 与 3 个常驻节点）：
     ```swift
     private struct EngineGraph {
         let engine: AVAudioEngine
         let interruptiblePlayerNode: AVAudioPlayerNode
         let nonInterruptiblePlayerNode: AVAudioPlayerNode
         let playbackMixerNode: AVAudioMixerNode
     }
     ```
     - `private var graph: EngineGraph?`（受 `lifecycleLock` 保护）。
     - **`init(sessionController:)` 中严禁创建 `AVAudioEngine` 或访问 `mainMixerNode` / `inputNode` / `outputNode`**；仅初始化 `sessionController`、`playbackFormat`（24 kHz mono）、三个 `AsyncStream` 及 `playbackState`。
  2. **锁层次（严禁逆序加锁）**：
     - 进程级：`private static let hardwareLock = OSAllocatedUnfairLock(initialState: ())`
     - 实例级：`private let lifecycleLock = OSAllocatedUnfairLock(initialState: ())`
     - 叶子锁：`playbackState`、`AudioSessionLeaseCoordinator.activeToken`
     - 固定加锁顺序：**`hardwareLock → lifecycleLock → (playbackState | leaseCoordinator)`**。
     - `start()`、`stop()`、`recoverEngineAfterRouteOrInterruption()` 获取 `hardwareLock → lifecycleLock`；`enqueue` / `flush` / `cancel` / `setPlaybackGain` / `interruptionBegan` 获取 `lifecycleLock`（不取 `hardwareLock`）。
  3. **专用串行恢复队列**：
     - `private let recoveryQueue = DispatchQueue(label: "com.minimate.audioio.recovery", qos: .userInitiated)`
     - `startObservingConfigurationChangesLocked(for engine: AVAudioEngine)` 收到通知后仅 `yield(.routeChanged(reason: "configurationChange"))` 并 `recoveryQueue.async { [weak self] in self?.recoverEngineAfterRouteOrInterruption() }`，严禁在通知线程同步调用恢复逻辑。
  4. **`start()` 精确流程**：
     - `PlaybackState` 增加 `var startGeneration: UInt64 = 0`。
     - 入口原子检查：若 `isStarted` 已为 `true` 直接 `return`；否则置 `isStarted = true`、`startGeneration &+= 1`，记录 `generation`。
     - 权限请求：`guard await sessionController.requestMicrophonePermission()`；若拒绝，在 `playbackState` 中校验 `startGeneration == generation` 后置 `isStarted = false` 并抛 `AudioIOError.microphonePermissionDenied`。
     - 权限返回后检查 `!Task.isCancelled` 与 `playbackState.withLock { $0.isStarted && $0.startGeneration == generation }`；若已取消/已停止，确保 `if s.startGeneration == generation { s.isStarted = false }` 并 `return`。
     - 调用 `AudioEngineStartOrchestrator().execute(...)`：
       - `shouldContinue`: `!Task.isCancelled && playbackState.withLock { $0.isStarted && $0.startGeneration == generation }`
       - `sleep`: `{ try await Task.sleep(for: $0) }`（在锁外执行！）
       - `runAttempt`: 在 `Self.hardwareLock.withLock { lifecycleLock.withLock { ... } }` 内：
         1. 再次守卫 `guard !Task.isCancelled, playbackState.withLock({ $0.isStarted && $0.startGeneration == generation }) else { return }`（若已中止，不抛错也不启动）；
         2. `try sessionController.configureAndActivate()` → 标记 `sessionActivated = true`；
         3. 新建 `let engine = AVAudioEngine()`；
         4. **第一步即启用 VPIO（严禁在此前访问 `mainMixerNode`）**：
            `try ObjCExceptionBridge.catching { try engine.inputNode.setVoiceProcessingEnabled(true) }`；
         5. **校验输入与输出硬件格式**：
            读取 `inputFormat = try ObjCExceptionBridge.catching { engine.inputNode.outputFormat(forBus: 0) }` 与 `outputFormat = try ObjCExceptionBridge.catching { engine.outputNode.outputFormat(forBus: 0) }`；
            校验 `AudioEngineFormatValidation.isValid(sampleRate: inputFormat.sampleRate, channelCount: inputFormat.channelCount)` 且 `AudioEngineFormatValidation.isValid(sampleRate: outputFormat.sampleRate, channelCount: outputFormat.channelCount)`，任一无效抛出 `AudioIOError.invalidInputFormat`；
         6. **VPIO 就绪后构建播放图**：
            新建 `interruptibleNode`、`nonInterruptibleNode`、`mixerNode`，读取 `gain = playbackState.withLock { $0.playbackGain }`，在 `ObjCExceptionBridge.catching` 内 `attach` 三节点并 `connect(interruptibleNode → mixerNode, format: playbackFormat)`、`connect(nonInterruptibleNode → mixerNode, format: playbackFormat)`、`connect(mixerNode → engine.mainMixerNode, format: nil)`，设置 `mixerNode.outputVolume = gain`；
         7. 安装输入 tap：`try installInputTap(on: engine)`（函数内部也使用 `ObjCExceptionBridge.catching`，成功后标记 `tapInstalled = true`）；
         8. 准备并启动：`try ObjCExceptionBridge.catching { engine.prepare(); try engine.start() }`；
         9. 提交 `self.graph = EngineGraph(...)`，启动 `startOutputLevelTimerLocked()`、`sessionController.startObserving()`、`startEventForwardingLocked()`、`startObservingConfigurationChangesLocked(for: engine)`。
         10. `catch` 分支：调用 `rollbackAttemptLocked(engine: candidateEngine, interruptiblePlayerNode: candidateInterruptible, nonInterruptiblePlayerNode: candidateNonInterruptible, tapInstalled: tapInstalled, sessionActivated: sessionActivated)`（安全移除 tap、停节点、停引擎、`engine.reset()`、置 `graph = nil`、停观察、仅 `sessionActivated == true` 时调 `sessionController.deactivate()`，不清除 `isStarted` 以允许重试），然后重抛错误。
     - 若 `orchestrator.execute` 抛出最终错误或返回 `false`（中止）：确保在 `playbackState` 内（仅当 `startGeneration == generation` 时）重置 `isStarted = false`、`isInterruptedPaused = false`、`tracker.resetAll()`、`outputLevelSmoother.reset()`、`didEmitActiveOutputLevel = false`；若是错误则重抛该 `AudioIOError`。
  5. **`stop()` 精确流程**：
     - 在 `Self.hardwareLock.withLock { lifecycleLock.withLock { ... } }` 内：
       1. 停止 `outputLevelTimer`、取消并置空 `eventForwardingTask`、移除并置空 `configurationObserver`；
       2. 取出 `let activeGraph = graph; graph = nil`；若 `activeGraph != nil`，在 `try? ObjCExceptionBridge.catching` 内依次执行 `interruptiblePlayerNode.stop()`、`nonInterruptiblePlayerNode.stop()`、`engine.inputNode.removeTap(onBus: 0)`、`engine.stop()`、`engine.reset()`（在 `deactivate()` **之前**彻底销毁 VPIO 音频图！）；
       3. `sessionController.stopObserving()` 与 `sessionController.deactivate()`（受租约保护）；
       4. 在 `playbackState.withLock` 内置 `isStarted = false`、`startGeneration &+= 1`、`isInterruptedPaused = false`、`tracker.resetAll()`、`outputLevelSmoother.reset()`、提取 `emitZero`、唤醒全部 `waiters`。
     - 锁外若 `shouldEmitZero` 则 `scheduleZeroOutputLevelEmission()`。
  6. **`enqueue` / `flush` / `cancel` / `setPlaybackGain` / `interruptionBegan` / `recoverEngineAfterRouteOrInterruption` / `deinit`**：
     - 全部对 `guard let g = graph else { return }` 操作；
     - `setPlaybackGain` 在 `lifecycleLock.withLock` 内先更新 `playbackState.playbackGain` 再设置 `graph?.playbackMixerNode.outputVolume = clamped`；
     - `recoverEngineAfterRouteOrInterruption()` 在 `Self.hardwareLock.withLock { lifecycleLock.withLock { ... } }` 内先验 `isStarted` 与 `graph != nil`，在 `ObjCExceptionBridge.catching` 内校验输入/输出格式、重装 tap、`prepare()` + `start()`，捕获任何异常（含 `NSException`）静默等待下一次路由/配置通知；
     - `deinit` 在 `try? ObjCExceptionBridge.catching` 内停节点/停引擎/reset，移除观察者，调用 `sessionController.stopObserving()` 与租约守卫 `sessionController.deactivate()`，并 finish 三个 `AsyncStream` continuation。

#### 5.5 `AppComposition` 与 `AvatarScene` 接线契约
- **`App/MiniMate/AppComposition.swift`**：
  - 在 `AppComposition` 存储属性区新增：`@ObservationIgnored let conversationLifecycle = ConversationLifecycleCoordinator()`。
- **`App/MiniMate/Screens/AvatarScreen.swift`**：
  - `AvatarScene` 属性变更：
    - 移除 `@ObservationIgnored private var conversationStopTask: Task<Void, Never>?`；
    - 新增 `@ObservationIgnored private let conversationOwnerID = UUID()`；
    - 新增 `@ObservationIgnored private var isStartingConversation = false`。
  - 新增私有同步清理辅助方法：
    ```swift
    @discardableResult
    private func detachAndBeginConversationStop(resetAvatarState: Bool) -> Task<Void, Never>? {
        conversationLifecycleGeneration &+= 1
        isStartingConversation = false
        conversationStreamTask?.cancel()
        conversationDiagnosticsTask?.cancel()
        conversationStreamTask = nil
        conversationDiagnosticsTask = nil
        conversationEngine = nil
        turnRecorder = nil
        isConversationRunning = false
        conversationStatusMessage = nil
        mergedConversationMetricTurnIDs.removeAll()
        if resetAvatarState {
            resetConversationState()
        } else if liveAudioLevel != 0 {
            liveAudioLevel = 0
        }
        return composition?.conversationLifecycle.beginStop(for: conversationOwnerID)
    }
    ```
  - **`handleScreenDisappear()`**：
    ```swift
    func handleScreenDisappear() {
        if !isDebugPanelPresented {
            #if DEBUG
            cancelTTSNetworkProbe()
            #endif
            stopPerception()
            _ = detachAndBeginConversationStop(resetAvatarState: false)
        }
    }
    ```
    - **关键不变量**：完全同步触发，`AppComposition.conversationLifecycle` 强持有 `engine.stop()` + `finishRecording(recorder)` 异步清理任务直至完成；即使 `AvatarScene` 立刻 deinit，也绝不丢失清理、绝不泄漏引擎与音频线程。
  - **`stopConversation()`**：
    ```swift
    func stopConversation() async {
        let stopTask = detachAndBeginConversationStop(resetAvatarState: true)
        if let stopTask {
            await stopTask.value
        } else {
            await composition?.finishRecording(nil)
        }
    }
    ```
  - **`startConversation()`**：
    1. `#if DEBUG if debugFreezeIdle { return } #endif`；
    2. `guard !isConversationRunning, !isStartingConversation, conversationEngine == nil else { return }`；
    3. `guard let composition else { conversationStatusMessage = "未配置语音模型，请前往设置添加"; return }`；
    4. `conversationLifecycleGeneration &+= 1; let generation = conversationLifecycleGeneration; isStartingConversation = true`；
       `defer { if conversationLifecycleGeneration == generation { isStartingConversation = false } }`；
    5. `guard let lease = await composition.conversationLifecycle.acquireLease(for: conversationOwnerID) else { return }`；
    6. `guard !Task.isCancelled, generation == conversationLifecycleGeneration, composition.conversationLifecycle.isCurrent(lease) else { _ = composition.conversationLifecycle.release(lease: lease); return }`；
    7. `built = try await composition.makeConversationEngine(...)`（`catch` 中必须先 `_ = composition.conversationLifecycle.release(lease: lease)`，仅当 `generation == conversationLifecycleGeneration` 时写 `conversationStatusMessage`）；
    8. 构造 teardown 闭包 `{ [engine = built.engine, recorder = built.recorder, composition] in await engine.stop(); await composition.finishRecording(recorder) }`：
       - 若 `!Task.isCancelled && generation == conversationLifecycleGeneration`，调用 `composition.conversationLifecycle.attachTeardown(for: lease, teardown: teardown)`；
       - 否则调用 `_ = composition.conversationLifecycle.release(lease: lease)` 并标记未绑定；
       - 若未绑定成功：直接 `await built.engine.stop(); await composition.finishRecording(built.recorder); return`（未启动引擎无副作用，绝不干扰新页面）。
    9. 赋值 `conversationEngine = built.engine; turnRecorder = built.recorder`，调用 `try await built.engine.start(context: built.context)`：
       - `catch` 分支：仅当 `composition.conversationLifecycle.isCurrent(lease)` 时，清除 `conversationEngine = nil; turnRecorder = nil; isConversationRunning = false`，调用 `let rollback = composition.conversationLifecycle.release(lease: lease, teardown: teardown)` 并 `await rollback?.value`，若仍 `generation == conversationLifecycleGeneration` 写入 `conversationStatusMessage = conversationStatusMessage(for: error)`；若 `!isCurrent(lease)`（已被 `beginStop` 或新页面接管清理），直接 `return` 避免重复停止或覆盖新状态。
    10. `engine.start` 返回后二次核验 `!Task.isCancelled && generation == conversationLifecycleGeneration && composition.conversationLifecycle.isCurrent(lease) && conversationEngine != nil`；否则触发 `detachAndBeginConversationStop(resetAvatarState: false)`（若 `lease` 仍有效则将其入队清理）并 `return`。
    11. 置 `isConversationRunning = true; conversationStatusMessage = nil`，同步注视/闸门状态，拉取 `diagnostics = await engine.currentDiagnostics()`，再次核验 `!Task.isCancelled && generation == conversationLifecycleGeneration && composition.conversationLifecycle.isCurrent(lease)`（否则按上一步退场），赋值 `conversationDiagnostics = diagnostics`，调用 `startConversationStreamTasks(engine: engine)`。
  - **`startConversationStreamTasks(engine:)`**：
    - 先局部提取 `let events = engine.events` 与 `let diagnostics = engine.diagnostics`，两个 `Task` 闭包仅捕获 `[weak self]` 与流句柄（不再强捕获 `engine`）。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：`MMCore` 跨实例对话生命周期协调器与单测**
  - 改动文件：`Packages/MiniMateKit/Sources/MMCore/ConversationLifecycleCoordinator.swift`、`Packages/MiniMateKit/Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift`
  - 改动要点：按 §5.1 实现 `ConversationLifecycleCoordinator`（含 `Lease`、FIFO `pendingTeardownTask` 串联、`ownerTeardownTasks`、自动驱逐、并发抢占仲裁、`release` 回滚防重入），并补齐 §7.1 对应全量确定性单测。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter ConversationLifecycleCoordinatorTests
    ```

- **Step 2：`MMAudioObjC` 异常安全边界 target 与 `Package.swift` 接线**
  - 改动文件：`Packages/MiniMateKit/Package.swift`、`Packages/MiniMateKit/Sources/MMAudioObjC/include/MMObjCExceptionCatcher.h`、`Packages/MiniMateKit/Sources/MMAudioObjC/MMObjCExceptionCatcher.m`
  - 改动要点：按 §5.2 新增 `MMAudioObjC` 目标并加入 `MMAudio` 依赖；确认不改动 `App/MiniMate.xcodeproj/project.pbxproj`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift build --target MMAudioObjC
    ```

- **Step 3：`AudioSessionLeaseCoordinator` 与 `AudioSessionController` 租约守卫**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift`
  - 改动要点：按 §5.3 在 `#if os(iOS)` 外新增 `AudioSessionLeaseCoordinator`，更新 `AudioSessionController` 保持 `public` API 零破坏并接入租约激活/停用及 `deinit` 安全停用。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 4：`ObjCExceptionBridge`、`AudioEngineStartOrchestrator` 与 `AVAudioEngineIO` 重构 + 跨平台单测**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`、`Packages/MiniMateKit/Tests/MMAudioTests/AudioEngineLifecycleTests.swift`
  - 改动要点：按 §5.2 与 §5.4 实现 `ObjCExceptionBridge`、`AudioEngineFormatValidation`、`AudioEngineStartOrchestrator`，重构 `#if os(iOS)` `AVAudioEngineIO`（移除 `init()` 构图、先会话激活与 VPIO 再验格式与连播放图、进程级 `hardwareLock`、`stop()` 先 `reset` 置空引擎再停会话、`recoveryQueue.async` 异步恢复、`setPlaybackGain` 加锁、`deinit` 完整安全清理），并补齐 §7.1 全部 `MMAudioTests` 确定性单测。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter AudioEngineLifecycleTests && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 5：`AppComposition` 与 `AvatarScreen` 对话生命周期接线与全量构建**
  - 改动文件：`App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/AvatarScreen.swift`
  - 改动要点：按 §5.5 在 `AppComposition` 持有 `conversationLifecycle`，重构 `AvatarScene` 的 `handleScreenDisappear()`、`startConversation()`、`stopConversation()` 与 `startConversationStreamTasks(engine:)`；核对 `ConversationDebugPanel`、`handleBackground()`、`handleForeground()` 全部零破坏编译。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言，零真实 `Task.sleep` 竞态）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 正例 | 跨实例快速切页：`scene1` 调用 `beginStop`（异步清理被 barrier 挂起），`scene2` 随即 `acquireLease` | `scene2` 在 `scene1` 的 `teardown` 未完成前**绝不返回**（`scene2Started == false`）；放行 barrier 后事件序列严格等于 `["stop1-begin", "stop1-end", "lease2-acquired"]`，且 `activeOwnerID == owner2`、`hasPendingTeardown == false` |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 正例 | 离页调用方即刻销毁（模拟 `AvatarScene` deinit）：调用方仅同步调 `beginStop` 后立即释放自身 | 清理闭包仍完整执行且计数 `teardownCount == 1`，不因调用方释放而被丢弃 |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 边界 | SwiftUI 动画交错：`scene2` 先 `acquireLease`，`scene1` 尚未调用 `beginStop`（随后才迟到调用） | `scene2.acquireLease` 自动先执行并等待 `scene1` 的 `teardown` 完成，再颁发 `lease2`；随后 `scene1` 迟到调用 `beginStop(for: owner1)` 返回 `nil` 且 `activeOwnerID` 仍为 `owner2`（`scene2` 零中断） |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 边界 | 多等待者竞争抢占：`scene1` 清理挂起期间，`scene2` 与 `scene3` 先后调用 `acquireLease` | 清理完成后 `scene2` 的 `acquireLease` 返回 `nil`，仅最新请求 `scene3` 获颁有效 `Lease`（`activeOwnerID == owner3`） |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 异常反例 | 等待期间被 `beginStop(for: owner2)` 或 `Task.cancel()` 中止 | `acquireLease` 返回 `nil`、`activeOwnerID == nil`；若在 `makeConversationEngine` 期间被驱逐，`attachTeardown(for: oldLease)` 返回 `false` |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 异常反例 | 启动失败 `release(lease:teardown:)` 后再遇重复 `beginStop` / 重复 `release` | `teardown` 精确执行 `1` 次（绝不双停），且后续新 `acquireLease` 必须等待该回滚清理完成才获颁租约 |
| `Tests/MMCoreTests/ConversationLifecycleCoordinatorTests.swift` | 兼容回归 | 同 `owner` 先同步 `beginStop` 再异步 `stop`（模拟 `handleScreenDisappear` + `stopConversation`） | 第二次 `stop` 等待同一清理任务完成，清理闭包仅执行 `1` 次且 `hasPendingTeardown == false` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 正例 | `ObjCExceptionBridge.catching` 捕获真实 `NSException` | 抛出 `NSException(name: .internalInconsistencyException, reason: "AVAE _Connect invalid format")` 时进程不崩溃，捕获 `NSError` 满足 `domain == ObjCExceptionBridge.errorDomain`、`code == -1`、`localizedDescription.contains("AVAE _Connect invalid format")` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 兼容回归 | `ObjCExceptionBridge.catching` 正常返回值与 Swift `Error` 透传 | 正常闭包返回精确值；抛出 `AudioIOError.invalidInputFormat` 时捕获精确等值 `AudioIOError.invalidInputFormat`（未被吞错或改写） |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 正例 / 竞态 | `AudioSessionLeaseCoordinator` 新旧实例交错停用 | 实例 A `activate` 得 `tokenA` → 实例 B `activate` 得 `tokenB` → 实例 A 迟到调用 `deactivate(token: tokenA)` 返回 `false` 且停用回调执行次数为 `0`、`hasActiveLease == true`；实例 B `deactivate(token: tokenB)` 返回 `true` 且停用回调执行次数为 `1`、`hasActiveLease == false` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 异常反例 | `AudioSessionLeaseCoordinator.activate` 内部抛错不破坏既有租约 | 实例 A 持有有效租约时，实例 B `activate` 抛错后 `hasActiveLease == true`，随后实例 A `deactivate(token: tokenA)` 仍返回 `true` 并正常停用 |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 正例 | `AudioEngineStartOrchestrator` 严格构图顺序与单次成功 | 记录步骤序列严格等于 `["activateSession", "enableVPIO", "validateFormats", "buildPlaybackGraph", "installTap", "startEngine"]`；`sleepCalls == 0`；返回值 `true` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 正例 | 首次尝试遭遇 `NSException` / `invalidInputFormat` → 回滚 → `120 ms` 退避 → 二次成功 | `attemptCount == 2`、`rollbackCount == 1`、`recordedSleepDurations == [.milliseconds(120)]`、返回值 `true` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 异常反例 | 两次尝试均抛 `NSException` 或 `invalidInputFormat` | `attemptCount == 2`、`rollbackCount == 2`、精确抛出 `AudioIOError.engineStartFailed`（含异常描述）或 `AudioIOError.invalidInputFormat` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 异常反例 | `.microphonePermissionDenied` 绝不重试 | `attemptCount == 1`、`sleepCalls == 0`、直接抛出 `AudioIOError.microphonePermissionDenied` |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 边界 | 退避期间收到 `stop()`（`shouldContinue` 翻 `false`）或 `Task.cancel()` | 不执行第 2 次尝试（`attemptCount == 1`），返回 `false` 且不抛错 |
| `Tests/MMAudioTests/AudioEngineLifecycleTests.swift` | 边界 | `AudioEngineFormatValidation.isValid` 全边界覆盖 | `(48000, 1) == true`、`(0, 1) == false`、`(48000, 0) == false`、`(.nan, 1) == false`、`(.infinity, 1) == false`、`(-16000, 1) == false` |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标单测（macOS）
cd Packages/MiniMateKit && swift test --filter ConversationLifecycleCoordinatorTests
cd Packages/MiniMateKit && swift test --filter AudioEngineLifecycleTests

# 2. 全量纯逻辑单测（macOS，基线 512 + 本次新增用例全绿）
cd Packages/MiniMateKit && swift test

# 3. iOS 单模块条件编译（验证 #if os(iOS) 与 MMAudioObjC 链接零告警）
cd Packages/MiniMateKit && xcodebuild -scheme MMCore \
  -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio \
  -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug 与 Release 无签名构建（验证 App 与 MMAudioObjC 传递链接及零新增告警）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 静态脱敏与仓库状态核查（确认未触碰 project.pbxproj 及其他 Non-Goals 文件）
git status -sb
```
> 沙盒环境运行 `swift test` 时按 §3.2 附带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。

#### 7.3 真机压力复现与回归验收步骤（供用户确认验收）
1. 使用 `./scripts/deploy-ios.sh` 将 Debug 构建部署至真机。
2. **高频切页压力测试（复现原 Issue 004 路径）**：连续快速往返「主页 → 形象页（等待 0.2–1.5 s 或立即返回）→ 设置 → 记忆 → 返回主页 → 形象页」至少 **20 次**（覆盖启动未完即退页、正常连接后快速退页、刚退页立即重进）：
   - 预期：全程 **0 闪退**；每次停留在形象页后对话正常进入 `connected` 并可正常收音与播报；退出形象页回到主页/设置页后系统状态栏麦克风橙点在 1 s 内熄灭（证明无后台 `AVAudioEngineIO` 泄漏）。
3. **调试面板热重启与前后台切换测试**：在形象页打开调试面板连续点击「重启对话」5 次、以及切后台再切回前台 5 次：
   - 预期：全程 **0 闪退**、AEC 回声消除正常（播报时不自触发打断）、口型联动与记忆保存正常。
4. 验收后确认无新增 `MiniMate-*.ips` 崩溃日志。

---

### 8. 项目附加产出要求（仅在用户明确确认验收后收口时执行）
- 更新 [docs/issues/004-avaudioengine-voice-processing-crash.md](file:///Users/hzjconan/workspace/mini-mate/docs/issues/004-avaudioengine-voice-processing-crash.md)：状态更新为「已修复待观察 / 已验收」，补充四项根因、修复方案摘要与真机压测结果。
- 同步 [docs/CODEBASE_MAP.md](file:///Users/hzjconan/workspace/mini-mate/docs/CODEBASE_MAP.md)：
  - `MMCore` 行补充 `ConversationLifecycleCoordinator`；
  - `MMAudio` 行补充内部 ObjC 异常桥 `MMAudioObjC`（`MMObjCExceptionCatcher`）、`AudioSessionLeaseCoordinator` 与延迟 VPIO 构图；
  - 第 4 节依赖方向补充 `MMAudio → MMCore, MMAudioObjC`（`MMAudioObjC` 仅依赖系统 `Foundation`）。
- 同步 [docs/HANDOFF_LEDGER.md](file:///Users/hzjconan/workspace/mini-mate/docs/HANDOFF_LEDGER.md)：
  - 删除第 1 节已解决的 `[MMAudio / issue-004]` 待办；
  - 在第 2 节补录一条简明陷阱（`AVAudioEngine` 必须先激活 `AVAudioSession` 并对未连接节点调用 `setVoiceProcessingEnabled(true)` 后再访问 `mainMixerNode`，且 Swift 需经 ObjC 类方法 `+perform:error:` 兜底 `AVFAudio` `NSException`；SwiftUI 离页停引擎禁靠 `Task { [weak self] }`）；
  - 在第 3 节记录本次收口契约变更并确保台账严格 `≤ 100` 行。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件（尤其是 `App/MiniMate.xcodeproj/project.pbxproj` 或 `RealtimeTextConversationEngine.swift`）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、隐私、只读或隔离红线；
  5. 实测发现新的编译器、SwiftPM 链接或环境阻断问题（例如 `MMAudioObjC` 在 iOS `xcodebuild` 出现意外链接错误）。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

---

## 独立复审闭环记录

- **闭环结果**：Round 2 一致通过（阻断项 = 0，无未决异议），已回收 `implementer-issue004` 与 `reviewer-issue004` 节点。
- **实现通道**：隔离单节点 `implementer-issue004`（`gemini-4-neon-medium` / Gemini 4 Neon (Medium)，因改动 10 文件触发隔离阈值）。
- **复审档位与通道**：标准档，独立只读单节点 `reviewer-issue004`（`gemini-4-neon-high` / Gemini 4 Neon (High)），两轮送审前后整树指纹均字节级零修改（Round 2 `T_CUR = 59bb6146934e554f5587b2f99df9dce83989c576`）。
- **每轮问题与处置**：
  - **Round 1（3 项阻断项，全盘根因修复）**：① `AudioEngineStartOrchestrator` 升级 `AttemptSteps` + `runOrderedAttempt(_:)` 真正编排 6 步构图与回滚，`AudioEngineLifecycleTests` 改用 spy 回调消除自证假阳性；② 新增 `ObjCExceptionBridge.performIsolatedSteps` 与 `teardownEngineSafely` 令 3 处清理路径 5 步各自独立 `catching` 并补真实 `NSException` 回归单测；③ 为 `enqueue`/`flush`/`cancel`/`recoverEngineAfterRouteOrInterruption` 中全部 `AVAudioPlayerNode` 调度与启停补齐 `ObjCExceptionBridge.catching`（`scheduleBuffer` 失败同步回滚 `tracker`）。
  - **Round 2（0 阻断）**：3 项阻断项全部复核根治通过；1 条低风险非阻断备忘（`AudioIO.swift:1063-1066` 失败回滚可后续改 `removeLast()` 精确回退尾部项）。
- **最终门禁实测**（实施方与审查员双侧独立复跑一致）：
  - 全量 `swift test --disable-sandbox`：**530 tests in 58 suites passed**（较基线 512/56 新增 18/2：`ConversationLifecycleCoordinatorTests` 7/7 + `AudioEngineLifecycleTests` 11/11，0 failed / 0 skipped）；
  - `MMCore` iOS、`MMAudio` iOS（含 `MMAudioObjC`）、`MiniMate` iOS Simulator Debug / Release 4 项构建全部 `** BUILD SUCCEEDED **`（零新增告警）；
  - 待用户真机高频切页压测验收。
