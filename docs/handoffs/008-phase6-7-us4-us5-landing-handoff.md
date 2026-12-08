# 008 Phase 6 US4（发热/低电量自动降档）+ Phase 7 US5 方案 1（全天候轻量化渲染）联合执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `c384d20`（全量单测基线 `729/729，80 suites`）
- **关键基线**：iOS 26.0 部署目标 / 本机 `iPhoneOS27.0.sdk` + `iPhoneSimulator27.0.sdk` / 参考真机 iPhone 16 Pro Max（iOS 27.2.1，Release）；当前工作区留有未提交的 T036 临时原型（4 个未跟踪文件 + 3 个源码临时改动）与已落盘的 `specs/008-always-on-power/research.md` R5 实测结论及 `docs/handoffs/008-phase7-us5-r5-render-research-handoff.md` 调研留档
- **拍板决议摘要**：2026-12-08 用户全选推荐项 1A 2A——单方向光主光默认强度设为 `2300`（保留 `#if DEBUG` `-light` 覆盖）；删除无对应补光实体的 `#if DEBUG` `-fill` 参数解析。

> **红线声明**
> - **隐私红线（继承 `AGENTS.md`）**：严禁读取用户配置的其他模型厂商任何信息（连厂商名称都不行），严禁打开 `MMConversation/Realtime`、`TTS`、`Registry` 目录；严禁在仓库、日志或测试夹具中写入 API Key。
> - **RealityKit 骨架防飞出铁律（`docs/HANDOFF_LEDGER.md` §2）**：严禁改动 `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift`，严禁破坏 `guard playback == nil else { return }` 与整骨架 `skeletonJointNames`。
> - **定向清理红线**：清理 T036 临时原型时**严禁使用 `git checkout -- .`、`git reset --hard` 或 `git clean -fd`**；必须**完整保留** `specs/008-always-on-power/research.md` 已写入的 R5 实测结论、`docs/handoffs/008-phase7-us5-r5-render-research-handoff.md` 历史调研执行单留档以及本执行单。
> - **零第三方依赖 + Swift 6 严格并发 + 纯逻辑测试先行**：仅使用系统框架；`MMCore`、`MMPerception` 改动先补齐/更新 Swift Testing 确定性单测。
> - 设计阶段仅创建本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/008-always-on-power/tasks.md` 任务项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：在同一实施单中完成三项闭环工作——① **定向清理工作区未提交的 T036 临时原型**（保留 `research.md` R5 实测结论与 T036 调研执行单）；② **落地 Phase 6 US4（T034）**：发热与低电量模式实时自动降档（`.fair` 手势上限同步收紧至 `8 Hz`、`AvatarScene` 实时监听低电量模式与热状态变化并驱动 `PowerProfileResolver` 下发）；③ **落地 Phase 7 US5 方案 1（T037）**：在现有 `RealityView` 上全天候启用轻量化渲染（关闭 4× MSAA 与后处理 + 合并双方向光为单主光 `2300`），保持 `supportsReducedRenderRate = false`。复审通过后，由用户在真机 Release 一并执行 **T035 + T038** 真机验收（低电量模式、Xcode 模拟热状态 `.fair`/`.serious`/`.critical` 以及场景 C 无人档 / 场景 A 在场功耗复测）。
- **选择理由**：前置依赖已全部核验（`main @ c384d20` 已完成 T001–T033，其中 T024 已按 R2 门禁跳过；T036 真机 R5 实测已回写 `specs/008-always-on-power/research.md`）。R5 实测表明组 3（`RealityView` 关 MSAA/后处理 + 单方向光）可零换宿主把 GPU 影响降低 23%（`5.2 → 4.0`，整机 `21.9%/hr`）且观感可接受；用户已拍板不单独提交 T036 原型，直接清理原型并合并落地 T034 与 T037 方案 1，一次真机 Release 编译即可联合验证 US4 与 US5。
- **摸底关键发现**：
  1. **热状态在无感知帧或调试面板开启期间存在刷新断层**：`c384d20` 中 `AvatarScene` 仅在 `syncARKitStabilityState`（感知帧或稳定压测 `tick()`）被动同步 `thermalState`，且同步后从未重新触发 `applyPowerProfileIfNeeded()`；同时 `currentPowerConditions()` 硬编码 `isLowPowerModeEnabled: false`。因此打开调试面板后（底层 `RealityView` 暂停）切换低电量模式或用 Xcode 模拟热状态时，`lastAppliedPowerProfile` 会滞后显示旧的 `12 / 3 Hz`。本次将在 `AvatarScene` 中直接复用非隔离 `NotificationObserverBag` 订阅 `NSProcessInfoPowerStateDidChange` 与 `ProcessInfo.thermalStateDidChangeNotification`，并在进前台/进页/启动感知/刷新面板时同步校验，彻底消除通知丢失与展示分裂。
  2. **双热表一致性已有跨模块单测守卫**：`ThermalGesturePolicy.maxRate(for:)`（`MMPerception`）与 `PowerProfileResolver.thermalCeilingHz(for:)`（`MMCore`）两处 `.fair` 当前均为 `15.0`，且 `AdaptiveGestureRateTests.powerProfileThermalTableMatchesThermalGesturePolicy()` 已校验两者强一致；同时 `ARKitPerceptionSource` 全部 5 处热限流均复用 `ThermalGesturePolicy.effectiveRate`，清理完 R5 临时改动后 `ARKitPerceptionSource.swift` 零业务改动即自动生效 `.fair → 8 Hz`。
  3. **单光合并全仓无 `-fill` 外部依赖**：全仓搜索确认仅 `AvatarScene.init` 的 `#if DEBUG` 块解析过 `-fill`，无任何脚本或测试引用；`RealityViewRenderingEffects` 5 项精简属性（`antialiasing = .none`、`motionBlur = .disabled`、`depthOfField = .disabled`、`cameraGrain = .disabled`、`dynamicRange = .standard`）已在 `iPhoneOS27.0.sdk` 真机 Release 与模拟器实测通过，直接永久写在 `RealityView` `make` 闭包即可，无需 `update:` 闭包或宿主切换状态。

