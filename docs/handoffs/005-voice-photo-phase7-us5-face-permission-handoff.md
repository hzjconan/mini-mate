# 005-voice-photo Phase 7（US5：不在画面与权限被拒）执行交接文档

- **Feature / Phase**：`005-voice-photo` · Phase 7 / User Story 5（T045–T048）
- **起草日期**：2026-12-10
- **代码基线**：`main` @ `6f67474`（`feat(photo): complete US4 composite photo, offscreen studio IBL, and heart anchor fix`）
- **状态**：已验收收口（决策：1A / 2A / 3A；本地单测、模拟器编译与 T048 真机验收全部通过）

---

## 上篇：面向用户决策（决策摘要）

### 1. 本阶段目标与用户可感价值

完成 **US5 不在画面与权限被拒（P2，SC-008）** 的异常路径闭环与真机验收：
- **人不在画面时清晰引导**：无论在授权通过瞬间、确认「准备好了」瞬间还是倒数过程中把脸移出画面，小瓜都会及时发出「你在哪呀」语音与屏幕提示；回到画面后按是否已确认自动衔接（未确认 → 问「准备好了吗」；已确认 → 直接开始倒数）；超过 10 秒未回来或说「不拍了」则礼貌放弃/取消。
- **相册权限被拒时零误入确认环节**：权限被拒后不弹取景小窗、不开启口型监听、不问「准备好了吗」，直接播报 `noPermission` 并在屏幕底部展示独立的 `PhotoPermissionBanner` 引导一键跳转系统设置。
- **T047 按 R11 / D12 实测结论免做**：`research.md` 已记录单人 1–1.5 m 正对 1 分钟丢失 0 次、侧身 1 次，D12 结论明确「当前不启用 Vision 兜底判断人在画面中」，本阶段不新增 Vision 兜底订阅（留待 Phase 8 US6 多人实测再评估）。

### 2. 现状摸底（已就绪 vs 真正缺口 / 隐患）

经逐文件核查当前 `main`（`6f67474`），Phase 4–5 已把 `waitingForFace` 状态框架和内联权限胶囊搭好，但对照 `quickstart.md` 第七节与 `photo-flow.md` 发现 **3 处真实缺口 / 缺陷**：

| 关注点 | 当前现状（`6f67474`） | Phase 7 实际增量 |
|---|---|---|
| **离开画面再说「好了」（Quickstart 7.4 缺陷）** | `PhotoFlowController.swift:238` 的 C5 口型校验（`requireMouthForReadyConfirm`）在无口型时无条件拦截 `<cmd:photoReady>`。当用户在「准备好了吗」之后离开画面再说「好了」时，镜头里无人脸、`mouthActivity` 恒为 `false`，导致 `<cmd:photoReady>` 被拦截，**无法进入 `waitingForFace(confirmed: true)`** | 按决策 1 修正 C5 生效边界，使 Quickstart 7.4 可正常走通 |
| **`waitingForFace` 屏幕提示残留（UI 缺陷）** | `PhotoFlowController.swift:167` / `:255` / `:291` 三条进入 `waitingForFace` 的路径均只播 `.whereAreYou`、**未发 `.showPrompt`**。从「准备好了吗？」或倒数「2」掉入等人脸时，顶部提示胶囊会卡在 `"准备好了吗？"` 或 `"2"` 长达 10 秒 | 按决策 2 统一在进入 `waitingForFace` 时更新 `.showPrompt` |
| **`PhotoPermissionBanner`（T046）** | `PhotoOverlays.swift:79-106` 目前是内联胶囊，尚未抽为独立 `PhotoPermissionBanner` 组件；未点击关闭时会永久悬浮 | 按决策 3 抽离 `PhotoPermissionBanner.swift`，打磨文案、无障碍标签与收起时机 |
| **T045 单元测试补全** | `PhotoFlowControllerTests.swift` 缺少：`waitingForFace(confirmed: true)` 超时/取消、倒数中丢脸 < `0.5 s` 恢复不中断、倒数中丢脸 > `0.5 s` 后人脸回来重问、离开画面后说「好了」进 `waitingForFace(confirmed: true)`、权限拒绝零进入确认断言（SC-008）、`waitingForFace` 下 `muted`/`interrupted` 成对清理 | 补齐 T045 全部确定性单测用例 |
| **T047 Vision 人脸兜底** | `research.md` R11 / D12 已明确当前单人不启用 Vision 兜底 | 按结论跳过（不增加多余算力负载） |

### 3. 待拍板决策清单

请就以下 **3 项** 拍板（括号内为推荐默认项，回复「按推荐」即可直接定稿开工）：

