# Implementation Plan: 常亮陪伴下的能耗优化

**Branch**: `008-always-on-power` | **Date**: 2026-12-06 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/008-always-on-power/spec.md`

## Summary

屏幕保持常亮，按"有没有人"分两档运行：

1. **先量**：用 Instruments Power Profiler 采集 4 个固定场景的基线，调试面板新增"能耗与在场"分区。
2. **无人档**：2 分钟（调试滑块 10 s – 10 min）没有任何在场信号后，亮度平滑调暗、背景变深、手势降到 2 Hz；R2 通过时人脸追踪降到 30 fps。人脸、触摸、手势、人声任一出现立即恢复。
3. **在场档**：手势按需提频（无手 3 Hz 巡检，有手升到 12 Hz），人脸框只在有手时检测；合并重复的姿态求值；Observable 去重；对话诊断节流到 10 Hz；输出电平定时器只在播放时运行。
4. **降档**：热状态与低电量模式参与能耗档案解析，取最保守值。
5. **渲染**（条件启动）：R5 找到可行的降帧方案才实施；否则只做灯光与素材降负载。

纯逻辑（档位策略、能耗档案、亮度会话、自适应手势频率、节流器）全部放在 Package 中先写测试；亮度、ARKit 格式切换、背景过渡按 quickstart 真机验收。

## Technical Context

**Language/Version**：Swift 6（严格并发）

**Primary Dependencies**：UIKit（`UIScreen.brightness` 经 `windowScene.screen`、`brightnessDidChangeNotification`）、Foundation（`ProcessInfo.isLowPowerModeEnabled`、`NSProcessInfoPowerStateDidChange`、`thermalState`）、ARKit（`ARFaceTrackingConfiguration.supportedVideoFormats`）、Vision、Accelerate（vDSP 批量转换）、SwiftUI；度量工具：Instruments Power Profiler（iOS 26+）

**Storage**：无持久化；"无人判定时长"与其他调试滑块一致，只存在内存

**Testing**：Swift Testing——`PresenceTierPolicy`、`PowerProfileResolver`、`BrightnessSession`、`EmissionThrottle`、`AdaptiveGestureRate`、修改后的 `ThermalGesturePolicy`；真机按 quickstart 验收

**Target Platform**：iOS 26+

**Project Type**：mobile-app

**Performance Goals**：无人档系统功耗比基线降低 ≥ 40%，在场档降低 ≥ 15%（基线测出后校准一次）；`M_wake` p50 < 300 ms、p90 < 500 ms；002 / 003 指标回归不劣于现有实测值的 110%

**Constraints**：屏幕不熄灭；不改变感知本地性与收音闸门；不新增第三方依赖；不新增 `AvatarStateKind`

**Scale/Scope**：2 个档位、4 个基线场景、1 个新调试分区、1 个新指标

## Constitution Check

| 原则 | 结论 |
|---|---|
| I. 陪伴而非镜像 | ✅ 档位只影响亮度、背景与感知 / 渲染负载，不向状态机注入事件，也不直接改 `AvatarPose`（presence-power.md A-3）；待机微动作在所有档位持续 |
| II. 感知在本地 | ✅ 不新增任何网络路径；降档只减少端侧计算 |
| III. 度量先于假设 | ✅ R1 基线是第一个任务；R2（ARKit 30 fps）、R3（亮度 API）、R5（渲染降帧）均在依赖它们的任务之前验证，且有不通过时的退路；成功标准以 p50 / p90 与功耗对比验收 |
| IV. 可替换边界 | ✅ 感知能耗控制以 `PerceptionSource` 协议增补暴露（带默认实现，`ScriptedPerceptionSource` 不受影响）；没有为不存在的第二种实现建立新协议 |
| V. 纯逻辑可测 | ✅ 档位、档案解析、亮度会话、自适应频率、节流器在 Package 中先写测试 |
| VI. 简单优先 | ✅ 只用系统框架；两档而不是三档；渲染降帧有调研门禁，不盲目改造渲染宿主 |
| VII. 隐私与密钥 | ✅ 收音闸门与静音不变；人声只作为在场信号的布尔输入，不新增任何音频上传 |

无违反项。

## Project Structure

### Documentation (this feature)

```text
specs/008-always-on-power/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── presence-power.md    # PresenceTierPolicy、PowerProfileResolver、BrightnessSession、App 侧约定
│   └── perception-power.md  # 对 002 PerceptionSource 的增补
└── tasks.md
```

### Source Code

```text
Packages/MiniMateKit/Sources/
├── MMCore/
│   ├── Power/PresenceTier.swift            # PresenceTier、PresenceInputs、PresenceEvent、PresenceTierPolicy
│   ├── Power/PowerProfile.swift            # PowerConditions、PowerProfile、FaceTrackingRate、RenderRate、PowerProfileResolver
│   ├── Power/BrightnessSession.swift
│   └── EmissionThrottle.swift
├── MMPerception/
│   ├── PerceptionSource.swift              # 增补 setGestureRates / setFaceTrackingRate（带默认实现）
│   ├── AdaptiveGestureRate.swift           # 新增
│   ├── ThermalGesturePolicy.swift          # .fair 15 → 8
│   └── ARKitPerceptionSource.swift         # 自适应频率、人脸框门控、请求复用、视频格式切换（R2 通过后）
├── MMAudio/AudioIO.swift                   # 输出电平定时器按播放启停；vDSP 转换
└── MMConversation/RealtimeTextConversationEngine.swift  # 诊断节流

