# 008 Phase 7 US5 前置调研（T036：R5 渲染降负载可行性与最小原型 + 720p@60 摄像头 A/B）执行单

- **状态**：已完成调研（R5 结论已留档 `research.md`，临时原型已随 US4+US5 落地单清理）
- **Git 基线**：`main` @ `c384d20`
- **关键基线**：iOS 26.0 部署目标 / 本机 `iPhoneOS27.0.sdk` + `iPhoneSimulator27.0.sdk` / macOS 全量单测 `729/729（80 suites）` / 参考真机 iPhone 16 Pro Max（iOS 27.2.1，Release）
- **拍板决议摘要**：2026-12-08 用户全选推荐项 1A 2A 3A——完整 5 项默认关闭的 Release 可用 A/B 调试能力（含 `RealityRenderer` + `MTKView` 原型与暂停渲染拆解）；`RealityRenderer` 原型保持 `lighting.resource = nil`；摄像头 `1280×720@60` 通过 `ARKitPerceptionSource` 启动格式偏好 + 显式冷重启切换。

> **红线声明**
> - **隐私红线（继承 `AGENTS.md`）**：严禁读取用户配置的其他模型厂商任何信息（连厂商名称都不行），严禁打开 `MMConversation/Realtime`、`TTS`、`Registry` 目录；严禁在仓库、日志或测试夹具中写入 API Key。
> - **RealityKit 骨架防飞出铁律（`docs/HANDOFF_LEDGER.md` §2）**：严禁改动 `RealityKitAvatarRenderer.swift`，严禁破坏 `guard playback == nil else { return }` 与整骨架 `skeletonJointNames`。
> - **零第三方依赖 + Swift 6 严格并发 + 纯逻辑测试先行**：仅使用系统框架（`RealityKit`、`Metal`、`MetalKit`、`ARKit`、`SwiftUI`）；`MMPerception` 新增纯逻辑先写 Swift Testing 单元测试。
> - **生产零回归原则**：本单仅交付 T036 调研最小原型与 A/B 调试开关，所有实验项**默认关闭 / 生产默认**，不改变正常启动时的渲染宿主、帧率、灯光、后处理与摄像头视频格式，不将 `PowerConditions.supportsReducedRenderRate` 置为 `true`。
> - 设计阶段仅创建本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/008-always-on-power/tasks.md` 任务项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：完成 `008-always-on-power` Phase 7 US5 前置调研 **T036（R5 渲染降负载可行性摸底与最小原型）**，并叠加用户指定的 **ARKit 摄像头 `1280×720 @ 60 fps` 分辨率 A/B 开关**，交付一套可在真机 Release 构建下配合 Instruments Power Profiler 定量拆解 GPU 5.0 构成的最小原型与调试控制面板（默认全关，生产零变化）。待真机跑完对比数据并回写 `specs/008-always-on-power/research.md` 后，再由用户拍板 T037 正式落地方案。
- **选择理由**：前置依赖 `main @ c384d20` 已核验（T001–T033 除跳过的 T024 外均已验收收口）。当前已实测功耗显示：场景 C（无人档）`20.9%/hr`（CPU `1.0` / **GPU `5.0`** / Display `2.0` / Net `0.0`），场景 A（在场静止）`23.9%/hr`（CPU `1.5` / **GPU `5.2`** / Display `3.9` / Net `0.0`）。Display 经 US2 已腰斩、CPU 经 US3 已降 21%，**GPU `5.0–5.2` 已成为绝对最大耗电头**，且目前尚无法区分 GPU `5.0` 中 `RealityKit 3D 渲染` 与 `ARKit TrueDepth 60 fps 追踪` 各自占比，必须先通过 R5 调研原型 + 720p@60 A/B 在真机定量拆解再决定 T037 投入方向。
- **摸底关键发现（实测本机 `iPhoneOS27.0.sdk` 与源码核验）**：
  1. **原生降帧 API 摸底结果**：
     - **`RealityView` / `RealityViewCameraContent`**（`_RealityKit_SwiftUI.swiftinterface`，全量 901 行）：**无任何帧率限制或渲染暂停 API**；但暴露了 `content.renderingEffects`（`antialiasing: .none / .multisample4X`、`motionBlur`、`depthOfField`、`cameraGrain`、`dynamicRange: .standard`），可零换宿主 A/B 测试关闭 4× MSAA 与后处理的 GPU 收益。
     - **`ARView(cameraMode: .nonAR)`**（`RealityKit.swiftinterface`，全量 1,105 行）：**无公开帧率控制 API**，仅存在双下划线私有 SPI `__enableAutomaticFrameRate` / `__preferredFrameRate`（第 222–223 行），**严禁用于生产**。
     - **`RealityRenderer` + `MTKView`**（`RealityFoundation.swiftinterface:2021-2133` + `MetalKit/MTKView.h`）：**唯一 100% 公开、支持真机与 iOS 模拟器的自定义帧率与渲染分辨率方案**（`@available(iOS 18.0, *)`）。支持 `MTKView.preferredFramesPerSecond`（`60 / 30 / 20 / 15` 整除 60 Hz 无抖动）、`contentScaleFactor` 渲染分辨率缩放（`1.0× / 0.75× / 0.5×`）、`cameraSettings.antialiasing`（`.none / .multisample4X`），且可直接复用现有 `scene.root`、`scene.camera`（`PerspectiveCamera`）与 `RealityKitAvatarRenderer`（**零改动 `MMAvatar`**）。
  2. **素材与灯光现状**：`App/MiniMate/Resources/Avatar/minimate.usdz`（5.6 MB）内含 5 张 `2048×2048` 贴图（3 张身体/衣着 + 脸部颜色/法线）与 4 张 `16×16` 唇眼小图；场景当前挂 2 盏无阴影 `DirectionalLight`（主光 `2000` + 下方补光 `900`）。
  3. **架构风险与拆解关键点**：
     - 仅有 `RealityRenderer` 原型不够——必须同步提供**“暂停渲染（仅跑 ARKit）”**模式，才能直接量出 ARKit 自身的 GPU/整机底噪，避免误判渲染优化天花板；
     - `RealityRenderer` 走自管 `MTKView` Metal 提交，**切后台/失活前必须通过 `willResignActiveNotification` 同步暂停 `MTKView`**，否则 iOS 会因后台提交 Metal command buffer 触发看门狗强杀；
     - `1280×720 @ 60 fps`（R2 实测参考机 `#2 1280×720@60 HDR`，像素量比默认 `#0 1440×1080@60` 少 40.7%）画幅由 4:3 变为 16:9，虽与 Vision 归一化坐标兼容，但真机 A/B 除功耗外必须顺带抽检 `M_track` 与四种手势。

### 2. 待用户拍板的决策清单