1. **决策 1（无人脸时的 C5 口型校验边界）**
   - **选项 A（推荐）**：`awaitingReady` 中的 C5 口型防误触（`requireMouthForReadyConfirm`）仅在 **`isFacePresent == true`（画面内有人脸）** 时拦截无口型的 `<cmd:photoReady>`；当 `isFacePresent == false` 时放行，进入 `waitingForFace(confirmed: true)` 提示「你在哪呀」（即使无人时被电视误触发，也只等 10 秒自动放弃，绝不会无人在场误拍），完整对齐 Quickstart 7.4。
   - **选项 B**：保持无人脸时也拦截 `<cmd:photoReady>`（同步修改 Quickstart 7.4，要求用户先回到画面再说「好了」）。

2. **决策 2（`waitingForFace` 期间的顶部文字提示）**
   - **选项 A（推荐）**：三条进入 `waitingForFace` 的路径（授权时无人脸、确认时离开画面、倒数中丢脸超 `0.5 s`）统一发出 `.showPrompt("你在哪呀？")`，清除旧的 `"准备好了吗？"` / `"2"` 文案，并与语音短句及无声降级模式保持一致。
   - **选项 B**：进入 `waitingForFace` 时发 `.showPrompt(nil)` 仅清空旧文案，不显示文字提示。

3. **决策 3（T046 `PhotoPermissionBanner` 抽离与自动收起策略）**
   - **选项 A（推荐）**：抽离独立 `App/MiniMate/Photo/PhotoPermissionBanner.swift`，采用底部毛玻璃胶囊提示「需要「仅添加照片」权限」+「去设置」（跳转 `UIApplication.openSettingsURLString`）+ 关闭按钮；点击「去设置」/ 关闭或重新发起拍照时立即隐藏，未操作时 **15 秒后自动收起**（避免长期遮挡主界面）。
   - **选项 B**：抽离独立组件，但保持常驻直至用户手动点击「去设置」、关闭按钮或重新发起拍照。

---

## 下篇：面向实施方的零歧义施工图

### 4. 现状代码锚点表

| 关注点 | 文件路径 | 精确锚点 / 现状说明 |
|---|---|---|
| 状态机（US5 核心） | `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowController.swift` | `:164-171` 授权时无人脸；`:173-180` 权限拒绝；`:186-210` `handleWaitingForFace`；`:237-263` `awaitingReady` C5 门控与离开画面；`:291-305` 倒数中 `faceLostTolerance` |
| 状态机单测（T045） | `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowControllerTests.swift` | `:165-232` 现有权限拒绝与等人脸测试；`:346-358` 现有倒数丢脸测试 |
| App 协调器 | `App/MiniMate/Photo/PhotoFlowCoordinator.swift` | `:75` `showSettingsButton`；`:245` `dismissSettingsButton()`；`:305-307` `.showSettingsButton` 处理 |
| App 覆盖层与横幅（T046） | `App/MiniMate/Photo/PhotoOverlays.swift` | `:79-106` 当前内联权限引导胶囊；`:129-135` `openSystemSettings()` |
| 预置语音短句 | `App/MiniMate/Resources/photo-phrases.json` | 已包含 `photo.whereAreYou.01` 与 `photo.noPermission.01`，无需改动 |

### 5. 环境与实现陷阱预警

1. **倒数中短暂丢脸（< `0.5 s`）恢复**：`updateContext` 在 `facePresence(true)` 时必须清零 `context.faceAbsentSince = nil`（当前已实现），需通过单测锁定：丢脸 `0.3 s` 后恢复，再过 `0.4 s` 不会误触发 `faceLostTolerance`。
2. **`waitingForFace` 进入时的副作用对称性（PF-14）**：
   - 从 `checkingPermission` 进入 `waitingForFace(confirmed: false)`：已开启 `showPreview(true)`，未开启口型检测与手势让出；
   - 从 `awaitingReady` 进入 `waitingForFace(confirmed: true)`：必须 `leaveConfirmIfNeeded()`（关闭口型检测 + 恢复手势）；
   - 从 `countingDown` 进入 `waitingForFace(confirmed: false)`：必须 `stopPhrase` + `leaveCountdownKeywordIfNeeded()` + `releaseReplies(.infinity)` + `leaveConfirmIfNeeded()`。
3. **自动收起定时器的任务取消**：若决策 3 选 A（15 秒自动收起 `PhotoPermissionBanner`），定时任务须挂在 `PhotoFlowCoordinator`（`settingsBannerDismissTask`），在手动关闭、点击「去设置」、新发起拍照或 `stop()` 时立即 `cancel()`，避免旧定时器误关新一次权限提示。
4. **真机测试注意注视门控**：Quickstart 第七节第 1/4/5 条需在人离开画面时语音对话；若当前开启了 003 注视暂停收音且离开画面已超过宽限窗，可在调试面板关闭注视暂停或使用调试面板 `<cmd:photo>` / `<cmd:photoReady>` / `<cmd:photoCancel>` 辅助验证，不要破坏 003 既有的注视门控契约。
5. **Phase 7 边界（Non-Goals）**：不做 Phase 8 多人场景（US6，T049–T050）；不做 T047 Vision 人脸兜底（按 R11/D12 结论跳过）；未获用户真机验收确认前不勾选 `tasks.md`、不 `git commit`、不 `git push`。

