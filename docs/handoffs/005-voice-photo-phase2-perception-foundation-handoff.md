# 005 Phase 2 拍照纯逻辑与协议执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `f4e5629a7397`，与 `origin/main` 一致
- **关键基线**：首批 T000–T003、T009 已验收，Xcode 27.0 / Swift 6.4，iOS 26 / macOS 26，包测试基线 730 项
- **拍板决议摘要**：用户选择 1B，合并 T005–T008 与 T010–T016，完成剩余 Phase 2。T004 仍随 Phase 3 的真机探针实施。

> 摄像头帧、照片、人脸框与口型信号留在端侧。测试图只使用程序生成的像素。开发和调试期间如需访问用户配置的其他模型厂商信息（含名称），须先获得用户当次明确同意。实现前须拍板，验收后才勾选任务、更新台账及提交推送。

## 上篇

### 1. 任务目标与选择理由

本批完成剩余 Phase 2。`MMPerception` 提供照片、预览、口型和脚本源以及两项人脸几何工具，`MMPhoto` 提供流程数据、注入协议、角落布局、合成编码、两路说话判定和测试替身。用 macOS 单测验证，供 Phase 3 技术探针和后续拍照流程复用。

前置的 T000–T003、T009 已验收并推送。R9 真机测量前，内唇归一化上限和说话判定阈值使用探针初值。

### 2. 拍板记录

用户选择 **1B**。同批验收两个模块，实施按感知、布局与输出、说话判定、注入替身顺序执行。

## 下篇

### 3. 现状锚点与环境

| 位置 | 复用与约束 |
| --- | --- |
| `Packages/MiniMateKit/Package.swift:27`、`:40`、`:52` | `MMPerception` 已依赖 `MMCore`，现有 `MMPerceptionTests` 可导入两者，`MMPhoto` 已向下依赖。 |
| `Packages/MiniMateKit/Sources/MMCore/MMCore.swift:4` | 已有 `MMCore.Clock` / `SystemClock`，供延迟抓帧与取消测试注入。 |
| `Packages/MiniMateKit/Sources/MMPerception/ScriptedPerceptionSource.swift:60`、`:84`；`Packages/MiniMateKit/Tests/MMPerceptionTests/ScriptedPerceptionSourceTests.swift:7` | 现有感知回放是带 start/stop 的独立生产入口。沿用注入时钟、`AsyncStream` 和 Swift Testing，拍照与口型脚本各自只持有有限输入。 |
| `Packages/MiniMateKit/Sources/MMPerception/HandGestureClassifier.swift:35`；`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:316` | `NormalizedFaceBox` 使用左下原点，拍照值类型按 005 使用 `CGRect`。实际设备已有 ARFrame 时间戳投影到 `Clock.now.timeIntervalSinceReferenceDate` 的先例。 |
| `specs/005-voice-photo/contracts/photo-capture.md:7`、`:36`、`:54`；`specs/005-voice-photo/data-model.md:35`；`specs/005-voice-photo/research.md:98` | 抓帧、口型、纯逻辑接口与 D11 度量定义。 |
| `specs/005-voice-photo/data-model.md:73`、`:163`、`:178`、`:224`；`specs/005-voice-photo/contracts/photo-flow.md:131`、`:154`；`specs/005-voice-photo/contracts/photo-output.md:28`、`:46`、`:64` | `MMPhoto` 类型、持续时间、判定参数、媒体边界和注入协议的主契约。 |
| `Packages/MiniMateKit/Sources/MMCore/AvatarCue.swift:2`、`PlaybackResult.swift:2`、`ActionTag.swift:4`、`EmotionTag.swift:4`（同目录） | 直接复用形象、播放及动作类型；已有 `AvatarCueTests` 验证消费方。 |

已对 App、Package 源码和测试搜索本批新符号，基线无对应定义、调用者或同名 mock。安装的 macOS CoreGraphics SDK 为 `CGImage` 提供 `Sendable` 扩展，可直接声明持有 `CGImage` 的值类型为 `Sendable`。设备采样频率、方位转换、图像拷贝和 ARKit 访问调整由 Phase 3 验证。上一批两种模拟器构建已通过，包测试曾出现既有对话用例的间歇失败，复验时须保留原始日志及实际失败名。

