# 005 Phase 3 / US1 拍照技术路径探针执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `e01074593d38`，与 `origin/main` 一致
- **关键基线**：Xcode 27.0 / Swift 6.4，iOS 26 / macOS 26；005 Phase 0–2 已验收收口，包测试基线 771/771（87 suites）；008 已实测未通过 500 ms 门禁而未实施 `setFaceTrackingRate` 视频格式切换
- **拍板决议摘要**：2026-12-08 用户口头拍板按推荐实施：**1A**（一次实施 T004/T017–T021 后进入 T022 真机验证）、**2A**（不更改 video format，out-of-band 高分辨率取帧实测）、**3A**（口型探针期间手势检测临时降为 0，退出后恢复）

> **红线声明**
> - 摄像头帧、照片、人脸框、口型信号与形象快照只留在端侧内存；调试导出只含数值、分辨率、耗时和错误文本，严禁包含图像数据、Base64、密钥或厂商配置。
> - 开发 / Debug 期间严禁擅自读取用户配置的其他模型厂商任何信息（连厂商名称都不行）；本任务不需要也不允许读取这些信息。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/005-voice-photo/tasks.md`。
> - 不引入第三方依赖；优先复用 ARKit / Vision / CoreImage / RealityKit / SwiftUI 系统能力。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：005 Phase 3 / US1 的 T004、T017–T022。把 `PhotoCaptureSource` / `MouthActivitySource` 接到真机 `ARKitPerceptionSource`，抽出形象构图参数，实现离屏影子实体快照，并在调试面板提供“拍照”技术探针；随后按 quickstart 第一、二节真机采集 R1–R5、R9 冒烟、R10、R11，回写 D1 / D3 / D12 兜底结论。
- **选择理由**：Phase 0–2 已完成，`tasks.md` 明确 Phase 3 只依赖已完成的 002 US1–US4，是当前 005 的唯一清晰下一项。台账也记录“`[005 Phase 3]` T004 随 T017/T018 接入”为未清零待办。
- **摸底关键发现**：
  1. `ARKitPerceptionSource` 已用单一 `ARSession`、`sessionQueue` 串行回调、`gestureQueue` 单飞行 Vision、`OSAllocatedUnfairLock` 与 run/reset 代际守卫；拍照扩展必须复用这套生命周期，不能另建摄像头会话或暂停 session。
  2. 合约要求把 `state` / `sessionQueue` / `gestureQueue` 改为 `internal` 供两个扩展文件使用；当前嵌套 `MutableState` / `UncheckedBox` 仍是 `private`，只改属性访问级别无法编译，必须同步收窄为模块内 `internal`，不得公开为 public API。
  3. RealityKit 的 `SkeletalPosesComponent` 可读取动画求值后的骨架姿态，是 AS-2“同步骨骼”的关键；`HeartEffect` 是在屏动态子实体，快照时要以当帧克隆补充进离屏影子场景，而不是把在屏实体移入离屏场景。

### 2. 待用户拍板的决策清单

1. **本批范围**
   - **1A（推荐）**：一次实施 T004、T017–T021，完成后立即进入 T022 真机验证与 research 回写。理由：取帧、预览、口型和快照共同构成 US1 技术路径，拆开会导致调试面板反复返工。
   - **1B**：拆成两批：先做 T004/T017/T018 感知探针，再做 T019/T020/T021 快照探针；*差量：若选 1B，本执行单第一批仅保留 §4/§5 中 MMPerception 与调试面板拍照/口型部分，MMAvatar 与快照 UI 延后。*
2. **高分辨率取帧的视频格式策略**
   - **2A（推荐）**：不更改当前 `ARFaceTrackingConfiguration.videoFormat`，只在运行时探测到 `recommendedVideoFormatForHighResolutionFrameCapturing != nil` 时调用 out-of-band `captureHighResolutionFrame`；调试面板列出全部格式与实际分辨率。理由：PC-1 禁止暂停/重配运行中 session，008 已实测重配视频格式未通过 500 ms 中断门禁；先用非侵入路径拿真实数据。
   - **2B**：启动 session 时直接选用推荐高分辨率格式；*差量：若选 2B，需在 §5.1 增加启动配置选择、R2 高热/帧率门禁与回退策略，并重新评估与 008 结论的冲突。*
3. **口型探针期间的手势检测口径**
   - **3A（推荐）**：调试页开启“口型检测”时按正式拍照流程 PF-14 / MA-4 把手势检测频率临时降为 0，关闭或离开页面时恢复当前能耗档案频率。理由：测到的是正式拍照期间的真实负载，避免手势 Vision 与口型 Vision 在同一 `gestureQueue` 互相污染。
   - **3B**：保持手势检测不变；*差量：若选 3B，删除 §5.8 的 `setPhotoProbeGestureSuspended` 契约，R10 结果标注为“高于正式流程负载”的保守上限。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ARKitPerceptionSource` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:16` | 唯一真机感知源，已持有独立 `ARSession`；必须复用同一 session。 |
| `MutableState` / `state` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:22`、`:54` | 现有连续订阅、session、中断、代际、Vision 单飞行状态均在锁内；本批只在模块内扩展可见性并追加拍照/口型探针状态。 |
| `sessionQueue` / `gestureQueue` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:52-53` | ARFrame 回调在串行 `sessionQueue`；Vision 在串行 `gestureQueue`。不得阻塞 `sessionQueue` 做图像转换。 |
| `start()` / `stop()` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:182`、`:273` | start/stop 已重置 runGeneration、手势状态与中断计数；本批挂钩会话失效。 |
| `handleFrame(_:from:)` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:314` | 已把 `ARFrame.timestamp`（uptime）换算为 `Clock` 时基，并提取 canonical blendShapes；本批在此增加同步钩子。 |
| 手势 Vision 单飞行 | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:444-524` | 已演示“只提取 `CVPixelBuffer` 投递到 `gestureQueue`，完成后再写锁”的模式；口型 Vision 沿用但状态独立。 |
| `PhotoCaptureSource` 合约类型 | `Packages/MiniMateKit/Sources/MMPerception/PhotoCapture.swift:1-78` | 协议、值类型已实现并经 Phase 2 单测；本批不修改字段语义。 |
| `FaceTrackAssociator` / `InnerLipOpenness` | `Packages/MiniMateKit/Sources/MMPerception/FaceTrackAssociator.swift`、`InnerLipOpenness.swift` | Vision 通道跨帧 ID 与内唇开合比直接复用；`InnerLipOpenness` 输入必须是横纵同尺度像素坐标。 |
| `SpeakingMotionDetector` | `Packages/MiniMateKit/Sources/MMPhoto/SpeakingMotionDetector.swift` | 调试页直接复用，不在 MMPerception 内做说话判定。 |
| `AvatarScene.root` / `camera` | `App/MiniMate/Screens/AvatarScreen.swift:166-168` | 在屏 RealityKit 根实体与虚拟相机；相机参数目前硬编码在 `init` 与 `frameCamera()`。 |
| `AvatarScene.frameCamera()` | `App/MiniMate/Screens/AvatarScreen.swift:2436-2445` | 当前按模型包围盒、35° FOV、20% 边距计算相机；本批抽出且行为不变。 |
| `RealityView` 接线 | `App/MiniMate/Screens/AvatarScreen.swift:2459-2467` | `content.camera = .virtual`，先 `frameCamera()` 再把相机加入场景；抽参后顺序不变。 |
| `RealityKitAvatarRenderer.root` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:13` | 在屏场景根，包含灯光与模型；快照影子根从它克隆。 |
| `heartEffectEntity` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:80`、`:397-414` | 爱心是动态加删的直接子实体；只暴露模块内只读快照入口，不改成 public。 |
| 调试面板分组 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:16-121` | 已采用 `DebugCollapsibleSection`；本批在“测试与导出”中加入“拍照技术探针”页面入口，实际页面独立新文件。 |
| 005 契约 | `specs/005-voice-photo/contracts/photo-capture.md`、`photo-output.md` | PC-1–PC-9、MA-1–MA-6、AS-1–AS-5 是本批硬约束。 |

#### 3.2 环境与第三方依赖实测陷阱

- **008 视频格式切换陷阱**：`specs/008-always-on-power/research.md` 已实测重选视频格式造成的追踪中断未通过 500 ms 门禁，因此 T024 已跳过。本批**不得**重配运行中 session，也不得借拍照之名实现 `setFaceTrackingRate`。
- **ARFrame 帧缓冲陷阱**：不得把 `ARFrame` 或 `CVPixelBuffer` 原引用长留到异步队列；需要时必须在 `sessionQueue` 回调内立刻深拷贝 pixel buffer，随后释放帧。现有手势代码注释（`ARKitPerceptionSource.swift:444`）已是项目内先例。
- **Vision  landmarks 坐标**：`VNFaceLandmarkRegion2D.normalizedPoints` 是相对人脸 bounding box 的归一化坐标，必须先经 `VNImagePointForFaceLandmarkPoint` 转到统一图像像素坐标，再送入 `InnerLipOpenness`；不能直接喂 normalizedPoints。
- **RealityRenderer 异步渲染**：`updateAndRender` 的 `onComplete` 在 Metal command buffer 完成后回调，回调为 `@Sendable` 且不在 MainActor；纹理读取与 continuation 恢复必须做单次完成守卫，500 ms 超时不得导致二次 resume。
- **隐私陷阱**：调试页可以显示本地图像以便人工验收，但导出文本严禁携带图像；日志不得打印图像对象内容或 pixel data。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

以下路径均相对仓库根目录。

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改 | T004：把模块内所需状态/队列/工具降为 `internal`；抽出 ARFrame 时间换算；在 frame/start/stop/interruption 生命周期挂接拍照与口型扩展钩子；行为不变。 |
| `Packages/MiniMateKit/Sources/MMPerception/PhotoCapture.swift` | 修改 | 新增平台无关 `CaptureVideoFormatSummary` 值类型；不改既有协议字段。 |
| `Packages/MiniMateKit/Sources/MMPerception/PhotoImageConversion.swift` | 新增 | 平台无关 internal 图像工具：pixel buffer 深拷贝、CI 方向/缩放转换、Vision 归一化框转左上原点。可供 macOS 单测。 |
| `Packages/MiniMateKit/Sources/MMPerception/MouthVisionRatePolicy.swift` | 新增 | 平台无关 internal 口型 Vision 频率策略：nominal/fair 12 Hz、serious 8 Hz、critical 0 Hz。 |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource+PhotoCapture.swift` | 新增 | T017：`PhotoCaptureSource` 真机实现、视频格式摘要、方式 A/B 取帧、1 s 总超时、方向转换、照片人脸框、预览流。 |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource+MouthActivity.swift` | 新增 | T018：`MouthActivitySource` 真机实现、ARKit 通道 60 Hz、Vision 通道关键点/关联/限频。 |
| `Packages/MiniMateKit/Sources/MMAvatar/AvatarFraming.swift` | 新增 | T019：相机与构图参数纯值类型及应用方法。 |
| `Packages/MiniMateKit/Sources/MMAvatar/TransparentImageCropper.swift` | 新增 | 透明边界裁切 internal 工具，供快照和 macOS 单测复用。 |
| `Packages/MiniMateKit/Sources/MMAvatar/AvatarOffscreenSnapshotter.swift` | 新增 | T020：`RealityRenderer` 离屏影子场景、当帧状态同步、500 ms 超时、透明裁剪、诊断计数。 |
| `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift` | 修改 | 仅新增模块内只读 `heartEffectEntityForSnapshot` 入口；不公开、不改变动作播放行为。 |
| `Packages/MiniMateKit/Package.swift` | 修改 | 新增 `MMAvatarTests` 测试 target（仅依赖 `MMAvatar`；如编译期需要可补 `MMCore`/`MMEmotion`，但不得新增第三方依赖）。 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/PhotoImageConversionTests.swift` | 新增 | pixel buffer 拷贝、方向尺寸、预览缩放、归一化框转换测试。 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/MouthVisionRatePolicyTests.swift` | 新增 | 热状态频率边界测试。 |
| `Packages/MiniMateKit/Tests/MMAvatarTests/AvatarFramingTests.swift` | 新增 | 构图参数数学与非法输入测试。 |
| `Packages/MiniMateKit/Tests/MMAvatarTests/TransparentImageCropperTests.swift` | 新增 | 透明裁剪、padding、全透明测试。 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | T019 行为不变接线；缓存 `AvatarFraming`；暴露调试页所需的 ARKit/快照 seam；口型探针手势让出恢复。 |
| `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift` | 新增 | T021 独立“拍照技术探针”页面与页面私有 `@Observable` 模型。 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | 在“测试与导出”分区加 `NavigationLink` 入口；不承载大段新逻辑。 |
| `specs/005-voice-photo/research.md` | 修改（T022 真机验证后） | 填写 R1–R5、R9 冒烟、R10、R11 与 D1 / D3 / D12 兜底结论；只写数值和结论，不写图像。 |
| `docs/CODEBASE_MAP.md`、`docs/HANDOFF_LEDGER.md` | 验收收口时修改 | 本任务新增真机取帧/口型/快照边界后同步；按项目收口规则，验收前不改。 |

#### 4.2 明确不做清单（Non-Goals）

- 不实现 T022 以外的正式拍照流程：`PhotoFlowController`、Runner、相册写入、`<cmd>`、语音倒数、缩略图 UI 全部留到 Phase 4 以后。
- 不创建 `AVCaptureSession`，不暂停/重配正在运行的 `ARSession`，不实现或修改 `setFaceTrackingRate`。
- 不写入相册、不写沙盒图像文件、不上传图像。
- 不修改 002/003/004 的契约文本；本批只消费已同步契约。
- 不引入贴纸兜底资源 `avatar-sticker.png`；只有 R4 真机失败后，才按 T022 结论另起返工。
- 不读取用户模型厂商配置、Keychain、环境变量或网络对话配置。

### 5. 精确接口与行为契约

#### 5.1 MMPerception：T004 最小内部接口

- `UncheckedBox<T>`、`MutableState` 从 `private` 改为 `internal`；`state`、`sessionQueue`、`gestureQueue` 从 `private` 改为 `internal`。这些符号**不得 public**，只允许同模块两个扩展文件使用。
- `clock` 保持 `private`。在 `ARKitPerceptionSource.swift` 内新增：
  ```swift
  internal func referenceTimestamp(forARFrameTimestamp timestamp: TimeInterval) -> TimeInterval
  ```
  语义与当前 `handleFrame` 中 uptime 换算完全一致：`uptime - frame.timestamp` 夹到 `0...0.5` 作为 age，返回 `clock.now.timeIntervalSinceReferenceDate - age`。
- `handleFrame` 在锁内确认 `isRunning && !isInterrupted && session 相同` 并取得单调 timestamp 后，在锁外调用两个扩展钩子：
  ```swift
  photoCaptureHandleNormalFrame(frame, timestamp: timestamp, session: session, runGeneration: gens.run)
  mouthActivityHandleNormalFrame(frame, timestamp: timestamp, arkitBlendShapes: extractedFace?.blendShapes, session: session, runGeneration: gens.run)
  ```
  无追踪人脸时 `arkitBlendShapes = nil`，仍须调用以便输出空 `faces`、预览和普通帧抓帧。钩子不得持有 `ARFrame`。
- `handleSessionWasInterrupted` 在状态失效后调用 `photoCaptureHandleSessionPaused()` 与 `mouthActivityHandleSessionPaused()`；`stop()` 调用 `photoCaptureHandleSessionStopped()` 与 `mouthActivityHandleSessionStopped()`。interruption 不 finish 流，stop finish 流。

#### 5.2 视频格式摘要

在 `PhotoCapture.swift` 增加平台无关值类型：

```swift
public struct CaptureVideoFormatSummary: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let framesPerSecond: Int
    public let isRecommendedForHighResolutionFrameCapturing: Bool
    public let isVideoHDRSupported: Bool
    public let isCurrent: Bool

    public init(width: Int, height: Int, framesPerSecond: Int, isRecommendedForHighResolutionFrameCapturing: Bool, isVideoHDRSupported: Bool, isCurrent: Bool)
}
```

`ARKitPerceptionSource+PhotoCapture.swift` 增加 public 计算属性（不要求进协议）：

```swift
public var captureVideoFormats: [CaptureVideoFormatSummary] { get }
```

- 数据源为 `ARFaceTrackingConfiguration.supportedVideoFormats`。
- `isCurrent` 以当前运行配置 `videoFormat` 的分辨率与 fps 匹配；未运行时全部为 false。
- 顺序保持系统返回顺序；不得排序或过滤。

#### 5.3 图像转换与 pixel buffer 深拷贝

`PhotoImageConversion.swift` 为平台无关 internal 工具，精确接口：

```swift
internal enum PhotoImageConversion {
    internal static func copyPixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer?
    internal static func makeCGImage(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        targetWidth: CGFloat?,
        context: CIContext
    ) -> CGImage?
    internal static func topLeftNormalizedRect(fromVisionNormalizedRect rect: CGRect) -> CGRect?
}
```

行为契约：

- `copyPixelBuffer` 使用同 width/height/pixelFormat 创建输出；支持 planeCount 0 与多 plane，按 plane 逐行复制有效字节；源/目的 lock/unlock 必须配对；失败返回 nil，不抛错。
- `makeCGImage` 以 `CIImage(cvPixelBuffer:).oriented(orientation)` 开始；`targetWidth == nil` 不缩放，有限且 `0 < targetWidth < orientedWidth` 时等比缩到该宽度，非法或大于等于原宽时按原尺寸；最终 `createCGImage` 使用输出图像 extent。
- 拍照输出方向初始实现为 `.right`（竖屏、不镜像候选）；预览为 `.leftMirrored`（镜像竖屏）。R5 实机纸面文字是方向正确性的最终验收。
- `topLeftNormalizedRect` 将 Vision 左下原点归一化框转为左上原点：`x = minX`、`y = 1 - maxY`；与单位正方形相交，空交集、非有限或零/负面积返回 nil。

#### 5.4 `ARKitPerceptionSource + PhotoCapture`

声明：

```swift
extension ARKitPerceptionSource: PhotoCaptureSource {
    public var captureMethod: CaptureMethod { get }
    public func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame>
    public func capture() async throws -> CapturedPhoto
}
```

- `captureMethod`：当前设备存在 `ARFaceTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing` 时返回 `.highResolution`，否则 `.currentFrame`；这是运行前选择策略。单次失败回退后的真实结果只以 `CapturedPhoto.method` 为准。
- `capture()` 并发调用必须 FIFO 串行化，同一时刻只允许一个取帧请求进入 ARKit。实现者可使用模块内私有 actor/锁，但对外不得暴露。
- `capture()` 开始即检查 session 存在、`isRunning == true`、`isInterrupted == false`；否则立即抛 `PhotoCaptureError.sessionNotRunning`。任务取消传播 `CancellationError`，不得包装成 `.captureFailed`。
- 从请求开始进入 **1 s 总截止时间**。超过截止时间仍未得到可处理 pixel buffer → `PhotoCaptureError.timeout`。
- 方式 A：`session.captureHighResolutionFrame(completion:)`；completion 中成功拿到 frame 后先深拷贝 `capturedImage` 再释放 frame。nil frame 或任何 error 不直接失败，转为方式 B 等待下一普通帧一次；仍使用同一个 1 s 总截止时间。
- 方式 B：只在请求注册之后到达的第一个普通 `ARFrame` 生效；在 `sessionQueue` 内只深拷贝 `capturedImage`，转换与 Vision 必须离开 `sessionQueue`。
- 图像处理在 `.userInitiated` 专用队列或同等后台执行：按 `.right` 转竖屏不镜像 → 生成最终 `CGImage` → 在最终 `CGImage` 上以 `.up` 运行 `VNDetectFaceRectanglesRequest` → 转换全部有效人脸框为归一化左上原点。无人脸输出空数组；Vision 失败按空数组处理但保留照片。
- `timestamp` 用 `referenceTimestamp(forARFrameTimestamp:)` 对产生图像的 ARFrame timestamp 换算；方式 A 用高分辨率 frame，方式 B 用普通 frame。
- interruption/stop 使未完成请求以 `.sessionNotRunning` 单次完成；timeout、cancel、session 失效和成功不得重复 resume。
- PC-9：`capture()` 不写文件、不访问网络，且不改变 `features` 的既有行为。

预览流行为：

- 每次调用 `previewFrames(maxFPS:)` 注册独立订阅；取消订阅立即移除，最后一个订阅移除后不再派发转换。
- `maxFPS` 非有限或 ≤ 0：立即 finish 空流；正常上限按 `1/maxFPS` 依据帧 timestamp 节流。
- 热状态 `.serious` 或 `.critical` 时实际上限不得超过 10 fps；`.nominal` / `.fair` 使用调用方上限。
- 转换队列单飞行；上一帧转换未完成时丢弃新帧，不排队膨胀。转换输出为 `.leftMirrored`、竖屏、宽 360 px（等比高度）的 `PreviewFrame`。
- session interrupted 期间不 yield；stop 后 finish 流。预览不得阻塞 `sessionQueue`。

#### 5.5 `ARKitPerceptionSource + MouthActivity`

声明：

```swift
extension ARKitPerceptionSource: MouthActivitySource {
    public func mouthActivity() -> AsyncStream<MouthActivityFrame>
}
```

- 每个订阅独立收到两路流；首个订阅建立时重置 Vision `FaceTrackAssociator`、调度时间与单飞行状态，最后一个订阅取消后停止 Vision 调度。interruption 暂停输出但不 finish；stop finish。
- ARKit 通道：每个有效 `ARFrame` 输出一帧 `MouthActivityFrame(channel: .arkit)`。有追踪人脸时 `faces` 恰好一个：`trackID = 0`、`rect = nil`、`openness = clamp(jawOpen - mouthClose, 0, 1)`；缺键按 0 参与减法；无追踪人脸时 `faces = []`。
- Vision 通道：只在存在订阅时调度，沿用 `gestureQueue` 串行单飞行；不得修改手势检测频率（MA-4），也不得与手势 Vision 共用 `isVisionInFlight`。
- Vision 频率由 `MouthVisionRatePolicy.rate(for:)` 决定：`.nominal` / `.fair` 12 Hz、`.serious` 8 Hz、`.critical` 0 Hz、未知未来值 8 Hz。按帧 timestamp 节流。
- Vision 请求为复用的 `VNDetectFaceLandmarksRequest`；handler 使用与原像素 buffer 对应的 `.right` 竖屏不镜像方向。每个 `VNFaceObservation`：
  1. boundingBox 转为左上归一化 `rect`；
  2. `landmarks.innerLips.normalizedPoints` 用 `VNImagePointForFaceLandmarkPoint` 转到方向后图像像素坐标（旋转后宽高必须交换）；
  3. 调 `InnerLipOpenness.compute`；
  4. 无有效 openness 的脸不进入 `faces`。
- 对同一帧有效 rect 按 Vision 返回顺序调用一个跨帧 `FaceTrackAssociator.assign`；输出 ID 与对应样本顺序一致。Vision 帧的 `faces` 按同一顺序输出。检测失败或无人脸输出空 `faces`，不得静默丢弃整帧。
- MA-5：不保存图像、不访问网络、输出只有数值与人脸框。

#### 5.6 `AvatarFraming`

新文件 `Packages/MiniMateKit/Sources/MMAvatar/AvatarFraming.swift`：

```swift
public struct AvatarFraming: Sendable, Equatable {
    public static let defaultFieldOfViewInDegrees: Float = 35
    public static let defaultNear: Float = 0.05
    public static let defaultFar: Float = 100
    public static let defaultMargin: Float = 1.2