1. **R5 调研原型范围与 GPU 拆解手段**
   - **1A（推荐）**：落地完整 5 项正交默认关闭的 R5 A/B 调试能力：① 渲染宿主切换（`RealityView 生产默认` / `RealityRenderer 原型` / `暂停渲染拆解 ARKit 基线`）；② `RealityRenderer` 帧率（`60 / 30 / 20 / 15 fps`）与分辨率缩放（`1.0× / 0.75× / 0.5×`）；③ 关闭 4× MSAA 与后处理（`RealityView` 与 `RealityRenderer` 均支持）；④ 灯光合并（双光默认 vs 单主光）；⑤ 启动时摄像头格式 A/B（`默认 1440×1080@60` vs `720p 1280×720@60`）。一次真机测试即可彻底拆解 GPU 5.0 并评估所有 T037 候选路线。
   - **1B**：仅在现有 `RealityView` 内做零换宿主降负载 A/B（关闭 MSAA/后处理 + 单双光 + 摄像头 `720p@60` + 暂停渲染拆解），暂不编写 `RealityRenderer` + `MTKView` 原型。*差量：若选 1B，需从下篇 §4–§6 删除 `RealityRendererHostView.swift`、`R5RenderHostMode.realityRenderer` 分支以及帧率/分辨率缩放控件与接线，其余 4 项与 `FaceTrackingVideoFormatSelector` 单测照常保留。*

2. **`RealityRenderer` 原型的环境光（IBL）处理**
   - **2A（推荐）**：原型阶段保持 `RealityRenderer.lighting.resource = nil`（仅依赖现有 `scene.root` 上的双/单 `DirectionalLight`，零额外资源生成），先测出 `RealityRenderer` 降帧的极限 GPU 下界与实际观感；若确偏暗且拍板进入 T037，再在 T037 补充轻量程序化 `EnvironmentResource(equirectangular:)`。
   - **2B**：原型阶段即在 `RealityRenderer` 初始化时程序化生成 16×8 微型渐变 `CGImage` 并通过 `EnvironmentResource(equirectangular:)` 挂入 `lighting.resource`，尽量拉齐与 `RealityView` 默认 IBL 的观感后再测功耗。*差量：若选 2B，需在下篇 §5.4 与 §6 Step 3 中于 `RealityRendererHostView.Coordinator` 补充微型 `CGImage` 构造与 `try? await EnvironmentResource(equirectangular:)` 异步挂载逻辑。*

3. **`1280×720 @ 60 fps` 摄像头格式 A/B 切换方式**
   - **3A（推荐）**：在 `ARKitPerceptionSource` 中新增启动格式偏好（默认 `.systemDefault`，不改 `PerceptionSource` 协议），并在 `AvatarDebugPanel` 提供 A/B 选择器；切换时由 `AvatarScene` 执行**显式 `stopPerception()` + `startPerception()` 冷重启会话**（不在 `present↔away` 运行中热切，规避 R2 558 ms 热切门禁问题），且在系统 AR 中断恢复后维持当前已选格式。
   - **3B**：仅通过进程启动参数（如 `-videoFormat 720p60`）在冷启动时指定格式，不在调试面板暴露切换控件与重启逻辑。*差量：若选 3B，需在下篇 §4–§6 移除 `AvatarDebugPanel` 的摄像头格式 Picker 与 `AvatarScene.setR5VideoFormatPreference(_:)` 重启路径，改为在 `AppComposition.makePerceptionSource()` 解析启动参数传入 `ARKitPerceptionSource(preferredVideoFormat:)`。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `AvatarScene` 灯光初始化 | `App/MiniMate/Screens/AvatarScreen.swift:268-324` | 构造两盏无阴影 `DirectionalLight`（`intensity = 2000`、`fillIntensity = 900`）挂在 `root` 上；当前为局部变量，需升格为 `@ObservationIgnored` 存储属性以便动态切换单/双光 |
| `AvatarScene.load()` | `App/MiniMate/Screens/AvatarScreen.swift:340-359` | 全仓唯一调用方在 `AvatarScreen.swift:2396`；需改为幂等 `loadIfNeeded()` 防止切换渲染宿主时重复加载 5.6 MB USDZ |
| `AvatarScene.startPerception()` / `stopPerception()` | `App/MiniMate/Screens/AvatarScreen.swift:369-476` | `stopPerception()` 会停止 `powerDiagnosticsPolling` 并恢复 `isIdleTimerDisabled(false)`；A/B 切摄像头格式冷重启后须在面板开启时重拉 `startPowerDiagnosticsPolling()` |
| `AvatarScene.refreshPowerDiagnostics()` | `App/MiniMate/Screens/AvatarScreen.swift:675-712` | 仅调试面板打开时 1 Hz 采样；可同步读取 `ARKitPerceptionSource.currentVideoFormatDescription` |
| `AvatarScene.currentPowerConditions()` | `App/MiniMate/Screens/AvatarScreen.swift:770-780` | `supportsReducedRenderRate` 保持 `false`、`supportsReducedFaceTrackingRate` 保持 `false`，本单严禁改动 |
| `AvatarScene.handleScreenDisappear()` | `App/MiniMate/Screens/AvatarScreen.swift:966-983` | `NavigationStack` 推入 `AvatarDebugPanel` 时会触发 `.onDisappear`；**严禁**在 `RealityView.onDisappear` 拆解 `root`/`camera` |
| `AvatarScene.subscribeToUpdates(in:)` & `tick()` | `App/MiniMate/Screens/AvatarScreen.swift:2223-2366` | `RealityView` 通过 `SceneEvents.Update` 驱动 `tick()`；`RealityRenderer` 改为由 `MTKViewDelegate.draw(in:)` 主动调用 `renderHostTick()` |
| `AvatarScreen.body` (`RealityView`) | `App/MiniMate/Screens/AvatarScreen.swift:2391-2403` | 当前固定渲染 `RealityView` + `.background(backgroundColor)`；替换为 `avatarRenderLayer` 分发三种宿主模式，默认仍走 `RealityView` |
| `AvatarDebugPanel` 能耗分区 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:280-318` | Release 构建可用（无 `#if DEBUG` 守卫），适合在其正下方新增独立 `"R5 渲染与摄像头 A/B（008 调研）"` 分区 |
| `ARKitPerceptionSource` 配置与中断恢复 | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:161-272, 620-650, 717-722` | `start()`（229 行）与 `handleSessionInterruptionEnded`（622 行）均调用 `Self.makeConfiguration()`，两处必须统一传入 `preferredVideoFormat` |
| `PerceptionSource` 协议与测试桩 | `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift:4-30` | 本单不改协议签名，保持 `ScriptedPerceptionSource` 及 `PerceptionSourcePowerDefaultsTests` 零变动 |
| `RealityKitAvatarRenderer` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:11-676` | 只操作 `root` 下实体、`BlendShapeWeightsComponent` 与 `jointTransforms`，与宿主无关；**本单严禁修改任何一行** |