### 2. 待用户拍板的决策清单

1. **单方向光主光默认强度**
   - **1A（推荐）**：主光 `intensity = 2300`（原双光 `2000 + 900` 合并后的均衡折中，兼顾整体亮度与高光区不过曝；仍保留 `#if DEBUG` 的 `-light <值>` 启动参数供真机微调）。
   - **1B**：沿用 R5 组 3 实测时的 `2400`（`2000 × 1.2`）。*差量：若选 1B，仅需将下篇 §5.4 与 §6 Step 4 中的主光默认强度 `2300` 改为 `2400`。*
2. **`#if DEBUG` 旧 `-fill` 启动参数清理**
   - **2A（推荐）**：直接删除 `AvatarScene.init` 中已无对应补光实体的 `-fill` 启动参数解析（全仓零引用），仅保留 `-light`。
   - **2B**：删除补光实体但保留 1 行注释说明 `-fill` 已随单光合并废弃。*差量：若选 2B，仅在下篇 §6 Step 4 的灯光初始化处增加 1 行废弃说明注释，无行为差异。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 工作区 T036 未提交现状清单（实测 `git status --short`）

| 路径 | 当前 Git 状态 | 本单处理策略 |
| :--- | :--- | :--- |
| `specs/008-always-on-power/research.md` | `M`（仅 R5 行已写入实测结论） | **严禁回退，完整保留** |
| `docs/handoffs/008-phase7-us5-r5-render-research-handoff.md` | `??`（T036 历史调研执行单） | **严禁删除，完整保留** |
| `docs/handoffs/008-phase6-7-us4-us5-landing-handoff.md` | `??`（本执行单） | **严禁删除，完整保留** |
| `App/MiniMate/Power/R5RenderExperiment.swift` | `??`（T036 临时原型） | **删除** |
| `App/MiniMate/Power/RealityRendererHostView.swift` | `??`（T036 临时原型） | **删除** |
| `Packages/MiniMateKit/Sources/MMPerception/FaceTrackingVideoFormatSelector.swift` | `??`（T036 临时原型） | **删除** |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | `??`（T036 临时原型） | **删除** |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | `M`（含 R5 临时调试分区） | **定向 `git checkout HEAD --` 还原，后续不改** |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | `M`（含 R5 临时 720p 格式钩子） | **定向 `git checkout HEAD --` 还原，后续不改** |
| `App/MiniMate/Screens/AvatarScreen.swift` | `M`（含 R5 临时宿主/实验代码） | **先定向 `git checkout HEAD --` 还原至 `c384d20`，再叠加 T034 + T037** |

#### 3.2 现有代码锚点（均以清理 T036 后回归的 `c384d20` 基线行号为准）