Packages/MiniMateKit/Tests/
├── MMCoreTests/PresenceTierPolicyTests.swift
├── MMCoreTests/PowerProfileResolverTests.swift
├── MMCoreTests/BrightnessSessionTests.swift
├── MMCoreTests/EmissionThrottleTests.swift
├── MMPerceptionTests/AdaptiveGestureRateTests.swift
└── MMPerceptionTests/ThermalGesturePolicyTests.swift   # 更新 .fair 期望

App/MiniMate/
├── Power/ScreenBrightnessController.swift  # 新增（iOS only）
├── Screens/AvatarScreen.swift              # 档位求值、亮度 / 背景、触摸信号、姿态求值合并、Observable 去重
└── Screens/Debug/AvatarDebugPanel.swift    # "能耗与在场"分区 + 无人判定时长滑块 + M_wake
```

**Structure Decision**：沿用单 Package 多 target。档位与档案类型放在 `MMCore`，因为 `MMPerception`（手势频率）与 App 都要用；亮度控制器依赖 UIKit，放在 App。

## 关键设计

### 数据流

```
ARSession (60/30 Hz) ─▶ PerceptionFeatures ─┬─▶ EmotionStateMachine（不变）
                                            └─▶ PresenceTierPolicy.update(inputs)
触摸 / 手势 / userSpeechStarted ─────────────────▶ PresenceTierPolicy.record(event)
对话事件（助手说话、轮次） ──▶ PresenceInputs
                                                   │ tier
thermalState / LowPowerMode / photoLock ─▶ PowerProfileResolver.resolve ─▶ PowerProfile
                                                   │
             ┌─────────────────────────────────────┼──────────────────────────────┐
             ▼                                     ▼                              ▼
 ScreenBrightnessController            PerceptionSource                 AvatarScreen 背景
 （BrightnessSession，过渡动画）  setGestureRates / setFaceTrackingRate     （插值过渡）
