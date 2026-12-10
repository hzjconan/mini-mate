# 005-voice-photo Phase 5（US3：确认环节与倒数喊停）执行交接文档

- **Feature / Phase**：`005-voice-photo` · Phase 5 / User Story 3（T039–T041）
- **起草日期**：2026-12-09
- **代码基线**：`main` @ `0c9afc7`（`feat(photo): complete US2 voice photo MVP and device validation`）
- **状态**：已完成并通过真机验收（2026-12-09）

---

## 上篇：面向用户决策（决策摘要）

### 1. 本阶段目标与用户可感价值

完成 **US3 确认环节等待与倒数喊停（P1）** 的端到端能力与真机验收闭环：
- **确认环节不催不抢**：问「准备好了吗」后，用户说「还没好 / 等一下」或忙着摆姿势不说话时，小瓜不会提前倒数，而是在每次说完话（问句或回应完整播完）约 **5 秒**后再问一次（多条问法轮换不重复），用户说话或小瓜回应期间暂停计时；问满 **5 次**仍未确认则说「那下次再拍吧」并收起小窗。
- **任意时刻可取消**：确认环节或倒数「3、2、1」中说「不拍了」，立刻中止拍照并收起小窗，由模型简短回应取消确认，App 不再重复补播提示音。
- **倒数「3、2、1」口型 + 人声双门槛喊停**：开启端侧双路口型检测（ARKit 60 Hz + Vision 12 Hz），仅当人声闸门打开期间（含打开前 0.3 s）检测到画面内有人在做说话口型时立即停止倒数、切回确认环节（再问次数归零）并只释放触发停止的那一轮回应；电视声、画面外人声等无口型环境声不打断倒数，且模型回应在倒数期间被暂缓并在拍完后丢弃。
- **「茄子」阶段不可打断**：进入「茄子」后，跟喊「茄子」或笑出声均照常拍照，拍完后小瓜不会对「茄子」补一句回应。

### 2. 现状摸底（已就绪 vs 真正增量与隐藏缺陷）

经逐文件核查当前 `main`（`0c9afc7`），Phase 4 决议 3A 已提前落地了 `PhotoFlowController` 与 `PhotoFlowRunner` 的状态机骨架，但距离 US3 真机可用仍存在 **1 处核心开关未开启、2 处真实缺陷、2 类测试/观测缺口**：

| 关注点 | 当前现状（`0c9afc7`） | Phase 5 实际增量 |
|---|---|---|
| **App 口型监听总开关** | `App/MiniMate/Photo/PhotoFlowCoordinator.swift:151` 仍硬编码 `enableMouthListening: false` | 切换为 `enableMouthListening: true`，在确认与倒数期间真正订阅 `ARKitPerceptionSource.mouthActivity()` |
| **缺陷 1：RN-5 边缘触发与持续说话竞态** | `PhotoFlowRunner` 按 RN-5 仅在 `SpeakingMotionDetector` 布尔结果**变化**时发 `.mouthActivity(Bool)`；但 `PhotoFlowController` 未记录当前持续态 `isMouthSpeaking: Bool`，也未在 `true→false` 时更新 `lastMouthSpeakingAt`。若口型先于人声 > 0.3 s 且持续在说，`userSpeechStarted` 到达时不会再有新 `true` 边沿，导致**倒数漏停** | 在 `PhotoFlowController` 增加 `isMouthSpeaking: Bool` 电平状态并在 `true→false` 刷新 `lastMouthSpeakingAt`、退出确认/倒数关闭口型检测时清零；`userSpeechStarted` 时 `isMouthSpeaking \|\| (now - lastMouthSpeakingAt <= preSpeechMouthWindow)` 均触发喊停 |
| **缺陷 2：`stopLatency`（R7）口径** | `PhotoAttemptTracker.recordStop` 仅算 `now - userSpeechStartedAt`，在持续环境声（电视提前开闸门）下会把环境声前置时长算作停止延迟，且未含 `AudioIO.cancel(turnID:)` 停播耗时 | 按决策 1 校准 R7 采集口径，使真机调试面板读数准确反映「触发停止 → 停播」耗时 |
| **T039 单测补全** | `PhotoFlowControllerTests` 缺少 PF-2、PF-1 确认等价、PF-10 暂停/恢复全矩阵、PF-9 重问再倒数、PF-11 轮换不重复、PF-12 持续口型与 `true→false` 边界、PF-13/PF-14 成对校验；`PhotoFlowRunnerTests` 3 个用例全部 `enableMouthListening: false`，**零覆盖 RN-5 真实口型流与 RN-2 `.stopped`** | 补齐 `PhotoFlowControllerTests` 全量 US3 契约与竞态场景，新增 `PhotoFlowRunnerTests` 的 RN-2 / RN-5 真实口型管道端到端单测与 `PresetCacheStore` PF-11 不重复单测 |
| **T041 真机验收观测** | `PhotoDebugPanel` 仅展示 `asks`/`stops`/`photoStart`/`shutter`/`composite`，未显示 `ambientVoiceIgnored`、`stopLatency`（R7）、`confirmDuration`，也未将 `PhotoAttempt` 纳入导出 Markdown | 按决策 2 补全 US3 指标展示与无图导出，支撑 quickstart 第五节 SC-006 / SC-011 / SC-012 / SC-013 / R7 / R9 验收 |