| 模块/符号 | 精确位置（`c384d20` 基线） | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ThermalGesturePolicy` | `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift:4-32` | `maxRate(for:)` 当前将 `.nominal, .fair` 合并返回 `15.0`；需拆分 `.fair → 8.0` 并更新注释。全仓调用方：`ARKitPerceptionSource.swift`（5 处）、`AvatarScreen.swift`（4 处）、`AdaptiveGestureRateTests.swift`、`HandGestureClassifierTests.swift` |
| `PowerProfileResolver.thermalCeilingHz(for:)` | `Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift:118-127` | 内置热表 `case .fair: return 15` 需同步改为 `8`；第 89–97 行 `thermalHot` 维持 `.nominal, .fair → false`（PP-5 契约不变） |
| `HandGestureClassifierTests` 热策略单测 | `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift:749-761` | 第 753 行 `.fair` 期望从 `12` 改为 `8`，并补 `maxRate(for: .fair) == 8` 与 `configuredHz: 6` 在 `.fair` 仍为 `6` 的边界断言 |
| `PowerProfileResolverTests` | `Packages/MiniMateKit/Tests/MMCoreTests/PowerProfileResolverTests.swift:24-44` | 现有仅测 `.serious` / `.critical` 与低电量单条件，需补 `.fair`、`fair + 低电量`、`away + fair`、`critical + 低电量` 与 `.fair` 不降人脸帧率断言 |
| `AdaptiveGestureRateTests` 交叉一致性测试 | `Packages/MiniMateKit/Tests/MMPerceptionTests/AdaptiveGestureRateTests.swift:79-88` | 校验 `PowerProfileResolver` 与 `ThermalGesturePolicy` 在 `[.nominal, .fair, .serious, .critical]` 100% 一致，无需改动 |
| `NotificationObserverBag` | `App/MiniMate/Power/ScreenBrightnessController.swift:22-49` | 非隔离线程安全通知令牌容器（`OSAllocatedUnfairLock` + `deinit` 自动 `removeAll()`）；当前为 `private`，提升为 `internal` 供 `AvatarScene` 复用，避免重复实现并满足 Swift 6 `@MainActor deinit` 规则 |
| `AvatarScene` 存储属性与热/低电量观测 | `App/MiniMate/Screens/AvatarScreen.swift:136-162` | 已有 `thermalState`、`effectiveGestureRateHz`；需增补 `isLowPowerModeEnabled` 与 `@ObservationIgnored private let systemPowerObserverBag = NotificationObserverBag()` |
| `AvatarScene.init` 灯光与初始化 | `App/MiniMate/Screens/AvatarScreen.swift:247-324` | 第 268–319 行构造 `light`（`2000`）与 `fill`（`900`）；合并为单方向光 `intensity: Float = 2300`（移除 `fill` 与 `-fill`），并在 `init` 注册系统低电量与热状态观察者 |
| `AvatarScene.startPerception` / `handleForeground` / `handleScreenAppear` / `setDebugPanelPresented` | `App/MiniMate/Screens/AvatarScreen.swift:412-417, 542-574, 576-593, 948-964` | 需在 `applyPowerProfileIfNeeded()` 前同步刷新一次系统低电量与热状态，防后台/离页期间漏通知 |
| `AvatarScene.refreshPowerDiagnostics` | `App/MiniMate/Screens/AvatarScreen.swift:675-712` | 面板打开期 1 Hz 采样；先同步一次系统功耗状态再生成快照，确保低电量/热状态与 `profile` 强一致 |
| `AvatarScene.currentPowerConditions` / `applyPowerProfileIfNeeded` | `App/MiniMate/Screens/AvatarScreen.swift:770-845` | 第 774 行 `isLowPowerModeEnabled: false` 改为真实属性 `isLowPowerModeEnabled`；`supportsReducedFaceTrackingRate` 与 `supportsReducedRenderRate` 均保持 `false` |
| `AvatarScene.syncARKitStabilityState` | `App/MiniMate/Screens/AvatarScreen.swift:890-908` | 同步 `arkitSource.currentThermalState` 发现 `thermalState` 变化时，立即调用 `applyPowerProfileIfNeeded()` 兜底 |
| `AvatarScreen.body` (`RealityView`) | `App/MiniMate/Screens/AvatarScreen.swift:2391-2403` | 在 `RealityView` `make` 闭包中永久写入 `renderingEffects` 5 项轻量化设置 |
| `AvatarDebugPanel` 能耗分区 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:280-318` | 已完整展示 `低电量模式`、`热状态`、`手势采样率（上限/巡检/当前）`、`人脸追踪帧率`，还原至 `c384d20` 后无需新增修改 |

#### 3.3 环境与第三方依赖实测陷阱

1. **Swift 6 `@MainActor deinit` 与 `NotificationCenter` 隔离陷阱**：
   - `AvatarScene` 标注 `@MainActor`，在 `deinit` 中直接访问隔离属性注销 `NotificationCenter` 观察者会触发 Swift 6 编译错误 → **必须复用 `NotificationObserverBag`**（已用 `OSAllocatedUnfairLock` 实现 `@unchecked Sendable` 非隔离存储与自动 `deinit` 清理），并确保回调中严禁强引用 `self`（`[weak self]`）且按 `Thread.isMainThread` 分流 `MainActor.assumeIsolated` / `Task { @MainActor [weak self] in ... }`。