```

- `PowerProfile` 只在输入变化时重新解析；结果与上次相同则不下发（避免重复 `session.run`）。
- 档位求值放在 `handleIncomingFeatures` 内（感知帧频率），开销是几次比较；无摄像头权限时由 `tick()` 以 1 Hz 兜底（A-5）。

### 触摸信号

在 `RealityView` 外层加 `simultaneousGesture(DragGesture(minimumDistance: 0))`，`onChanged` 首次触发时记录 `.touch`；不拦截按钮与调试面板入口。

### 亮度与背景

- 进入形象页（`startPerception` 成功且场景前台）时创建 `BrightnessSession(userBrightness: 当前亮度)`；`away` 时 `beginDimCycle()` 并以 3 s 过渡到 `target(dimmed: true)`，`present` 时以 0.3 s 过渡回 `target(dimmed: false)`。
- 过渡用一个 `@MainActor` Task 以约 30 Hz 步进，每次写入后调用 `didApply`；结束即退出（A-2）。
- 订阅 `UIScreen.brightnessDidChangeNotification`，交给 `observeSystemBrightness`；R3 确认 App 自身写入是否会触发该通知，若会，则依靠 `overrideTolerance` 区分。
- 背景色：`AvatarScreen.body` 的 `.background` 按 `usesAwayBackground` 在两组颜色之间用 `withAnimation(.linear(duration:))` 过渡，时长与亮度一致。

### 手势与 Vision

- `ARKitPerceptionSource.MutableState` 新增 `AdaptiveGestureRate`；`handleFrame` 中的调度间隔改为 `1 / adaptive.effectiveRate(at:)`，再与热状态上限取 min。
- Vision 闭包内：先 `perform([handRequest])`；`results` 非空时再 `perform([faceRequest])`（同一个 handler）。两个请求对象作为 `gestureQueue` 专属的实例属性复用。
- 检测结果回写时调用 `adaptive.observeHands(count:at:)`。

### ARKit 帧率（R2 通过后）

- `setFaceTrackingRate` 在 `sessionQueue` 上比较当前偏好，变化时从 `ARFaceTrackingConfiguration.supportedVideoFormats` 选 `framesPerSecond == 30` 的格式（`.reduced`）或默认格式（`.full`），`session.run(config)`（不带 `.resetTracking`，以 R2 实测为准）。
- 运行中只在档位 / 热 / 低电量变化时切换，频率很低。

### 姿态求值合并（D7）

- `AvatarScene` 记录 `lastPoseEvaluatedAt`；感知循环求值后更新。
- `tick()` 只在 `now - lastPoseEvaluatedAt > 1/60 s` 且 `poseTask == nil` 时创建求值 Task。

### Observable 去重

- `handleIncomingFeatures`、`tick`、`syncARKitStabilityState` 中所有赋值改为"不相等才写"。
- `lastGestureDiagnostics`、`detectedHandCount` 等只在 `isDebugPanelPresented` 时读取 ARKit 源。

### 对话诊断节流（D8）

- `RealtimeTextConversationEngine` 持有 `EmissionThrottle(minimumInterval: 0.1)`；`emitCurrentDiagnostics(force:)` 默认走节流，闸门 / 连接 / 轮次状态变化的调用点传 `force: true`。

### 音频

- 输出电平定时器：`enqueue` 时若未运行则启动；`sampleAndEmitOutputLevel` 发出最后一次 0 电平后停止。保持现有 0 电平收尾语义。
- 输入 tap：`vDSP.clip` + `vDSP.multiply` + `vDSP.convertElements(of:to:rounding:)` 批量转换 Float → Int16。

### 渲染（US5，R5 门禁）

- R5 通过：按调研方案实现 `RenderRate.reduced`，并把 `supportsReducedRenderRate` 设为 true。
- R5 不通过：评估两盏方向光合并为一盏的观感、贴图尺寸，结论写入 research；不改渲染宿主。

## 对既有契约的修改

| 契约 | 修改 | 时间点 |
|---|---|---|
| 002 `contracts/perception-source.md` | 接口增补 `setGestureRates` / `setFaceTrackingRate`；P-4 改为自适应；新增 P-7–P-9 | plan 定稿后、代码开工前（T003） |
| 002 `plan.md` 热降频 | `.fair` 手势上限 15 → 8 | 同上 |
| 005 `contracts/photo-capture.md` | 注明拍照流程期间 App 锁定 `present` 且不切换人脸追踪帧率 | 同上 |
| `docs/tech-selection.md` §2.1 / §2.2 | "单次几分钟、耗电不做专门设计"改为"常驻陪伴、屏幕常亮"；热约束补充 008 的分级降档 | 同上；实测后再回写数据 |

## 风险

| 风险 | 影响 | 应对 |
|---|---|---|
| 参考设备没有 30 fps 人脸追踪格式，或切换中断过长 | 无人档省电幅度变小 | R2 门禁；不通过时人脸追踪保持 60 fps，其余照做 |
| 系统亮度在强杀后不恢复 | 用户屏幕停在暗值 | R3 实测；只能依赖系统行为，记录到 research 与 quickstart |
| 按需提频导致挥手漏检 | SC-005 回退 | R4；必要时提高巡检频率或缩短提频后的分类保持时长 |
| 背景变深后形象观感变差（PBR 材质在深底上偏暗） | 主观验收不过 | 无人背景颜色作为真机调参项；仅在无人档使用 |
| 档位抖动（人脸时有时无） | 亮度反复变化 | 进入 `away` 需 120 s 无信号，且恢复只看 ≥ 100 ms 持续人脸 |

## Complexity Tracking

无。
