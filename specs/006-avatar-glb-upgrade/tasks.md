# Tasks: 006 — 小瓜 3D 形象升级（GLB 原装脸 + 2D 卡通嘴部/闭眼形变）

- **Spec**: [`spec.md`](./spec.md)
- **Plan**: [`plan.md`](./plan.md)
- **Status**: All Tasks Done（2026-11-30 视觉与 37 项自动化门禁全部通过）

---

## Phase 1：基础骨架、蒙皮与 A/B 对比管线（US1 / US3）

- [x] **T001** 实现 `Assets/avatar/auto-build/scripts/glb_ab_common.py`：GLB 焊点去重、25 骨 Q 版骨架、胶囊 + 拉普拉斯 Top-4 权重（含卫衣下摆 `arm_sep_x` 零泄漏锁）、8 动作关键帧与 Cycles CPU 灯光
- [x] **T002** 实现 `Assets/avatar/auto-build/scripts/build_glb_route1.py` 初版（原装脸拆分 + 52 ARKit 程序化形态键）与 `build_glb_route2.py`（VRoid 脸移植对照）
- [x] **T003** 实现 `Assets/avatar/auto-build/scripts/export_glb_ab.py`（单时间线 UsdSkel 导出、贴图相对化打包与材质白名单）
- [x] **T004** 实现 `Assets/avatar/auto-build/scripts/validate_glb_ab.py`（37 项自动化硬门禁与 `validation-glb-ab.md` 报告生成）与 `render_glb_ab.py`（同屏对比页 `review.html`）
- [x] **T005** 完成 A/B 同屏对比审阅并采纳**方案 1**（首轮 3 轮独立复审通过并提交 `e8886d1`）

## Phase 2：方案 1 动作、2D 嘴部与闭眼/Wink 精修（US2 / US3）

- [x] **T006** 修正 `glb_ab_common.py` 中 `wave` 挥手动作：掌心朝向屏幕（`-Y`）且小臂自然上抬，并核查 `HeartEffect.swift` 确认真机比心爱心特效自动兼容
- [x] **T007** 在 `build_glb_route1.py` 实现 2D 卡通嘴部挂件体系：背部轻度减面保预算、嘴部凹槽平滑、BaseColor + Normal 双图逐三角面 UV 精准修复、`omega_ribbon` + `open_mouth_disc` 挂件与 52 键联动（保留开口说话能力）
- [x] **T008** 精修 `happy`（消除 D 型嘴两侧残余 `ω` 黑线、微抬上眼睑使眼型更圆）与 `mouthPucker`（改为极小抿嘴圆口）
- [x] **T009** 精修 `eyeBlinkLeft/Right` 与 `playful` wink：移除纯色椭圆肤色贴片消除色差，改用原生上眼皮平滑下拉 + 眼下肌肉上提（自然中眼位 `+5 px`）+ 窄幅暖棕色 `EyelidLash` 封边与局部零翻转保护，实现 `playful` / `eyeBlinkLeft` / `eyeBlinkBoth` 100% 闭合且纤细自然
- [x] **T010** 核查高清版 vs 轻量版 GLB 原生右眼差异并归档至 [`docs/issues/002-glb-lite-right-eye-baking-artifact.md`](../../docs/issues/002-glb-lite-right-eye-baking-artifact.md)

## Phase 3：全量校验与 SDD 文档补齐

- [x] **T011** 全量重构建、导出并运行 `validate_glb_ab.py -- --route all`（37/37 PASS：方案 1 `49,614` tris、`5.51 MB`、`flipped={}`、`max_hem_arm_w=0.0000`；方案 2 `46,780` tris、`10.57 MB`）与 `render_glb_ab.py -- --route route1`，用户确认视觉验收通过
- [x] **T012** 补齐 `specs/006-avatar-glb-upgrade/` 完整 SDD 文档（`spec.md`、`plan.md`、`research.md`、`quickstart.md`、`tasks.md`）并同步 `specs/README.md` 与项目台账