2. **`NSProcessInfoPowerStateDidChange` 派发线程不确定**：
   - Apple 文档明确 `Notification.Name.NSProcessInfoPowerStateDidChange` 与 `ProcessInfo.thermalStateDidChangeNotification` 可在任意后台线程派发（`queue: nil`）→ 回调内必须安全切换 `@MainActor` 后再读取/写入 `AvatarScene` 状态，严禁在非主线程直接 `MainActor.assumeIsolated`。
3. **双热状态观察者顺序与 `ARKitPerceptionSource.effectiveGestureRateHz` 一致性**：
   - `ARKitPerceptionSource`（`start()` 内）与 `AvatarScene` 都会收到 `ProcessInfo.thermalStateDidChangeNotification`。升温降档（如 `.nominal → .fair/.serious/.critical`）时，`AvatarScene` 调用 `perceptionSource?.setGestureRates(ceilingHz: profile.gestureCeilingHz, scoutHz: profile.gestureScoutHz)` 已直接把 `adaptiveGestureRate.ceilingHz` 压到目标上限，不依赖两者回调先后；降温回升（如 `.critical → .nominal`）时，若 `AvatarScene` 回调微秒级先于 `ARKitPerceptionSource` 回调，随后下一帧或 1 Hz `refreshPowerDiagnostics()` 会立刻把 `effectiveGestureRateHz` 刷新至恢复值，严禁因此改动 `ARKitPerceptionSource` 协议或内部锁逻辑。
4. **`iPhoneOS27.0.sdk` `RealityViewRenderingEffects` 实测确认**：
   - 已在 R5 原型中通过 `iPhoneOS27.0.sdk`（真机 Release）与 `iPhoneSimulator27.0.sdk` 验证：`RealityViewCameraContent.renderingEffects` 精确支持：
     - `antialiasing = .none`
     - `motionBlur = .disabled`
     - `depthOfField = .disabled`
     - `cameraGrain = .disabled`
     - `dynamicRange = .standard`
5. **沙盒内 `swift test` Clang Module Cache 权限（继承 `HANDOFF_LEDGER.md` §2）**：
   - 沙盒内运行单测须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（常规本机终端直接 `swift test`）。
6. **`AvatarScene` 非 ARKit 降级分支的 `effectiveGestureRateHz` 初始值与刷新**：
   - `AvatarScene.init` 第 155 行初始化 `effectiveGestureRateHz` 与非 ARKit 分支计算逻辑保留即可；`applyPowerProfileIfNeeded()` 下发后会由真实 `ARKitPerceptionSource`（iOS）或 `lastAppliedPowerProfile`（非 ARKit / macOS）驱动展示。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `App/MiniMate/Power/R5RenderExperiment.swift` | 删除 | 清理 T036 临时原型 |
| `App/MiniMate/Power/RealityRendererHostView.swift` | 删除 | 清理 T036 临时原型 |
| `Packages/MiniMateKit/Sources/MMPerception/FaceTrackingVideoFormatSelector.swift` | 删除 | 清理 T036 临时原型 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 删除 | 清理 T036 临时原型 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 定向还原至 `HEAD` | 移除 R5 临时调试分区，保留原有完整 US1/US2/US4 观测面板 |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 定向还原至 `HEAD` | 移除 R5 临时 720p 格式钩子，自动继承 `ThermalGesturePolicy` `.fair → 8.0` |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift` | 修改 | 更新 `.fair` 期望（`12 → 8`），补充 `maxRate(for: .fair) == 8` 与 `configuredHz < 8` 边界断言 |
| `Packages/MiniMateKit/Tests/MMCoreTests/PowerProfileResolverTests.swift` | 修改 | 补充 `.fair`、`.fair + 低电量`、`away + .fair`、`.critical + 低电量` 及 `.fair` 人脸追踪率不变的确定性单测 |
| `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift` | 修改 | `maxRate(for:)` 将 `.fair` 从 `15.0` 改为 `8.0` 并更新注释 |
| `Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift` | 修改 | `PowerProfileResolver.thermalCeilingHz(for:)` 将 `.fair` 从 `15` 改为 `8` |
| `App/MiniMate/Power/ScreenBrightnessController.swift` | 微调 | 仅将 `private final class NotificationObserverBag` 提升为 `internal`（去掉 `private`）供 `AvatarScene` 复用，不改变任何运行时逻辑 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 先还原至 `HEAD` 再修改 | 落地 T034（实时监听低电量模式与热状态变化、`currentPowerConditions()` 传入真实值、生命周期与面板同步刷新）与 T037 方案 1（`RealityView` 永久精简 `renderingEffects` + 单方向光 `2300` 移除 `fillLight` 与 `-fill`） |

#### 4.2 明确不做清单（Non-Goals）

- **严禁回退或修改 `specs/008-always-on-power/research.md`** 与 **`docs/handoffs/008-phase7-us5-r5-render-research-handoff.md`**（R5 实测结论与历史执行单只读留档；T035/T038 真机实测数据待用户验收后另行回写）。
- **严禁修改 `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift`** 及 `MMAvatar` 目录下任何文件。
- **严禁将 `PowerConditions.supportsReducedFaceTrackingRate` 或 `supportsReducedRenderRate` 设为 `true`**（R2 未通过跳过 T024；US5 按方案 1 不换宿主降帧）。
- **严禁修改 `PerceptionSource.swift`、`ScriptedPerceptionSource.swift`、`AdaptiveGestureRate.swift`、`PresenceTier.swift`、`BrightnessSession.swift`、`AppComposition.swift` 或 `minimate.usdz`**。
- **严禁修改 `AvatarDebugPanel.swift` 的功能逻辑**（仅定向还原 T036 临时改动即可）。
- **严禁读取或修改 `MMConversation/Realtime`、`TTS`、`Registry` 目录**，严禁引入第三方依赖。
- **严禁在用户明确确认真机验收前勾选 `specs/008-always-on-power/tasks.md`、更新台账/地图、`git commit` 或 `git push`**。

---

### 5. 精确接口与行为契约

#### 5.1 `ThermalGesturePolicy.maxRate(for:)`（T034）
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift`
  ```swift
  public static func maxRate(for state: ProcessInfo.ThermalState) -> Double
  ```