### 3. 待拍板决策清单

请就以下 **3 项** 拍板（括号内为推荐默认项，回复「按默认」即可直接按推荐项定稿开工）：

1. **决策 1（`stopLatency` R7 采集口径）**
   - **选项 A（推荐）**：严格对齐 `data-model.md` 定义——触发时刻取 `max(userSpeechStartedAt, mouthTriggerAt)`（避免持续环境声把前置时间算进 R7），并在 `PhotoFlowRunner` 等待 `stopActivePhrase()` 完成时测量端到端停播耗时回填到 `PhotoAttempt.stopLatency`（纯控制器单测仍保持确定性非负值）。
   - **选项 B**：保留当前纯控制器层 `now - userSpeechStartedAt` 实现，不引入 Runner 异步停播回填。

2. **决策 2（`PhotoDebugPanel` US3 指标展示与导出范围）**
   - **选项 A（推荐）**：在 `PhotoDebugPanel` 拍照流程区补充显示 `ambientVoiceIgnored`、`stopLatency`（逐次 ms 与均值/最大值）、`confirmDuration` 及流程内口型监听状态，并把 `PhotoAttempt` 汇总表接入「生成导出 Markdown」（严守 RN-7 零图像数据），方便 T041 真机一次性核验 SC-012 / SC-013 / R7。
   - **选项 B**：仅在界面列表行补文字展示 `ambientVoiceIgnored` 与 `stopLatency`，不改 Markdown 导出格式。

3. **决策 3（T041 单人口型阈值 R9 调参方式）**
   - **选项 A（推荐）**：T039–T040 保持 US1 冒烟验证过的 `SpeakingMotionParams` 默认值（ARKit `0.4s/12/0.04/0.12 + reversal≥1`、Vision `0.5s/3/0.15/0.35 + reversal≥1`），在 `PhotoFlowRunner.init` 暴露可选参数方便单测注入；T041 真机按 quickstart 第五节实测后，若出现漏停或误停，再复用现有口型样本导出做离线精调并写回默认值。
   - **选项 B**：本阶段额外在 `PhotoDebugPanel` 增加实时口型阈值滑杆并热更新给 `PhotoFlowRunner`。

---

## 下篇：面向实施方的零歧义施工图

### 4. 现状代码锚点表