### 4. 改动范围

以下路径均相对 `Packages/MiniMateKit/`，除注明者外均为新增。

| 文件 | 交付 |
| --- | --- |
| `Package.swift`（修改测试目标依赖） | `MMPhotoTests` 测试源码直接导入 `MMCore` 或 `MMPerception` 时声明对应的本地依赖。 |
| `Sources/MMPerception/PhotoCapture.swift` | 两个协议、取帧错误和六个值类型。 |
| `Sources/MMPerception/ScriptedPhotoCaptureSource.swift` | 可注入抓帧结果、延迟及预览序列。 |
| `Sources/MMPerception/ScriptedMouthActivitySource.swift` | 为每个订阅重放完整的有限口型脚本。 |
| `Sources/MMPerception/FaceTrackAssociator.swift` | 跨帧一对一 IoU 关联。 |
| `Sources/MMPerception/InnerLipOpenness.swift` | 内唇几何计算。 |
| `Tests/MMPerceptionTests/FaceTrackAssociatorTests.swift` | T008 人脸关联行为。 |
| `Tests/MMPerceptionTests/InnerLipOpennessTests.swift` | T008 开合度计算。 |
| `Tests/MMPerceptionTests/ScriptedPhotoSourcesTests.swift` | T010 脚本源的结果、失败与取消回归。 |
| `Sources/MMPhoto/PhotoFlowTypes.swift` | T012 数据模型与短句标称时长。 |
| `Sources/MMPhoto/Protocols.swift` | T012 六个注入协议。 |
| `Sources/MMPhoto/CornerPlacement.swift` | T013 角落避让算法。 |
| `Sources/MMPhoto/PhotoCompositor.swift` | T014 CoreImage 合成及编码回退。 |
| `Sources/MMPhoto/SpeakingMotionDetector.swift` | T015 按通道与人脸判定。 |
| `Sources/MMPhoto/SilentCountdownVoice.swift`、`Sources/MMPhoto/Fakes/` | T016 无声回退和注入替身。Fakes 内可按职责拆文件。 |
| `Tests/MMPhotoTests/CornerPlacementTests.swift`、`PhotoCompositorTests.swift`、`SpeakingMotionDetectorTests.swift`（同目录） | T005–T007 测试。 |
| `Tests/MMPhotoTests/PhotoFoundationSupportTests.swift` | 流程类型常量、降级语音、替身协议行为。 |

ARKit 与 App 接线、流程控制器与 Runner、相册适配和短句资源属于后续批次。本批使用系统框架，保留现有 manifest 和导入验证源。`MMPhotoTests` 在基线已直接依赖 `MMPhoto`，测试确需直接导入 `MMCore`/`MMPerception` 时可在 `Package.swift` 的同一测试 target 仅声明这两个已存在的依赖，生产依赖不变。

### 5. 精确接口与行为契约

#### 5.1 感知协议和值类型

`PhotoCapture.swift` 使用 `CoreGraphics` 和 `Foundation`。协议、枚举和值类型公开。下表四个结构体的字段为 `public let`，均提供显式的公开初始化器，参数名与字段一致。

```swift
public protocol PhotoCaptureSource: Sendable {
    var captureMethod: CaptureMethod { get }
    func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame>
    func capture() async throws -> CapturedPhoto
}

public protocol MouthActivitySource: Sendable {
    func mouthActivity() -> AsyncStream<MouthActivityFrame>
}

public enum CaptureMethod: String, Sendable { case highResolution, currentFrame }
public enum MouthChannel: String, Sendable { case arkit, vision }
public enum PhotoCaptureError: Error, Sendable, Equatable {
    case sessionNotRunning, captureFailed, timeout
}
```