#### 3.2 环境与 `iPhoneOS27.0.sdk` 实测陷阱

1. **`iPhoneOS27.0.sdk` 实测 API 核验矩阵**：
   - `_RealityKit_SwiftUI.swiftinterface`（901 行）：`RealityViewCameraContent` 含 `renderingEffects: RealityViewRenderingEffects`（`motionBlur` / `depthOfField` / `cameraGrain` / `antialiasing: AntialiasingMode` / `dynamicRange: RealityViewDynamicRange`）；**无任何帧率控制 API**。
   - `RealityKit.swiftinterface`（1,105 行）：`ARView` 仅含私有 SPI `__enableAutomaticFrameRate` / `__preferredFrameRate`（222–223 行），**严禁调用**。
   - `RealityFoundation.swiftinterface`（2021–2133 行，`iPhoneOS27.0.sdk` 与 `iPhoneSimulator27.0.sdk` 均存在）：`RealityRenderer` 为 `@available(iOS 18.0, *)`，`init()` / `entities` / `lighting` / `updateAndRender(deltaTime:cameraOutput:whenScheduled:onComplete:actionsBeforeRender:actionsAfterRender:)` 均为 `@MainActor`；`CameraSettings` 含 `isToneMappingEnabled`、`colorBackground`（`.color(CGColor)` / `.outputTexture()`）、`antialiasing: AntialiasingMode`（`.none` / `.multisample4X`）。
   - `MetalKit/MTKView.h`：`MTKViewDelegate` 的 `draw(in:)` 与 `mtkView(_:drawableSizeWillChange:)` 已标 `NS_SWIFT_UI_ACTOR`（Swift 6 `@MainActor`），`preferredFramesPerSecond` 为 `Int`，无 `CADisableMinimumFrameDurationOnPhone` 时系统上限 60 Hz，取 `60 / 30 / 20 / 15` 均为 60 的精确约数。
2. **`MTKView` 配合 `RealityRenderer` 的 4 条 Metal 必守规则**：
   - `mtkView.framebufferOnly = false`（必须设 `false`，允许 `RealityRenderer` 对 `drawable.texture` 执行着色器读写）；
   - `mtkView.depthStencilPixelFormat = .invalid`、`mtkView.sampleCount = 1`（避免 MTKView 额外分配冗余深度/MSAA 纹理，由 `RealityRenderer` 内部统一管理 MSAA）；
   - **显式 `MTLEvent` 同步呈屏**：`RealityRenderer.updateAndRender` 走内部命令队列且不呈屏，必须传入 `actionsAfterRender: [.signal(renderEvent, value: nextEventValue)]`，再在自有 `MTLCommandQueue` 上创建 `commandBuffer` → `encodeWaitForEvent(renderEvent, value: nextEventValue)` → `present(drawable)` → `commit()`；
   - **`willResignActive` 同步暂停防后台 GPU 闪退**：iOS 严禁后台提交 Metal command buffer。Coordinator 除响应 SwiftUI `isRenderingPaused` 外，必须以 `queue: .main` 订阅 `UIApplication.willResignActiveNotification` 与 `didBecomeActiveNotification`，在失活瞬间同步置 `mtkView.isPaused = true`（并在 `draw(in:)` 顶部二次守卫 `!isAppActive`），彻底杜绝切后台看门狗强杀。
3. **SwiftUI `NavigationStack` 推页与宿主实体所有权陷阱**：
   - 推入 `AvatarDebugPanel` 会触发底层 `AvatarScreen` / `RealityView` 的 `.onDisappear`，但返回时不会重跑 `RealityView` 的 `make`；因此**严禁在 `RealityView.onDisappear` 拆解 `root`/`camera`**，只通过 `AvatarScene` 的单调 `activeRenderHostToken` + `setR5RenderHostMode(_:)` + `RealityRendererHostView.dismantleUIView` 管理所有权迁移。
4. **禁止使用已弃用的 `UIScreen.main`**：
   - `RealityRendererHostView` 计算原生缩放因子时必须读取 `view.window?.windowScene?.screen.scale ?? view.traitCollection.displayScale`（若 ≤ 0 回退 `3.0`），严禁引用 `UIScreen.main`。
5. **沙盒内 `swift test` 缓存路径（继承 `HANDOFF_LEDGER.md` §2）**：
   - 沙盒内运行单测须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
6. **`1280×720 @ 60 fps` 画幅变化与中断恢复**：
   - 参考机 `#2 1280×720@60 HDR` 为 16:9（默认 `#0 1440×1080@60 HDR` 为 4:3）。Vision 输出归一化坐标可直接使用，但垂直视野比例略有变化，真机验收须顺带核验 `M_track` 与手势；`handleSessionInterruptionEnded` 必须沿用已选格式而非回退默认。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 新增 | 先写纯逻辑单元测试：覆盖 `.systemDefault`、精确 `1280×720@60`（含 HDR 匹配与旋转宽高）、回退更小 60 fps 格式、绝不降级到 30 fps、非法尺寸与空列表边界、格式文案生成 |
| `Packages/MiniMateKit/Sources/MMPerception/FaceTrackingVideoFormatSelector.swift` | 新增 | 跨平台纯逻辑类型 `FaceTrackingVideoFormatPreference`、`FaceTrackingVideoFormatDescriptor`、`FaceTrackingVideoFormatSelector` |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改 | 新增启动视频格式偏好存储与 `setPreferredVideoFormat(_:)`、只读 `currentVideoFormatDescription`、`makeConfiguration(preferredVideoFormat:)`（`start()` 与 `handleSessionInterruptionEnded` 共用）；默认 `.systemDefault` 零行为变化 |
| `App/MiniMate/Power/R5RenderExperiment.swift` | 新增 | T036 调研实验配置模型（`R5RenderHostMode`、`R5RenderFPS`、`R5RenderScale`、`R5LightingMode`、`R5RenderExperimentConfig`）与默认态/重置判定 |
| `App/MiniMate/Power/RealityRendererHostView.swift` | 新增 | `#if os(iOS)` `UIViewRepresentable` 封装 `MTKView` + `RealityRenderer`，支持帧率/缩放/MSAA 实时更新、`MTLEvent` 呈屏同步、`willResignActive` 同步暂停、透明背景、`drawableSize`/实测 FPS 回报与优雅降级 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | 保存 `keyLight`/`fillLight` 引用；`load()` 升级幂等 `loadIfNeeded()`；新增 `activeRenderHostToken` 宿主接管/释放与 `renderHostTick()`；接入 `r5Experiment`（宿主切换、`RealityView` `renderingEffects`、单/双光切换、摄像头格式冷重启）；`PowerDiagnostics` 增补当前视频格式摘要与 R5 渲染观测字段 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | 在 `"能耗与在场（008）"` 分区下新增 `"R5 渲染与摄像头 A/B（008 调研）"` 分区（Debug/Release 均可用）：渲染模式、帧率、分辨率缩放、MSAA/后处理开关、单双光开关、摄像头格式 A/B、实测 FPS / 分辨率 / 错误只读展示与一键“恢复全部生产默认” |

