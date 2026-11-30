# Feature Specification: 006 — 小瓜 3D 形象升级（GLB 原装脸 + 2D 卡通嘴部/闭眼形变）

- **Feature Branch**: `feat/avatar-glb-ab-compare`
- **Created**: 2026-11-29
- **Completed**: 2026-11-30
- **Status**: Done（已通过视觉验收与 37 项自动化校验；待在 `main` 集成真机验证）
- **Depends On**: `002-m1-presence`（100% 沿用既有 52 个 ARKit 形态键命名、8 个 `ActionTag` 动作清单与 RealityKit 渲染契约）

---

## 1. 背景与目标

`002-m1-presence` Phase 1 使用 VRoid 基础素体 + 风格化配件生成了初版 `minimate.usdz`，但与 2D 设定稿（`Assets/avatar/reference/three-view.jpg`、`expression-sheet.jpg`）相比，头身比、脸型、发型与卫衣质感仍有差距。

本需求基于用户提供的 AI 生成 Q 版 3D 素体 `mini-mate-avatar-lite.glb`（49,944 tris，2048² 贴图），通过 A/B 两条自动化构建方案对比，最终选定并打磨**方案 1（保留 GLB 原装脸 + 程序化 52 ARKit 形态键 + 2D 卡通风 3D 嘴部/闭眼挂件 + 25 骨 Q 版骨架与 8 动作）**，在**零改动 Swift 渲染契约**的前提下将小瓜形象升级至高度贴近 2D 原画，并保留完整的口型说话、8 表情与 8 动作表现。

> **范围边界**：新增 `thinking`（手指点下巴）动作涉及扩展 `ActionTag` 枚举与状态机调度，已明确拆分为后续独立需求，待切回 `main` 后再讨论排期，不在本 spec 范围内。

---

## 2. User Stories & Acceptance Criteria

### US1 — 形象 A/B 对比与方案选型（Priority: P1）
作为开发者/产品负责人，我希望同时看到**方案 1（保留 GLB 原装脸）**与**方案 2（GLB 身体 + 移植 VRoid 脸）**在统一灯光机位下的三视图、8 表情、9 项 ARKit 冒烟与 8 动作三帧对比页，以便直观选型且不破坏既有 Phase 1 资产。

- **AC-1.1**：在隔离脚本与输出路径下分别产出 `minimate_glb_route1.{usdz,actions.json}` 与 `minimate_glb_route2.{usdz,actions.json}`，零修改既有 Phase 0/1 脚本与 `App/MiniMate/Resources/Avatar/minimate.usdz`。
- **AC-1.2**：自动生成同屏对比页 `renders/glb-ab/review.html`，覆盖模型三视图、脸部特写、3/4 接缝、8 表情、9 项 ARKit 冒烟、8 动作 × 3 帧及 USDZ 回读预览。
- **结果**：用户审阅对比页后明确采纳**方案 1**。

### US2 — 方案 1 表情与口型还原（Priority: P1）
作为用户，我希望小瓜在静止时保持 2D 原画的 `ω` 嘴形，同时在开心、惊讶、难过、嘟嘴、开口说话（`jawOpen`）与眨眼/wink 时呈现自然贴近原画的 2D 卡通表情，不出现脸部凹陷、贴片色差或穿模。

- **AC-2.1（嘴部 2D 化与口型保留）**：
  - 静止态（`neutral`）呈现干净清晰的 `ω` 嘴形，原 GLB 静态 `ω` 凹槽与贴图已擦除平整；
  - `happy` 与 `playful` 呈现干净的 D 型开心嘴，嘴角两侧无残留 `ω` 黑线；
  - `surprised` 与 `jawOpen`（说话口型）平滑浮出珊瑚粉口腔 + 舌头，无向脸内凹陷感；
  - `sad` / `mouthFrown` 嘴线反转为委屈弧 `︵`；
  - `mouthPucker`（嘟嘴）呈现极小尺寸的抿嘴圆口。
- **AC-2.2（自然眨眼与单眼 Wink）**：
  - 不使用纯色椭圆肤色贴片（零色差、零边缘阴影环）；
  - 闭眼/wink 时上眼皮自身原生皮肤下拉、下眼睑与眼下肌肉自然上提（汇合线位于眼眶中下偏上自然位置），配合窄幅暖棕色睫毛封边；
  - `playful`（`eyeBlinkLeft = 0.9` + `cheekSquintLeft = 0.35`）、`eyeBlinkLeft` 与 `eyeBlinkBoth` 均完全闭合且线条纤细自然。

### US3 — Q 版骨骼、蒙皮与 8 动作验收（Priority: P1）
作为用户，我希望小瓜的 8 个既有动作（`nod`、`wave`、`spin`、`heart`、`shyCover`、`leanBack`、`lookAround`、`notice`）在 Q 版短手短腿比例下自然流畅，且不发生卫衣下摆拉扯或明显穿模。

- **AC-3.1**：`wave` 挥手时掌心朝向屏幕（`-Y`），小臂自然上抬；
- **AC-3.2**：`heart` 双手放胸前比心姿态自然，真机运行时由既有 `HeartEffect.swift` 叠加粉色爱心粒子（不破坏现有特效契约）；
- **AC-3.3**：卫衣下摆区域零手臂骨骼权重泄漏（`max_hem_arm_w <= 0.05`），挥手/抬臂时下摆抬升 `< 25 mm`；
- **AC-3.4**：25 根骨骼命名与 `Head` / `Neck` 轴向与 Phase 1 对齐（点积 `> 0.99`），确保 `RealityKitAvatarRenderer` 视线追踪与头部旋转直接兼容。

---

## 3. Success Criteria

| 编号 | 指标 | 门禁 | 实测结果（方案 1） |
|---|---|---|---|
| SC-001 | 总三角面数 | `< 50,000` | `49,614`（PASS） |
| SC-002 | ARKit 52 形态键完整性 | 52/52 齐全、0 死键 | `52/52`，0 死键（PASS） |
| SC-003 | 拆分边界位移 & 三角面翻转 | 边界 `< 1e-5 m`，翻转 `= 0` | `0.00e+00 m`，`flipped={}`（PASS） |
| SC-004 | USDZ 体积与贴图自包含 | `<= 10 MB`，贴图 `<= 2048²`，0 缺失 | `5.51 MB`，9 张贴图 100% 内嵌（PASS） |
| SC-005 | 8 动作单时间线与蒙皮约束 | 326 帧 / 8 片段、每顶点 `<= 4` 骨、下摆无泄漏 | `max_inf=4`，`max_hem_arm_w=0.0000`，`hemLift=0.0 mm`（PASS） |
| SC-006 | 自动化校验总览 | 方案 1 + 方案 2 全部硬校验 PASS | 37/37 PASS（`GLB_AB_VALIDATION_OK`） |

---

## 4. 已知局限与后续跟踪

- **轻量版 GLB 右眼上游烘焙瑕疵**：`mini-mate-avatar-lite.glb` 原生贴图右眼睫毛偏厚且上方自带一条浅褐色折痕（高清 62 MB 原模无此问题），已归档至 [`docs/issues/002-glb-lite-right-eye-baking-artifact.md`](../../docs/issues/002-glb-lite-right-eye-baking-artifact.md)，待后续择机基于高清源定制减面修复。