| 关注点 | 文件路径 | 精确锚点 / 现状说明 |
|---|---|---|
| 纯逻辑状态机 | `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowController.swift` | `:50-80` `updateContext` 缺少 `isMouthSpeaking` 跟踪与 `true→false` 刷新；`:192-278` `handleAwaitingReady`；`:280-346` `handleCountingDown`；`:348-358` `handleCheese`；`:447-466` `stopCountdown` |
| 指标累积器 | `Packages/MiniMateKit/Sources/MMPhoto/PhotoAttemptMetrics.swift` | `:92-97` `recordStop(userSpeechStartedAt:now:)` 需按决策 1 对齐 `data-model.md` R7 口径 |
| 异步编排器 | `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift` | `:49-79` `init`（可增 `arkitMouthParams`/`visionMouthParams` 默认参数）；`:254-261` `.mouthDetection`；`:287-300` `startMouthListeningIfEnabled()`（RN-5 仅变化时送入 `.mouthActivity`）；`:270-285` `stopActivePhrase` / `handlePhraseCompleted`（RN-2） |
| 口型检测器 | `Packages/MiniMateKit/Sources/MMPhoto/SpeakingMotionDetector.swift` | `:33-48` `.arkitDefault` / `.visionDefault`（US1 冒烟后基线） |
| 预置短句与轮换 | `App/MiniMate/Resources/photo-phrases.json`、`Packages/MiniMateKit/Sources/MMConversation/Presets/PresetCatalog.swift:411-440` | `photo.askReady` 含 3 条短句；`PresetCacheStore.selectPhrase` 已用 `lastSelectedIDByCategory` 保证 ≥2 条时相邻不重复（PF-11） |
| App 协调器 | `App/MiniMate/Photo/PhotoFlowCoordinator.swift` | `:140-154` `PhotoFlowRunner` 构造处当前 `enableMouthListening: false`，需改为 `true`（保持 `enableComposite: false` 留给 Phase 6） |
| App 感知与对话接线 | `App/MiniMate/Screens/AvatarScreen.swift` | `:429-450` 已传 `mouthSource: source as? MouthActivitySource`、`onGestureSuspendChanged`、`onHoldReplies`、`onReleaseReplies` |
| 拍照调试面板 | `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift` | `:606-650` 拍照流程状态、模拟按钮与 `PhotoAttempt` 展示；`:458-519` `exportMarkdown()` |
| 现有单测 | `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowControllerTests.swift`、`PhotoFlowRunnerTests.swift` | 需按 T039 补全 PF-2 / PF-4 / PF-5 / PF-9–PF-14 / RN-2 / RN-5 全部用例 |

### 5. 环境与实现陷阱预警

1. **RN-5 边缘触发 vs 电平状态**：`PhotoFlowRunner` 仅在 `SpeakingMotionDetector` 返回值翻转时发送 `.mouthActivity(Bool)`。`PhotoFlowController` 绝不可假设每帧都会收到 `.mouthActivity(true)`；必须在控制器内维护 `isMouthSpeaking: Bool`，并在 `leaveConfirmIfNeeded()` 关闭口型检测时同步重置 `isMouthSpeaking = false`，防止上一次拍照残留状态污染下一次。
2. **持续环境声跨拍保持闸门**：当电视一直开着（`userSpeechStarted` 在 beat3 到达且未收到 `userSpeechEnded`），倒数推进到 beat2/beat1 时 `context.isUserSpeaking` 保持 `true`；此时画面内的人一开口产生 `.mouthActivity(true)`，必须立刻 `stopCountdown`，且 `releaseReplies` 仍传入 `context.userSpeechStartedAt ?? now`（保留触发停止的那一轮），而 R7 `stopLatency` 起点取 `max(userSpeechStartedAt, mouthTriggerAt)`（决策 1A）。
3. **Swift 6 严格并发与 `any MMCore.Clock`**：所有新增/修改代码须满足 Swift 6 strict concurrency，引用时钟协议显式写 `any MMCore.Clock`（避免与 `Swift.Clock` 冲突）。
4. **Phase 5 边界（严守 Non-Goals）**：本阶段**不开启合影版**（`PhotoFlowCoordinator` 保持 `enableComposite: false`，留给 Phase 6 US4）；**不做权限被拒「去设置」横幅 UI**（留给 Phase 7 US5）；**不做多人合影与多人 R9 精调**（留给 Phase 8 US6）。
5. **隐私红线（FR-019 / RN-7）**：任何调试面板展示、日志与 Markdown 导出均不得包含图像数据或原始像素；开发调试期间严禁读取用户配置的第三方模型厂商信息。
6. **沙盒测试命令**：在受限沙盒运行 `swift test` 时按台账使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。

### 6. 改动范围表与 Non-Goals