| 结构体 | 公开 `init` 参数及字段 | 遵循 |
| --- | --- | --- |
| `CapturedPhoto` | `image: CGImage, timestamp: TimeInterval, method: CaptureMethod, faceRects: [CGRect]` | `Sendable` |
| `PreviewFrame` | `image: CGImage, timestamp: TimeInterval` | `Sendable` |
| `MouthActivityFrame` | `timestamp: TimeInterval, channel: MouthChannel, faces: [FaceMouthSample]` | `Sendable, Equatable` |
| `FaceMouthSample` | `trackID: Int, rect: CGRect?, openness: Float` | `Sendable, Equatable` |

`timestamp` 表示 `Clock.now.timeIntervalSinceReferenceDate` 同一时基中的画面时间。抓帧图像由生产源输出竖屏、非镜像，faceRects 为对应照片归一化、左上原点；预览为竖屏、镜像。`FaceMouthSample.rect` 采用帧对应的归一化左上原点，ARKit 样本的 rect 为 nil、ID 为 0，Vision ID 只在该通道内有意义。初始化器保存原值，坐标转换、取帧策略和 0–1 开合度由生产源负责。

#### 5.2 脚本源

- `public struct ScriptedPhotoCaptureSource: PhotoCaptureSource`，签名 `public init(captureMethod: CaptureMethod, result: Result<CapturedPhoto, PhotoCaptureError>, preview: [PreviewFrame] = [], delay: Duration = .zero, clock: any MMCore.Clock = SystemClock())`。每次 `capture()` 先查取消，正延迟用注入时钟睡眠，睡眠后再次查取消，再返回 `result` 或抛出其错误。非正延迟立即求值。时钟错误直接传播。保留 `result` 中真实方法、时间戳、图像和人脸框；允许与 `captureMethod` 不同，用于脚本模拟高分辨率退回普通帧。
- `previewFrames(maxFPS:)` 对有限脚本按传入顺序筛选并在读完后结束流。有限且大于零的 fps 按 `1 / maxFPS` 秒距上一条已选帧节流，等于阈值可选，首个有限时间戳直接入选；重复、倒序或非有限时间戳跳过。非法 fps 返回立即结束的空流。按脚本时间计算筛选，消费时直接重放。每个订阅独立，无后台 producer 或共享游标。
- `public struct ScriptedMouthActivitySource: MouthActivitySource`，签名 `public init(frames: [MouthActivityFrame])`。每个 `mouthActivity()` 流依输入顺序输出整份脚本再结束，保留两路交错顺序和空 `faces` 帧。空脚本直接结束。与预览同样采用有限流，无后台 producer。抓帧和流均在内存中运行。

#### 5.3 人脸关联

- 签名 `public struct FaceTrackAssociator: Sendable`、`public init(minIoU: Double = 0.3, maxMissedFrames: Int = 3)`、`public mutating func assign(_ rects: [CGRect]) -> [Int]`。`minIoU` 的有限值夹到 0–1，非有限恢复 0.3，最大漏帧数最小为 0。用同一坐标系下有效矩形的面积交集除以并集，输入分量、边界及正面积须有限。
- 每帧计算已有 track 与当前输入间的候选对，要求 IoU > 0 且 ≥ 阈值。按 IoU 降序，等分时先小 track ID 后小输入索引，按序取互不占用的配对。匹配更新矩形并将漏帧数归零，未匹配旧 track 累加漏帧数，超过上限才移除。空帧也计漏帧。最后按输入顺序向未匹配项发放从 1 起递增且不复用的 ID，输出与输入等长同序。非法框占一个新 ID，当前帧输出后即丢弃其关联状态。完全重叠且不可区分的人脸按上述稳定平局规则决定 ID。

#### 5.4 内唇开合度

