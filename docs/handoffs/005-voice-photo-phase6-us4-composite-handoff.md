# 005-voice-photo Phase 6（US4：合影版）执行交接文档

- **Feature / Phase**：`005-voice-photo` · Phase 6 / User Story 4（T042–T044）
- **起草日期**：2026-12-09
- **代码基线**：`main` @ `98060ce`（`feat(photo): complete US3 confirm-stop and ARKit mouth voice gate`）
- **状态**：已验收收口（2026-12-10 真机验收通过）

> 附注：Phase 5（US3，T039–T041）已在 `specs/005-voice-photo/tasks.md` 与 `docs/HANDOFF_LEDGER.md` 补齐收口记录。

---

## 上篇：面向用户决策（决策摘要）

### 1. 本阶段目标与用户可感价值

完成 **US4 合影版（P2）** 的端到端能力与真机验收闭环：
- **一次拍照、双图同存**：快门触发瞬间，取帧与离屏影子形象快照并行启动；保存阶段自动将透明背景的小瓜（同步快门瞬间的比心姿态、表情形态键与 `HeartEffect`）合成到不遮挡人脸的角落（优先右下 → 左下 → 右上 → 左上，约占照片宽度 30%；四角都被占则缩至 20% 取重叠最小角），并与真实原图在**同一次相册事务**中以相同 `creationDate` 写入系统相册。
- **快照异常无缝降级**：若离屏快照超时（> 500 ms）或渲染失败，流程不中断，静默降级为只存真实原图并记录 `compositeFailure`，不阻塞用户体验。
- **大图双版切换**：拍完点击右下角缩略图打开 `PhotoFullScreenViewer` 后，可在「合影版 / 真实版」之间自由切换查看（若本次仅存原图则自动隐藏切换控件）。

### 2. 现状摸底（已就绪 vs 真正增量）

经逐文件核查当前 `main`（`98060ce`），Phase 2–3 已把纯逻辑与离屏渲染器打底完毕，Phase 6 的真正增量聚焦在 **App 适配器接线、大图切换 UI 与 T042 补齐单测**：

| 关注点 | 当前现状（`98060ce`） | Phase 6 实际增量 |
|---|---|---|
| **角落避让与合成编码** | `CornerPlacement`（CP-1–CP-6）与 `PhotoCompositor`（PO-1–PO-4）已在 Phase 2 落地且单测通过 | 无需改动，直接复用 |
| **Runner 并行快照与同事务写入** | `PhotoFlowRunner.swift` 已实现 `startCaptureAndSnapshot()`（RN-3 / AS-1 / AS-4 500 ms 超时）与 `startComposeAndSave()`（合成 + 同事务写入 + 失败降级）；`PhotosLibraryWriter.swift` 已支持同事务写双图（PL-2）。但 `PhotoFlowRunner.swift:329` 硬编码 `pixelHeight: 512` | 按决策 2 将 `snapshotPixelHeight` 参数化并对齐 R4 实测口径（`768`） |
| **App 离屏快照适配与开关** | `PhotoFlowCoordinator.swift:150-156` 仍注入 `FakeAvatarSnapshotter()` 且 `enableComposite: false`；`AvatarScreen.swift:789` 已有调试复用方法 `makePhotoSnapshotterForDebug()` | 新增 `App/MiniMate/Photo/AvatarSnapshotAdapter.swift` 适配 `MMAvatar.AvatarOffscreenSnapshotter` 为 `MMPhoto.AvatarSnapshotter`，在 `AvatarScene` 统一提供快照器并开启 `enableComposite: true` |
| **缩略图与大图切换** | `App/MiniMate/Photo/PhotoOverlays.swift:154-175` 的 `PhotoFullScreenViewer` 仅展示 `result.original`，无切换控件 | 按决策 3 补齐真实版 / 合影版切换体验，且仅原图时自动隐藏切换控件 |
| **调试面板观测** | `PhotoDebugPanel.swift` 尚未展示 `enableComposite` 开关状态及 `PhotoAttempt.compositeOK` | 补充展示合影开关状态与每次尝试的 `compositeOK` 标记（含导出表列，严守 RN-7 零图像） |
| **T042 单元测试** | `PhotoFlowRunnerTests.swift` 仅有 1 条正向合影用例（`:253`），**缺少**快照超时降级、快照抛错降级、同事务双图格式/时间一致、合影开启下 `saveFailed` 与并行启动验证 | 补齐 T042 全部 `PhotoFlowRunnerTests` 用例（兼顾无 Metal 沙盒环境，不依赖真机 GPU） |