#### 修改文件
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowController.swift`
  - 新增私有电平状态 `isMouthSpeaking: Bool`，在 `updateContext` 中维护：`.mouthActivity(true)` → `isMouthSpeaking = true` 且 `lastMouthSpeakingAt = now`；`.mouthActivity(false)` → 若此前为 `true` 则刷新 `lastMouthSpeakingAt = now`，并置 `isMouthSpeaking = false`；`leaveConfirmIfNeeded()` 重置 `isMouthSpeaking = false`。
  - `handleCountingDown(.userSpeechStarted)` 判定条件升级为 `isMouthSpeaking || (lastMouthSpeakingAt != nil && lastMouthSpeakingAt! >= now - script.preSpeechMouthWindow)`。
  - `handleCapturing` 明确保持 PF-5（忽略语音、口型、指令、人脸变化）。
  - 按决策 1 对齐 `stopCountdown` 的 R7 触发时间点记录。
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoAttemptMetrics.swift`
  - 按决策 1 调整 `recordStop` 触发基准计算，并补充 `stopLatency` 格式化辅助（供调试面板与导出复用）。
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift`
  - `init` 增加可选默认参数 `arkitMouthParams: SpeakingMotionParams = .arkitDefault`、`visionMouthParams: SpeakingMotionParams = .visionDefault`（向下兼容所有调用方），透传给 `SpeakingMotionDetector`。
  - 若决策 1 选 A：在 `stopCountdown` 路径下测量 `stopActivePhrase()` 实际完成耗时并写入 `PhotoAttempt.stopLatency`。
- `App/MiniMate/Photo/PhotoFlowCoordinator.swift`
  - 将 `PhotoFlowRunner` 的 `enableMouthListening` 由 `false` 改为 `true`（保持 `enableComposite: false`）。
  - 暴露只读观测属性（如 `isMouthListeningEnabled: Bool`）供调试面板确认口型监听已启用。
- `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift`
  - 标题由「US2 语音拍照流程」更新为「语音拍照流程（US2 / US3）」；
  - `PhotoAttempt` 列表补充展示 `ambientVoiceIgnored`、`stopLatency`（R7）、`confirmDuration`；
  - 若决策 2 选 A：在 `exportMarkdown()` 追加 `## 拍照流程指标（PhotoAttempt，不含图像）` 表格。
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowControllerTests.swift`
  - 按 T039 补齐确认环节全部转换行与 PF-1 / PF-2 / PF-4 / PF-5 / PF-9–PF-14 全部竞态与组合场景。
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowRunnerTests.swift`
  - 补齐 RN-2（`.stopped` 不发 `phraseFinished`、不启动 5 s 再问）、RN-5（`enableMouthListening: true` + `ScriptedMouthActivitySource` 触发口型喊停与环境声过滤、`releaseReplies` 截断时间戳、R7 `stopLatency` 记录）、RN-6（`saving`/`presenting` 不受 `muted`/`interrupted` 中断）以及 `PresetCacheStore` PF-11 `photo.askReady` 轮换不重复测试。

#### Non-Goals（本阶段明确不做）
- 不开启 `enableComposite` / 离屏快照合影合成（留给 Phase 6 T042–T044）。
- 不做权限被拒「去设置」横幅与 Vision 人脸兜底（留给 Phase 7 T045–T048）。
- 不做 2–3 人多人口型精调与多人合影验收（留给 Phase 8 T049–T050）。
- 未获用户真机验收确认前，不勾选 `tasks.md`、不 `git commit`、不 `git push`。

### 7. 精确接口与行为契约（Phase 5 增量）

#### 7.1 `PhotoFlowController` 口型电平与窗口语义（PF-12）
- 状态字段（私有）：`private var isMouthSpeaking: Bool = false`
- `updateContext`:
  - `.mouthActivity(true)`：`isMouthSpeaking = true`；`context.lastMouthSpeakingAt = now`
  - `.mouthActivity(false)`：`if isMouthSpeaking { context.lastMouthSpeakingAt = now }`；`isMouthSpeaking = false`
- `leaveConfirmIfNeeded()`：关闭 `mouthDetection(false)` 时同步重置 `isMouthSpeaking = false`。
- `handleCountingDown(.userSpeechStarted)`:
  - 若 `isMouthSpeaking` 为 `true`，或 `context.lastMouthSpeakingAt` 非空且 `context.lastMouthSpeakingAt! >= now - script.preSpeechMouthWindow` → 立即执行 `stopCountdown(now: now)`。
- `handleCountingDown(.mouthActivity(true))`:
  - 若 `context.isUserSpeaking` 为 `true` → 立即执行 `stopCountdown(now: now)`。

#### 7.2 `PhotoFlowController` R7 `stopLatency` 与 `releaseReplies`（决策 1A）
- `stopCountdown(now:)` 发出 `.releaseReplies(discardingTurnsStartedBefore: context.userSpeechStartedAt ?? now)`（确保触发停止的那一轮对话回应被保留，早于它的环境声回应全部丢弃，对齐 D14）。
- R7 `stopLatency`：触发基准时刻 `triggerAt = max(context.userSpeechStartedAt ?? now, mouthTriggerAt ?? now)`；Runner 同步记录从触发点到 `stopActivePhrase()` 完成的实测时长，并反映在最终 `.record(attempt)` 的 `attempt.stopLatency` 数组中。