    public let fieldOfViewInDegrees: Float
    public let near: Float
    public let far: Float
    public let target: SIMD3<Float>
    public let eye: SIMD3<Float>

    public init(fieldOfViewInDegrees: Float, near: Float, far: Float, target: SIMD3<Float>, eye: SIMD3<Float>)

    public static func frame(
        boundsMin: SIMD3<Float>,
        boundsMax: SIMD3<Float>,
        fieldOfViewInDegrees: Float = Self.defaultFieldOfViewInDegrees,
        near: Float = Self.defaultNear,
        far: Float = Self.defaultFar,
        margin: Float = Self.defaultMargin
    ) -> AvatarFraming?

    public func apply(to camera: PerspectiveCamera)
}
```

行为契约：

- `center = (boundsMin + boundsMax) / 2`；`distance = (height / 2) / tan(fovRadians / 2) * margin`；`eye = SIMD3(center.x, center.y, boundsMax.z + distance)`。公式必须与现 `frameCamera()` 完全一致。
- bounds 非有限、height ≤ 0、fov 不在有限 `(0, 180)`、near/far/margin 非正或非有限、near ≥ far 时返回 nil。
- `apply(to:)` 写入 fov/near/far并调用 `camera.look(at: target, from: eye, relativeTo: nil)`。
- `AvatarScene.init` 中相机三个硬编码值改由常量来源；`frameCamera()` 改为计算并缓存 `private(set) var avatarFraming: AvatarFraming?` 后应用。屏幕构图必须逐位保持原公式。

#### 5.7 `AvatarOffscreenSnapshotter`

`RealityKitAvatarRenderer.swift` 只新增模块内入口：

```swift
var heartEffectEntityForSnapshot: Entity? { heartEffectEntity }
```

新文件接口：

```swift
public enum AvatarOffscreenSnapshotError: Error, Sendable, Equatable {
    case invalidPixelHeight
    case metalUnavailable
    case rendererUnavailable
    case renderFailed
    case emptyImage
    case timeout
}