#### 4.2 明确不做清单（Non-Goals）

- **严禁修改 `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift`** 及 `MMAvatar` 目录下任何文件（铁律：不碰骨架动画与 `guard playback == nil else { return }`）。
- **严禁修改 `Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift`** 或将 `AvatarScene.currentPowerConditions().supportsReducedRenderRate` 设为 `true`（正式自动降帧属 T037，须等真机 Power Profiler 数据与用户拍板后再做）。
- **严禁修改 `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift`** 协议签名与 `ScriptedPerceptionSource.swift`。
- **严禁修改 `minimate.usdz`** 或贴图资源（贴图减尺寸是否需要视真机像素填充/分辨率缩放 A/B 数据再定）。
- **严禁在本单施工阶段改写 `specs/008-always-on-power/research.md` 的实测数据表或勾选 `tasks.md` T036**（待用户在真机 Release 跑完 Power Profiler 后回写实测结论）。
- **严禁使用 `ARView.__preferredFrameRate` / `__enableAutomaticFrameRate`** 等双下划线私有 API，严禁引入第三方依赖，严禁触碰 `MMConversation/Realtime`、`TTS`、`Registry` 目录。

---

### 5. 精确接口与行为契约

#### 5.1 `FaceTrackingVideoFormatSelector`（`MMPerception` 纯逻辑）

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMPerception/FaceTrackingVideoFormatSelector.swift`
  ```swift
  import Foundation

  /// 008 T036 A/B：ARKit 人脸追踪启动视频格式偏好（默认 `.systemDefault`）。
  public enum FaceTrackingVideoFormatPreference: String, CaseIterable, Sendable, Equatable {
      /// 保持 ARFaceTrackingConfiguration 系统默认格式（参考机为 1440×1080 @ 60 fps HDR）。
      case systemDefault
      /// 优先选用 1280×720 @ 60 fps 格式（像素量约少 41%）；不支持时安全回退默认格式。
      case hd720At60
  }

  /// 脱离 ARKit 类型的视频格式描述符，供纯逻辑选择与调试面板展示复用。
  public struct FaceTrackingVideoFormatDescriptor: Sendable, Equatable {
      public let index: Int
      public let width: Int
      public let height: Int
      public let framesPerSecond: Int
      public let isVideoHDRSupported: Bool

      public init(
          index: Int,
          width: Int,
          height: Int,
          framesPerSecond: Int,
          isVideoHDRSupported: Bool
      )

      public var pixelCount: Int { width * height }

      /// 形如 `"1280×720 @ 60 fps (HDR)"` 或 `"1280×720 @ 60 fps (SDR)"`。
      public var summaryText: String
  }

  public enum FaceTrackingVideoFormatSelector {
      /// 从可用格式中选择目标索引；返回 `nil` 表示保持系统默认格式。
      public static func selectFormatIndex(
          for preference: FaceTrackingVideoFormatPreference,
          from formats: [FaceTrackingVideoFormatDescriptor],
          defaultFormat: FaceTrackingVideoFormatDescriptor? = nil
      ) -> Int?
  }
  ```
- **精确选择与边界口径**：
  1. `preference == .systemDefault` → 恒返回 `nil`。
  2. `preference == .hd720At60`：
     - 过滤合法 60 fps 候选：`framesPerSecond == 60 && width > 0 && height > 0 && index >= 0`；无候选直接返回 `nil`（**严禁降级选择 30 fps 或其他非 60 fps 格式**）。
     - **精确匹配**：筛选 `(width == 1280 && height == 720) || (width == 720 && height == 1280)`；若命中多个，当 `defaultFormat != nil` 时优先返回 `isVideoHDRSupported == defaultFormat!.isVideoHDRSupported` 的最小 `index` 项，否则返回最小 `index` 项。
     - **设备兼容回退**：若无精确 `1280×720@60`，从合法 60 fps 候选中筛选 `pixelCount < (defaultFormat?.pixelCount ?? Int.max)` 且（若 `defaultFormat != nil`）`pixelCount > 0` 的格式；按 `pixelCount` 升序、HDR 与 `defaultFormat` 一致优先、`index` 升序取第一项；无更小 60 fps 格式则返回 `nil`。
     - 不会对 `index` 做越界假设：调用方在 `ARKitPerceptionSource` 中须再守卫 `supported.indices.contains(selectedIndex)`。

#### 5.2 `ARKitPerceptionSource` 启动视频格式 A/B 扩展

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`（`#if os(iOS)`）
  - 既有 `public init(...)` 保持完全二进制/源码兼容，仅在末尾新增默认参数：
    `preferredVideoFormat: FaceTrackingVideoFormatPreference = .systemDefault`
  - 新增只读属性与设置方法（不改动 `PerceptionSource` 协议）：
    ```swift
    /// 当前设置的启动视频格式偏好（默认 `.systemDefault`）。
    public var preferredVideoFormat: FaceTrackingVideoFormatPreference

    /// 当前运行中 `ARFaceTrackingConfiguration.videoFormat` 的描述（未运行为 `nil`）。
    public var currentVideoFormatDescription: FaceTrackingVideoFormatDescriptor?

    /// 设置下次 `start()` 或中断恢复时使用的视频格式偏好；不直接热切运行中的 session。
    public func setPreferredVideoFormat(_ preference: FaceTrackingVideoFormatPreference)
    ```
- **行为契约**：
  - `MutableState` 新增 `preferredVideoFormat: FaceTrackingVideoFormatPreference` 与 `activeVideoFormat: FaceTrackingVideoFormatDescriptor? = nil`。
  - `makeConfiguration(preferredVideoFormat:)` 构造 `ARFaceTrackingConfiguration()`（保持 `isLightEstimationEnabled = false`、`maximumNumberOfTrackedFaces = 1`），读取 `ARFaceTrackingConfiguration.supportedVideoFormats` 构造 `[FaceTrackingVideoFormatDescriptor]` 与 `defaultDescriptor`，调用 `FaceTrackingVideoFormatSelector.selectFormatIndex(...)`；命中有效索引时设置 `config.videoFormat = supported[selectedIndex]`，并返回 `(config, resolvedDescriptor)`。
  - `start()` 与 `handleSessionInterruptionEnded(_:)` 均先从锁内读取 `preferredVideoFormat` 再调用 `makeConfiguration(preferredVideoFormat:)`，并同步写入 `s.faceTrackingFramesPerSecond = configuredFPS` 与 `s.activeVideoFormat = resolvedDescriptor`。
  - `stop()` 将 `s.activeVideoFormat = nil`、`s.faceTrackingFramesPerSecond = 0`，但**保留 `s.preferredVideoFormat`**，确保 `stopPerception()` + `startPerception()` 重启生效。
  - `preferredVideoFormat == .systemDefault` 时 `selectFormatIndex` 返回 `nil`，完全不覆盖 `config.videoFormat`，与现有生产行为逐字节等价。