- **精确映射表**（对齐 `specs/008-always-on-power/contracts/presence-power.md` PP-2 与 `specs/002-m1-presence/plan.md`）：
  - `.nominal` → `15.0`
  - `.fair` → `8.0`
  - `.serious` → `5.0`
  - `.critical` → `0.0`
  - `@unknown default` → `5.0`
- **边界与兼容**：`effectiveRate(configuredHz:thermalState:)` 签名与夹紧逻辑不变（`<= 0` 或非有限值返回 `0.0`，先夹紧到 `15.0` 再与 `maxRate(for:)` 取 `min`）。

#### 5.2 `PowerProfileResolver.thermalCeilingHz(for:)`（T034）
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift`
  ```swift
  private static func thermalCeilingHz(for state: ProcessInfo.ThermalState) -> Double
  ```
- **精确映射表**（必须与 `ThermalGesturePolicy.maxRate(for:)` 逐项一致）：
  - `.nominal` → `15`
  - `.fair` → `8`
  - `.serious` → `5`
  - `.critical` → `0`
  - `@unknown default` → `5`
- **既有契约不变**：`thermalHot` 保持 `.nominal, .fair → false`、`.serious, .critical, @unknown default → true`；`lowPowerCeilingHz = 5`、`lowPowerScoutHz = 2` 不变；叠加规则继续取最小值（例如 `.present + .fair + isLowPowerModeEnabled: true` → `ceiling = min(12, 15, 8, 5) = 5`、`scout = min(3, 2, 5) = 2`）。

#### 5.3 `NotificationObserverBag` 复用与 `AvatarScene` 系统功耗状态监听（T034）
- **复用锚点**：将 `App/MiniMate/Power/ScreenBrightnessController.swift:27` 的 `NotificationObserverBag` 改为 `internal`（移除 `private` 关键字；内部 `UncheckedObserverToken` 仍保持 `private`），禁止在 `AvatarScreen.swift` 重复定义第二份观察者容器。
- **`AvatarScene` 新增属性**：
  ```swift
  private(set) var isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
  @ObservationIgnored private let systemPowerObserverBag = NotificationObserverBag()
  ```
- **通知注册与生命周期契约**：
  - 在 `AvatarScene.init` 末尾调用 `registerSystemPowerObservers()`，向 `NotificationCenter.default` 注册 2 条通知（`object: nil, queue: nil`）：
    1. `Notification.Name.NSProcessInfoPowerStateDidChange`
    2. `ProcessInfo.thermalStateDidChangeNotification`
  - 两条回调均弱引用 `self`，严格按线程安全切回 `@MainActor`：
    ```swift
    if Thread.isMainThread {
        MainActor.assumeIsolated {
            self?.refreshSystemPowerState(reapplyProfile: true)
        }
    } else {
        Task { @MainActor [weak self] in
            self?.refreshSystemPowerState(reapplyProfile: true)
        }
    }
    ```
  - 统一同步方法：
    ```swift
    private func refreshSystemPowerState(reapplyProfile: Bool) {
        let latestLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let latestThermal = ProcessInfo.processInfo.thermalState
        var didChange = false
        if isLowPowerModeEnabled != latestLowPower {
            isLowPowerModeEnabled = latestLowPower
            didChange = true
        }
        if thermalState != latestThermal {
            thermalState = latestThermal
            didChange = true
        }
        guard didChange else { return }
        if reapplyProfile {
            applyPowerProfileIfNeeded()
        }
        if isDebugPanelPresented {
            refreshPowerDiagnostics()
        }
    }
    ```
  - **全路径刷新钩子（防后台/休眠/无感知帧漏通知）**：
    1. `startPerception()`：在 `if isSceneActive` 块中 `applyPowerProfileIfNeeded()` 之前调用 `refreshSystemPowerState(reapplyProfile: false)`；
    2. `handleForeground()`：在 `sceneLifecycle.enterForeground()` 之后、首个 `applyPowerProfileIfNeeded()` 之前调用 `refreshSystemPowerState(reapplyProfile: false)`；
    3. `handleScreenAppear()`：在 `applyPowerProfileIfNeeded()` 之前调用 `refreshSystemPowerState(reapplyProfile: false)`；
    4. `setDebugPanelPresented(_ presented: Bool)`：当 `presented == true` 时在 `evaluatePresenceTier` 前调用 `refreshSystemPowerState(reapplyProfile: false)`（紧随的 `evaluatePresenceTier` 会触发 `applyPowerProfileIfNeeded()`）；
    5. `refreshPowerDiagnostics()`：在解析 `profile` 前先调用 `refreshSystemPowerState(reapplyProfile: true)`，快照中的 `isLowPowerModeEnabled` 与 `thermalState` 直接读取 `self.isLowPowerModeEnabled` 与 `self.thermalState`，保证面板展示与当前已下发 `PowerProfile` 100% 强一致；
    6. `syncARKitStabilityState(at:)`：若发现 `thermalState != latestThermal`，在更新 `thermalState = latestThermal` 后立即调用 `applyPowerProfileIfNeeded()`。
  - **`currentPowerConditions()` 精确输出**：
    ```swift
    private func currentPowerConditions() -> PowerConditions {
        PowerConditions(
            tier: presenceTierPolicy.tier,
            thermalState: thermalState,
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            isPhotoFlowLocked: false,
            configuredGestureHz: 12.0,
            supportsReducedFaceTrackingRate: false,
            supportsReducedRenderRate: false
        )
    }
    ```
  - **不变量守卫**：热状态或低电量切换只更新 `PowerProfile`（下发手势上限/巡检频率），不向情绪状态机注入事件（A-3）、不关闭 `isIdleTimerDisabled`（A-4）、不中断人脸追踪。

#### 5.4 `AvatarScene` 单方向光与 `RealityView` 轻量化渲染（T037 方案 1）
- **单方向光契约（`AvatarScene.init`）**：
  - 主光默认强度 `var intensity: Float = 2300`；保留 `#if DEBUG` 下 `-light <Float>` 启动参数覆盖；删除 `fillIntensity`、`fill` 实体、`root.addChild(fill)` 及 `-fill` 启动参数解析。
  - 保留主光朝向 `simd_quatf(angle: -.pi / 4, axis: [1, 0, 0])` 与 `light.shadow = nil`，挂载至 `root.addChild(light)`。