public struct AvatarOffscreenSnapshotDiagnostics: Sendable, Equatable {
    public let durationMilliseconds: Double
    public let rawPixelWidth: Int
    public let rawPixelHeight: Int
    public let outputPixelWidth: Int
    public let outputPixelHeight: Int
    public let synchronizedEntityCount: Int
    public let copiedSkeletalPoseCount: Int
    public let copiedBlendShapeCount: Int
    public let includedHeartEffect: Bool
}

@MainActor
public final class AvatarOffscreenSnapshotter {
    public private(set) var lastDiagnostics: AvatarOffscreenSnapshotDiagnostics?
    public init(avatarRenderer: RealityKitAvatarRenderer, framing: AvatarFraming) throws
    public func snapshot(pixelHeight: Int) async throws -> CGImage
}
```

行为契约：

- 初始化时创建 `RealityRenderer`、以 `avatarRenderer.root.clone(recursive: true)` 建立影子根。若初始化瞬间存在 heart effect，按源 root 直接子实体索引从克隆根中移除对应克隆，保证基准影子树不包含动态爱心。影子相机为新 `PerspectiveCamera` 并应用同一 `AvatarFraming`；`cameraSettings.colorBackground = .outputTexture()`；不把在屏 root 或相机加入 renderer。
- `pixelHeight <= 0` 或 `> 4096` 抛 `.invalidPixelHeight`。渲染目标为正方形 `pixelHeight × pixelHeight`，`bgra8Unorm`，usage 至少含 `.renderTarget` 与 `.shaderRead`。
- 每次快照：
  1. 移除上一轮动态爱心克隆；
  2. 递归同步源影子树（按克隆时的稳定子顺序）：复制 `transform`、`isEnabled`；若源实体有 `SkeletalPosesComponent` 则整组件复制到目标（优先，兼容动画求值姿态）；无该组件且双方为 `ModelEntity` 时复制 `jointTransforms`；复制 `BlendShapeWeightsComponent`；
  3. 若 `heartEffectEntityForSnapshot` 当前非 nil，立即 `clone(recursive: true)` 加为影子根直接子实体；
  4. `updateAndRender(deltaTime: 0, ...)` 渲染；
  5. completion 后读取 Metal texture，转 `CGImage`，经透明边界裁剪后返回。
- 统计同步实体数、骨架组件复制数、blendshape 组件复制数、是否含爱心、原始/输出尺寸与总耗时，写入 `lastDiagnostics`。
- 500 ms 内未完成 → `.timeout`；timeout 与 completion 只能有一个生效。调用任务取消传播 `CancellationError`，不得把在屏实体、在屏动画或在屏相机暂停/移动/重建。
- 透明裁剪工具 `TransparentImageCropper.cropToVisibleBounds(_:padding:alphaThreshold:)`：先把输入绘制到 canonical 8-bit RGBA bitmap 扫描 alpha；无任何 alpha 超过阈值返回 nil；否则按非透明 bounds 加 padding（边界内夹紧）裁剪。默认 `padding = 1`、`alphaThreshold = 0`。
- R4 真机验收关注透明通道、骨骼/形态键/HeartEffect 同步完整性、单次耗时与在屏流畅度；`lastDiagnostics` 必须在调试页可见。

#### 5.8 App 调试 seam 与手势让出

`AvatarScreen.swift` 增加模块内/文件内可访问 seam（不进入 public 包接口）：

```swift
#if os(iOS)
var debugARKitPerceptionSource: ARKitPerceptionSource? { perceptionSource as? ARKitPerceptionSource }
#endif
private(set) var avatarFraming: AvatarFraming?
func makePhotoSnapshotterForDebug() throws -> AvatarOffscreenSnapshotter
func setPhotoProbeGestureSuspended(_ suspended: Bool)
```

- `makePhotoSnapshotterForDebug` 懒创建并缓存同一个 `AvatarOffscreenSnapshotter`；形象未加载或无 `avatarFraming` 时抛出页面可显示的 `.rendererUnavailable`。
- `setPhotoProbeGestureSuspended(true)` 后，`applyPowerProfileIfNeeded()` 计算出的手势 ceiling/scout 均视为 0；false 后恢复 `PowerProfileResolver.resolve(currentPowerConditions())` 的当前值。恢复必须立即调用 `perceptionSource.setGestureRates`，即使数值与上次正式档案相同。
- 该开关只服务调试页；离开拍照探针页时必须传 false。

#### 5.9 `PhotoDebugPanel` 页面契约

新增 `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift`，页面私有 `@Observable @MainActor` 模型。入口为 `AvatarDebugPanel` “测试与导出”分区中的 `NavigationLink("拍照技术探针（005 US1）")`。

必须包含以下分区与控制：

1. **取帧与格式**
   - 显示 `captureMethod`、当前格式及 `captureVideoFormats` 全列表（分辨率、fps、是否推荐高分辨率、HDR、是否当前）。
   - “测试拍照”按钮：运行期间禁用；显示最近一次照片缩略图、分辨率、实际 `CapturedPhoto.method`、face count、耗时、错误；维护至少 20 条数值记录。
2. **取景预览**
   - 开关与 fps 选择（5 / 10 / 15，默认 15）；显示镜像预览、实测 fps、输入帧/输出帧/丢弃转换计数。
   - 关闭时取消订阅并清空转换状态，但保留统计数据。
3. **形象快照**
   - “测试形象快照”按钮；显示棋盘格上的透明背景缩略图、耗时、诊断计数、错误；维护至少 10 条数值记录。
4. **口型检测**
   - 开关；开启时调用 `scene.setPhotoProbeGestureSuspended(true)` 并订阅 `mouthActivity()`，关闭或页面消失时取消并恢复 false。
   - 用 SwiftUI `Canvas` 或 `Path` 画最近 3 秒两路 openness 曲线（ARKit/Vision 不同颜色），显示每路实测 fps、最近 face count、Vision max face count、`SpeakingMotionDetector` 的 `isAnyoneSpeaking`。
5. **人脸追踪与负载**
   - 页面打开期间订阅 `features`，统计 tracked→lost 次数、当前是否追踪、累计丢失时长、最长连续丢失；显示 `scene.currentFps`、热状态、感知帧率（`currentFaceTrackingFramesPerSecond`）。CPU 由 quickstart 指导用 Xcode gauge 人工记录。
6. **导出**
   - `ShareLink` 导出 Markdown 文本，包含视频格式表、拍照记录表（不含图像）、预览统计、快照记录、口型统计、人脸丢失统计。导出文件名/标题不要求真实文件，只复制文本。

页面模型不得保存像素 buffer 或导出图像；最新预览/照片/快照的 `CGImage` 仅用于屏幕显示，替换时释放旧引用。

### 6. 原子化施工步骤（自底向上）

- **Step 1：MMPerception 基础工具与访问级别**
  - 改动文件：`ARKitPerceptionSource.swift`、`PhotoCapture.swift`、`PhotoImageConversion.swift`、`MouthVisionRatePolicy.swift`。
  - 改动要点：先做 internal 访问调整与时间换算抽取；新增纯工具与值类型；不接 ARKit 扩展。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter "PhotoImageConversionTests|MouthVisionRatePolicyTests"`