- 签名 `public enum InnerLipOpenness`、`public static func compute(innerLips: [CGPoint]) -> Float?`。输入为按轮廓顺序排列的内唇关键点，建立局部嘴轴前使用横纵同尺度的坐标（Phase 3 在 Vision 调用点统一为像素尺度），任意原点、上下方向均可。去掉重复的末尾闭合点后至少 4 个样本，坐标必须有限。
- 取 x 最小、最大点为嘴角（同一极值多点取其 y 均值）。以嘴角连线为局部 x 轴、垂直方向为局部 y 轴。把内唇轮廓视为闭合折线，在局部 x 等于嘴宽一半处与各线段求交；共线线段收录两个端点，中心线未穿过的线段略过。最上和最下交点的局部 y 差为开口距离。嘴宽为零、计算结果非有限或没有足够交点时返回 nil。闭口轮廓的上下交点可以同高，此时返回 0。
- 返回 `Float(min(1, max(0, (开口距离 / 嘴宽) / 0.5)))`。`0.5` 是 Phase 3 探针暂用的原始宽高比上限，后续 R9 记录观测再调。此函数计算一个时刻的开合比，说话判定由 T015 处理。

#### 5.5 流程值类型与注入协议

- `PhotoFlowTypes.swift` 逐项采用 `data-model.md` §MMPhoto 的类型、字段名、标签、枚举值。领域类型全部 `Sendable`、结构体提供公开初始化器。无图像值的类型在实用处实现 `Equatable`，带 `CGImage` 的流程输入、效果、保存结果按 payload 分开测试。`ControllerContext`、`ConfirmState`、`PhotoAttempt` 允许通过公开 `var` 读取和更新表中跨状态、采集字段，其余数据值用 `let`。`ControllerContext.init()` 默认布尔值为 false、时刻为 nil。`ConfirmState.init(asks: Int = 0, nextAskAt: TimeInterval? = nil, replyDeadline: TimeInterval? = nil, readyPending: Bool = false, enteredAt: TimeInterval)`。
- `PhotoAttempt` 用 `UUID`、`TimeInterval` 表示 `id`、`startedAt`，`method` 为 `CaptureMethod?`、`resolution` 为 `CGSize?`、`compositeOK` 和 `livePose` 为 `Bool?`（尚未尝试/取得时 nil），其余计数为 `Int`。`PhotoAttemptOutcome` 对应 `.saved`、`.cancelled(CancelReason)`、`.failed(FailureReason)`。用 `public init(id: UUID = UUID(), startedAt: TimeInterval, outcome: PhotoAttemptOutcome)` 建立计数 0、可选值 nil、`stopLatency` 空的记录，后续 T032 负责汇总。`PhotoFlowEffect.record` 包含完整该记录。依 Runner 控制流契约补 `PhotoControlEvent` 两个无负载 case `.muted`、`.interrupted`。
- `CountdownScript` 使用 `TimeInterval`（秒）、`Int` 及 `AvatarCue` / `[CountdownBeat: AvatarCue]`，保留 `data-model.md` 表中字段，公开全参数默认初始化和 `static let default`。形象默认按 `plan.md` 时间线逐拍填齐。脚本算法及验证归 T031。`PhotoPhrase` 与 `CountdownBeat` 为 `String` / `CaseIterable` 枚举。`PhotoPhrase.nominalDuration: Duration` 用整数毫秒对应规格表（1500/500/800/1200/2500 ms），与无声播放共用。
- `Protocols.swift` 中六个协议均 `public` / `Sendable`。`AvatarSnapshotter.snapshot(pixelHeight: Int) async throws -> AvatarSnapshot`；`PhotoLibraryWriter.authorizationStatus() -> PhotoPermission`、`requestAuthorization() async -> PhotoPermission`、`save(original: EncodedImage, composite: EncodedImage?, creationDate: Date) async throws`；`CountdownVoice.isReady() async -> Bool`、`play(_ phrase: PhotoPhrase, turnID: UUID, interruptible: Bool) async -> PlaybackResult`、`stop(turnID: UUID) async`；`PhotoAudioFeedback.playShutter() async`；`GestureSuspending.suspend()`、`resume()`；`ReplyHolding.hold()`、`release(discardingTurnsStartedBefore: TimeInterval)`。复用 `MMCore.PlaybackResult`。

#### 5.6 角落布局与合成编码