#### 5.3 `R5RenderExperiment`（App 调研配置模型）

- **位置与精确签名**：`App/MiniMate/Power/R5RenderExperiment.swift`
  ```swift
  import Foundation
  import MMPerception

  enum R5RenderHostMode: String, CaseIterable, Identifiable, Equatable {
      case realityView        // 生产默认：SwiftUI RealityView
      case realityRenderer    // R5 原型：RealityRenderer + MTKView（自定义帧率/分辨率）
      case pausedZeroRender   // R5 GPU 拆解：暂停 3D 渲染，仅运行 ARKit
      var id: String { rawValue }
  }

  enum R5RenderFPS: Int, CaseIterable, Identifiable, Equatable {
      case fps60 = 60
      case fps30 = 30
      case fps20 = 20
      case fps15 = 15
      var id: Int { rawValue }
  }

  enum R5RenderScale: Double, CaseIterable, Identifiable, Equatable {
      case full = 1.0
      case threeQuarter = 0.75
      case half = 0.5
      var id: Double { rawValue }
  }

  enum R5LightingMode: String, CaseIterable, Identifiable, Equatable {
      case dualDefault    // 生产默认：主光 2000 + 补光 900
      case singleMerged   // 合并单光：移除补光实体，主光 2400
      var id: String { rawValue }
  }

  struct R5RenderExperimentConfig: Equatable {
      var hostMode: R5RenderHostMode = .realityView
      var targetFPS: R5RenderFPS = .fps60
      var renderScale: R5RenderScale = .full
      var disablePostProcessingAndMSAA: Bool = false
      var lightingMode: R5LightingMode = .dualDefault
      var videoFormatPreference: FaceTrackingVideoFormatPreference = .systemDefault

      static let productionDefault = R5RenderExperimentConfig()

      var isAnyOverrideActive: Bool {
          self != .productionDefault
      }
  }
  ```

#### 5.4 `RealityRendererHostView`（`MTKView` + `RealityRenderer` 原型）

- **位置与精确签名**：`App/MiniMate/Power/RealityRendererHostView.swift`（`#if os(iOS)`）
  ```swift
  #if os(iOS)
  import Metal
  import MetalKit
  import QuartzCore
  import RealityKit
  import SwiftUI
  import UIKit

  struct RealityRendererHostView: UIViewRepresentable {
      let scene: AvatarScene
      let targetFPS: R5RenderFPS
      let renderScale: R5RenderScale
      let disableMSAA: Bool
      let isRenderingPaused: Bool
      ...
  }
  #endif
  ```
- **精确行为与边界契约**：
  1. **初始化与优雅降级**：
     - 在 `Coordinator` 中初始化 `MTLCreateSystemDefaultDevice()`、`device.makeCommandQueue()`、`device.makeEvent()` 与 `try RealityRenderer()`；任一失败时写入 `scene.recordR5PrototypeError("...")` 并让 `MTKView` 保持暂停，绝不 force-unwrap 闪退。
     - 配置 `MTKView`：`device = device`、`colorPixelFormat = .bgra8Unorm`、`depthStencilPixelFormat = .invalid`、`framebufferOnly = false`、`sampleCount = 1`、`autoResizeDrawable = true`、`enableSetNeedsDisplay = false`、`isOpaque = false`、`backgroundColor = .clear`、`(layer as? CAMetalLayer)?.isOpaque = false`。
     - 配置 `RealityRenderer`：`cameraSettings.isToneMappingEnabled = true`、`cameraSettings.colorBackground = .color(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0))`、`cameraSettings.antialiasing = disableMSAA ? .none : .multisample4X`、`lighting.resource = nil`（按决策 2A）。
     - 宿主挂载：调用 `let token = scene.attachRenderHost()`，将 `scene.root` 与 `scene.camera` 加入 `realityRenderer.entities`，设置 `realityRenderer.activeCamera = scene.camera`，并启动 `Task { await scene.loadIfNeeded() }`（已加载时立即返回）。
  2. **动态参数更新（`updateUIView`）**：
     - 更新 `view.preferredFramesPerSecond = targetFPS.rawValue`。
     - 更新 `realityRenderer.cameraSettings.antialiasing = disableMSAA ? .none : .multisample4X`。
     - 更新 `contentScaleFactor`：`let nativeScale = view.window?.windowScene?.screen.scale ?? view.traitCollection.displayScale`（`> 0 ? ... : 3.0`），`targetScale = max(1.0, nativeScale * CGFloat(renderScale.rawValue))`；变化超过 `0.01` 时更新 `view.contentScaleFactor = targetScale`，若 `bounds.width > 0 && bounds.height > 0` 同步刷新 `view.drawableSize` 并回调 `scene.updateR5DrawableSize(...)`。
     - 同步暂停态：`let shouldPause = isRenderingPaused || !isAppActive`；由暂停切回运行前清空 `lastDrawTimestamp = nil`（防首帧 `deltaTime` 跳变）。
  3. **后台 GPU 安全守卫**：
     - `Coordinator` 在 `makeUIView` 注册 `UIApplication.willResignActiveNotification` 与 `UIApplication.didBecomeActiveNotification`（`queue: .main`），`MainActor.assumeIsolated` 内即时更新 `isAppActive` 与 `mtkView.isPaused`；`dismantleUIView` 中必须移除通知观察者、暂停 `MTKView`、将 `realityRenderer.activeCamera = nil`、`realityRenderer.entities.removeAll()`，并调用 `scene.detachRenderHost(token: token)`。
  4. **逐帧渲染（`draw(in view: MTKView)`）**：
     - 顶部守卫：`guard isAppActive, !isRenderingPaused, let realityRenderer, let commandQueue, let renderEvent`；`guard view.drawableSize.width > 0, view.drawableSize.height > 0`；`guard let drawable = view.currentDrawable, let commandBuffer = commandQueue.makeCommandBuffer()`。
     - 计算 `deltaTime`：`let now = CACurrentMediaTime()`；首次或恢复后取 `1.0 / Double(max(targetFPS.rawValue, 1))`，否则 `min(max(now - last, 1.0 / 120.0), 0.1)`；更新 `lastDrawTimestamp = now`。
     - 先调用 `scene.renderHostTick()`（驱动状态机兜底求值 + `renderer.apply(pose)` + 指标采集），再构造 `RealityRenderer.CameraOutput(.singleProjection(colorTexture: drawable.texture))`，递增 `eventSignalValue &+= 1`，调用 `try realityRenderer.updateAndRender(deltaTime: deltaTime, cameraOutput: output, actionsAfterRender: [.signal(renderEvent, value: eventSignalValue)])`。
     - 随后 `commandBuffer.encodeWaitForEvent(renderEvent, value: eventSignalValue)` → `commandBuffer.present(drawable)` → `commandBuffer.commit()`。
     - `updateAndRender` 抛错时捕获并写入 `scene.recordR5PrototypeError(...)`（不崩 App）。