#### 7.3 `PhotoFlowRunner` 可注入 `SpeakingMotionParams`
```swift
public init(
    ...,
    arkitMouthParams: SpeakingMotionParams = .arkitDefault,
    visionMouthParams: SpeakingMotionParams = .visionDefault,
    ...
)
```
`startMouthListeningIfEnabled()` 使用 `SpeakingMotionDetector(arkit: arkitMouthParams, vision: visionMouthParams)`，并在每次重新进入 `mouthDetection(true)` 时创建全新检测器实例（无跨次残留样本）。

### 8. 原子化施工步骤

1. **T039（测试先行）**：在 `PhotoFlowControllerTests.swift` 补齐 PF-2、PF-1 确认等价、PF-4、PF-5（含 `capturing`）、PF-9–PF-14 全部竞态与组合场景（包含「持续口型跨 0.3 s 窗口后 `userSpeechStarted` 必停」的失败回归用例）；在 `PhotoFlowRunnerTests.swift` 补齐 RN-2、RN-5（真实 `ScriptedMouthActivitySource` 喊停与环境声过滤）、RN-6 及 `stopLatency` / `ambientVoiceIgnored` 断言；补齐 `photo.askReady` 轮换不重复（PF-11）测试。
2. **T040（包层修复与增强）**：修改 `PhotoFlowController.swift`、`PhotoAttemptMetrics.swift`、`PhotoFlowRunner.swift`，跑通全部 `MMPhotoTests`。
3. **T040（App 层接线与调试面板）**：在 `PhotoFlowCoordinator.swift` 打开 `enableMouthListening: true`；按决策 2 更新 `PhotoDebugPanel.swift` 展示与导出 `ambientVoiceIgnored`、`stopLatency`、`confirmDuration`。
4. **自动化门禁与独立复审闭环**：执行全量 `swift test` 与 iOS 模拟器/真机编译验证，完成独立只读复审闭环至零阻断。
5. **T041（真机验收与 R9 精调）**：交付用户在真机按 `specs/005-voice-photo/quickstart.md` 第五节逐项实测，记录 SC-006 / SC-011（后半）/ SC-012 / SC-013 / R7；如 R9 单人样本提示需调参，精调并写回 `SpeakingMotionParams` 默认值后再复测收口。

### 9. 确定性测试矩阵与验收门禁命令

#### 自动化测试矩阵
| 套件 | 覆盖编号 | 关键断言 |
|---|---|---|
| `PhotoFlowControllerTests` | PF-1 / PF-2 / PF-4 / PF-5 / PF-9–PF-14 | 确认环节全表行；`photoCancel` 无 App 补播；`photo` 在确认态等价 `photoReady`；说话/回应期间不重问；`replyDeadline` 到期与回应中屏蔽；倒数喊停后 `asks` 归零、无回应走 `replyDeadline` 再问、再确认从 3 重数；持续口型跨 0.3 s 与 `true→false` 边界；持续环境声跨拍开闸门后口型喊停；`cheese`/`capturing` 忽略所有语音/口型/指令；`mouthDetection`/`suspendGestures` 成对开关 |
| `PhotoFlowRunnerTests` | RN-2 / RN-5 / RN-6 | `.stopped` 不送 `phraseFinished` 且不启动 5 s 再问；`enableMouthListening: true` 接入 `ScriptedMouthActivitySource` + `SpeakingMotionDetector`，说话口型+人声停倒数并调用 `voice.stop` 与 `replies.release(cutoff)`，安静口型+人声不停止且 `ambientVoiceIgnored == 1`；`saving`/`presenting` 不被 `muted`/`interrupted` 取消；`stopLatency` 正确记录 |
| `MMConversationTests`（或 `MMPhotoTests`） | PF-11 | `photo.askReady` 连续选择多次相邻不重复 |