- `public enum CornerPlacement` 的 `public static func layout(faceRects: [CGRect], photoSize: CGSize, avatarAspect: Double) -> CompositeLayout` 遵循 CP-1–CP-6。归一化框乘对应轴的像素尺寸、每边扩展该轴长度的 10%，再裁入照片。忽略非有限或非正面积的框。使用严格正交集面积视为重叠，贴边等于零。默认 30%，顺序右下、左下、右上、左上；全部重叠后以 20% 求重叠面积之和的最小者，等分维持顺序，`overlapsFace` 始终为 true 以表明触发缩小。常规边距是照片宽 4%，极宽照片将边距上限夹到照片高的 1/4。过高形象等比缩至边距内，`widthRatio` 记录选择 0.30/0.20。非正或非有限照片尺寸/形象宽高比返回右下、空 rect、0.30、false，供合成抛出输入错误。
- `public struct PhotoCompositor: Sendable`，提供 `public init()`、`public func composite(photo: CGImage, avatar: CGImage, layout: CompositeLayout) throws -> CGImage`、`public func encode(_ image: CGImage, quality: Double = 0.9) throws -> EncodedImage`。合成复用静态 `CIContext`，转换左上像素框到 CI 左下坐标，用实际头像宽高缩放并平移，source-over 后从原照片 extent 出图。Core Image 输出支持 RGB 和单色，保留这两种空间；其他输入空间（例如索引色、CMYK）按输入图像原空间解释像素，再输出 sRGB，缺失空间也输出 sRGB。无效、超出照片范围的布局抛 `PhotoCompositorError.invalidLayout`，CI 无法生成图像抛 `.renderFailed`。
- 通过 ImageIO 对每种格式使用独立 `CGImageDestination` 和独立内存缓冲。`quality` 有限时夹到 0–1，非有限抛 `.invalidQuality`。HEIC 创建/完成失败即重试 JPEG，均失败抛 `.encodeFailed`。成功返回与缓冲实际格式一致的 `UTType`。用内部初始化器注入 `@Sendable (CGImage, UTType, Double) -> Data?`，公开初始化器使用真实 ImageIO；测试只在 HEIC 返回 nil 时仍通过真实 JPEG 编码，并覆盖双失败。保持照片数据在内存中。

#### 5.7 两路说话检测

- `public struct SpeakingMotionParams: Sendable, Equatable`，`init(window: TimeInterval, minSamples: Int, minStdDev: Double, minPeakToPeak: Double)` 与 `static let arkitDefault` / `visionDefault` 使用 `data-model.md` 原值。非正或非有限窗口、非正样本数、负或非有限阈值令对应通道无判定；0 阈值合法。`public struct SpeakingMotionDetector: Sendable`，`init(arkit: SpeakingMotionParams = .arkitDefault, vision: SpeakingMotionParams = .visionDefault)`、`public mutating func ingest(_ frame: MouthActivityFrame) -> Bool`、`public mutating func reset()`。
- 时间戳非有限或同通道不晚于此前帧时丢弃，返回最近判定。不同通道可以交错到达，公共水位取两路有效帧的最新画面时间。每通道按最新一帧的在场有效 ID 保留历史，缺失 ID 或空帧立刻清退该通道相应历史，重现以新窗口起算。单帧同 ID 只接收第一个有效样本，非有限或不在 0–1 的开合值无效。用 `timestamp >= (水位 - window)` 保留窗口左边界、按每路独立样本数统计。用 `Double` 累计总体标准差和峰谷差，以微小浮点容差（最多 `1e-8`）比较由 `Float` 输入形成的精确阈值边界。任一路任一张脸同时满足样本数、标准差和峰谷差则返回 true。`reset()` 清除两路线及时间水位。

#### 5.8 无声倒数与替身