- **Step 2：T017 取帧与预览**
  - 改动文件：`ARKitPerceptionSource+PhotoCapture.swift`、`ARKitPerceptionSource.swift`。
  - 改动要点：实现串行 capture、A/B、timeout、方向/人脸框、预览流和格式摘要；挂接 interruption/stop。
  - 最小验证命令：`cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`
- **Step 3：T018 两路口型**
  - 改动文件：`ARKitPerceptionSource+MouthActivity.swift`、`ARKitPerceptionSource.swift`。
  - 改动要点：ARKit 通道逐帧输出；Vision 通道独立限频单飞行、landmarks 转像素、关联 ID。
  - 最小验证命令：同 Step 2；另跑 `swift test --filter "MMPerceptionTests"`。
- **Step 4：T019 构图抽取与测试**
  - 改动文件：`AvatarFraming.swift`、`AvatarScreen.swift`、`Package.swift`、`Tests/MMAvatarTests/AvatarFramingTests.swift`。
  - 改动要点：先加值类型与测试，再替换 `frameCamera()` 公式；确认屏幕构图行为不变。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter "AvatarFramingTests"`
- **Step 5：T020 离屏快照与透明裁剪**
  - 改动文件：`TransparentImageCropper.swift`、`AvatarOffscreenSnapshotter.swift`、`RealityKitAvatarRenderer.swift`、`Tests/MMAvatarTests/TransparentImageCropperTests.swift`。
  - 改动要点：先透明裁剪测试，再实现影子克隆/同步/渲染/诊断。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter "TransparentImageCropperTests|AvatarFramingTests"`；再用 `xcodebuild -scheme MMAvatar -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO` 验证 iOS 编译。
