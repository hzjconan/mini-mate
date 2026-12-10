# 005-voice-photo Phase 8（US6：多人）执行交接文档

- **Feature / Phase**：`005-voice-photo` · Phase 8 / User Story 6（T049–T050）
- **起草日期**：2026-12-10
- **代码基线**：`main` @ `4dcda66`（`feat(photo): complete US5 face-wait, C5 speech-face guard, and PhotoPermissionBanner`）
- **状态**：已验收收口（决策：1A / 2A）

---

## 上篇：面向用户决策（决策摘要）

### 1. 本阶段目标与用户可感价值

完成 **US6 多人场景（P2，SC-014）** 的端到端稳定性补齐、单元测试（T049）与真机验收（T050）：
- **多人同框一人离画不误停倒数**：2–3 人同框拍照倒数期间，即使恰好被 ARKit 追踪的主脸走出画面，只要画面内还有其他人，倒数继续进行；只有当**全部人**都离开画面超过 `0.5 s` 时才停止倒数并提示「你在哪呀？」。
- **非主脸人员喊停同样生效**：画面内任意一人（包括非 ARKit 主脸、由 Vision 通道追踪的第 2/3 人）说「等一下」或「不拍了」，均可正常喊停/取消。
- **多人合影自动避开所有人脸**：快门后 `VNDetectFaceRectanglesRequest` 提取的全部 `faceRects` 传入 `CornerPlacement`，优先放 30% 宽度无重叠角落；四角均被占时自动缩至 20% 宽度并选最小重叠角。

### 2. 现状摸底（已就绪 vs 真实缺口）

经逐文件核查当前 `main`（`4dcda66`），底层多人口型与多人避让基础已在 Phase 2–3 就绪，但 `PhotoFlowRunner` 存在 **2 处真实缺口** 与 **T049 测试空白**：

| 关注点 | 当前现状（`4dcda66`） | Phase 8 实际增量 |
|---|---|---|
| **多人倒数 1 人离画（Quickstart 9.3 隐患）** | `ARKitPerceptionSource.swift:734` 固定 `maximumNumberOfTrackedFaces = 1`（保护 002 单脸注视与热预算）。`PhotoFlowRunner.handlePerceptionFeatures` 目前只看单脸 `features.isFaceTracked`，忽略已开启的 8 Hz Vision 口型流中的全帧人脸数 `frame.faces.count`。若离画的恰好是 ARKit 主脸，可能误触发「你在哪呀？」 | 按决策 1 在 `PhotoFlowRunner` 融合 ARKit + Vision 人脸存在性，确保至少 1 人在画面即不中断倒数 |
| **`PhotoAttempt.maxFaceCount` 埋点口径** | `PhotoAttemptMetrics.swift:92` 仅在快门后从 `photo.faceRects.count` 更新 `maxFaceCount`；流程中途 2 人变 1 人或取消时无法反映过程最大人数 | 按决策 2 在 `PhotoFlowRunner` 同步记录 Vision 口型帧中观测到的最大人脸数并写回 `PhotoAttempt.maxFaceCount` |
| **多人口型 & 避让基础设施** | `ARKitPerceptionSource+MouthActivity`（Vision 8 Hz 全脸 `FaceTrackAssociator`）、`SpeakingMotionDetector`（全通道全 `trackID` 或判定）、`ARKitPerceptionSource+PhotoCapture`（全脸 `VNDetectFaceRectanglesRequest`）、`CornerPlacement`（30%/20% 四角避让）均已就绪 | 无需重写底层；在 T049 补齐 Runner 端到端集成测试锁定行为 |
| **R9 多人口型阈值精调（T050）** | `SpeakingMotionParams.visionDefault` 当前为 `window: 0.5, minSamples: 3, minStdDev: 0.15, minPeakToPeak: 0.35, minDirectionChanges: 1` | 不盲调；先完成 T049 并按 Quickstart 第九节真机实测，视实测数据再微调 |

### 3. 待拍板决策清单

请就以下 **2 项** 拍板（括号内为推荐默认项，回复「按推荐」即可直接定稿开工）：

1. **决策 1（多人倒数/确认期的 `facePresence` 融合策略）**
   - **选项 A（推荐）**：保持 `ARKitPerceptionSource` 的 `maximumNumberOfTrackedFaces = 1` 不变（零影响 002 单人注视与功耗），在 `PhotoFlowRunner` 中把 `facePresence` 改为融合判定：`arkitFaceTracked || (mouthListeningActive && visionFaceCount > 0)`；当 `mouthDetection(false)` 关闭口型订阅时立即清零 `visionFaceCount` 并回落到 `arkitFaceTracked`。同时不新增额外的独立 Vision 订阅（直接复用已有 8 Hz 口型流，零额外算力）。
   - **选项 B**：不修改 `PhotoFlowRunner` 的 `facePresence` 合成逻辑，完全依赖 ARKit 自动切换主脸（若 ARKit 切换慢于 `0.5 s` 或剩余人员较远，Quickstart 9.3 存在误停风险）。

