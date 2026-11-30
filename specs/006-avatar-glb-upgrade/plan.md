# Implementation Plan: 006 — 小瓜 3D 形象升级（方案 1 生产管线）

- **Spec**: [`spec.md`](./spec.md)
- **Research**: [`research.md`](./research.md)
- **Tasks**: [`tasks.md`](./tasks.md)
- **Quickstart**: [`quickstart.md`](./quickstart.md)
- **Related Handoff**: [`docs/handoffs/002-m1-avatar-glb-ab-compare-handoff.md`](../../docs/handoffs/002-m1-avatar-glb-ab-compare-handoff.md)

---

## 1. 技术架构与模块布局

本需求为纯离线 3D 资产构建与验证管线（Blender 5.x Python + OpenUSD `pxr` + Cycles CPU），完全不改动 `Packages/MiniMateKit` 或 `App/MiniMate` 的运行时协议与 Swift 业务代码；集成时仅替换 `App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}`。

```text
Assets/avatar/auto-build/scripts/
├── glb_ab_common.py        # GLB 焊点去重、25 骨 Q 版骨架、胶囊+拉普拉斯 Top-4 蒙皮（含卫衣下摆锁）、8 动作、Cycles 灯光
├── build_glb_route1.py     # 方案 1：拆 Face/Body → 背部减面保预算 → 嘴部平滑+贴图/法线修复 → 2D 嘴部/睫毛挂件 → 52 ARKit 形态键
├── build_glb_route2.py     # 方案 2（A/B 对照留档）：切 GLB 脸 + 移植 VRoid 125 键 Face
├── export_glb_ab.py        # 单时间线 UsdSkel 合成、贴图相对化与 usdz 打包（保留不透明材质白名单）
├── validate_glb_ab.py      # 37 项自动化硬门禁校验并输出 reports/validation-glb-ab.md
└── render_glb_ab.py        # Cycles CPU 批量渲染 + review.html 同屏对比页生成
```

---

## 2. 核心设计决策

1. **原装脸保留 + 嘴部 2D 卡通 3D 挂件（Option 1）**：
   - 将原 GLB 的 `Face` 嘴部静态 `ω` 物理凹槽局部拉普拉斯平滑，并在 `Image_0`（BaseColor）与 `Image_2`（Normal）上按三角面 UV 光栅化精准修复，零伤及双眼与鼻梁；
   - 在 `Face` 网格内部追加 `omega_ribbon`（`MouthLine`）与 `open_mouth_disc`（`MouthCavity` / `MouthLine` / `MouthTongue`），静止态只显 `ω` 线，开口（`jawOpen`）/开心（`happy`）/嘟嘴（`mouthPucker`）时无缝切换为 2D 卡通口型，保持与 `003` 口型说话驱动 100% 兼容。
2. **无缝上眼皮下拉 + 眼下肌上提 + 窄睫毛封边（闭眼/Wink）**：
   - 不使用易产生色差与阴影环的纯色肤色覆片；闭眼时通过严格单调垂直映射将 `Face` 自身上眼皮皮肤网格下拉、眼下肌肉柔和上提 `+15 mm` 至自然中眼位，配合仅厚度 `7.6 mm` 的窄幅暖棕色 `EyelidLash` 封边及局部零翻转阻尼，确保 `playful`（`eyeBlinkLeft = 0.9` + `cheekSquintLeft = 0.35`）、`eyeBlinkLeft` 与 `eyeBlinkBoth` 均完全闭合且零三角面翻转。
3. **面数预算控制**：
   - 通过 `decimate_body_back_margin` 仅对背部不可见卫衣区按整网比例轻度减面（`450` tris），为 `Face` 新增的嘴部/睫毛挂件腾出预算，最终方案 1 总面数 `49,614 < 50,000`。
4. **卫衣下摆零权重泄漏**：
   - 在 `glb_ab_common.py` 中对躯干下摆区域设置 `arm_sep_x` 隔离屏障，使下摆与手臂骨骼权重隔离（`max_hem_arm_w = 0.0000`，`hemLift = 0.0 mm`）。

---

## 3. Constitution Check

| 原则 | 合规性 | 说明 |
|---|---|---|
| I. 陪伴而非镜像 | PASS | 仅升级 3D 表现资产，所有表情/动作仍经 `RuleBasedEmotionStateMachine` 驱动 |
| II. 感知在本地，永不经过 LLM | PASS | 不涉及任何感知数据流或网络请求 |
| III. 度量先于假设 | PASS | 建立 37 项自动化数值门禁（面数、体积、边界位移、翻转、权重泄漏、骨骼点积）与 Cycles 视觉对比页，所有指标实测记入 `research.md` 与 `validation-glb-ab.md` |
| IV. 可替换边界 | PASS | 100% 遵循 `AvatarRenderer` 与 `002` USDZ/actions.json 契约，随时可与 Phase 1 资产零代码互换 |
| V. 纯逻辑可测 | PASS | 离线 Python 管线具备完整自动化验收脚本 `validate_glb_ab.py`；集成到 App 后运行 `swift test` 与真机 `quickstart.md` 验收 |
| VI. 简单优先 | PASS | 零新增 Swift/iOS 第三方依赖；离线管线仅用本机 Blender 内置 Python 与 `pxr` |
| VII. 隐私与密钥 | PASS | 零密钥、零个人语音或隐私资产入库；二进制大文件（`.glb` / `.blend` / `.usdz` / 渲染图）均保持 gitignore |

Complexity Tracking：无违宪项。