### 6. 改动范围表

#### 新增文件
- `App/MiniMate/Photo/PhotoPermissionBanner.swift`（T046）：独立权限拒绝引导横幅视图，封装文案、跳转系统设置回调、关闭按钮与无障碍标签。

#### 修改文件
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowController.swift`
  - 按决策 1 调整 `awaitingReady` 中 C5 校验条件（`isFacePresent` 守卫）；
  - 按决策 2 在 3 处进入 `waitingForFace` 的路径补齐 `.showPrompt("你在哪呀？")`（或 `.showPrompt(nil)`）。
- `App/MiniMate/Photo/PhotoFlowCoordinator.swift`
  - 若决策 3 选 A：维护 `settingsBannerDismissTask` 实现 15 秒自动收起，并在 `dismissSettingsButton()` / 新 `.photo` / `stop()` 时取消。
- `App/MiniMate/Photo/PhotoOverlays.swift`
  - 用 `PhotoPermissionBanner` 替换原内联权限引导胶囊，保持动画与布局一致。
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowControllerTests.swift`
  - 补齐 T045 全部 US5 状态转换、超时、恢复、取消、权限拒绝与中断清理用例。

### 7. 确定性测试矩阵（T045）与验收门禁

#### 自动化测试矩阵
| 用例 | 覆盖场景 | 关键断言 |
|---|---|---|
| `waitingForFaceConfirmedTrueTimeoutAndCancel` | `waitingForFace(confirmed: true)` 超时 & 取消 | 超时 10 s 播 `.giveUp` + `.faceTimeout` + 关预览；取消不补播短句 + `.userCancelled` + 关预览 |
| `readyAfterLeavingFrameWithSpeechEntersWaitingForFace` | Quickstart 7.4（决策 1A） | `awaitingReady` 离开画面后 `userSpeechStarted`（无口型）+ `<cmd:photoReady>` + `assistantSpeechEnded` → `waitingForFace(confirmed: true)` + `.showPrompt("你在哪呀？")` + 离开确认；人脸回来直接进 `countingDown(.three)` |
| `countdownBriefFaceLossUnderToleranceContinues` | `faceLostTolerance` 边界 | 倒数中丢脸 `0.3 s` 后恢复，后续 `tick` 不退回 `waitingForFace`，倒数正常推进 |
| `countdownFaceLossOverToleranceWaitsAndReasksOnReturn` | Quickstart 7.3 | 倒数中丢脸 > `0.5 s` → `waitingForFace(confirmed: false)` + `stopPhrase` + `countdownKeywordListening(false)` + `releaseReplies(.infinity)` + `mouthDetection(false)` + `resumeGestures` + `.showPrompt("你在哪呀？")`；人脸回来进入 `awaitingReady(asks: 1)` 重问 |
| `permissionDeniedNeverEntersConfirmOrPreview` | SC-008 / Quickstart 7.6 | 无论 `facePresence` 为真或假，`.permission(.denied)` 均直接回 `.idle` + `.noPermission` + `.showSettingsButton`，且 **0 次** 发出 `.showPreview(true)` / `.mouthDetection(true)` / `.suspendGestures` / `.playPhrase(.askReady, ...)` |
| `waitingForFaceInterruptedAndMutedCleanup` | PF-6 | `waitingForFace(confirmed: false / true)` 收到 `.muted` / `.interrupted` 成对关闭预览、提示文案与 `avatarCue` 并产出 `.record` |

#### 验收门禁命令
```bash
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit && swift test --filter MMPhotoTests
cd /Users/hzjconan/workspace/mini-mate && xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

#### T048 真机验收清单（`quickstart.md` 第七节 / SC-008）
1. 离开画面后请求拍照 → 播报并显示「你在哪呀」；5 s 后回到画面 → 1 s 内问「准备好了吗」（重复 5 次）。
2. 离开画面后请求拍照且一直不回来 → 10 s 后放弃并播报提示。
3. 倒数中把脸移出画面 → 倒数立即停止并提示「你在哪呀」；回来后重新问「准备好了吗」。
4. 被问「准备好了吗」后离开画面，再说「好了」→ 提示「你在哪呀」，回到画面后直接开始倒数。
5. 被问「准备好了吗」时离开画面并说「不拍了」→ 取消。
6. 系统设置将相册权限改为「无」，请求拍照 → 0 次进入确认环节、播报无权限提示并展示 `PhotoPermissionBanner`「去设置」按钮，点击能跳转系统设置。
