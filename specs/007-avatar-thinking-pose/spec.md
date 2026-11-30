# Feature Specification: 007 — 小瓜 3D 形象 `thinking` 思考姿态升级（手指点下巴 + 静息 `ω` 嘴形）

- **Feature Branch**: `main`（基于 `5c6593e`）
- **Created**: 2026-11-30
- **Status**: Done（已通过 2 轮独立复审、全部自动化门禁与用户验收）
- **Depends On**: `006-avatar-glb-upgrade`（Route 1 原装脸 + 2D 卡通嘴部/闭眼形变基线）、`002-m1-presence`（情绪状态机与 `ActionTag` 契约）

---

## 1. 背景与目标

`006-avatar-glb-upgrade` 将小瓜 3D 形象升级为贴近 2D 原画的 Route 1 资产，但 `thinking`（用户说完话、等待回复的思考态）此前仅表现为微仰视线 + 叠加 `gentle × 0.35` 或 `baseEmotion × 0.65` 的表情权重，缺少标志性的“手指轻点下巴 + 微歪头”动作，且叠加的 `mouthSmile*` / `mouthFrown*` 权重会破坏 Route 1 的静息 `ω` 嘴形。

本需求将 `thinking` 姿态升级为：
1. **右手食指轻点右下方下巴 + 三指自然卷拳 + 微歪头**的 3D 骨架动作（`ActionTag.thinking`，`2.0 s` / `60` 帧）；
2. **`.thinking` 阶段严格保持默认静息 `ω` 嘴形**（清零全部 28 个 `mouth*` / `jaw*` / `tongueOut` 形态键，完整保留上半脸眉眼共情与微仰视线）；
3. **零改动 `RealityKitAvatarRenderer`**，严格守住 RealityKit 骨架动画防飞出铁律与 006 既有全部 8 动作、52 ARKit 形态键和 `< 50,000` 面数预算。

---

## 2. User Stories & Acceptance Criteria

### US1 — 思考态右手食指轻点下巴与微歪头造型（Priority: P1）
作为用户，当我说完话小瓜进入思考状态时，我希望看到小瓜像 2D 设定图一样，右手握成小拳、伸出食指轻点右下方下巴并微微歪头思考，同时保持可爱的默认 `ω` 嘴形。

- **AC-1.1（右手 3 指骨与手型辨识度）**：在 `J_Bip_R_Hand` 下新增 3 根右手变形骨（`J_Bip_R_Thumb` / `J_Bip_R_Index` / `J_Bip_R_Fingers`，骨架 25 → 28 骨，0 增面），`thinking` 峰值帧三指弯曲 `>= 75°`、食指保持伸直 `<= 30°`，与 `shyCover` 形成清晰视觉区分。
- **AC-1.2（贴近下巴且零穿模）**：`thinking` 全过程右手距 `Face` 最小距离 `>= 2.0 mm`，峰值帧食指距下巴区 `<= 18.0 mm`，卫衣下摆手臂权重泄漏 `<= 0.05` 且下摆抬升 `< 25 mm`。
- **AC-1.3（静息 `ω` 嘴形锁定）**：`.thinking` 状态下无论 `baseEmotion` 为 `.neutral`、`.concerned` 或 `.happy`，亦无论存在 `fadingLayers` 淡出残影或残留音频电平，`AvatarPose.expressionWeights` 中全部 28 个嘴/颌/舌键严格为 `0`。
- **AC-1.4（姿态连贯与微歪头保持）**：进入 `.thinking` 边沿触发 `.play(.thinking)`（`2.0 s` 完整抬手 → 微幅呼吸保持 → 自然放手）；若思考超过 `2.0 s` 放手后，由 `thinkingHeadRollRadians = +9°` 继续维持微歪头思考神态；未消费前即离开 `.thinking` 自动清理未消费动作防错播。

### US2 — 调试触发与 `<act:thinking>` 标签协议兼容（Priority: P2）
作为开发者或语音对话用户，我希望在调试面板和云端对话标签协议中也能直接触发 `thinking` 动作。

- **AC-2.1**：`ActionTag.thinking` 纳入 `ActionTag.allCases`，`Persona` 与 `TagParser` 自动支持 `<act:thinking>`，`ActionClipManifest` 与 `AnimationNameMatcher` 精确解析 `"thinking"`。
- **AC-2.2**：`AvatarDebugPanel` 动作列表显示 `思考` 按钮并可随时手动触发预览。

---

## 3. Success Criteria

| 编号 | 指标 | 门禁 | 实测结果 |
|---|---|---|---|
| SC-001 | 总三角面数 & 骨骼数 | `< 50,000` 面，28 骨 | `49,614` 面，28 骨（PASS） |
| SC-002 | 蒙皮完整性与下摆隔离 | `unweighted=0`，`max_inf<=4`，`max_hem_arm_w<=0.05` | `unweighted=0`，`max_inf=4`，`max_hem_arm_w=0.0000`（PASS） |
| SC-003 | `thinking` 防穿模与手型辨识 | `hand_face>=2 mm`，`index_chin<=18 mm`，`fingers>=75°`，`index<=30°`，`hemLift<25 mm` | `hand_face=13.9 mm`，`index_chin=10.4 mm`，`fingers=100.3°`，`index=6.9°`，`hemLift=0.0 mm`（PASS） |
| SC-004 | USDZ 单时间线与体积 | 9 片段 / `388` 帧，`<= 10 MB`，9 张贴图完整 | `388` 帧 / 9 片段，`5.54 MB`，9/9 贴图内嵌（PASS） |
| SC-005 | Swift 6 纯逻辑单测 | 全量通过（含 `ω` 嘴形锁定、未消费清理、9 动作清单） | 227/227 tests（32 suites）全绿（PASS） |
| SC-006 | iOS App 编译验证 | 无签名 iOS Simulator 构建通过 | `** BUILD SUCCEEDED **`（PASS） |
