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