- `public actor SilentCountdownVoice: CountdownVoice`，`public init(clock: any MMCore.Clock = SystemClock())`，`isReady()` 固定 true。每个 turnID 对应一个正在等待标称时长的可取消任务，`stop(turnID:)` 取消活跃等待，播放结果 `.stopped`；任务取消、时钟抛错亦返回 `.stopped`。标称时间正常经过才返回 `.completed`。重复活跃的同 ID 直接 `.stopped`，其他 ID 互不影响。`play` 外层任务取消须传给其等待任务，清理旧 ID 时不能删除另一代注册。无声降级只解释本地脚本，不访问音频设备。
- `Fakes/` 提供 `FakeAvatarSnapshotter`、`InMemoryLibraryWriter`、`FakeAudioFeedback`、`FakeGestureSuspending`、`FakeReplyHolding`。快照替身可传入成功快照或失败、记录请求 pixelHeight，默认用程序生成带透明边的图像。相册替身可配置当前/请求结果及写入失败，记录一条含 `original`、`composite`、`creationDate` 的原子写入，未授权或注入失败时记录为空。音效记录调用次数，手势和回应替身记录完整调用顺序与 release cutoff。线程安全使用 actor（仅异步接口）或 `OSAllocatedUnfairLock`（同步接口），用只读快照供测试读取。替身只保存内存数据，方法及初始化签名以实现自然调用为准。

### 6. 施工顺序

1. 先写 `ScriptedPhotoSourcesTests.swift`，运行 `swift test --package-path Packages/MiniMateKit --filter ScriptedPhotoSourcesTests` 并记录待实现符号导致的失败。实现 `PhotoCapture.swift` 和两个脚本源，再用同一命令验证通过。
2. 先写 `FaceTrackAssociatorTests.swift`，运行 `swift test --package-path Packages/MiniMateKit --filter FaceTrackAssociatorTests` 确认失败，再实现 §5.3，复跑同一命令。
3. 先写 `InnerLipOpennessTests.swift`，运行 `swift test --package-path Packages/MiniMateKit --filter InnerLipOpennessTests` 确认失败，再实现 §5.4，复跑同一命令。
4. 先加入支持类型与布局测试，再按 §5.5、§5.6 实现类型和布局。逐套先红后绿，格式回退测试与 `PhotoCompositor` 紧接。
5. 先加入 `SpeakingMotionDetectorTests`，再实现 §5.7 并跑该 suite。按相同步骤完成无声倒数与替身测试。最终运行 §7 全部门禁。

### 7. 确定性测试与门禁

| 测试 | 断言底线 |
| --- | --- |
| `FaceTrackAssociatorTests` | 空帧返回 `[]`；左右两个框从 `[1,2]` 开始，输入次序交换时返回 `[2,1]`；逐帧交叉移动且可区分时保留两条 ID；两个输入争同一个 track 时恰有一个继承旧 ID。三帧缺失后重现仍继承，四帧缺失后获得新 ID。IoU 恰好等于阈值时匹配，等分与非法矩形按 §5.3 精确断言。 |
| `InnerLipOpennessTests` | 四个样本组成闭口轮廓返回 `0`；嘴宽 4、中央上下距离 1 返回 `0.5`，距离 2 或更大返回 `1`；等比例缩放、位移、点序反向和重复闭合点不改变结果。少样本、零宽及 NaN 返回 nil。浮点误差上限 `1e-6`。 |
| `ScriptedPhotoSourcesTests` | 固定抓帧的 `CGImage` 实例、时间、方法和框逐字段匹配；三种错误逐例匹配。注入记录时钟验证正延迟调用一次，并用可控异步挂起点确认取消会以 `CancellationError` 结束。10 fps 下输入 `0, 0.05, 0.10, 0.12, 0.25` 输出 `0, 0.10, 0.25`；非法 fps 立即结束。两次独立订阅均逐元素匹配脚本，两通道及空人脸帧完整交付，迭代完成。 |
| `CornerPlacementTests` | 900×1200 与 900×1600 的空脸正方形头像框分别是 `(594,894,270,270)`、`(594,1294,270,270)`。横屏、非 1:1 头像、外扩 10% 与仅贴边、四角各遮挡、居中大脸、2–3 人分别覆盖。两人同时遮挡四角（其中一张脸覆盖全幅，另一张占右下）必须按面积逐个累加，选择左下 `(4,76,20,20)`、比例 `0.20`、`overlapsFace = true`；另覆盖平局。 |
| `PhotoCompositorTests` | 上/下非对称图证实左上到左下转换；区域外、透明点、半透明点和不透明点检查具体像素值（源色/alpha 操作允许 1–2 个码值误差）；尺寸与 RGB 色彩空间保持。有效索引色图合成须输出 sRGB，合成前后检查区内/区外像素。原生测试以独立 ImageIO 探测编码服务，支持时要求可解码 HEIC，否则要求真实 JPEG，两条路径均校验格式和尺寸；授权环境至少跑一次真实 HEIC。注入优先失败后真实 JPEG 可读，双失败与无效布局有对应错误。 |
| `SpeakingMotionDetectorTests` | 默认参数逐值校验；两通道各自稳定张嘴/闭嘴 false、交替开合为 true，样本不足 false、8 Hz 的 0.5 s 边界纳入、过期剔除、任一活跃脸跨通道取 OR。两路相同 ID 不能合并，缺失与重现不复用历史，过期通道和重复/倒序帧无误触发，`reset()` 后重新计数。 |
| `PhotoFoundationSupportTests` | 标称时长和脚本默认值逐项断言。用可控时钟确证完成、按 turn 停止、外层取消和其他 turn 不受影响。快照参数和反馈计数精确，授权请求后相册单条事务记录，错误或拒绝时零写入，手势/暂缓替身事件与 cutoff 保序。 |