### 3. 待拍板决策清单

请就以下 **3 项** 拍板（括号内为推荐默认项，回复「按默认」即可直接按推荐项定稿开工）：

1. **决策 1（离屏快照器创建与复用时机）**
   - **选项 A（推荐）**：在 `AvatarScene` 中统一维护可复用的 `AvatarOffscreenSnapshotter` 实例（替代仅调试用的 `makePhotoSnapshotterForDebug()`），**首次实际拍照（或首次调试快照）时惰性创建**并缓存复用，`load()` 重新加载模型时清空重建；平时零离屏内存占用，后续拍照零克隆开销。
   - **选项 B**：在 `AvatarScene.load()` 完成后立即预热创建离屏影子树，消除首次拍照时的克隆耗时（常驻一份离屏影子树内存）。

2. **决策 2（离屏快照分辨率 `pixelHeight`）**
   - **选项 A（推荐）**：将 `PhotoFlowRunner` 的快照请求高度由当前硬编码 `512` 升级为可配置默认 **`768`**，与 US1 R4 真机实测口径完全一致（实测 p50 142.25 ms / max 247.3 ms，远低于 500 ms 超时预算），保证 1080×1920 竖屏合影中小瓜占 30% 宽度时边缘锐利。
   - **选项 B**：保持 `512`，进一步压低单次快照耗时。

3. **决策 3（缩略图与大图默认展示与切换交互）**
   - **选项 A（推荐）**：有合影版时，右下角缩略图默认展示合影版（无合影版时回退原图）；点击进入 `PhotoFullScreenViewer` 后支持底部胶囊分段控件（`合影版` / `真实版`）+ 左右滑动切换，默认停在合影版；仅有原图时隐藏切换控件。
   - **选项 B**：缩略图与大图均默认展示真实版，由用户在大图内手动切换查看合影版。

---

## 下篇：面向实施方的零歧义施工图

### 4. 现状代码锚点表

| 关注点 | 文件路径 | 精确锚点 / 现状说明 |
|---|---|---|
| 离屏影子快照器 | `Packages/MiniMateKit/Sources/MMAvatar/AvatarOffscreenSnapshotter.swift` | `:51` `@MainActor public final class AvatarOffscreenSnapshotter`，`:124` `snapshot(pixelHeight: Int) async throws -> CGImage`（内建 500 ms gate 超时 + 透明边界裁切） |
| Runner 并行快照与合成 | `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift` | `:48-81` `init`（增 `snapshotPixelHeight: Int = 768`）；`:306-343` `startCaptureAndSnapshot()`（RN-3 并行 + `captureSnapshotWithTimeout`）；`:368-420` `startComposeAndSave(_:)` |
| 相册同事务写入器 | `Packages/MiniMateKit/Sources/MMPhoto/PhotosLibraryWriter.swift` | `:23-34` 单次 `performChanges` 内依次 `addAsset(original)` + `addAsset(composite)`，共用 `creationDate` 与各自 `encoded.uti.identifier` |
| 测试替身 | `Packages/MiniMateKit/Sources/MMPhoto/Fakes/PhotoFakes.swift` | `:5-39` `FakeAvatarSnapshotter` 目前仅支持静态 `result`，不支持模拟延迟/超时；需扩展可选 `delay: Duration?` 或测试内自定义延迟替身 |
| App 协调器 | `App/MiniMate/Photo/PhotoFlowCoordinator.swift` | `:70-185` `configure(...)` 需接收 `snapshotter: (any AvatarSnapshotter)?`，将 `enableComposite` 改为 `true`，暴露只读 `isCompositeEnabled: Bool` |
| App 形象场景 | `App/MiniMate/Screens/AvatarScreen.swift` | `:177` `photoSnapshotterForDebug`、`:431-455` `photoFlowCoordinator.configure(...)`、`:789-799` `makePhotoSnapshotterForDebug()` |
| App 大图与缩略图 | `App/MiniMate/Photo/PhotoOverlays.swift` | `:49-71` 右下角缩略图；`:154-175` `PhotoFullScreenViewer` |
| 拍照调试面板 | `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift` | `:531-555` `exportPhotoAttemptLines()`；`:638-683` 拍照流程区与 `PhotoAttempt` 列表 |
| Runner 单测 | `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowRunnerTests.swift` | `:253-312` 现有正向合影测试；需按 T042 补齐超时/失败降级、格式与时间一致性、`saveFailed` 等用例 |