#### 验收门禁命令
```bash
# 1. MiniMateKit 全量测试（Swift 6 严格并发）
cd Packages/MiniMateKit && swift test

# 2. App 模拟器编译验证（无签名）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

# 3. App 真机架构编译验证（覆盖 #if os(iOS) 分支，无签名）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

#### T041 真机验收清单（`quickstart.md` 第五节）
- 确认环节「还没好」10 种说法：0/10 误开始倒数，小瓜简短回应后约 5 s 再问（**SC-011 后半**）。
- 确认环节一直不说话：共问 5 次，相邻问句间隔 5 s ± 0.5 s（从上一句播完算起），第 5 次后 5 s ± 0.5 s 放弃并说「那下次再拍吧」（**SC-012**）。
- 确认环节说「不拍了」5 次 + 倒数「2」说「不拍了」5 次：≥ 9/10 正确取消且无拍照（**SC-006**）。
- 倒数「1」说「等一下」5 次：5/5 立即停播并回确认环节；接着说「好了拍吧」从「3」重新开始（**SC-006**）。
- 倒数「2」说无关话（如「今天几号」）：停止倒数、小瓜正常回答，约 5 s 后再问。
- 倒数「2」画面内说「等一下」10 次（≥ 9/10 停止）vs 画面内安静 + 电视/画外/外放人声 10 次（≤ 1/10 误停且倒数中不搭话）（**SC-013**）。
- 持续电视声下倒数「2」画面内说「等一下」：可正常停止。
- 「茄子」时跟喊「茄子」10 次：10/10 照常拍照，拍完后小瓜不对「茄子」补一句回应（**SC-006**）。
- 调试面板记录每次停止耗时（**R7**），按单人实测结果复核/精调 `SpeakingMotionParams` 默认值（**R9**）。

---

## 收尾记录：真机验收、踩坑复盘与最终增量改动（2026-12-09）

### 1. 真机验收结论
- **C5 / C7 / C8 / C9 / C10 / C11** 全部通过。
- **普通模式与拍照准备阶段防电视人声干扰** 通过（注视且不张嘴时拦截电视人声，张嘴说话正常开闸与打断，未注视自动回退原有视线闸门）。

### 2. 踩坑与根因复盘
1. **C9 倒数期喊「等一下 / 停一下」无反应或被直接取消**
   - **根因**：① 主对话引擎的 `OnDeviceStopPhraseRecognizer` 与倒数专用 `OnDeviceCountdownKeywordListener` 同时争抢 iOS 端侧 `SFSpeechRecognitionTask`；② 倒数期麦克风音频仍在上传云端，云端将「等一下」误判为 `<cmd:photoCancel>` 直接取消。
   - **修复**：新增独立于 `holdReplies()` 的 `setCloudVoiceSuspended(_ suspended: Bool) async`（不破坏既有 `RH-1`–`RH-5`、`GI-10` 契约），倒数期暂挂云端拾音、主引擎端侧识别与 `.assistantCommand` 派发，保持 `AudioIO` 硬件运行与 WebSocket 在线（退出任意路径自动恢复且零重连）。
2. **注视状态下对电视人声过于敏感（普通模式 + 拍照准备）**
   - **根因**：纯声学能量闸门无法区分用户本人开口与背景电视人声。
   - **修复**：新增 `ARKitMouthMotionTracker`（复用 60 Hz ARKit `jawOpen - mouthClose` 滑动窗口，零 Vision 开销），仅在追踪正常 + 注视屏幕 + 含 `jawOpen` 时门控开闸与 1a 打断（保留 `0.45s` 闭嘴宽限期，已开闸说话中途不截断）；未注视/遮挡/降级源自动传 `nil` 回退 `GazeGatePolicy`，并在调试面板提供 `注视期口型门控（防电视人声）` 开关（默认开启）。
3. **实现与代码审查期排雷**
   - **`OfflineConversationEngine` 包装层透传**：`AppComposition` 装配的是 `OfflineConversationEngine`，新增协议方法必须在包装层显式透传，否则会静默命中默认空实现。
   - **60 Hz 去重导致长句宽限期归零与异步乱序**：在 `true → false` 翻转时同步锚定 `lastMouthSpeakingTrueAt = now` 保留完整 `0.45s` 宽限期，并引入 `OSAllocatedUnfairLock<UInt64>` 单调序号防止 `stopPerception()`/`handleBackground()` 的 `nil` 被旧 `false` 覆盖。
   - **倒数监听器快速停启串行竞态**：`stopListening()` 与 `cancelSessionIfMatching(_:)` 保留 `sessionTask` 引用，确保下一次 `startListening()` 严格串行等待上一次会话清理与云端拾音恢复完成，并在挂起后检查 `!Task.isCancelled`。

### 3. 最终验证与审查记录
- **单元测试**：`ARKitMouthMotionTrackerTests` 4/4、`MMAudioTests` 82/82、`RealtimeTextEngineTests` 86/86（含新增 6 项 C9 / 方案 1A / `OfflineConversationEngine` 透传与 2.0s 长句宽限期回归测试，及全部 `RH-1`–`RH-5` 既有契约）全部通过。
- **独立代码审查**：复审结论 **`Approved`**。