```bash
swift test --package-path Packages/MiniMateKit --filter 'FaceTrackAssociatorTests|InnerLipOpennessTests|ScriptedPhotoSourcesTests'
swift test --package-path Packages/MiniMateKit --filter MMPerceptionTests
swift test --package-path Packages/MiniMateKit --filter MMPhotoTests
swift test --package-path Packages/MiniMateKit
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/minimate-005-phase2-perception build CODE_SIGNING_ALLOWED=NO
git diff --check
git status --short
```

### 8. 验收与交接

实施后走独立只读复审并记入本单。用户验收后勾 T005–T008、T010–T016，更新地图中 `MMPerception`/`MMPhoto` 的接口和工具，台账记录门禁及 R9 定标待办。Phase 3 的 T004 按已推送的计划及任务清单提供最小接口，并同步 `photo-capture.md` 中仍写成直接放宽三个成员可见性的旧表述。

### 9. 实施偏差处理

可自决内部结构和辅助函数命名。发现 SDK 的 Sendable 或坐标假设与实测冲突、需要改变公开契约或扩大改动范围时，保留复现输出和准确路径后上报。禁止为通过测试改动既有用例预期或放宽隐私约束。

## 复审闭环记录

- 实施与复审使用独立子代理，继承会话模型，具体版本与推理档不可核验。两轮标准档只读复审前后的工作区、真实暂存区及 HEAD 指纹均一致。
- 第 1 轮有两项阻断。Core Image 不能以索引色等空间输出，改为保留 RGB/单色空间，其余输出 sRGB，并用原生索引色样本先复现 `.renderFailed`，修复后逐像素验证。补充两人同时遮挡四角的面积求和反例，既有布局算法通过该用例。
- 第 2 轮通过，阻断 0、未决异议 0。最终定向 15 项（3 suites）、MMPerception 59 项（10 suites）、MMPhoto 26 项（4 suites）、全量 771 项（87 suites），原生 HEIC 与真实 JPEG 回退验证通过，Debug 模拟器构建退出 0。
- T016 测试先落盘，首次单独运行被同一测试目标中的另一套比较表达式编译失败挡住，只有最终绿灯可直接归因于 T016。其他新增套件记录了生产符号缺失的红灯或可归因的断言失败。
- 用户确认真机回归通过。已按 §8 更新任务、地图、台账及 `photo-output.md` PO-3。Phase 3 仍负责设备采样、口型定标和真机探针。