### 5. 环境与实现陷阱预警

1. **AS-2 与 `@MainActor` 线程隔离**：`AvatarOffscreenSnapshotter` 为 `@MainActor`，`AvatarSnapshotAdapter` 在调用 `snapshot(pixelHeight:)` 时必须经 `await MainActor.run`（或自身将调用桥接到 `@MainActor`），且绝不可移动在屏实体或修改在屏相机。
2. **模型尚未加载或重载时的快照器生命周期**：`AvatarScene.load()` 异步加载 USDZ，且失败或重载时会清空 `photoSnapshotter`；`AvatarSnapshotAdapter` 必须通过闭包动态向 `AvatarScene` 获取/惰性创建 `AvatarOffscreenSnapshotter`，不可在 `configure()` 时提前捕获空引用；若 `capabilities == nil || avatarFraming == nil`，直接抛 `AvatarOffscreenSnapshotError.rendererUnavailable` 让 Runner 优雅降级为只写原图。
3. **双层超时协调（AS-4）**：`AvatarOffscreenSnapshotter` 内部自带 500 ms 超时，`PhotoFlowRunner` 外层也有 `snapshotTimeout: .milliseconds(500)`。当外层超时取消子任务时，`AvatarOffscreenSnapshotter` 的 `withTaskCancellationHandler` 会立刻释放 `RenderCompletionGate`，确保无悬挂任务与内存泄漏。
4. **macOS 无头沙盒 Metal 限制**：`PhotoCompositor` 依赖 CoreImage（macOS 与 iOS 均可用，`PhotoCompositorTests` 已在 macOS 跑通），但 `AvatarOffscreenSnapshotter` 依赖 RealityKit + Metal，因此 `MMPhotoTests` 中 T042 必须继续用 `FakeAvatarSnapshotter` / 测试替身验证 Runner 编排逻辑，真机 RealityKit 渲染质量与 SC-007 留在 T044 真机验收。
5. **FR-017 / RN-7 隐私与内存释放**：`PhotoSaveResult` 仅存于内存（`PhotoUIState` / `PhotoFlowCoordinator`），缩略图隐藏且大图关闭后自动释放；任何阶段不写 App 沙盒文件，调试面板与 Markdown 导出严禁包含图像数据。
6. **Phase 6 边界（Non-Goals）**：不做权限被拒横幅专项重构与不在画面 `waitingForFace` 流程（Phase 7 US5）；不做 2–3 人多人场景合影与多人口型精调（Phase 8 US6）；未获用户真机验收确认前不勾选 `tasks.md`、不 `git commit`、不 `git push`。

### 6. 改动范围表与 Non-Goals

#### 新增文件
- `App/MiniMate/Photo/AvatarSnapshotAdapter.swift`
  - 实现 `MMPhoto.AvatarSnapshotter`（`Sendable`），通过 `@MainActor () throws -> AvatarOffscreenSnapshotter` 提供者获取共享离屏快照器，调用 `try await snapshotter.snapshot(pixelHeight: pixelHeight)` 并封装返回 `AvatarSnapshot(image: image, isLivePose: true)`。