#### 5.5 `AvatarScene` 与 `AvatarScreen` 接线契约

- **位置**：`App/MiniMate/Screens/AvatarScreen.swift`
- **精确新增/调整成员**：
  1. `PowerDiagnostics` 新增只读观测字段（全为 `Equatable` 值类型）：
     - `var videoFormatSummary: String?`（来自 `arkitSource.currentVideoFormatDescription?.summaryText`）
     - `var r5HostMode: R5RenderHostMode`
     - `var r5MeasuredFPS: Double?`（仅 `r5Experiment.isAnyOverrideActive` 期间采样；默认模式为 `nil`，零开销）
     - `var r5DrawableSizeText: String?`（如 `"1320×2868"`，仅 `RealityRenderer` 宿主有效）
  2. `AvatarScene` 新增状态与方法：
     - `private(set) var r5Experiment = R5RenderExperimentConfig.productionDefault`
     - `private(set) var r5PrototypeError: String?`
     - `@ObservationIgnored private let keyLight: DirectionalLight` / `fillLight: DirectionalLight` / `defaultKeyLightIntensity: Float` / `defaultFillLightIntensity: Float`
     - `@ObservationIgnored private var isLoadingAvatar = false`
     - `@ObservationIgnored private var activeRenderHostToken: UInt64 = 0`
     - `@ObservationIgnored private var defaultRealityViewRenderingEffects: RealityViewRenderingEffects?`
     - `@ObservationIgnored private var lastAppliedDisablePostProcessing: Bool?`
     - `@ObservationIgnored private var videoFormatRestartGeneration: UInt64 = 0`
     - `@ObservationIgnored private var r5DrawableSize: CGSize?`
     - `@ObservationIgnored private var r5LastMeasuredFPS: Double?`（滚动 1 秒窗口计数，仅在 `r5Experiment.isAnyOverrideActive` 为 `true` 时在 `renderHostTick()` 中维护；关闭所有覆盖时置 `nil` 且零计算）
     - `func loadIfNeeded() async`：守卫 `guard capabilities == nil, !isLoadingAvatar else { return }`，原有 `load()` 逻辑移入其中。
     - `func attachRenderHost() -> UInt64`：递增 `activeRenderHostToken`，取消 `subscription = nil`，重置 `lastAppliedDisablePostProcessing = nil`，执行 `root.removeFromParent()` 与 `camera.removeFromParent()`，返回新 token。
     - `func isActiveRenderHost(_ token: UInt64) -> Bool`
     - `func detachRenderHost(token: UInt64)`：仅当 `token == activeRenderHostToken` 时取消 `subscription = nil`、移除 `root`/`camera` 父节点。
     - `func applyRenderingEffects(to content: inout RealityViewCameraContent)`：首次缓存 `defaultRealityViewRenderingEffects`；仅在 `lastAppliedDisablePostProcessing != r5Experiment.disablePostProcessingAndMSAA` 时写入 `content.renderingEffects`（`true` → `.none` / `.disabled`×3 / `.standard`；`false` → 恢复缓存的 `defaultRealityViewRenderingEffects`）。
     - `func renderHostTick()`：若 `r5Experiment.isAnyOverrideActive` 更新 1 秒滚动渲染帧率到 `r5LastMeasuredFPS`（不直接触发 `@Observable` 写，仅在调试面板 1 Hz `refreshPowerDiagnostics()` 读取，零主线程刷新抖动）；随后调用 `tick()`。
     - 调试控制 setter：`setR5RenderHostMode(_:)`、`setR5TargetFPS(_:)`、`setR5RenderScale(_:)`、`setR5DisablePostProcessingAndMSAA(_:)`、`setR5LightingMode(_:)`、`setR5VideoFormatPreference(_:)`、`resetR5ExperimentToDefaults()`。
       - `setR5RenderHostMode(_:)`：变更时先执行 `detachActiveRenderHost()`（使当前 token 失效并解绑 `root`/`camera`/`subscription`）、清空 `r5PrototypeError` 与 `r5DrawableSize` / `r5LastMeasuredFPS`，再更新 `r5Experiment.hostMode`；切回 `.realityView` 时若 `isDebugPanelPresented` 刷新诊断。
       - `setR5LightingMode(_:)`：`.dualDefault` 恢复 `fillLight` 挂回 `root` 且 `keyLight.light.intensity = defaultKeyLightIntensity`；`.singleMerged` 执行 `fillLight.removeFromParent()` 且 `keyLight.light.intensity = defaultKeyLightIntensity * 1.2`。
       - `setR5VideoFormatPreference(_:)`：写入 `r5Experiment.videoFormatPreference`，更新 `arkitSource.setPreferredVideoFormat(preference)`；若当前 `perceptionTask != nil || isStartingPerception`，递增 `videoFormatRestartGeneration` 并异步执行 `stopPerception()` → `await startPerception()`（检查世代未过期后，若 `isDebugPanelPresented && isSceneActive` 调 `startPowerDiagnosticsPolling()`）。
       - `resetR5ExperimentToDefaults()`：依次恢复全部 6 项回 `.productionDefault`。
  3. `AvatarScreen.body`：
     - 将原 `RealityView { ... }` 替换为 `avatarRenderLayer`：
       - `.realityView`：`RealityView(make:update:)`，默认态下 `r5Experiment == .productionDefault`，与改造前完全等价（不绑 `.onDisappear` 拆解宿主！）；
       - `.realityRenderer`：`#if os(iOS)` 渲染 `RealityRendererHostView(scene:targetFPS:renderScale:disableMSAA:isRenderingPaused:)`，其中 `isRenderingPaused = (scenePhase != .active || isShowingDebugPanel)`；
       - `.pausedZeroRender`：渲染 `Color.clear`（保留外层 `.background(backgroundColor)` 与触摸唤醒手势），叠加居中弱提示文案 `"R5 拆解模式：3D 渲染已暂停（仅运行 ARKit）"`（静态文本，无动画）。
     - 注意 `RealityView` 内 `subscribeToUpdates` 的回调改为调用 `self?.renderHostTick()`，保持 `RealityView` 下也可观测实测 FPS（仅实验开关开启时采样）。

