# Contract: 在场档位、能耗档案与亮度会话

**Module**: `MMCore` | **Feature**: `008-always-on-power`

类型定义见 [data-model.md](../data-model.md)。

## PresenceTierPolicy

| 编号 | 约定 |
|---|---|
| PT-1 | 初始档位为 `present`，`lastPresentAt` 在第一次 `update` / `record` 时设为当前时间 |
| PT-2 | `present` 下，任一持续型信号为 true（人脸、助手说话、用户轮次、调试面板、拍照流程）或收到任一 `PresenceEvent`，都把 `lastPresentAt` 刷新为当前时间 |
| PT-3 | `present` 下，`time - lastPresentAt >= awayAfter` 时切换到 `away` |
| PT-4 | `away` 下，`touch`、`gesture`、`userSpeechStarted` 立即切回 `present` 并刷新 `lastPresentAt` |
| PT-5 | `away` 下，人脸需从第一次 `isFaceTracked == true` 起连续追踪 ≥ `faceConfirmDuration` 才切回 `present`；中途丢失则重新计时 |
| PT-6 | `away` 下，除人脸外的持续型信号（助手说话、用户轮次、调试面板、拍照流程）变为 true 时立即切回 `present`（正常情况下这些信号存在时不会进入 `away`，此条处理边界时序） |
| PT-7 | 时间倒退或非有限时间戳时忽略本次输入，档位不变 |
| PT-8 | 修改 `params.awayAfter` 立即生效：若新阈值已被超过，下一次 `update` 即进入 `away`；不会因修改参数而直接离开 `away` |

`remainingUntilAway(at:)`：`present` 且无持续型信号冻结时返回 `max(0, awayAfter - (time - lastPresentAt))`；否则返回 nil。

## PowerProfileResolver

输入 `PowerConditions`，输出 `PowerProfile`。所有上限取最小值。

| 编号 | 约定 |
|---|---|
| PP-1 | 档位上限：`present` → 手势上限 15、巡检 3 Hz；`away` → 手势上限 2、巡检 2 Hz |
| PP-2 | 热状态上限沿用修改后的 `ThermalGesturePolicy`：`.nominal` 15、`.fair` 8、`.serious` 5、`.critical` 0 |
| PP-3 | 低电量模式：手势上限 ≤ 5、巡检 ≤ 2 Hz |
| PP-4 | `gestureCeilingHz = min(configuredGestureHz 夹紧到 0...15, PP-1, PP-2, PP-3)`；`gestureScoutHz = min(PP-1 巡检, PP-3 巡检, gestureCeilingHz)` |
| PP-5 | `faceTrackingRate = .reduced`，当且仅当 `supportsReducedFaceTrackingRate` 且 `!isPhotoFlowLocked` 且（`tier == .away` 或 热状态 ≥ `.serious` 或 低电量模式）；否则 `.full` |
| PP-6 | `isDisplayDimmed = usesAwayBackground = (tier == .away)`；`renderRate = .reduced` 当且仅当 `supportsReducedRenderRate` 且 `tier == .away`；`isPhotoFlowLocked` 时调用方须已把档位强制为 `present`（PT-6） |

## BrightnessSession

| 编号 | 约定 |
|---|---|
| BS-1 | `target(dimmed: true)` = `clamp(userBrightness × dimRatio, dimFloor, userBrightness)`；`userBrightness < dimFloor` 时返回 `userBrightness`（不调暗也不调亮） |
| BS-2 | `target(dimmed: false)` 只在 App 曾写过亮度时返回 `userBrightness`，否则返回 nil（从未改过就不写） |
| BS-3 | `isSuspendedByUser == true` 时 `target` 恒为 nil |
| BS-4 | `observeSystemBrightness(v)`：`lastAppliedBrightness == nil` 时直接更新 `userBrightness = v`；否则 `abs(v - lastApplied) > overrideTolerance` 时视为用户手动修改：`userBrightness = v`、`isSuspendedByUser = true`、`lastAppliedBrightness = nil` |
| BS-5 | `beginDimCycle()` 清除 `isSuspendedByUser` |
| BS-6 | `restoreValue()`：`lastAppliedBrightness != nil` 时返回 `userBrightness`，否则 nil |
| BS-7 | 所有输入夹紧到 `0...1`，非有限值忽略 |

## App 侧约定

| 编号 | 约定 |
|---|---|
| A-1 | 形象页可见且场景处于前台时才会调暗；`handleScreenDisappear`、`handleBackground` 必须先写回 `restoreValue()`，再执行其他清理 |
| A-2 | 亮度过渡只在过渡期间运行定时步进（≤ 30 Hz），过渡结束即停止，不常驻定时器 |
| A-3 | 档位变化只影响亮度、背景与 `PowerProfile`，不向情绪状态机注入事件、不直接改变 `AvatarPose`（宪章 I） |
| A-4 | `isIdleTimerDisabled` 的成对维护保持不变；任何档位下屏幕都不熄灭 |
| A-5 | 档位在每个感知帧与每次瞬时事件时求值；感知不可用（无摄像头权限）时由 `tick()` 以 ≤ 1 Hz 求值兜底 |