- **Step 6：T021 调试页接线**
  - 改动文件：`PhotoDebugPanel.swift`、`AvatarDebugPanel.swift`、`AvatarScreen.swift`。
  - 改动要点：先模型后 UI；页面离开必须取消全部订阅并恢复手势频率。
  - 最小验证命令：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
- **Step 7：T022 真机验证与文档回写**
  - 改动文件：`specs/005-voice-photo/research.md`；若实测推翻选型，另同步 `docs/tech-selection.md`。
  - 改动要点：按 quickstart 第一、二节采集并填写 R1–R5、R9 冒烟、R10、R11、D1/D3/D12 结论。
  - 最小验证命令：见 §7.2 全量门禁 + 真机人工记录。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- | :--- |
| `Tests/MMPerceptionTests/PhotoImageConversionTests.swift` | 正例 | 生成已知像素 buffer，复制后改写源 buffer | 复制 buffer 像素字节保持原快照值，源后续变化不影响复制。 |
| 同上 | 边界 | 以 `.right` / `.leftMirrored` 转换竖屏方向 | 输出宽高相对输入交换；预览 targetWidth 360 时输出宽度精确为 360 且高度按原比例取整。 |
| 同上 | 边界 | Vision 左下归一化框 `(0.2, 0.3, 0.4, 0.5)` | 输出左上框精确为 `(0.2, 0.2, 0.4, 0.5)`（容差 ≤ 1e-6）；越界框被裁剪到 0...1，空交集返回 nil。 |
| `Tests/MMPerceptionTests/MouthVisionRatePolicyTests.swift` | 正例/边界 | nominal/fair/serious/critical | 精确为 12/12/8/0 Hz；未知未来值的 8 Hz 由 `@unknown default` 代码审查保证，不构造无法实例化的未来枚举。 |
| `Tests/MMAvatarTests/AvatarFramingTests.swift` | 正例 | 固定 bounds `min=(-1,-2,-1)`、`max=(1,2,1)`、默认参数 | target/eye/fov/near/far 与原 `frameCamera` 公式逐项相等（浮点容差 ≤ 1e-5）。 |
| 同上 | 异常反例 | 零高度、NaN bounds、非法 fov/margin/near/far | 全部返回 nil。 |
| `Tests/MMAvatarTests/TransparentImageCropperTests.swift` | 正例/异常反例 | 10×10 全透明 canonical bitmap，仅 x=3...5、y=4...7 不透明 | padding=1 时输出尺寸精确为 5×6；裁剪后相对像素 (1,1) 与 (3,4) alpha=255，padding 边 (0,0)、(4,0)、(0,5)、(4,5) alpha=0；全透明输入返回 nil。 |
| 既有全量测试 | 兼容回归 | Phase 2 的 `MMPhotoTests` / `MMPerceptionTests` | 不失败、不修改既有断言；总数只允许因新增测试增加。 |
| 真机人工 | R1/R5 | 测试拍照 20 次 + 拍文字纸 | research 记录每次方法/分辨率/耗时/中断；文字方向正确且不镜像。 |
| 真机人工 | R4 | heart 动作中快照 10 次 | 透明背景、完整姿态、含爱心（若快门时爱心存在）、在屏无卡顿/闪动；记录耗时与诊断计数。 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测
cd Packages/MiniMateKit && swift test --filter "PhotoImageConversionTests|MouthVisionRatePolicyTests|AvatarFramingTests|TransparentImageCropperTests"

