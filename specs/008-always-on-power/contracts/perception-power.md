# Contract: 感知能耗控制（对 002 `PerceptionSource` 的增补）

**Module**: `MMPerception` | **Feature**: `008-always-on-power`

本文件修改 `specs/002-m1-presence/contracts/perception-source.md`。plan 定稿后、代码开工前，把下列变更同步回 002 契约（tasks T003）。

## 接口增补

```swift
public protocol PerceptionSource: Sendable {
    // 既有成员不变 …
    func setGestureRate(_ hz: Double)

    /// 008：设置手势检测的上限频率与巡检频率（均夹紧到 0...15，scout ≤ ceiling）。
    func setGestureRates(ceilingHz: Double, scoutHz: Double)

    /// 008：设置人脸追踪帧率偏好；实现不支持时忽略。
    func setFaceTrackingRate(_ rate: FaceTrackingRate)
}

public extension PerceptionSource {
    func setGestureRates(ceilingHz: Double, scoutHz: Double) { setGestureRate(ceilingHz) }
    func setFaceTrackingRate(_ rate: FaceTrackingRate) {}
}
```

- `setGestureRate(_ hz)` 保留，语义等价于 `setGestureRates(ceilingHz: hz, scoutHz: hz)`（关闭自适应）。005 在口型检测期间调用 `setGestureRate(0)` 的约定不变。
- `ScriptedPerceptionSource` 使用默认实现。

## 行为约定变更

| 编号 | 原约定 | 新约定 |
|---|---|---|
| P-4 | 手势检测频率默认 12 Hz，范围 0（关闭）– 15 Hz | 上限默认 12 Hz，范围 0–15 Hz；未检测到手时以巡检频率运行，检测到手后升到上限并保持到最后一次见到手之后 2 s（`AdaptiveGestureRate`）；实际频率再与热状态上限取 min |
| P-7（新增） | — | 人脸框检测只在同一帧检测到手时执行；Vision 请求对象复用 |
| P-8（新增） | — | `setFaceTrackingRate(.reduced)` 时选用 `supportedVideoFormats` 中 30 fps 的格式重新运行 session（不带 `.resetTracking`，R2 确定最终选项）；没有该格式时保持默认。切换造成的追踪中断须 ≤ 500 ms（R2 门禁），远短于状态机 3 s 的离开阈值，因此不会触发"离开 / 回来"反应；同一偏好重复设置时不重新运行 session |
| P-9（新增） | — | 005 `PhotoCaptureSource` 的调用方在拍照流程期间必须保证不调用 `setFaceTrackingRate`（由 App 通过 `isPhotoFlowLocked` 保证，presence-power.md PP-5 / PP-6） |

## 验证

- `AdaptiveGestureRate`、修改后的 `ThermalGesturePolicy` 为纯逻辑，先写测试。
- P-7 / P-8 依赖设备，按 quickstart 第三、四节真机验证；P-8 只在 research R2 通过后实施。
