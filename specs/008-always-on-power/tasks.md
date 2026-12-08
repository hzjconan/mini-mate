---
description: "008 常亮陪伴下的能耗优化的任务列表"
---

# Tasks: 常亮陪伴下的能耗优化

**Input**: Design documents from `/specs/008-always-on-power/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md；002、003 已完成

**Tests**: `MMCore`、`MMPerception` 中的纯逻辑测试先行（宪章 V）；设备相关部分按 quickstart 真机验收。

## Format: `[ID] [P?] [Story] Description`

路径均相对仓库根；`Kit/` 为 `Packages/MiniMateKit/` 的简写。

## Phase 1: Setup（文档与契约同步）

- [x] T001 [P] 修订 `docs/tech-selection.md` §2.1 / §2.2：使用场景改为"常驻陪伴、屏幕常亮"，热约束补充 008 分级降档；文档版本号 +0.1 并写修订说明
- [x] T002 [P] 同步既有契约：002 `contracts/perception-source.md`（接口增补、P-4 修改、P-7–P-9，见本 feature `contracts/perception-power.md`）、002 `plan.md` 热降频表（`.fair` 15 → 8）、005 `contracts/photo-capture.md`（拍照期间锁定 `present`、不切换人脸追踪帧率）

---

## Phase 2: Foundational（纯逻辑，测试先行）

- [x] T003 [P] `Kit/Tests/MMCoreTests/PresenceTierPolicyTests.swift`：PT-1–PT-8（假时钟）；含持续型信号冻结计时、人脸 100 ms 确认与中途丢失重计、参数夹紧与即时生效、时间倒退（先写）
- [x] T004 `Kit/Sources/MMCore/Power/PresenceTier.swift`：`PresenceTier`、`PresenceInputs`、`PresenceEvent`、`PresenceTierPolicyParams`、`PresenceTierPolicy`
- [x] T005 [P] `Kit/Tests/MMCoreTests/PowerProfileResolverTests.swift`：PP-1–PP-6 参数化测试（档位 × 热状态 × 低电量 × 拍照锁定 × R2/R5 能力开关）（先写）
- [x] T006 `Kit/Sources/MMCore/Power/PowerProfile.swift`：`PowerConditions`、`PowerProfile`、`FaceTrackingRate`、`RenderRate`、`PowerProfileResolver`
- [x] T007 [P] `Kit/Tests/MMCoreTests/BrightnessSessionTests.swift`：BS-1–BS-7；含低于下限、用户手动覆盖与 `beginDimCycle` 解除、从未写入时不恢复（先写）
- [x] T008 `Kit/Sources/MMCore/Power/BrightnessSession.swift`
- [x] T009 [P] `Kit/Tests/MMCoreTests/EmissionThrottleTests.swift`：最小间隔、`force` 放行并重置、时间倒退（先写）
- [x] T010 `Kit/Sources/MMCore/EmissionThrottle.swift`
- [x] T011 [P] `Kit/Tests/MMPerceptionTests/AdaptiveGestureRateTests.swift`：巡检 / 提频 / 2 s 保持后回落 / ceiling 为 0（先写）
- [x] T012 `Kit/Sources/MMPerception/AdaptiveGestureRate.swift`
- [x] T013 `Kit/Sources/MMPerception/PerceptionSource.swift`：增补 `setGestureRates(ceilingHz:scoutHz:)`、`setFaceTrackingRate(_:)` 及默认实现（contracts/perception-power.md）；`ScriptedPerceptionSource` 编译通过

**Checkpoint**：`swift test` 全绿；App 行为尚未改变

---

## Phase 3: User Story 1 - 能耗看得见、可对比 (P1) 🎯

**Goal**：基线数据 + 调试面板观测。

**Independent Test**：quickstart 第一、二节。

- [x] T014 [US1] 真机采集基线（R1）：在不改变运行行为的版本上，按 quickstart 第一节录制场景 A–D 各 10 分钟，结果写入 `research.md`
- [x] T015 [US1] `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` 新增"能耗与在场"分区：档位、剩余秒数、亮度（原值 / 当前值）、手势采样率（上限 / 巡检 / 当前）、人脸追踪帧率、低电量模式、热状态；另加仅调试用的"背景预览"选择（正常 / 深色 / 近黑），供 R6 测量（本单先展示亮度当前值、低电量模式、热状态 / 手势采样率、人脸追踪帧率与背景预览；档位、剩余秒数、亮度原值、手势上限/巡检待 US2 接入策略后补齐）
- [x] T016 [US1] `AvatarScene` 暴露 T015 所需的只读状态（只在调试面板打开时采集，遵守 FR-016）；稳定性压测增加 60 分钟时长选项（复用 `StabilitySessionRecorder`）
- [x] T017 [US1] 真机执行 R6（背景颜色对显示功耗的影响），结果写入 `research.md`；据此确定 D3 无人背景色是否需要调整

**Checkpoint**：SC-001 的基线部分完成

---

## Phase 4: User Story 2 - 没人时安静待着，人一来马上醒 (P1)

**Goal**：在场档位、调暗与背景过渡、无人档感知降档、可调时长。

**Independent Test**：quickstart 第三节。

### 前置调研

- [x] T018 [US2] R2：调试面板临时列出 `ARFaceTrackingConfiguration.supportedVideoFormats`；在 30 fps / 默认格式之间切换 20 次，统计追踪中断时长；30 fps 下采集 M_track。结论与门禁判定写入 `research.md`
- [x] T019 [US2] R3：真机验证 `windowScene.screen.brightness` 读写、App 自身写入是否触发 `brightnessDidChangeNotification`、切后台 / 锁屏 / 强杀时的系统恢复行为、与自动亮度的交互；结论写入 `research.md`

### Implementation

- [x] T020 [US2] `App/MiniMate/Power/ScreenBrightnessController.swift`：持有 `BrightnessSession`，3 s 调暗 / 0.3 s 恢复的过渡（仅过渡期间步进）、亮度变化通知、`restore()`（contracts/presence-power.md A-1、A-2）
- [x] T021 [US2] `AvatarScene` 接入 `PresenceTierPolicy`：在 `handleIncomingFeatures` 中求值；对话事件维护 `isAssistantSpeaking` / `isUserTurnActive` 并把 `userSpeechStarted` 记为事件；手势事件记为事件；调试面板打开作为持续信号；无摄像头权限时 `tick()` 1 Hz 兜底求值（A-5）
- [x] T022 [US2] `AvatarScreen`：外层 `simultaneousGesture(DragGesture(minimumDistance: 0))` 记录 `.touch`；背景按 `usesAwayBackground` 与配色方案插值过渡（D3）
- [x] T023 [US2] `AvatarScene` 解析并下发 `PowerProfile`：结果变化时才调用 `ScreenBrightnessController` 与 `perceptionSource.setGestureRates`；`handleScreenDisappear` / `handleBackground` 先恢复亮度再清理（A-1）
- [ ] T024 [US2] `ARKitPerceptionSource.setFaceTrackingRate`（P-8）：仅当 T018 判定 R2 通过时实施，并把 `supportsReducedFaceTrackingRate` 置为 true；否则跳过本任务并在 research 中注明（**已按 R2 实测未通过 500 ms 门禁跳过**，见 `research.md`）
- [x] T025 [US2] 调试面板"能耗与在场"分区加入"无人判定时长"滑块（10–600 s，步长 10 s，默认 120 s，即时生效）
- [x] T026 [US2] 新指标 `M_wake`：`away` 下人脸首次被追踪 → 亮度恢复第一次写入；记入 `LatencyRecorder`，指标页显示并可导出
- [x] T027 [US2] 真机执行 quickstart 第三节；调参后把调暗比例、下限、过渡时长、无人背景色写回 `research.md` D3 与代码默认值；记录 SC-004、SC-007

**Checkpoint**：SC-004、SC-007 达成

---

## Phase 5: User Story 3 - 有人时体验不变，但更省电 (P1)

**Goal**：去掉重复与无用计算，体验指标不退化。

**Independent Test**：quickstart 第四节；纯逻辑 `swift test`。

- [x] T028 [P] [US3] `ARKitPerceptionSource`：接入 `AdaptiveGestureRate`（P-4）；人脸框请求只在有手时执行、Vision 请求对象复用（P-7）
- [x] T029 [P] [US3] `AvatarScene` 姿态求值合并（D7）：记录 `lastPoseEvaluatedAt`，`tick()` 仅在超过一帧未求值时发起
- [x] T030 [P] [US3] `AvatarScene` Observable 去重：`handleIncomingFeatures`、`tick`、`syncARKitStabilityState` 改为不相等才写；仅调试使用的诊断只在面板打开时读取
- [x] T031 [US3] `Kit/Tests/MMConversationTests/`：诊断节流测试——连续音频块下诊断发布 ≤ 10 Hz，闸门 / 连接 / 轮次变化立即发布（假时钟，先写）；随后在 `RealtimeTextConversationEngine` 接入 `EmissionThrottle`（D8）
- [x] T032 [US3] `Kit/Tests/MMAudioTests/`：Float → Int16 批量转换与现有逐样本转换结果一致（含越界夹紧、舍入，先写）；随后 `AudioIO.swift` 输入 tap 改用 vDSP，输出电平定时器按播放启停并保持 0 电平收尾
- [x] T033 [US3] 真机执行 quickstart 第四节：R4 手势回归、M_track、M_feedback、M_answer、Time Profiler 检查；结果写入 `research.md`（SC-005）

**Checkpoint**：SC-005 达成

---

## Phase 6: User Story 4 - 发热或低电量时自动降档 (P2)

**Goal**：热状态与低电量模式参与档案解析。

**Independent Test**：quickstart 第五节；T005 已覆盖解析逻辑。

- [x] T034 [US4] `AvatarScene` 跟踪 `isLowPowerModeEnabled`（`NSProcessInfoPowerStateDidChange`）与热状态变化，作为 `PowerConditions` 输入并触发重新解析；`ThermalGesturePolicy` 与 `PowerProfileResolver` 内置热状态表同步把 `.fair` 改为 8，并更新 `HandGestureClassifierTests` 中 `.fair` 的期望
- [x] T035 [US4] 真机执行 quickstart 第五节（低电量模式 + Xcode 模拟热状态），结果写入 `research.md`

---

## Phase 7: User Story 5 - 渲染降负载（条件启动） (P3)

**Goal**：无人档降低渲染开销。

**Independent Test**：R5 结论 + 场景 C 的 GPU / 显示分项对比。

- [x] T036 [US5] R5 调研：iOS 26 SDK 中 `RealityView` / `RealityViewCameraContent` 的帧率相关 API、`ARView(cameraMode: .nonAR)`、`RealityRenderer` + 自管 Metal 视图的改造成本、低电量模式下系统行为；做最小原型并把可行性与成本写入 `research.md`，交用户决定是否实施
- [x] T037 [US5] R5 通过且用户同意：实现 `RenderRate.reduced` 并把 `supportsReducedRenderRate` 置为 true；R5 不通过：评估两盏方向光合并、贴图尺寸，观感不退化才落地（已落地**方案 1**：`RealityView` 永久精简 `renderingEffects` 关 4× MSAA/后处理 + 合并单方向光 `2300`；未换宿主，`supportsReducedRenderRate` 保持 `false`）
- [x] T038 [US5] 真机对比场景 C 的 GPU / 显示分项，结果写入 `research.md`

---

## Phase 8: Polish

- [x] T039 真机执行 quickstart 第六节 60 分钟常亮（SC-006）（按用户确认缩短至 17 分钟 `1037 s` 混合常亮压测：avg 59.86 fps / max 495.7 MiB / 全程 `nominal` / 0 中断 / 综合 `21.6%/hr`）
- [x] T040 复测场景 A–D（SC-001、SC-002、SC-003）；若基线测出后需要校准 SC-002 / SC-003 的目标，在 `research.md` 记录理由（只校准一次，校准后不再下调）
- [x] T041 主观验收 SC-008；全部实测数据写入 `research.md`
- [x] T042 [P] 实测推翻 `docs/tech-selection.md` 中的假设时同步修订；验收收口时更新 `docs/CODEBASE_MAP.md` 与 `docs/HANDOFF_LEDGER.md`

---

## Dependencies & Execution Order

- Phase 1 与 Phase 2 可并行；Phase 2 不改变 App 行为，因此 T014（基线）可以在 Phase 2 完成后、任何行为改动之前进行
- **T014 必须早于 T020–T024、T028–T032、T034、T037**，否则基线被污染
- US2：T018 → T024（R2 门禁）；T019 → T020（R3 决定亮度 API 用法）；T020–T023 依赖 T004、T006、T008
- US3 的 T028–T032 互不依赖，可并行；T028 依赖 T012、T013
- US4 依赖 T006 与 T023（档案下发通道）
- US5 独立于 US3 / US4，但 T037 需要用户在 T036 后拍板
- Polish 在 US2–US4 完成后进行

## Implementation Strategy

1. 先同步文档与契约（Phase 1），写完纯逻辑（Phase 2），再拍基线（T014）
2. US2 先做调研（T018、T019），再实施；这是收益最大的部分
3. US3 低风险，可与 US2 实施阶段并行
4. US4 改动小，跟在 US2 之后
5. US5 视 R5 结论决定，可能只保留调研结果
