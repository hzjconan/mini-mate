# Research & Verification Log: 006 — 小瓜 3D 形象升级

## 1. A/B 路线实测对比结论

| 维度 | 方案 1（保留 GLB 原装脸 + 2D 挂件） | 方案 2（GLB 身体 + VRoid 脸） | 结论 |
|---|---|---|---|
| 2D 原画还原度 | 极高（保留完整大眼、腮红与 Q 版婴儿肥轮廓） | 脸型偏瘦长、接缝过渡略显生硬 | **采纳方案 1** |
| 总三角面数 | `49,614`（`< 50,000`） | `46,780`（`< 50,000`） | 均达标 |
| USDZ 体积 | `5.51 MB`（`<= 10 MB`） | `10.57 MB`（`<= 10 MB` 门禁仅约束方案 1） | 方案 1 达标 |
| ARKit 52 形态键 | `52/52`，0 死键，0 翻转，边界位移 `0.00e+00 m` | `124` 目标含 `52/52` | 均达标 |
| 8 动作与下摆稳定性 | `max_hem_arm_w = 0.0000`，`hemLift = 0.0 mm` | `max_hem_arm_w = 0.0000`，`hemLift = 0.0 mm` | 均达标 |
| Head/Neck 骨骼对齐 | `Neck=0.9933`, `Head=0.9991`（`> 0.99`） | `Neck=0.9933`, `Head=0.9991` | 均达标 |

## 2. 关键技术坑位与实测解决记录

1. **沙盒环境渲染器限制**：macOS 沙盒下 `BLENDER_EEVEE` 与 `/usr/bin/usdrecord` 因无 Metal GPU 上下文会崩溃（exit 139 / SIGSEGV -11）；统一改用 Cycles CPU 与 `wm.usd_import` 回读渲染，100% 稳定可复现。
2. **多 UV 岛嘴部贴图修复**：GLB 嘴部跨越多个 UV 岛，直接按 UV 外接框涂抹会误伤眼睛与鼻梁；改为逐三角面重心坐标光栅化掩码，同时修复 `Image_0`（BaseColor）与 `Image_2`（Normal Map，置平 `[0.5, 0.5, 1.0]`），精准覆盖 `110 tris / 4,123 px`，零外溢。
3. **`happy` 嘴角残余黑线**：在 `jawOpen = 0.2` + `mouthSmile = 0.8` 叠加下，`omega_ribbon` 外端沿脸颊曲率向外伸出重新露出皮肤；通过让 `mouthSmile` 沿 `surf_y(x, z)` 贴合曲面并将 `jawOpen` 向后藏入深度增至 `+22 mm`，残余黑线彻底消失。
4. **闭眼与 Wink 感官优化（从纯色覆片转向原生眼皮下拉）**：
   - 初版仅做 `0.76` 垂直压缩导致虹膜半露；
   - 次版引入纯色椭圆 `EyelidSkin` 覆片虽可遮住虹膜，但破坏了额头至腮红的原生渐变并投出边缘阴影环；
   - 最终版彻底移除 `EyelidSkin`，采用角色自身 `Face` 网格上眼皮平滑下拉 + 眼下肌肉上提（自然中眼位 `z ≈ 0.753`）+ 窄幅暖棕色 `EyelidLash` 封边（横宽收窄 `10%`，厚度 `7.6 mm`）+ 局部零翻转阻尼，达成零色差、零贴片、零翻转且 `playful`（`0.9`）/`eyeBlinkLeft`/`eyeBlinkBoth` 均完全闭合。
5. **比心爱心粒子确认**：核查 `HeartEffect.swift` 与 `RealityKitAvatarRenderer.swift`，确认粉色爱心为运行时基于实体 `visualBounds` 动态生成，切换方案 1 USDZ 后无需改代码即可自动生效。
6. **轻量版 GLB 右眼瑕疵核查**：对桌面 62 MB 高清源与 2.8 MB 轻量版做原生无改造对照渲染，确认右眼睫毛偏厚及上方浅褐折痕为轻量版上游烘焙瑕疵，已建档 [`docs/issues/002-glb-lite-right-eye-baking-artifact.md`](../../docs/issues/002-glb-lite-right-eye-baking-artifact.md)。

## 3. 最终验证数据摘要（2026-11-30）

- 校验命令：`blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route all`
- 结果：`GLB_AB_VALIDATION_OK`（37/37 全部 PASS，详表见 `Assets/avatar/auto-build/reports/validation-glb-ab.md`）。

## 4. 嘴部开合连续过渡修复实测记录（2026-12-04）

- **问题现象**：在 US6 口型同步与轻声 `gentle` / 微笑情绪开合过渡期间，嘴角左右两侧出现两根深褐色孤立黑线闪烁，且静态 `gentle` / `shy` 闭嘴态下 `ω` 线下方隐约露出粉红舌点。
- **实测根因**：
  1. `mouthSmileLeft/Right` 上提嘴周皮肤并将 `open_mouth_disc` 横向拉宽但零曲面深度补偿，导致 `jawOpen == 0` 闭嘴态下 `open_mouth_disc` 露出皮肤，与 `omega_ribbon` 外翼同屏叠加形成嘴角双黑线；
  2. `_surface_y_sampler`（`sigma = 8 mm` 高斯平滑）导致 `omega_ribbon` 中心仅浮出 `-0.14 mm` 而嘴角浮出 `-1.47 mm`，开嘴过渡时中心先沉入、嘴角两翼孤立残露；
  3. `mouthFunnel` 在 `omega_ribbon` 上施加 `-7.5 mm` 反向前拉力并与 `jawOpen` 拔河，同时推前中心皮肤；
  4. `open_mouth_disc` 在 Basis 使用平面 `rest_y` 且缺少 `mouthFrown` 追踪，导致 `sad`/`concerned` 说话过渡存在无嘴死区。