#### 修改文件
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift`
  - `init` 增加可选默认参数 `snapshotPixelHeight: Int = 768`（按决策 2，向下兼容全部既有调用方），`startCaptureAndSnapshot()` 透传 `pixelHeight: snapshotPixelHeight`。
- `App/MiniMate/Screens/AvatarScreen.swift`
  - 将 `photoSnapshotterForDebug` 重命名为共享 `photoSnapshotter`，`makePhotoSnapshotterForDebug()` 复用统一的 `makeOrReusePhotoSnapshotter()`（若决策 1 选 B，在 `load()` 成功后触发一次无阻断预热）。
  - `photoFlowCoordinator.configure(...)` 传入 `AvatarSnapshotAdapter`。
- `App/MiniMate/Photo/PhotoFlowCoordinator.swift`
  - `configure(...)` 增加 `snapshotter: (any AvatarSnapshotter)? = nil` 参数；接入真实 `snapshotter` 时开启 `enableComposite: true`（未传时安全回退 `false`），暴露只读 `isCompositeEnabled: Bool`。
- `App/MiniMate/Photo/PhotoOverlays.swift`
  - 按决策 3 更新缩略图展示与 `PhotoFullScreenViewer`：支持合影版 / 真实版切换（底部胶囊分段控件 + 左右滑动 `TabView(.page)`），仅原图时隐藏切换控件。
- `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift`
  - 拍照流程区标题更新为「语音拍照流程（US2 / US3 / US4）」，新增 `合影版` 状态行，并在 `PhotoAttempt` 列表与 `exportPhotoAttemptLines()` 补充 `compositeOK` 列。
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowRunnerTests.swift`
  - 按 T042 补全合影版全部编排与降级测试（见第 9 节测试矩阵）。

#### Non-Goals
- 不实现 `StickerAvatarSnapshotter`（US1 R4 已 10/10 通过，D3 结论采用离屏影子实体，无需贴纸兜底）。
- 不改动 Phase 7（US5 权限拒绝/不在画面）与 Phase 8（US6 多人）逻辑。
- 不勾选 `tasks.md`、不提交代码，直至用户完成 T044 真机验收并确认收口。

### 7. 精确接口与行为契约

#### 7.1 `AvatarSnapshotAdapter`（App 层）
```swift
struct AvatarSnapshotAdapter: AvatarSnapshotter {
    private let provider: @MainActor @Sendable () throws -> AvatarOffscreenSnapshotter

    init(provider: @escaping @MainActor @Sendable () throws -> AvatarOffscreenSnapshotter) {
        self.provider = provider
    }

    func snapshot(pixelHeight: Int) async throws -> AvatarSnapshot {
        let image = try await runOnMainActor(pixelHeight: pixelHeight)
        return AvatarSnapshot(image: image, isLivePose: true)
    }

    @MainActor
    private func runOnMainActor(pixelHeight: Int) async throws -> CGImage {
        let snapshotter = try provider()
        return try await snapshotter.snapshot(pixelHeight: pixelHeight)
    }
}
```

#### 7.2 `PhotoFlowRunner` 拍照与快照并发契约（RN-3 / AS-1 / AS-4 / PL-2）
- `enableComposite == true` 时，`startCaptureAndSnapshot()` 通过 `async let` 并行执行 `capture.capture()` 与 `captureSnapshotWithTimeout(snapshotter:pixelHeight:timeout:clock:)`。
- 快照成功 → `CornerPlacement.layout` → `PhotoCompositor.composite` → `PhotoCompositor.encode` → 单次 `library.save(original:composite:creationDate:)` 写入两张，`PhotoSaveResult.composite != nil`，`PhotoAttempt.compositeOK == true`。
- 快照超时（`> snapshotTimeout`）或抛错或合成/编码失败 → `library.save(original:composite:nil, creationDate:)` 只写原图，`PhotoSaveResult.composite == nil`，`PhotoSaveResult.compositeFailure != nil`，`PhotoAttempt.outcome == .saved` 且 `compositeOK == false`。
- `library.save` 抛错 → `.failed(.saveFailed)`，相册两张均不写入。