- **`RealityView` 轻量化渲染契约（`AvatarScreen.body`）**：
  - 在 `AvatarScene` 中提供静态或实例辅助方法（或在 `RealityView` `make` 闭包直接调用）：
    ```swift
    static func applyLightweightRenderingEffects(to content: inout RealityViewCameraContent) {
        content.renderingEffects.antialiasing = .none
        content.renderingEffects.motionBlur = .disabled
        content.renderingEffects.depthOfField = .disabled
        content.renderingEffects.cameraGrain = .disabled
        content.renderingEffects.dynamicRange = .standard
    }
    ```
  - 在 `AvatarScreen.body` 的 `RealityView { (content: inout RealityViewCameraContent) in ... }` 中紧接 `content.camera = .virtual` 后调用 `AvatarScene.applyLightweightRenderingEffects(to: &content)`。
  - 不使用 `update:` 闭包，不新增任何实验开关或第二套渲染宿主。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：定向清理工作区未提交的 T036 临时原型（保护 `research.md` 与历史执行单）**
  - 删除 4 个未跟踪临时文件：
    ```bash
    rm App/MiniMate/Power/R5RenderExperiment.swift \
       App/MiniMate/Power/RealityRendererHostView.swift \
       Packages/MiniMateKit/Sources/MMPerception/FaceTrackingVideoFormatSelector.swift \
       Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift
    ```
  - 定向还原 3 个被 T036 临时修改的已跟踪文件（**严禁**对 `specs/008-always-on-power/research.md` 执行 checkout）：
    ```bash
    git checkout HEAD -- \
      App/MiniMate/Screens/AvatarScreen.swift \
      App/MiniMate/Screens/Debug/AvatarDebugPanel.swift \
      Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift
    ```
  - 最小验证命令（确认仅保留 `research.md` 修改与两份 handoff 未跟踪文件，且单测回到基线 `729/729`）：
    ```bash
    git status --short
    git diff specs/008-always-on-power/research.md | head -n 20
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "PowerProfileResolverTests|AdaptiveGestureRateTests|HandGestureClassifierTests"
    ```