# 2. 全量测试
cd Packages/MiniMateKit && swift test

# 3. iOS 包编译（覆盖 #if os(iOS) 分支）
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMAvatar -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 仓库状态检查
git status --short --branch
```

真机验收按 `specs/005-voice-photo/quickstart.md` 第一、二节执行；Xcode CPU gauge 用于 R3/R10 的 CPU 记录。任何图像 only visually inspect，不进入导出与日志。

### 8. 项目附加产出要求

- T022 完成后回写 `specs/005-voice-photo/research.md` 实测表；若 D1/D3/D12 结论推翻 `docs/tech-selection.md`，同步修订该文档。
- 验收收口时更新 `docs/CODEBASE_MAP.md`：`ARKitPerceptionSource+PhotoCapture` / `+MouthActivity`、`AvatarFraming`、`AvatarOffscreenSnapshotter`、`PhotoDebugPanel` 的职责边界。
- 验收收口时更新 `docs/HANDOFF_LEDGER.md`：清掉或改写 `[005 Phase 3]` 待办，记录 R1/R4/R9/R11 的非清零限制（若有）。
- 未经用户明确验收，以上收口文档和 tasks 勾选均不得提前修改。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、锁内状态拆分、局部 helper、UI 布局间距与颜色、导出的 Markdown 排版细节（不改变数据口径）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. `SkeletalPosesComponent` 无法读到动画求值姿态，或 RealityRenderer 透明通道不可用，需要改走贴纸兜底；
  2. `.right` / `.leftMirrored` 实机方向不符合 R5，需要调整方向常量；
  3. 需要修改文件改动表之外的文件，或需要改 002/003/004 契约；
  4. 需要重写既有测试断言、跳过既有失败、引入第三方依赖；
  5. 发现高分辨率取帧必须重配 video format 才能工作，或任何实现会暂停/重配运行中 `ARSession`；
  6. 真机验证需要读取或披露用户模型厂商配置。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 实现通道：隔离写权限子代理 `implementer`（因主会话上下文已脏且改动规模 > 8 文件）；后台子代理无法执行写产物的编译命令，主会话补修编译问题并跑门禁；精确模型名未暴露，按继承模型执行。
- 复审通道：独立只读 reviewer 子代理（SWE-2.1 High 标准档；无精确单节点 swarm 工具，按降级 1 执行）。
- Round 1：阻断项 0，非阻断建议 8；采纳 4 条小修（快照器重载失效、取消 ID 清理、离开页面取消一次性任务、未来热状态限频兜底）。
- Round 2：阻断项 0；确认 4 条修复根因成立，再采纳 1 条小修（取消后复位 `isCapturing` / `isSnapshotting`）。剩余理论微窗口 UUID 残留为有界已知限制，不再投入。
- Round 3：阻断项 0，复审闭环通过；T_CUR=`7aec05825678230b102647a99eaf1f6647f2ae8c`。
- 最终门禁：目标单测 8/8 通过；Packages 树按位相同版本全量 779 tests / 91 suites 通过；`MMPerception` 与 `MMAvatar` iOS 编译通过；最终 App 模拟器编译通过；`git diff --check` 通过。
- 测试备注：009 `GreetingInterception` 在并行全量中出现既有随机时序 flake（GI-5/GI-9/GI-11 各出现过一次），单筛 14/14 通过；与本批 Packages 改动无交集，最终 Packages 树与已全绿版本按位一致。
- 尚未执行：T022 真机人工验证与 research.md 回写；未经用户验收，不勾选 tasks、不更新台账/地图、不 commit/push。

---

## T022 首轮真机反馈后的授权返工增补（2025-12-08）

### 用户已拍板决议

- R5 方向偏差：按推荐**交换两个方向常量**——预览由 `.leftMirrored` 改为 `.right`，拍照输出由 `.right` 改为 `.leftMirrored`；随后重新部署并用带文字纸复测“预览镜像、成片竖屏不镜像”。
- “笑”导致 `isAnyoneSpeaking` 跳变：现在就进入调参流程，但不盲调阈值；先补数值采样能力，取得说话 / 安静 / 笑 / 只张嘴不动的真实曲线后再修改 `SpeakingMotionParams` 或判定算法。
- 下一轮真机验证：补齐缺口，即 R5 复测 + R3 / R10 / R11 缺失数据。

### 本轮允许改动范围

| 文件 | 改动 |
|---|---|
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource+PhotoCapture.swift` | 仅交换拍照 / 预览两处方向常量；Vision 手势检测既有 `.leftMirrored` 不受影响。 |
| `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift` | 增加口型数值采样与导出：保留最近至少 10 s 的 ARKit / Vision 开合度序列（数值、相对时间戳、通道）；提供“清除口型样本”按钮；导出当前阈值、样本数、`isAnyoneSpeaking` 变化记录与紧凑数值表。不得导出图像。 |