#### 5.6 `AvatarDebugPanel` R5 调研实验分区

- **位置**：`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`（在 `"能耗与在场（008）"` 分区正下方，**不加 `#if DEBUG`**，确保真机 Release 构建可直接操作 A/B）。
- **UI 元素**：
  - `Section("R5 渲染与摄像头 A/B（008 调研）")`：
    1. 只读观测行：
       - `当前视频格式`：`d.videoFormatSummary ?? "—"`（替换或补充原 `人脸追踪帧率` 行信息，能直接看到 `1440×1080 @ 60 fps (HDR)` vs `1280×720 @ 60 fps (HDR)`）；
       - `上次实测渲染 FPS`：`d.r5MeasuredFPS.map { String(format: "%.1f fps", $0) } ?? "默认未采样"`；
       - 若 `d.r5DrawableSizeText != nil`，显示 `渲染分辨率 (px)`；
       - 若 `scene.r5PrototypeError != nil`，红色 `Text` 展示错误文本。
    2. `Picker("渲染宿主")`（Segmented）：`RealityView` / `Renderer` / `暂停渲染`；
    3. 当 `hostMode == .realityRenderer` 时显示：
       - `Picker("目标帧率")`（Segmented）：`60` / `30` / `20` / `15`；
       - `Picker("渲染缩放")`（Segmented）：`1.0×` / `0.75×` / `0.5×`；
    4. `Toggle("关闭 MSAA 与后处理")`（`hostMode != .pausedZeroRender` 时可用）；
    5. `Picker("场景灯光")`（Segmented，`hostMode != .pausedZeroRender` 时可用）：`双光 (默认)` / `单光合并`；
    6. `Picker("摄像头格式（重启感知）")`（Segmented）：`默认 (1080p@60)` / `720p@60`；
    7. `Button("恢复全部生产默认", role: .destructive)`（`.disabled(!scene.r5Experiment.isAnyOverrideActive)`）。

#### 5.7 真机 Release Power Profiler A/B 测量协议（交付后由用户实测并回写 `research.md`）

统一测量条件沿用 `specs/008-always-on-power/quickstart.md`（iPhone 16 Pro Max、Release、不插电、固定 50% 亮度、关闭自动亮度、统一环境光），每组稳态录制 **5 分钟**（记整机 `%/hr` 与 CPU / GPU / Display / Net 分项）：

| 组别 | 场景与状态 | R5 开关组合 | 拆解目标 |
| :--- | :--- | :--- | :--- |
| **G0（对照）** | 场景 C（无人，10 s 滑块进 `away`） | 全部生产默认 | 复核基线（预期 ~20.9%/hr，GPU ~5.0） |
| **G1（纯 ARKit 拆解）** | 场景 C（`away`） | `暂停渲染` + 摄像头默认 `1440×1080@60` | 直接量出 **ARKit 1080p@60 单独占多少 GPU 与整机功耗** |
| **G2（纯 ARKit 720p）** | 场景 C（`away`） | `暂停渲染` + 摄像头 `720p@60` | 对比 G1，量出 **720p@60 对 ARKit 的纯降耗幅度** |
| **G3（零换宿主降负载）** | 场景 C（`away`） | `RealityView` + 关 MSAA/后处理 + 单光合并 | 量出 **不换宿主** 时 R5 退路的真实 GPU 降幅 |
| **G4（降帧 30 fps）** | 场景 C（`away`） | `RealityRenderer` + `30 fps` + `1.0×` + 关 MSAA + 单光 | 量出 `RealityRenderer` 30 fps 的 GPU 降幅与观感（含无 IBL 亮度） |
| **G5（降帧 20 fps + 0.75×）** | 场景 C（`away`） | `RealityRenderer` + `20 fps` + `0.75×` + 关 MSAA + 单光 | 探明渲染降负载极限下界 |
| **G6（720p@60 在场回归）** | 场景 A（在场静止） | `RealityView` 默认 + 摄像头 `720p@60` | 对比 US3 场景 A（`23.9%/hr`），同时抽检 `M_track` 与挥手/比心/点赞/嘘准确率 |
| **G7（低电量模式核对）** | 场景 A（在场，开低电量模式） | 全部生产默认 | 核实系统在低电量模式下是否自动降低 `RealityView` 帧率（R5 遗留观察项） |

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：先写 `MMPerception` 纯逻辑单测并实现 `FaceTrackingVideoFormatSelector`**
  - 改动文件：
    - 新增 `Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift`（先写）
    - 新增 `Packages/MiniMateKit/Sources/MMPerception/FaceTrackingVideoFormatSelector.swift`
  - 改动要点：按 §5.1 完整实现枚举、描述符、选择器与全部确定性测试（覆盖 7 项参考机格式矩阵、回退、防 30 fps 误选与非法参数）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter FaceTrackingVideoFormatSelectorTests
    ```

- **Step 2：`ARKitPerceptionSource` 接入启动视频格式偏好与格式摘要暴露**
  - 改动文件：
    - 修改 `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`
  - 改动要点：按 §5.2 扩展 `MutableState`、`init` 默认参数、`preferredVideoFormat`、`currentVideoFormatDescription`、`setPreferredVideoFormat(_:)` 与 `makeConfiguration(preferredVideoFormat:)`，并在 `start()` 与 `handleSessionInterruptionEnded(_:)` 统一使用；确认 `.systemDefault` 完全不改写 `config.videoFormat`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 3：新增 App 层 `R5RenderExperiment` 配置与 `RealityRendererHostView` 原型**
  - 改动文件：
    - 新增 `App/MiniMate/Power/R5RenderExperiment.swift`
    - 新增 `App/MiniMate/Power/RealityRendererHostView.swift`
  - 改动要点：按 §5.3、§5.4 实现配置模型与 `MTKView` + `RealityRenderer` 原型，严格落实 `framebufferOnly = false`、`depthStencilPixelFormat = .invalid`、`MTLEvent` 呈屏同步、`willResignActive` 同步暂停、无 `UIScreen.main`、错误兜底与 `dismantleUIView` 资源清理。
  - 最小验证命令（需与 Step 4 接线后联编，或先确认语法无误后接 Step 4 立即编译）。

- **Step 4：`AvatarScene` / `AvatarScreen` 接线宿主切换、灯光合并、后处理开关与摄像头格式重启**
  - 改动文件：
    - 修改 `App/MiniMate/Screens/AvatarScreen.swift`
  - 改动要点：按 §5.5 升格 `keyLight`/`fillLight`；`load()` 改为幂等 `loadIfNeeded()`；实现 `activeRenderHostToken` 宿主接管/释放与 `renderHostTick()`；`RealityView(make:update:)` 接入 `applyRenderingEffects`（绝不在 `.onDisappear` 拆解宿主）；接入 `RealityRendererHostView` 与 `.pausedZeroRender` 分支；实现 `setR5VideoFormatPreference(_:)` 带世代守卫冷重启；扩充 `PowerDiagnostics` 展示当前视频格式与 R5 状态。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 5：`AvatarDebugPanel` 新增 R5 调研控制分区并执行全量门禁**
  - 改动文件：
    - 修改 `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：按 §5.6 在 `"能耗与在场（008）"` 下方新增 `"R5 渲染与摄像头 A/B（008 调研）"` 分区（Debug/Release 均可见），接入全部只读展示、6 项开关与“恢复全部生产默认”按钮。
  - 最小验证命令：运行 §7.2 完整门禁命令清单（含 Debug + Release 模拟器构建）。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 正例 | `.systemDefault` 传入参考机 7 项格式列表（含 `#0 1440×1080@60 HDR`、`#1 1440×1080@30 HDR`、`#2 1280×720@60 HDR`） | `selectFormatIndex == nil` |