2. **决策 2（`PhotoAttempt.maxFaceCount` 统计范围）**
   - **选项 A（推荐）**：`PhotoFlowRunner` 在确认与倒数期间统计 Vision 口型帧的 `frame.faces.count` 峰值，在 `.record(attempt)` 发出前取 `max(attempt.maxFaceCount, observedMaxFaceCount)`，新流程开始与停止时清零（便于 T050 多人真机调试与 R9 分析）。
   - **选项 B**：保持仅在快门瞬间按 `photo.faceRects.count` 记录，不统计过程人数。

---

## 下篇：面向实施方的零歧义施工图

### 4. 现状代码锚点表

| 关注点 | 文件路径 | 精确锚点 / 现状说明 |
|---|---|---|
| Runner 人脸与口型编排 | `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift` | `:45` `lastFacePresence`；`:149-155` `handlePerceptionFeatures`；`:225-231` `.record` 写回；`:302-322` `startMouthListeningIfEnabled` / `stopMouthListening`；`:432-436` `CornerPlacement.layout` |
| Runner 集成测试（T049） | `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowRunnerTests.swift` | 现有 12 组测试均为单人场景，缺多人离画、多人非主脸喊停与多人 `faceRects` 避让集成用例 |
| 角落避让算法 | `Packages/MiniMateKit/Sources/MMPhoto/CornerPlacement.swift` | `:6-32` 30% 四角避让 → 20% 最小重叠角（已支持任意数量 `faceRects`） |
| 双通道口型判定 | `Packages/MiniMateKit/Sources/MMPhoto/SpeakingMotionDetector.swift` | `:148` `arkit.hasSpeakingFace || vision.hasSpeakingFace`（已支持多 `trackID`） |
| ARKit 配置 | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | `:734` `config.maximumNumberOfTrackedFaces = 1`（保持不变） |

### 5. 环境与实现陷阱预警

1. **口型订阅关闭时的状态回落**：当 `mouthDetection(false)`（如进入 `cheese` / `capturing` / `waitingForFace` / `idle`）调用 `stopMouthListening()` 时，必须将 `visionFaceCount = 0` 并取消 `mouthTask`，然后重新计算有效 `facePresence`（若在 `waitingForFace` 或 `idle` 阶段仅以 `arkitFaceTracked` 为准），防止旧的 `visionFaceCount > 0` 残留污染后续状态。
2. **仅以 `.vision` 通道更新 `visionFaceCount`**：`MouthActivityFrame` 同时包含 `.arkit`（永远 0 或 1 脸）与 `.vision`（全帧多脸）两路帧；`visionFaceCount` 必须只在 `frame.channel == .vision` 时更新，避免 `.arkit` 帧的 `faces: []` 覆盖 Vision 的多人计数。
3. **测试合成像素避让的确定性**：T049 验证多张 `faceRects` 传入 `CornerPlacement` 时，应通过解析 `library.writes[0].composite` 图像或注入固定单色照片 + 不同色快照，直接验证合影版实际落位在未被人脸占据的目标角落（30% 宽）以及四角全占时的 20% 缩放避让，杜绝只测 `composite != nil` 的弱断言。
4. **Phase 8 边界（Non-Goals）**：不修改 `ARKitPerceptionSource` 的 `maximumNumberOfTrackedFaces`（避免影响 002）；不提前盲改 `SpeakingMotionParams.visionDefault`（等 T050 真机实测数据再决定是否精调）；不做 Phase 9 Polish（T051–T053）；未获真机验收前不勾选 `tasks.md`、不 `git commit`。

### 6. 改动范围表

#### 修改文件
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift`
  - 新增 `arkitFaceTracked: Bool`、`visionFaceCount: Int`、`observedMaxFaceCount: Int` 与 `syncFacePresence()` 融合辅助方法；
  - 在 `startMouthListeningIfEnabled()` 的 Vision 帧分支更新 `visionFaceCount` 与 `observedMaxFaceCount` 并调用 `syncFacePresence()`；
  - 在 `stopMouthListening()` 清零 `visionFaceCount` 并调用 `syncFacePresence()`；
  - 在 `.record(var attempt)` 写回 `attempt.maxFaceCount = max(attempt.maxFaceCount, observedMaxFaceCount)`，并在流程进入非 `idle` 或 `cleanupAllTasks()` 时重置 `observedMaxFaceCount = 0`。
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowRunnerTests.swift`
  - 补齐 T049 4 组多人集成测试。