### 明确不做

- 本轮不修改 `SpeakingMotionDetector` 的正式默认阈值或算法；等真实数值曲线回来后再单独定参。
- 不修改 002/003/004 契约，不读取任何模型厂商配置，不导出图像或像素数据。
- 不勾选 tasks、不更新台账 / 地图、不 commit / push。

### 验收门禁

- 目标单测：`swift test --filter "PhotoImageConversionTests|MouthVisionRatePolicyTests|AvatarFramingTests|TransparentImageCropperTests"`。
- 全量：`swift test`。
- iOS 编译：`MMPerception`、`MMAvatar`。
- App 模拟器编译。
- `git diff --check`。
- 独立复审闭环后，由用户重新部署真机采样。

### R3 仪表缺陷修正（同一任务范围内）

首轮 R3 记录显示“渲染 fps = 0”；核实后这是探针仪表缺陷：`AvatarScene.currentFps` 只在 SC-006 稳定性压测中更新，不能作为常设形象帧率。为完成原执行单 T021/T022 既定的 R3/R10 测量，允许在 `App/MiniMate/Screens/AvatarScreen.swift` 内新增基于 `SceneEvents.Update` 的轻量滚动测量接口，并只让 `PhotoDebugPanel` 改读该接口；不得改变既有稳定性压测 `currentFps` 语义与正式渲染行为。