| `MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 正例 | `.hd720At60` 传入参考机 7 项格式列表且默认格式为 `#0 1440×1080@60 HDR` | `selectFormatIndex == 2`（精确命中 `#2 1280×720@60 HDR`） |
| `MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 正例 | 存在 SDR 与 HDR 两个 `1280×720@60` 格式，默认格式为 HDR vs SDR | 默认 HDR 时选 HDR 索引；默认 SDR 时选 SDR 索引 |
| `MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 边界 | 旋转宽高 `720×1280 @ 60 fps`；以及设备无精确 720p 但有更小 `960×540 @ 60 fps` | 旋转 720p 命中精确匹配；无 720p 时回退选 `960×540@60` |
| `MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 异常反例 | 列表中仅有 `1440×1080@60` 与 `1280×720@30`（无更小 60 fps）；或空列表 / 非法 0×0 宽高 / 负索引 | 均严格返回 `nil`（**绝不回退选到 30 fps**） |
| `MMPerceptionTests/FaceTrackingVideoFormatSelectorTests.swift` | 正例 | `FaceTrackingVideoFormatDescriptor.summaryText` 格式化 | HDR 为 `"1280×720 @ 60 fps (HDR)"`，SDR 为 `"1440×1080 @ 60 fps (SDR)"` |
| `MMPerceptionTests/PerceptionSourcePowerDefaultsTests.swift`（既有） | 兼容回归 | `PerceptionSource` 默认实现与 `ScriptedPerceptionSource` | 既有测试零修改全通过 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter FaceTrackingVideoFormatSelectorTests

# 2. 全量 macOS 纯逻辑单测（须 >= 729 全部通过）
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox

# 3. MMPerception iOS 条件编译验证（含 ARKitPerceptionSource #if os(iOS) 分支）
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug + Release 编译验证（覆盖 RealityRendererHostView 与 AvatarDebugPanel Release 可用性）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 红线与仓库状态校验（确认未改动 MMCore / MMAvatar / research.md / tasks.md，无私有 SPI）
git status
git grep -n "__preferredFrameRate\|__enableAutomaticFrameRate\|UIScreen\.main" App/MiniMate/Power/ App/MiniMate/Screens/ Packages/MiniMateKit/Sources/MMPerception/ || true
```

---

### 8. 项目附加产出要求

- 本单为 T036 前置调研原型，代码门禁与复审闭环通过后先交用户在真机 Release 上按 §5.7 执行 Power Profiler A/B 实测；
- **实测数据回收后**（验收收口阶段），由主会话把本机 SDK 摸底结论与 G0–G7 真机实测表回写至 `specs/008-always-on-power/research.md` R5 行与实测表，交用户拍板是否进入 T037；若用户确认收口本调研单，按 `AGENTS.md` 同步更新 `docs/HANDOFF_LEDGER.md`（及若后续保留相关模块则同步 `docs/CODEBASE_MAP.md`）。

---

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、调试面板行文案排版与注释调整（不改变对外契约、默认关闭行为与测试预期）；若真机实测 `RealityRenderer` 透明清屏在 `isToneMappingEnabled = true` 下显示纯黑背景，可停工汇报或按需改为向 `RealityRendererHostView` 传入解析后的 `backgroundColor` 的 `CGColor` 并置 `mtkView.isOpaque = true`。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状或 `iPhoneOS27.0.sdk` 编译期签名冲突；
  2. 需要修改文件改动表之外的文件（尤其是 `RealityKitAvatarRenderer.swift`、`PowerProfile.swift`、`PerceptionSource.swift`）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽隐私红线、引入私有 SPI（`__preferredFrameRate`）或引入第三方依赖；
  5. 实测发现 `RealityRenderer` 在 iOS 27 真机或模拟器存在阻断性渲染/Metal 兼容问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **结论**：Round 3 标准档复审一致通过（阻断项 = 0，非阻断建议 = 0），零修改指纹核验一致。
- **执行通道**：
  - 实施：隔离单节点 `implementer-us5-r5`（Gemini 4 Neon Medium）— 已回收。
  - 复审：隔离单节点只读 `reviewer-us5-r5`（Gemini 4 Neon High，标准档）— 已回收。
- **每轮问题与处置**：
  - Round 1：抓出 `AvatarScreen.swift` 1 项阻断（`setR5VideoFormatPreference` 并发冷重启竞态可能误杀新 `ARSession` 且离页/切后台未取消挂起重启）与 3 条小建议（FPS 窗口重置、共享 `avatarLoadTask` 忽略 `CancellationError`、默认态 `applyRenderingEffects` 零写），均由 `@implementer-us5-r5` 修复。
  - Round 2：主路径与 3 条建议落地，但在 `AvatarScreen.swift:452` 抓出 1 行回归（本世代 `Task.isCancelled` 时因 `defer` 尚未清 `isStartingPerception` 跳过 `source.stop()`）。
  - Round 3：`L452` 补齐 `perceptionGeneration == generation || ...` 根治，阻断项 = 0，通过。
- **最终门禁实测（基于最终代码）**：
  - 目标单测：`FaceTrackingVideoFormatSelectorTests` 6/6（1 suite）。
  - 全量单测：`735/735`（`81 suites`，基线 729/80 新增 +6 tests / +1 suite；实施员与审查员双验证）。
  - 编译：`MMPerception` iOS 与 `MiniMate` App Debug/Release（`generic/platform=iOS Simulator`）均 `BUILD SUCCEEDED`；私有 SPI 与 `UIScreen.main` 零违规调用。
- **待办**：待用户在真机（iOS 27.2.1，Release）执行 Power Profiler A/B 实测并回写 `specs/008-always-on-power/research.md` R5，再拍板 T037 正式落地方案。