- **Step 2：测试先行——更新并扩充 `MMPerceptionTests` 与 `MMCoreTests` 热降档确定性断言（T034）**
  - 改动文件：
    - `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift`
    - `Packages/MiniMateKit/Tests/MMCoreTests/PowerProfileResolverTests.swift`
  - 改动要点：
    - `HandGestureClassifierTests.thermalGesturePolicyEffectiveRateMatchesSpec()`：将 `.fair` 下 `configuredHz: 12` 期望由 `12` 改为 `8`；增补 `ThermalGesturePolicy.maxRate(for: .nominal) == 15`、`.fair == 8`、`.serious == 5`、`.critical == 0` 以及 `effectiveRate(configuredHz: 6, thermalState: .fair) == 6`；
    - `PowerProfileResolverTests`：新增确定性测试覆盖 `.fair`（`present` → `8/3`、`away` → `2/2`、`.fair + lowPower` → `5/2`、`.critical + lowPower` → `0/0`、`.fair + supportsReducedFaceTrackingRate: true` → `.full`）。
  - 最小验证命令（验证新断言先失败——Red）：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "PowerProfileResolverTests|HandGestureClassifierTests"
    ```

- **Step 3：落地 `ThermalGesturePolicy` 与 `PowerProfileResolver` `.fair → 8`（T034 纯逻辑）**
  - 改动文件：
    - `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift`
    - `Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift`
  - 改动要点：
    - 按 §5.1 与 §5.2 将两处 `.fair` 热上限同步改为 `8.0` / `8`，并同步更新 `ThermalGesturePolicy` 注释；
    - 确认 `AdaptiveGestureRateTests.powerProfileThermalTableMatchesThermalGesturePolicy` 交叉一致性测试绿灯。
  - 最小验证命令（Green）：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "PowerProfileResolverTests|AdaptiveGestureRateTests|HandGestureClassifierTests"
    ```

- **Step 4：App 侧落地 T034（低电量/热状态实时监听）+ T037 方案 1（单方向光 + 永久轻量化渲染）**
  - 改动文件：
    - `App/MiniMate/Power/ScreenBrightnessController.swift`
    - `App/MiniMate/Screens/AvatarScreen.swift`
  - 改动要点：
    - `ScreenBrightnessController.swift`：将 `NotificationObserverBag` 访问级别由 `private` 改为 `internal`；
    - `AvatarScreen.swift`：
      1. **T034**：按 §5.3 新增 `isLowPowerModeEnabled`、`systemPowerObserverBag`、`registerSystemPowerObservers()`、`refreshSystemPowerState(reapplyProfile:)`；在 `init` 注册通知；在 `startPerception`、`handleForeground`、`handleScreenAppear`、`setDebugPanelPresented(true)`、`refreshPowerDiagnostics`、`syncARKitStabilityState` 接入同步；`currentPowerConditions()` 传入真实 `isLowPowerModeEnabled`（保持 `supportsReducedFaceTrackingRate = false`、`supportsReducedRenderRate = false`）；
      2. **T037**：按 §5.4 在 `AvatarScene.init` 将主光默认强度改为 `2300` 并移除 `fill` 补光与 `-fill` 参数；新增 `AvatarScene.applyLightweightRenderingEffects(to:)` 并在 `AvatarScreen.body` 的 `RealityView` `make` 闭包中永久启用 5 项轻量化 `renderingEffects`。
  - 最小验证命令（iOS Simulator 构建，含 Debug 与 Release）：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
      -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift` | 正例 | `ThermalGesturePolicy.maxRate(for:)` 四态与 `effectiveRate(configuredHz: 12, ...)` | `.nominal → 15 / 12`，`.fair → 8 / 8`，`.serious → 5 / 5`，`.critical → 0 / 0` |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift` | 边界 | `.fair` 下配置频率低于上限（`configuredHz: 6`）及非法输入（`nan` / `infinity` / `-5`） | `effectiveRate(6, .fair) == 6`；`nan`/`infinity`/`-5` 恒为 `0` |