### 7. 确定性测试矩阵（T049）与验收门禁

#### 自动化测试矩阵
| 用例 | 覆盖场景 | 关键断言 |
|---|---|---|
| `multiPersonOneLeavesDuringCountdownContinues` | Quickstart 9.3（一人离画） | 倒数中 ARKit `isFaceTracked` 变为 `false`，但 Vision 口型帧仍有 1 张脸；等待超过 `faceLostTolerance`（> `0.5 s`）后倒数不中断、顺利拍完保存，且 `maxFaceCount >= 2` |
| `multiPersonAllLeaveDuringCountdownStopsAndWaits` | T049（全部人离画） | 倒数中 ARKit `isFaceTracked = false` 且 Vision 口型帧变为 0 张脸；超过 `faceLostTolerance` 后停止倒数进入 `waitingForFace(confirmed: false)` 并发出 `.showPrompt("你在哪呀？")` |
| `multiPersonSecondaryVisionFaceStopsCountdown` | Quickstart 9.3（另一人喊停） | ARKit 主脸保持安静闭嘴，Vision 通道第 2 张脸（`trackID: 2`）反复开合 + 暂停关键词 → 立即停止倒数回到 `awaitingReady` 并记录 `countdownStops == 1` |
| `multiPersonFaceRectsPassedToCornerPlacementAndAvoidsFaces` | Quickstart 9.4 / SC-014 | 场景 A：3 张人脸占据右下/左下/右上 → 合影版小瓜像素实际落在左上角（30% 宽），人脸区域像素不被覆盖，`maxFaceCount == 3`；场景 B：4 张人脸占据四角 → 合影版仍正常生成且缩至 20% 宽，`maxFaceCount == 4` |

#### 验收门禁命令
```bash
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit && swift test --filter "MMPhotoTests|MMPerceptionTests"
cd /Users/hzjconan/workspace/mini-mate && xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

#### T050 真机验收清单（`quickstart.md` 第九节 / SC-014）
1. 2 人、3 人同框请求拍照 → 不提示「你在哪呀？」，直接问「准备好了吗？」。
2. 由非请求者说「好了」→ 开始倒数。
3. 倒数中另一人说「等一下」→ 倒数停止；倒数中让一人走出画面 → 倒数继续（剩余人员正常完成拍摄）。
4. 多人脸占据不同角落共拍 5 次 → 检查合影版小瓜不挡任何一张脸（四角都被占时缩小到 20%）。
5. 2–3 人各做说话 / 安静 / 笑 / 只张嘴，记录表现；如有误触发或漏检，再按实测数据精调 `SpeakingMotionParams`（R9）。

### 8. 实施与独立审查记录

- **沙箱编译验证**：`swift build --disable-sandbox --target MMPhotoTests` 通过（0 错误、0 Swift 警告）。
- **独立代码审查**：完成 2 轮独立只读审查，结论 **`Approved`**。第 1 轮提出的问题均已修复并复审通过：
  - `PhotoFlowRunner.handleMouthFrame` 在 `await syncFacePresence()` 挂起恢复后复核 `mouthTask != nil && mouthGeneration == generation`，消除跨 `await` 重入旧代际帧串入风险；
  - `startMouthListeningIfEnabled` 增加 `guard frame.channel == .vision || speakingChanged else { continue }`，消除无变化 ARKit 帧的冗余 actor 调度；
  - 新增 `handleMouthStreamEnded(generation:)` 在口型流自然 EOF 时清理 `mouthTask` 与 `visionFaceCount` 并重同步 `facePresence`；
  - `multiPersonSecondaryVisionFaceStopsCountdown` 补强「全员闭嘴 + 暂停词不中断倒数」负向对照，且倒数/离画等待改为状态轮询以消除 CI 调度抖动。
- **设计边界备忘（1A 热/功耗权衡）**：`waitingForFace` 阶段未开启 Vision `mouthDetection`（`mouthTask == nil`），恢复至 `awaitingReady` 依赖 ARKit 重新锁定任意一张人脸；常规人员回画场景可正常触发，仅在极端侧脸/边缘遮挡导致 ARKit 无法锁定时维持等待直至锁定或 `faceWaitTimeout` 超时。