### 8. 原子化施工步骤

1. **T042（测试先行）**：在 `PhotoFlowRunnerTests.swift` 补齐快照超时降级、快照抛错降级、双图同事务 `uti`/`creationDate` 一致性、`snapshotPixelHeight` 透传、合影模式下 `saveFailed` 与 `capture`/`snapshot` 并行执行验证。
2. **T043（包层与 App 层实现）**：
   - 更新 `PhotoFlowRunner.swift` 支持 `snapshotPixelHeight`（默认按决策 2）；
   - 新增 `App/MiniMate/Photo/AvatarSnapshotAdapter.swift`；
   - 更新 `AvatarScreen.swift` 与 `PhotoFlowCoordinator.swift` 接入真实快照器并开启 `enableComposite: true`；
   - 更新 `PhotoOverlays.swift` 实现大图真实版 / 合影版切换与缩略图展示（按决策 3）；
   - 更新 `PhotoDebugPanel.swift` 展示并导出合影状态与 `compositeOK`。
3. **自动化门禁与独立复审闭环**：运行 `swift test` 与 iOS 模拟器/真机编译检查，执行独立只读复审闭环直至零阻断。
4. **T044（真机验收）**：交付用户在真机按 `specs/005-voice-photo/quickstart.md` 第六节完成四角人脸避让、相册双图核对与大图切换验收（SC-007）。

### 9. 确定性测试矩阵与验收门禁命令

#### 自动化测试矩阵（T042）
| 用例 | 覆盖契约 | 关键断言 |
|---|---|---|
| `compositeEnabledWritesBothOriginalAndComposite` | RN-3 / PL-2 / PO-4 | `library.writes.count == 1`，`original` 与 `composite` 均非空、均为有效编码数据且 `uti` 合法（`.heic` 或 `.jpeg`），共用同一 `creationDate`；`attempt.compositeOK == true`；`snapshotter.requestedPixelHeights == [768]` |
| `compositeSnapshotTimeoutFallsBackToOriginalOnly` | AS-4 / RN-3 | 快照器挂起超过 `snapshotTimeout` → 在超时后继续保存原图；`library.writes.count == 1`，`writes[0].composite == nil`；`showThumbnail` 的 `result.composite == nil` 且 `result.compositeFailure == "snapshot_timeout"`；`attempt.outcome == .saved`、`attempt.compositeOK == false` |
| `compositeSnapshotFailureFallsBackToOriginalOnly` | AS-4 / RN-3 | 快照器抛错 → 降级只写原图；`writes[0].composite == nil`；`result.compositeFailure != nil`；`attempt.outcome == .saved`、`attempt.compositeOK == false` |
| `compositeSaveFailureEmitsSaveFailed` | PL-2 | `library` 抛错且 `enableComposite: true` → `attempt.outcome == .failed(.saveFailed)`，`library.writes.isEmpty` |
| `captureAndSnapshotRunInParallel` | AS-1 / RN-3 | 取帧与快照各自延迟 40 ms，在并行启动下两方均在对方完成前进入调用（验证确为并行而非串行） |

#### 验收门禁命令
```bash
# 1. MiniMateKit 全量单元测试（Swift 6 严格并发）
cd Packages/MiniMateKit && swift test

# 2. App 模拟器编译验证（无签名）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

# 3. App 真机架构编译验证（覆盖 #if os(iOS) 分支，无签名）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

#### T044 真机验收清单（`quickstart.md` 第六节 / SC-007）
- 让脸分别位于画面**左上、右上、左下、右下**各拍 1 次（共 4 次）。
- 打开系统相册核对：每次新增两张（真实版 + 合影版），拍摄时间相同；合影版中小瓜**不遮挡人脸（重叠 0/4）**、背景透明、边缘干净、约占照片宽度 30%、呈现快门瞬间的比心姿态与特效。
- 点击右下角缩略图打开大图，验证可在「合影版 / 真实版」之间顺畅切换，且打开超过 4 秒不会随缩略图消失而被自动关闭。