| `Packages/MiniMateKit/Tests/MMCoreTests/PowerProfileResolverTests.swift` | 正例 | `present` + `.fair` 解析手势频率与人脸帧率 | `gestureCeilingHz == 8`、`gestureScoutHz == 3`、`faceTrackingRate == .full`（即便 `supportsReducedFaceTrackingRate == true`） |
| `Packages/MiniMateKit/Tests/MMCoreTests/PowerProfileResolverTests.swift` | 边界/叠加 | `.fair + lowPower`、`away + .fair`、`.critical + lowPower` 同时出现取最保守值 | `.fair + lowPower → ceiling 5, scout 2`；`away + .fair → ceiling 2, scout 2`；`.critical + lowPower → ceiling 0, scout 0` |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/AdaptiveGestureRateTests.swift` | 兼容回归 | `powerProfileThermalTableMatchesThermalGesturePolicy()` | 遍历 `[.nominal, .fair, .serious, .critical]` 断言 `PowerProfileResolver` 与 `ThermalGesturePolicy.maxRate` 精确相等 |
| 真机 Release 验收（T035 + T038，用户执行） | 端到端 | ① 低电量模式开/关（含后台切换后切回前台）与 Xcode `Induce Device Conditions > Thermal State`（`.fair`/`.serious`/`.critical`）；② 场景 C 无人档与场景 A 在场 Power Profiler 复测 + 观感检查 | ① 面板低电量/热状态实时同步，低电量上限/巡检 `5 / 2 Hz`，热状态上限 `8 / 5 / 0 Hz`，人脸追踪与视线跟随不中断；② 观感无退化且 GPU/整机功耗较 US2/US3 下降，结果回写 `research.md` |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标纯逻辑单测
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter "PowerProfileResolverTests|AdaptiveGestureRateTests|HandGestureClassifierTests"

# 2. 全量纯逻辑单测（预期 729+ 全绿，0 失败）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. iOS 条件编译校验（MMPerception）
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception \
  -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug 与 Release 无签名构建校验
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 工作区清理与只读基线校验（确认 4 个 T036 临时文件已消失、R5 符号零残留、research.md R5 结论完整保留、RealityKitAvatarRenderer 零改动）
git status --short
git diff --stat
grep -rn "R5Render\|RealityRendererHostView\|FaceTrackingVideoFormat" App Packages/MiniMateKit || true
```

---

### 8. 项目附加产出要求（验收收口阶段执行，本单施工阶段暂不动）

待用户完成 T035 + T038 真机 Release 验收并明确确认收口时，一并完成以下同步后再提交：
- 回写 `specs/008-always-on-power/research.md`：补录 T035（低电量 + 热降档实测）与 T038（方案 1 场景 C / 场景 A 功耗复测）；
- 勾选 `specs/008-always-on-power/tasks.md`：T034、T035、T036（标注调研已落盘且临时原型按方案 1 清理）、T037、T038；
- 同步 `docs/CODEBASE_MAP.md`：更新 `App/MiniMate/Screens/`（`AvatarScreen` 增补 US4 低电量/热状态实时降档 + US5 全天候精简 `renderingEffects` 与单方向光 `2300`）及 `MMPerception`/`MMCore` `.fair → 8 Hz` 描述；
- 同步 `docs/HANDOFF_LEDGER.md`：在 §3 近期关键契约变更中追加 `[008-phase6-7-us4-us5]` 记录并保持全文件 ≤ 100 行。

---

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写本单明确指定之外的既有测试预期断言；
  4. 需要放宽安全、只读或隔离红线（如误动 `research.md`、`RealityKitAvatarRenderer.swift` 或禁读目录）；
  5. 实测发现新的 SDK API 变更或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **结论**：Round 1 标准档复审一次通过（阻断项 = 0，零修改指纹核验一致）。
- **执行通道**：
  - 实施：隔离单节点 `implementer-us4-us5`（Gemini 4 Neon Medium）— 已回收。
  - 复审：隔离单节点只读 `reviewer-us4-us5`（Gemini 4 Neon High，标准档）— 已回收。
- **每轮问题与处置**：
  - Round 1：阻断项 0；非阻断建议 1 条（调试面板打开态下后台回前台的首帧窗口约 ~16 ms 会由首帧 ARKit 自愈，按需后续可放宽 `handleForeground` `applyPowerProfileIfNeeded` 条件）。
- **最终门禁实测（基于最终代码，实施员与审查员双验证）**：
  - 目标单测：`PowerProfileResolverTests` + `AdaptiveGestureRateTests` + `HandGestureClassifierTests` 29/29 全绿（含 `.fair = 8` 与双热表交叉一致）。
  - 全量单测：`730/730`（`80 suites`，基线 729 + 新增 1；0 失败、0 跳过）。
  - 编译：`MMCore` / `MMPerception` iOS、`MiniMate` App Debug/Release Simulator 以及 `MiniMate` App Release iOS（`generic/platform=iOS`，`iPhoneOS27.0.sdk`）全部 `BUILD SUCCEEDED`、改动文件零警告。
  - 清理校验：4 个 T036 临时原型已删除、零符号残留、`specs/008-always-on-power/research.md` R5 实测结论完整保留。
- **待办**：待用户在真机（iOS 27.2.1，Release）执行 T035（低电量 + 热状态）与 T038（场景 C 无人档 / 场景 A 功耗对比）验收并回写 `research.md`。