- **修复方案（纯 006 资产层根治）**：
  - 在 `build_glb_route1.py` 引入基于原始皮肤三角网格的精确 BVH 射线采样器 `_make_exact_skin_y_sampler`；
  - `omega_ribbon` Basis 按 `rest_clear(u) = 0.80 - 0.20 * u² mm` 贴合精确皮肤，`open_mouth_disc` 按部件分层藏于皮肤后方（`+0.60 / +0.70 / +0.72 / +0.78 mm`）；
  - 重构 `jawOpen` / `mouthSmileLeft/Right` / `mouthFrownLeft/Right` / `mouthFunnel` / `mouthPucker`：嘴角优先内收退隐、`jawOpen == 0` 下全情绪 100% 隐藏 `open_mouth_disc`、`mouthFunnel` 刚体同向追踪皮肤、`mouthFrown` 同步追踪 `open_mouth_disc` 深度。
- **新增硬门禁实测结果（`validate_glb_ab.py -- --route route1`）**：
  - 全部 `24/24` 项 PASS（`GLB_AB_VALIDATION_OK`），`total_tris = 49,614`、`flipped = {}`、`max_boundary_disp = 0.00e+00 m`、`usdz = 5.56 MB`；
  - 新增「方案 1 嘴部开合连续过渡无嘴角黑线与漏盘」门禁：`frames=704, whiskers=0, covis_outer=0, rim_only=0, closed_leak=0, open_static_ok=True, max_float=8.40mm, max_dead=1, ray_miss=0`。
- **同步产物 SHA-256**：
  - `App/MiniMate/Resources/Avatar/minimate.usdz`（= `Assets/avatar/auto-build/out/minimate_glb_route1.usdz`）：`e40bdec119e134de321ea817ab10874ae7a1979995c329aec937a7a666eddd31`
  - `App/MiniMate/Resources/Avatar/minimate.actions.json`（= `Assets/avatar/auto-build/out/minimate_glb_route1.actions.json`）：`cd22cd7c8539d8fdfbfcb7f4220f265aa5f8a58b326e6e4e8c2dd4a9a9b04758`

## 5. 无嘴死区根治（`max_dead=0, max_body_dead=0`）实测记录（2026-12-04）

- **问题现象**：对话结束后偶发「嘴巴彻底消失」，复现点为 `base_happy_0.3`（`jawOpen = 0.06`）等低开度区间——此时 `omega_ribbon = 0/50`、`cavity = 0/19`、`rim = 0/18`，仅淡粉 `tongue` 露出 `0.07 mm`（屏幕上不足 1 像素，肉眼等同无嘴）；且 `speak:happy/playful/neutral` 与 `fade:pout` 存在 `omega = 0/50, disc = 0/49` 双隐藏死区。
- **修复方案（配方 Z4b）**：
  - `omega_ribbon` Basis 贴合余量微调为 `rest_clear = 0.00096 - 0.00034 * u²`（中心 `-0.96 mm`，嘴角 `-0.62 mm`）；
  - `open_mouth_disc` Basis 分层藏皮深度微调为 `tongue/tongue_c: 0.00058`, `center: 0.00062`, `inner: 0.00064`, `outer: 0.00070`；
  - `jawOpen` / `mouthPucker` 的 `omega_ribbon` 退隐升级为「中心慢收 + 外翼高斯陡升（`wing = 1 - exp(-(au / 0.24)²)`）+ 二次单调尾项」：
    - `jawOpen`：`d_y = 0.0124 + 0.0180 * wing + 0.0220 * au²`，`disc` 浮出偏移 `-0.0109 / -0.0107 / -0.0105`；
    - `mouthPucker`：`d_y = 0.0060 + 0.0170 * wing + 0.0180 * au²`，`disc` 浮出偏移 `-0.0076 / -0.0074 / -0.0072`；
  - 同步收紧 `validate_glb_ab.py`（`route1`）硬门禁：`max_dead == 0` 且新增 `max_body_dead == 0`（`omega > 0 || disc_cavity > 0`），扩充精细过渡步长、`purejaw:<emo>`、加密 `fade:pout`（步长 `0.01`）与 6 个 `base_*` 低开度回归帧（总帧数由 `704` 扩充至 `1,240` 帧）。
- **硬门禁实测结果（`validate_glb_ab.py -- --route route1`）**：
  - 全部 `24/24` 项 PASS（`GLB_AB_VALIDATION_OK`），`total_tris = 49,614`、`flipped = {}`、`max_boundary_disp = 0.00e+00 m`、`usdz = 5.56 MB`；
  - 嘴部开合连续过渡门禁：`frames=1240, whiskers=0, covis_outer=0, rim_only=0, closed_leak=0, open_static_ok=True, max_float=8.82mm, max_dead=0, max_body_dead=0, ray_miss=0`。
- **同步产物 SHA-256**：
  - `App/MiniMate/Resources/Avatar/minimate.usdz`（= `Assets/avatar/auto-build/out/minimate_glb_route1.usdz`）：`a8077e8f3490fce3c28b0b2f5a8b261462f7459e6f2a3a120a3fc5eb6837aa99`
  - `App/MiniMate/Resources/Avatar/minimate.actions.json`（= `Assets/avatar/auto-build/out/minimate_glb_route1.actions.json`）：`cd22cd7c8539d8fdfbfcb7f4220f265aa5f8a58b326e6e4e8c2dd4a9a9b04758`