## T022 返工复审闭环记录（2025-12-08）

- 实现通道：隔离写权限子代理 `implementer`；主会话 SWE-2.1 Medium 编排。改动为方向常量交换、口型数值采样导出、renderFPS 仪表修复。
- 复审通道：独立只读 reviewer 子代理；首轮专用 High 模型一度不可用，随后成功以 reviewer 通道完成 Round 2/3。
- Round 1：因审查通道不可用未启动；主会话按 reviewer 协议自查发现 2 个采样问题（重开污染、乱序 prune/导出），已由 implementer 修复。
- Round 2：阻断项 1（speaking transition 导出仍可能非单调）；非阻断建议 4。采纳修复 transition 排序/裁剪与导出懒生成；renderFPS 精度与纯 helper 抽离留后续。
- Round 3：阻断项 0，复审通过；T_CUR=`b9cc80530ed762c404943c9804ca74b99f7487e4`。
- 最终门禁：目标单测 8/8；全量 779 tests / 91 suites 通过；`MMPerception`、`MMAvatar` iOS 编译通过；MiniMate 模拟器编译通过；`git diff --check` 通过。
- 备注：`TTSNetworkProbeTests` 并行全量偶发既有 flake，单筛 10/10 通过；与本批 App 侧改动无交集。仍未 commit/push，未勾选 tasks，未改台账/地图。

### R9 口型实测调参决议（2026-12-09）

基于用户采集的 8 份数值样本（`debug/005/mouth-{near,far}-{speaking,quiet,smile,open}.txt`，仅数值）：当前误判全部来自 Vision 通道；ARKit 通道在本批样本中 smile/quiet/open 均未误判。Vision 说话窗口的 std/peak-to-peak 明显大于稳定笑，但“开始/结束笑”的单调大幅度变化仍可能满足原幅度阈值。根因修正是给判定增加“方向反转”要求，过滤单调张嘴/收嘴：

- ARKit 默认参数保持 `window=0.4 s, minSamples=12, minStdDev=0.04, minPeakToPeak=0.12`，新增默认 `minDirectionChanges=1, directionEpsilon=0.01`。
- Vision 默认参数调整为 `window=0.5 s, minSamples=3, minStdDev=0.15, minPeakToPeak=0.35`，新增默认 `minDirectionChanges=1, directionEpsilon=0.01`。
- 离线重放 8 份样本的目标口径：speaking 两距离仍高频触发；quiet/open/smile 均不触发。该结果仍是 US1 冒烟调参，US3/US6 需按 quickstart 用更多多人样本精调。

允许改动 `Packages/MiniMateKit/Sources/MMPhoto/SpeakingMotionDetector.swift` 与 `Packages/MiniMateKit/Tests/MMPhotoTests/SpeakingMotionDetectorTests.swift`；不得放宽测试，需新增“单调大开/大合不误判、交替开合才判定”的确定性反例。

### R9 口型调参复审记录（2026-12-09）

- 实现通道：隔离写权限 implementer；主会话 SWE-2.1 Medium 编排。代码改动限于 `SpeakingMotionDetector.swift` 与其测试；后续按审查建议同步 `data-model.md`、调试导出参数与非法值回归测试。
- 复审通道：独立只读 reviewer 子代理（SWE-2.1 High 标准档）。Round 1 阻断项 0，提出 2 条非阻断建议；均已采纳修复。
- Round 2 阻断项 2：D11 旧阈值残留、R10 持续测量口径不明。已同步 D11 当前判定条件，并经用户确认 R10 连续约 3–5 分钟且间歇说话后将结论限定为 US1 冒烟口径。
- Round 3 阻断项 0，复审闭环通过；最终送审 T_CUR=`403d76bb0b46112d65a86dc212bfecbcfbc4437d`。
- 最终门禁：目标 `SpeakingMotionDetectorTests` 10/10；既有探针目标 8/8；全量 783 tests / 91 suites 通过；MMPerception/MMAvatar iOS 编译、MiniMate 模拟器编译、`git diff --check` 均通过。仍未 commit/push，未勾选 tasks，未改台账/地图。

### T022 真机验证收口记录（2026-12-09）

- R1/R2：`captureHighResolutionFrame` 无可用推荐格式，实际 `currentFrame`；1080×1440，20/20 成功，p50 40.65 ms / p90 46.8 ms / max 271.6 ms；7 个视频格式均 `hires=false`。
- R3：预览开 13/60/60 fps、fair、CPU 56%；预览关 0/60/60 fps、fair、CPU 52%。
- R4：离屏影子快照 10/10，透明、骨骼、blend shapes、HeartEffect 同步正确；p50 142.25 ms / p90 144.2 ms / max 247.3 ms。
- R5：方向修正后用户复测通过。
- R9：初值微笑误判；按 8 份样本调参并复审后，用户快速复测通过。US3/US6 多人精调仍未做。
- R10：用户确认口型检测 + 预览连续约 3–5 分钟且期间间歇说话，补测 13/60/60 fps、thermal nominal、CPU 65%；US1 冒烟口径暂不降频。
- R11：1–1.5 m 正对 1 分钟丢失 0 次，侧身 1 分钟丢失 1 次。
- 结论已回写 `specs/005-voice-photo/research.md`：D1=B（currentFrame），D3=A（离屏影子实体），D12 当前不启用 Vision 兜底；多人场景留待 US6 实测。
- 仍未 commit/push，未勾选 tasks，未改 HANDOFF_LEDGER.md / CODEBASE_MAP.md。
