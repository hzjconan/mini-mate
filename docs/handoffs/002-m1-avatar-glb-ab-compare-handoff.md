# 002-m1-avatar-glb-ab-compare 执行单

- **状态**：已完成（已验收收口，最终采纳方案 1）
- **Git 基线**：`main` @ `83b064b`
- **关键基线**：
  - 开发机工具链：`Blender 5.3.0`（`/opt/homebrew/bin/blender`，内建 NumPy 2.x 与 `pxr` USD）、`/usr/bin/usdzip`、`/usr/bin/usdrecord`（注意：沙盒内无 Metal GPU，仅 Cycles CPU 可渲染，详见 §3.2）
  - 新源模型：`mini-mate-avatar-lite.glb`（原件 `/Users/hzjconan/Downloads/mini-mate-avatar-lite.glb`，只读副本 `/tmp/mini-mate-avatar-lite.glb`；实测 `2.8 MB`，单对象 `Mesh_0`，未焊接前 `36,730` 顶点 / `49,944` 三角面 / `1,045` UV 断片，按 `1e-5 m` 焊接后为 **1 个闭合流形壳、`24,908` 顶点、`49,888` 三角面、`0` 边界边**；BBox `[-0.2961, -0.1995, 0.0]` → `[0.2974, 0.2356, 1.1702]`，高 `1.1702 m`，脚踩 `Z=0`、面向 `-Y`；3 张打包 `2048×2048` 贴图 `Image_0` sRGB BaseColor、`Image_1` Non-Color G=Roughness/B=Metallic、`Image_2` Non-Color Normal）
  - 既有 Phase 1 底座：`Assets/avatar/auto-build/work/phase1/minimate_phase1.blend`（含 VRoid `Face` 网格：`4,709` 顶点、`8,280` 三角面、`125` 形态键块 = Basis + `124` 目标、含完整原生 `52` ARKit；零 VRM Add-on 依赖可直读）与既有渲染 `Assets/avatar/auto-build/renders/phase1/`
  - 契约事实源：`specs/002-m1-presence/contracts/avatar-renderer.md`、`Packages/MiniMateKit/Sources/MMAvatar/BlendShapeIndex.swift`（52 ARKit 键）、`Packages/MiniMateKit/Sources/MMEmotion/Resources/expression-presets.json`（8 情绪预设）
- **拍板决议摘要**：用户全按推荐项拍板（**1A + 2A + 3A**，2026-11-29）：方案 1 无损拆独立前脸 `Face` 承 52 键；方案 2 VRoid `Face` 回调 `jawOpen=0.03` + GLB 暖桃校色 + 全 PBR；A/B 审核页全程 Cycles CPU + `wm.usd_import` USDZ 预览 + 复用既有 Phase 1 图。

> **红线声明**
> - 完整继承 `AGENTS.md` 与 `Assets/avatar/auto-build/PLAN.md` 全部红线：
>   - **隐私红线**：开发与 debug 期间严禁擅自读取用户配置的其他模型厂商的任何信息；`Assets/voice-samples/` 严禁读取或提交。
>   - **只读基线保护**：严禁修改 `App/`、`Packages/`、`App/MiniMate/Resources/Avatar/minimate.usdz`、`Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/`、`Assets/avatar/auto-build/scripts/{avatar_common,build_avatar,build_phase1,export_phase1,validate_phase1,render_phase1,render_usd_preview_phase1}.py`，以及 `work/phase0/`、`work/phase1/`、`textures/phase0/`、`out/minimate_phase1.*`、`out/textures/`、`renders/phase0/`、`renders/phase1/` 任何历史产物。
>   - **二进制不入库（I-7）**：`.glb`、`.blend`、`.usdc`、`.usdz`、生成贴图与渲染图全部落在 `Assets/avatar/auto-build/.gitignore` 覆盖目录（`work/`、`textures/`、`renders/`、`out/`），严禁提交进 Git。
>   - **设计/验收红线**：设计阶段仅修改本执行单；未经用户明确确认验收，不勾选任务清单、不 `git commit`、不 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：基于新轻量化高还原 Q 版模型 `mini-mate-avatar-lite.glb`，在 `Assets/avatar/auto-build/` 内并行构建并导出 **方案 1（整模保留 + 程序化 52 ARKit 形态键）** 与 **方案 2（切脸嵌 VRoid `Face` 变形场 + 原生 52 ARKit / 124 形态键）** 两套候选 USDZ（`out/minimate_glb_route1.usdz`、`out/minimate_glb_route2.usdz` 及各自 `.actions.json`），全部通过 M1 硬门禁（G-1–G-6），并生成统一可视化对比页 `renders/glb-ab/review.html`（原画参考 vs Phase 1 旧版 vs 方案 1 vs 方案 2），供用户肉眼并排评审后拍板最终采纳路线。
- **选择理由**：主会话已定题 A/B 双路线并行评估（避免单押路线返工）。前置依赖已全部核验：`Blender 5.3.0` / `pxr` / `usdzip` 可用、`minimate-avatar-lite.glb`（`/tmp/mini-mate-avatar-lite.glb`）与 `work/phase1/minimate_phase1.blend` 均已实测可读且结构符合预期，无阻断冲突。
- **摸底关键发现**（实测确认的 6 个硬风险，下篇均已给出确定性解法）：
  1. **GLB 顶点数与 UV 断片焊接**：原 GLB 因 glTF UV 缝拆成 `1,045` 断片（`21,544` 条开放边），直接蒙皮或变形会撕裂黑缝；经 `remove_doubles(1e-5)` 焊接后变为 **1 个闭合流形（`24,908` 顶点 / `49,888` 三角面 / 0 开放边）** 且 100% 保留 Loop UV。
  2. **Blender `ARMATURE_AUTO` 实测完全失败**：对焊接后 GLB 执行自动热力权重会报 `Bone Heat Weighting: failed to find solution` 导致 **24,908/24,908 顶点权重全 0**；且 GLB 后发底端与连帽衫帽檐在 `Z ≈ 0.640` 存在网格桥接折痕。必须采用**解剖分区胶囊权重 + 网格图拉普拉斯扩散 + Top-4 归一化**，彻底解决权重失效并防止转头拉扯帽檐。
  3. **面数预算硬碰撞（方案 1 贴线 / 方案 2 超限）**：方案 1 焊接后 `49,888` 面仅距 `< 50,000` 门禁余 `112` 面；方案 2 切掉 GLB 前脸（约 `-2,612` 面）再嵌入不可改拓扑的 VRoid `Face`（`8,280` 面）后达 `~55,556` 面超限，必须在方案 2 中仅对 GLB `Body` 非接缝区做 UV 边界保护减面（`Decimate(COLLAPSE, delimit={'UV'})`）至 `~38,500` 面，使总面数落于 `~46,800 < 50,000`。
  4. **Blender USD 导出稠密形态键膨胀与相对 `.jpg` 贴图丢图陷阱**：实测对整模 `24,908` 顶点挂 52 形态键会导出 `18.38 MB` 稠密 `.usdc`；且 GLB 打包贴图导出为相对路径 `@./textures/Image_0.jpg@`，既有 `avatar_common.relativize_textures`（仅处理绝对路径）和 `export_phase1.py`（仅 glob `*.png`）会**静默丢弃全部 GLB 贴图**。下篇采用独立暂存目录导出、统一落盘 PNG 并双向解析绝对/相对 Asset 路径，且在验证脚本中拆包 `zipfile` 断言 100% 贴图存在。
  5. **短手 Q 版比例不兼容 Phase 1 硬编码动作**：GLB 总高 `1.17 m`、肩到腕仅 `~19 cm`（Phase 1 为 `1.36 m`），`avatar_common.py` 中 `heart_pose`/`shy_pose` 的 Phase 1 局部四元数会直接穿模。必须基于实测 GLB 骨骼坐标构建 `make_glb_actions`（保留严格 `ActionTag` 名称与 `roll=0` 头部轴向与 RealityKit 视线追踪对齐）。
  6. **沙盒渲染引擎限制**：实测沙盒内 `BLENDER_EEVEE`（exit 139）和 `usdrecord`（SIGSEGV `-11`）均因无 Metal GPU 崩溃；`CYCLES` CPU 与 `bpy.ops.wm.usd_import` + `CYCLES` CPU 在沙盒内稳定且快速（全套 A/B 渲染约 75–90 秒），且需降低 Cycles 灯光能量避免白色头发与连帽衫过曝。

### 2. 待用户拍板的决策清单

1. **方案 1（整模保留）形态键承载结构与嘴部形变边界**
   - **1A（推荐）**：无损按刘海/侧发/下巴阴影线将前脸拆分为独立 `Face` 对象（`~2,600–3,000` 顶点、`~4,800` 三角面，保留 `DataTransfer` 连续法线，100% 绑定 `J_Bip_C_Head`，所有 52 键形变在边界内平滑衰减至 `0`），其余为 `Body`，总面数保持 **`49,888` 不变**；USDZ 体积压至 `~4–5 MB` 且真机 GPU 形态键开销降低 ~8×；52 键全部为程序化纯网格形变（闭眼/眯眼/睁大/视线纹理平移/眉毛/微笑撇嘴/嘟嘴/鼓腮/张嘴凹陷；诚实边界：原模无独立口腔与舌头几何，`jawOpen` 为原 ω 嘴向下凹陷拉伸，`tongueOut` 仅下唇微凸）。
   - **1B**：整模保持单个网格不拆分，直接把 52 键挂在全部 `24,908` 顶点上。
     - 权衡：完全零网格拆分边界，但 `.usdc` 稠密形态键膨胀至 `~18.4 MB`（USDZ 约 `20 MB`），真机渲染帧开销与内存显著偏高。*差量：若选 1B，需对下篇 §5.2、§6 Step 2、§7.1 调整：移除 `split_glb_face_shell` 拆分与 `DataTransfer` 法线传递步骤，直接将焊接网格命名为 `Face` 并以皮肤色+深度掩码严防拉动刘海；验证门禁取消 `Body` 存在检查并将 Route 1 USDZ 体积软阈值放宽至 25 MB。*

2. **方案 2（保脸换件）VRoid `Face` 静置嘴型与贴图风格**
   - **2A（推荐）**：从 `minimate_phase1.blend` 引入 `Face`（零 VRM 插件依赖，沿用已验收的 5 mm 虹膜前移与清晰琥珀大眼）并将静置 `jawOpen` 基态由 `0.15` 回调至轻微闭合（`0.03` 微缝，自然不显“常张口”）；脸部皮肤贴图以 GLB 颈部实测 RGB `#F6D5CD` 重新校色并配柔和腮红，**不画粗黑唇环**（吸取 Phase 1.2 实测教训，避免张嘴出现双嘴/黑圈），同时全部 `Face` 材质转为标准 `Principled BSDF` PBR（`Roughness=0.78, Metallic=0.0`）与 GLB 颈/发材质光感统一。
   - **2B**：将静置 `jawOpen` 完整回退至 `0.00` 并在 VRoid `_04` 皮肤贴图唇缘绘制清晰的棕色 ω 嘴曲线。
     - 权衡：静置正面更接近原画 `three-view.jpg` 的 ω 符号，但在 `surprised` / 说话大张嘴时绘制的 ω 线会随上唇拉伸，可能出现轻微上唇双线观感。*差量：若选 2B，需对下篇 §5.3、§6 Step 3 调整：将 `restore_idle_mouth` 回调量设为 `-0.15`（完整闭合），并在 `generate_route2_face_textures` 中于 `_04` 唇缘叠加宽 `2.5 px`、羽化 `1.2 px` 的棕色 ω 曲线，其余变形场与 PBR 转换逻辑不变。*

3. **A/B 审核页中 USDZ PBR 预览与 Phase 1 基线的渲染口径**
   - **3A（推荐）**：沙盒内全程用 `CYCLES` CPU 渲染两套候选方案的三视图、脸部/3/4 特写、8 情绪预设、9 关键 ARKit 滑杆与 8 动作抽帧，并通过 `bpy.ops.wm.usd_import` 回读两套成品 `.usdz` 渲染真实 PBR 预览；Phase 1 对照直接引用既有定稿 `../phase1/*.png`（零修改历史目录），脚本同时提供可选 `--use-usdrecord` 参数供后续在非沙盒终端按需补跑 Metal Storm 预览。
   - **3B**：额外在非沙盒终端调用 `/usr/bin/usdrecord` 生成 Metal Storm USDZ 预览，并用同一套 Cycles 灯光把 `minimate_phase1.blend` 重渲一份存入 `renders/glb-ab/phase1/`。
     - 权衡：三套模型灯光绝对一致且 USDZ 预览更近 Quick Look，但需用户授权提权运行 `usdrecord` 且渲染耗时增加约 35–45 秒。*差量：若选 3B，需对下篇 §5.5、§6 Step 5、§7.2 调整：增加 `render_glb_ab.py --rerender-phase1` 分支输出至 `renders/glb-ab/phase1/` 供 `review.html` 引用，并在门禁中追加一次非沙盒 `render_glb_ab.py --use-usdrecord`。*

---

## 下篇：面向实施方的零歧义施工图

> 本篇全部按推荐决策（**1A + 2A + 3A**）写成无条件分支终态。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ACTION_NAMES`、`TIMELINE_NAME`、`ANIMATION_GAP_FRAMES` | `Assets/avatar/auto-build/scripts/avatar_common.py:17-26, 470-471` | 8 动作规范名与单时间线常量；新脚本直接 `import avatar_common as ac` 复用，禁止修改本文件 |
| `_local_basis_for_world_euler` | `Assets/avatar/auto-build/scripts/avatar_common.py:60-68` | 将骨架空间世界轴欧拉角（X+ 低头/前倾、Y 侧向、Z 转身）转为骨骼局部 basis 四元数；`make_glb_actions` 直接复用 |
| `export_usd` / `build_animation_timeline` | `Assets/avatar/auto-build/scripts/avatar_common.py:451-467, 619-723` | 导出 USD 并把 8 动作拼为单条 `actions` `SkelAnimation` + 写出 `<stem>.actions.json`（自带 `max_deviation >= 5°`、`end_deviation <= 1°`、`blendShapeWeights` 剥离校验）；新导出脚本直接复用 `export_usd` 与 `build_animation_timeline`，但**禁止调用 `relativize_textures`**（见 §3.2 陷阱 4） |
| `make_actions`（Phase 1 专用） | `Assets/avatar/auto-build/scripts/avatar_common.py:71-448` | `heart_pose`（121–128）与 `shy_pose`（159–165）含 Phase 1 硬编码四元数，**不可直接用于 GLB 短手骨架**，须由 `glb_ab_common.make_glb_actions` 生成 GLB 适配版 |
| `export_phase1.main` | `Assets/avatar/auto-build/scripts/export_phase1.py:120-142` | 第 125–126 行会清空 `out/textures/`、第 136 行仅 glob `*.png`；新脚本必须隔离暂存目录，严禁改动或影响 `out/textures/` |
| `bake_idle_mouth` | `Assets/avatar/auto-build/scripts/build_phase1.py:653-675` | `minimate_phase1.blend` 已将 `0.15 * (jawOpen - Basis)` 烘进 `Face` 全部 125 个形态键块；方案 2 可逆回调 `-0.12` 得 `0.03` 自然微缝 |
| `BlendShapeIndex.arkitNames` | `Packages/MiniMateKit/Sources/MMAvatar/BlendShapeIndex.swift:7-29` | 52 个规范 camelCase ARKit 名称唯一事实源；`glb_ab_common.py` 与 `validate_glb_ab.py` 动态正则解析本文件 |
| `expression-presets.json` | `Packages/MiniMateKit/Sources/MMEmotion/Resources/expression-presets.json:1-98` | App 真实 8 情绪权重预设唯一事实源；`render_glb_ab.py` 直接读取本 JSON，禁止像 `render_phase1.py:285` 那样硬编码过时字典 |
| `RealityKitAvatarRenderer` 形态键/动作/头骨契约 | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:202-259, 492-569` | ① `collectBlendShapes` 扫描所有子树 `BlendShapeWeightsComponent` 并按 52 名注册；② `installTimelineActions` 读取同级 `<stem>.actions.json` 裁剪唯一 `SampledAnimation<JointTransforms>`；③ `findHeadJoint` 匹配 `*Head`/`*Neck`；④ `applyHeadRotation` 用 `rest * rotY(yaw) * rotX(pitch) * rotZ(roll)` 驱动，要求 `Head`/`Neck` 在 Blender 中竖直向上且 `roll = 0.0` |
| `AvatarScreen.frameCamera` | `App/MiniMate/Screens/AvatarScreen.swift:1129-1138` | 按模型世界包围盒自动定位相机与爱心特效锚点，`1.17 m` 身高原生兼容无需缩放补丁 |
| 历史验证/渲染参考 | `Assets/avatar/auto-build/scripts/validate_phase1.py:39-53, 136-146, 372-470`、`render_phase1.py:209-271` | 复用图像拼接/缩放工具范式与 USDZ 校验范式，保持历史脚本与产物只读不改 |

#### 3.2 环境与第三方依赖实测陷阱
1. **GLB 顶点 UV 缝分裂（实测）**：直接导入 `mini-mate-avatar-lite.glb` 为 `36,730` 顶点 / `1,045` 断片 / `21,544` 开放边。**必须写法**：在一切蒙皮/拆分/减面/形态键操作前，先用 `bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)` 焊接为 `24,908` 顶点 / `49,888` 三角面 / 0 开放边单流形（Loop UV 自动保留）。
2. **Blender `ARMATURE_AUTO` 热力权重失败（实测）**：对焊接后 GLB 调用 `bpy.ops.object.parent_set(type='ARMATURE_AUTO')` 报 `Bone Heat Weighting: failed to find solution`，结果 `24,908` 顶点全部无权重。**必须写法**：禁止使用 `ARMATURE_AUTO`，改用 `glb_ab_common.assign_glb_skin_weights()` 执行解剖分区胶囊权重 + 网格图拉普拉斯扩散（10 轮，禁止跨越颈/帽与左右腿边界）+ Top-4 截断归一化。
3. **GLB 后发与连帽衫帽檐在 `Z ≈ 0.640` 网格桥接（实测）**：实测 `Z=0.628`（帽檐 `Y=+0.176`）与 `Z=0.658`（后发 `Y=+0.175`）之间存在 `Z=0.643`（`Y=+0.159`）凹槽桥接边。**必须写法**：前脸与头上部（`Z >= 0.665` 或 `Y < -0.05 and Z >= 0.635`）100% 绑定 `J_Bip_C_Head`；后部 `Y > +0.04, Z ∈ [0.610, 0.665]` 采用 `UpperChest → Neck → Head` 平滑过渡带 + 拉普拉斯平滑，禁止在 `Z=0.640` 做 0/1 阶跃硬切。
4. **Blender 5.3 USD 导出相对 `.jpg` 贴图 + 稠密形态键膨胀（实测）**：
   - GLB 打包贴图导出 USD 时输出相对路径 `@./textures/Image_0.jpg@`；`avatar_common.relativize_textures`（739 行 `not os.path.isabs`）会直接跳过，且 `export_phase1.py:136` 仅 glob `*.png` 会丢图。**必须写法**：导出前把所有贴图落盘为独立目录 PNG（或显式解析相对与绝对两类 `Sdf.AssetPath`），在独立 `tempfile.TemporaryDirectory()` 内整理 `textures/` 并 glob `*.png` + `*.jpg` 传给 `usdzip`，最后以 `zipfile.ZipFile` + `pxr` 双重校验 100% 贴图在压缩包内。
   - Blender 5.3 对有形态键的网格写出全顶点稠密 `offsets`（`24,908` 顶点 × 52 键 = `18.38 MB` `.usdc`）。**必须写法**：方案 1 将前脸无损拆为 `Face`（`~2,600–3,000` 顶点）承载 52 键，其余为 `Body`（0 键）。
5. **Head / Neck 骨骼 Roll 与 RealityKit 轴向（实测）**：已通过 `pxr` 比对 `minimate_phase1.usdz` 验证，Blender 中竖直 `+Z` 骨骼取 **`roll = 0.0`** 时 USD `bindTransforms` 旋转矩阵为 `[[1,0,0],[0,0,1],[0,-1,0]]`，与 Phase 1 一致；`roll = pi` 会反转 X/Z 导致真机点头/转头反向。**必须写法**：所有中轴骨骼（`Root`、`Hips`、`Spine`、`Chest`、`UpperChest`、`Neck`、`Head`）严格竖直 `+Z` 且 `roll = 0.0`。
6. **沙盒内渲染引擎与 `usdrecord` 限制（实测）**：沙盒内无 Metal GPU，`BLENDER_EEVEE` 触发 exit 139 SIGSEGV，`/usr/bin/usdrecord` 触发 rc `-11` SIGSEGV；`CYCLES`（`scene.cycles.device = "CPU"`）与 `bpy.ops.wm.usd_import` + `CYCLES` CPU 均实测正常。**必须写法**：`render_glb_ab.py` 默认使用 `CYCLES` CPU + `exposure = -0.35`（防止白色头发/卫衣过曝），并通过 `wm.usd_import` 回读 `.usdz` 渲染 PBR 预览（仅当显式传入 `--use-usdrecord` 时调用 `usdrecord`）。
7. **Blender 5.3 内建 NumPy 2.x 与 `Face` 打包贴图**：沿用台账已知陷阱——禁止调用 `ndarray.ptp()`（须用 `np.ptp(arr)`）；`minimate_phase1.blend` 中 `_03.png`（高光）与 `_08.png`（睫毛）处于 `packed=True` 状态（路径指向不存在的 `work/phase0/textures/`），方案 2 读取时必须优先从 `work/base/textures/_03.png` / `_08.png` 或已加载 `bpy.data.images` 像素内存落盘到 `textures/glb_ab/`，禁止假设 `work/phase0/textures/` 存在。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Assets/avatar/auto-build/scripts/glb_ab_common.py` | 新增 | GLB A/B 共用模块：GLB 路径解析与焊接加载、皮肤/五官颜色分割工具、25 骨 Q 版骨架构造（`roll=0`）、解剖分区胶囊 + 拉普拉斯 Top-4 蒙皮权重、GLB 短手适配 8 动作 `make_glb_actions`、52 ARKit 名称读取、Cycles 通用灯光与图像拼接辅助 |
| `Assets/avatar/auto-build/scripts/build_glb_route1.py` | 新增 | 方案 1 构建脚本：加载并焊接 GLB → 拆出独立 `Face` 前脸（`DataTransfer` 连续法线，总面 `49,888` 不变）与 `Body` → 绑定共用 25 骨骨架 → 生成 52 个程序化 ARKit 形态键（全 52 键非零微动 + 核心表情高可读性 + 拆分边界严格归零）→ 生成 8 动作 → 保存 `work/glb-ab/minimate_glb_route1.blend` |
| `Assets/avatar/auto-build/scripts/build_glb_route2.py` | 新增 | 方案 2 构建脚本：加载并焊接 GLB → 切去前脸窗口并仅对 `Body` 非接缝区执行 UV 保护 `Decimate(COLLAPSE)` 控面至 `~38,500` 面 → 从 `minimate_phase1.blend` 导入 VRoid `Face`（零拓扑改动：`4,709` 顶 / `8,280` 面 / `125` 形态键块）→ 可逆回调静置 `jawOpen` 至 `0.03` → 对 Basis + 全部 `124` 形态键施加同一 C² 光滑包子脸变形场 `F(p)`（含后脑/耳朵内缩防穿模）→ 生成 GLB 校色皮肤/虹膜贴图并把 `Face` 全材质转为 `Principled BSDF` PBR → 绑定共用 25 骨骨架与 8 动作 → 保存 `work/glb-ab/minimate_glb_route2.blend` |
| `Assets/avatar/auto-build/scripts/export_glb_ab.py` | 新增 | 统一 USDZ 导出脚本（支持 `--route route1|route2|all`）：在独立临时目录导出 8 动作并复用 `ac.build_animation_timeline` 拼接单时间线、标准化全部贴图至临时 `textures/`（覆盖绝对与相对路径、PNG+JPG）、调用 `usdzip` 打包，仅拷贝成品 `out/minimate_glb_route{1,2}.usdz` 与 `out/minimate_glb_route{1,2}.actions.json`，零污染 `out/textures/` |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py` | 新增 | 统一确定性硬门禁校验脚本（支持 `--route route1|route2|all`）：逐项断言 `.blend` + `.usdz` + `.actions.json` + `zipfile` 内贴图完整性 + 骨骼轴向 + 权重完整性 + 面数 `<50k` + 方案 1 边界零位移 + 方案 2 I-1 拓扑不变性与眨眼闭合间隙 + 8 动作多帧防穿模，输出 `reports/validation-glb-ab.md` |
| `Assets/avatar/auto-build/scripts/render_glb_ab.py` | 新增 | Cycles CPU 对比渲染与审核页生成脚本（支持 `--quick`、`--route`、`--use-usdrecord`）：渲染两套候选三视图、脸部/头部/3/4 接缝特写、App 8 情绪网格（直读 `expression-presets.json`）、9 关键 ARKit 滑杆冒烟网格、8 动作抽帧表、USDZ `usd_import` PBR 回读预览，并生成 `renders/glb-ab/review.html`（并排对比原画 vs Phase 1 vs 方案 1 vs 方案 2） |
| `Assets/avatar/auto-build/reports/validation-glb-ab.md` | 新增（脚本生成） | 方案 1 与方案 2 完整硬门禁验证报告（纯文本可入库） |
| `Assets/avatar/auto-build/README.md` | 微调 | 仅在文末追加「GLB A/B 候选对比管线」运行命令与产物索引，不改动已有 Phase 0 / Phase 1 段落 |

> 以下产物全部位于 `Assets/avatar/auto-build/.gitignore` 目录，不入库：
> - `Assets/avatar/auto-build/work/glb-ab/{mini-mate-avatar-lite.glb,minimate_glb_route1.blend,minimate_glb_route2.blend}`
> - `Assets/avatar/auto-build/textures/glb_ab/*.png`
> - `Assets/avatar/auto-build/out/minimate_glb_route{1,2}.{usdz,actions.json}`
> - `Assets/avatar/auto-build/renders/glb-ab/{review.html,route1/*,route2/*,compare_*.png}`

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改** `App/`、`Packages/` 下任何 Swift 源码、资源或 Xcode 工程文件；严禁替换 `App/MiniMate/Resources/Avatar/minimate.usdz` 与 `minimate.actions.json`。
- **严禁修改** 既有 `Assets/avatar/auto-build/scripts/` 下任意 Phase 0 / Phase 1 脚本（含 `avatar_common.py`、`build_phase1.py`、`export_phase1.py`、`validate_phase1.py`、`render_phase1.py`、`render_usd_preview_phase1.py`、`config/avatar.json`）。
- **严禁修改或清理** `out/minimate_phase1.*`、`out/textures/`、`work/phase0/`、`work/phase1/`、`textures/phase0/`、`renders/phase0/`、`renders/phase1/`。
- **严禁修改** 只读原素材 `Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/*` 与 `/tmp/mini-mate-avatar-lite.glb`（构建脚本只读取不覆盖）。
- **不引入** 任何第三方 Python 包（如 Pillow / OpenCV / SciPy / trimesh）；全部图像处理与数值计算仅使用 Blender 内建 `bpy` / `bmesh` / `mathutils` / `numpy` / `pxr` 与 Python 标准库。
- **不做** 真机部署安装与 Phase 3 正式接入（待用户审核 `review.html` 拍板后再另行开单）。

---

### 5. 精确接口与行为契约

#### 5.1 `Assets/avatar/auto-build/scripts/glb_ab_common.py`
- **位置与精确签名**：
  - `ROOT: Path`（`Assets/avatar/auto-build`）、`WORK_DIR: Path`（`ROOT / "work" / "glb-ab"`）、`TEXTURE_DIR: Path`（`ROOT / "textures" / "glb_ab"`）、`OUT_DIR: Path`（`ROOT / "out"`）、`RENDER_DIR: Path`（`ROOT / "renders" / "glb-ab"`）、`REPORT_PATH: Path`（`ROOT / "reports" / "validation-glb-ab.md"`）
  - `resolve_glb_path(cli_path: str | None = None) -> Path`
    - 按顺序解析：① 显式 `cli_path`（若传入但不存在则立即 `raise SystemExit(1)`，不静默回退）；② `WORK_DIR / "mini-mate-avatar-lite.glb"`；③ `Path("/tmp/mini-mate-avatar-lite.glb")`；④ `Path.home() / "Downloads" / "mini-mate-avatar-lite.glb"`。均不存在时以明确中文报错退出码 `1`。
  - `load_arkit_names() -> list[str]`：正则解析 `Packages/MiniMateKit/Sources/MMAvatar/BlendShapeIndex.swift` 的 `arkitNames`，断言 `len == 52`。
  - `load_expression_presets() -> dict[str, dict[str, float]]`：读取 `Packages/MiniMateKit/Sources/MMEmotion/Resources/expression-presets.json`，返回 `emotion -> weights` 映射，断言包含全部 8 种情绪。
  - `import_and_weld_glb(glb_path: Path, weld_dist: float = 1e-5) -> tuple[bpy.types.Object, dict[str, Path]]`
    - 执行 `bpy.ops.wm.read_factory_settings(use_empty=True)` 后导入 GLB，断言存在且仅存在 1 个网格；
    - 使用 `bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=weld_dist)` 焊接并回写，断言 `boundary_edges == 0`、`non_manifold_edges == 0`、`len(mesh.uv_layers) >= 1`；
    - 将 GLB 的 3 张打包贴图 `Image_0`（sRGB）、`Image_1`（Non-Color）、`Image_2`（Non-Color）落盘到 `TEXTURE_DIR / "glb_{Image_0,Image_1,Image_2}.png"` 并将其 `image.filepath` 重绑定为绝对磁盘路径（同时解除旧 packed 状态），确保后续 USD 导出 100% 稳定可寻址。
  - `sample_vertex_rgb(obj: bpy.types.Object, image: bpy.types.Image) -> np.ndarray`：基于活动 UV 层采样每顶点均值 sRGB `(N, 3)` 浮点数组（范围 `[0, 1]`）。
  - `build_glb_armature(name: str = "Armature") -> bpy.types.Object`
    - 创建 25 根精确对齐 GLB 实测解剖坐标的骨骼（全部中轴骨骼竖直 `+Z` 且 `roll = 0.0`）：
      - 中轴（`roll = 0.0`）：`Root` `(0,0,0)→(0,0,0.28)`（`use_deform=False`）、`J_Bip_C_Hips` `(0,0,0.28)→(0,0,0.36)`、`J_Bip_C_Spine` `(0,0,0.36)→(0,0,0.44)`、`J_Bip_C_Chest` `(0,0,0.44)→(0,0,0.51)`、`J_Bip_C_UpperChest` `(0,0,0.51)→(0,0,0.575)`、`J_Bip_C_Neck` `(0,-0.005,0.575)→(0,-0.005,0.635)`、`J_Bip_C_Head` `(0,-0.005,0.635)→(0,-0.005,0.860)`；
      - 眼部挂点（供方案 2 `Face` 顶点组零失配，`use_deform=False`）：`J_Adj_L_FaceEye` `(+0.075,-0.095,0.768)→(+0.075,-0.150,0.768)`、`J_Adj_R_FaceEye`（`-X` 镜像），父骨骼 `J_Bip_C_Head`；
      - 左右臂（`L` 取 `+X`，`R` 取 `-X`，`use_deform=True`）：`Shoulder` `(±0.030,0.005,0.525)→(±0.130,0.008,0.515)`、`UpperArm` `(±0.130,0.008,0.515)→(±0.195,0.009,0.420)`、`LowerArm` `(±0.195,0.009,0.420)→(±0.245,0.008,0.345)`、`Hand` `(±0.245,0.008,0.345)→(±0.292,0.008,0.265)`；
      - 左右腿（`L` 取 `+X`，`R` 取 `-X`，`use_deform=True`）：`UpperLeg` `(±0.073,-0.006,0.255)→(±0.073,-0.006,0.175)`、`LowerLeg` `(±0.073,-0.006,0.175)→(±0.073,-0.006,0.095)`、`Foot` `(±0.073,-0.006,0.095)→(±0.073,-0.055,0.030)`、`ToeBase` `(±0.073,-0.055,0.030)→(±0.073,-0.090,0.015)`。
  - `assign_glb_skin_weights(mesh_obj: bpy.types.Object, armature: bpy.types.Object, smooth_iters: int = 10, max_influences: int = 4) -> dict[str, int]`
    - 按解剖区域分配初始权重（禁止 `ARMATURE_AUTO`）：
      1. **头部刚体区**：`z >= 0.665` 或 `(y < -0.05 and z >= 0.635)` 赋 `J_Bip_C_Head = 1.0`；
      2. **颈柱与后发/帽檐凹槽过渡带**：内颈 `r = hypot(x, y + 0.01) < 0.068, z ∈ [0.575, 0.635]` 及后凹槽 `y > 0.04, z ∈ [0.610, 0.665]` 沿 Z 平滑插值 `J_Bip_C_UpperChest → J_Bip_C_Neck → J_Bip_C_Head`；低于 `z = 0.605` 严禁含 `J_Bip_C_Head` 权重；
      3. **躯干与双臂**：`z ∈ [0.24, 0.61]` 区域按顶点到 `Hips/Spine/Chest/UpperChest` 脊柱段距离与左右臂线段距离（臂区 `|x| > 0.115` 随 `|x|` 与袖子方向平滑权重从 `UpperChest/Shoulder` 过渡到 `UpperArm → LowerArm → Hand`，且 `|x| >= 0.235, z < 0.36` 全部归 `LowerArm`/`Hand`）计算高斯软权重；
      4. **双腿**：`z < 0.255` 严格按 `sign(x)` 隔离左腿（`J_Bip_L_*`）与右腿（`J_Bip_R_*`），`z < 0.21` 零跨腿权重；
      5. **网格图拉普拉斯扩散**：构建顶点邻接表执行 `smooth_iters` 轮阻尼扩散（`alpha = 0.35`），**锁定规则**：头部刚体区与跨腿（`x` 异号且 `z < 0.22`）禁止扩散穿透；
      6. **Top-4 截断与归一化**：每顶点仅保留最大 `max_influences = 4` 个非零骨骼并归一化使 `sum == 1.0`；绑定 `ARMATURE` 修改器并将 `mesh_obj.parent = armature`。
  - `make_glb_actions(armature: bpy.types.Object, fps: int = 30) -> dict[str, int]`
    - 复用 `ac.ACTION_NAMES`、`ac._remove_generated_actions` 与 `ac._local_basis_for_world_euler`，按 GLB Q 版短手实测比例生成全部 8 个动作（起末帧严格回到静置态、动作时长落在 `0.8–1.6 s`、最大旋转偏差 `≥ 5°`）：
      - `nod`（1.0 s）：`Head` 两次温和点头（峰值 `X=+0.28 rad`，避免大下巴穿进帽领）+ `Neck` 辅动（`X=+0.08 rad`）；
      - `wave`（1.4 s）：右肩轻抬（`Y=+0.15`），右上臂外展略前举（`X=-0.22, Y=+1.05, Z=-0.12`），右前臂在颊/侧发外侧摆动（`Y ∈ [+0.55, +1.05]`），右手腕局部 Y 扭转使掌心朝前，头轻微左倾（`Y=-0.08`），实测保证右手与脸/侧发零穿模；
      - `spin`（1.6 s）：`Root` 绕竖直世界 Z 轴平滑转 `360°`（蓄力 `-0.22 rad` → 整圈 `2π` → 缓冲回正），`Chest` 轻滞后、双臂外展 `±0.24 rad`；
      - `heart`（1.4 s）：左右对称双臂经前抬内收（`Shoulder` 前收、`UpperArm` 前举内合 `X=-0.65, Z=±0.55`、`LowerArm` 前屈 `X=-0.55, Z=±0.45`、`Hand` 掌心斜上）使双手在胸前连帽衫前方（`Y ≈ -0.18..-0.22, Z ≈ 0.40..0.46`）自然捧心、零穿胸且左右手保持安全间隙 `≥ 1.5 cm`；
      - `shyCover`（1.4 s）：右肩上提 + 右上臂前上抬（`X=-0.95, Y=+0.55, Z=-0.45`）+ 右前臂内屈（`X=-0.75, Z=-0.35`）+ 头部温和低头微侧倾（`X=+0.18, Y=-0.06`）迎合右手，使右手举至下巴/嘴前下方，与脸保持 `≥ 3 mm` 清晰防穿模间隙；
      - `leanBack`（1.32 s）：轻预备前倾后 `Spine`/`Chest` 后仰（`-0.16/-0.10`），`Neck`/`Head` 反向补偿保持前视，双臂微前摆配重；
      - `lookAround`（1.45 s）：世界 Z 轴左右张望（`Chest ±0.03, Neck ±0.10, Head ±0.24`），两侧停顿一拍；
      - `notice`（0.80 s）：快速转头轻抬头（`Neck (-0.02, 0, 0.09), Head (-0.06, 0.03, 0.19)`）并回正。
- **边界与异常口径**：找不到 GLB / `BlendShapeIndex.swift` / `expression-presets.json` 时立即以非零退出码报错中止，严禁静默降级或生成空对象。

#### 5.2 `Assets/avatar/auto-build/scripts/build_glb_route1.py`（方案 1：整模保留）
- **CLI 契约**：`blender --background --factory-startup --python scripts/build_glb_route1.py -- [--glb <path>]`
- **精确构建流水线**：
  1. 调用 `import_and_weld_glb()` 得焊接流形网格（`24,908` 顶、`49,888` 面）；先备份一份不可见临时法线源副本 `NormalSource`（供拆分后法线传递，保存前删除）。
  2. **`split_glb_face_shell(mesh_obj, image0) -> tuple[face_obj, body_obj]`**：
     - 选择属于前脸皮肤/眼/眉/嘴区域的多边形：`abs(c.x) < 0.148`、`c.y < -0.075`、`0.635 < c.z < 0.860`、`normal.y < -0.12`，且按 `Image_0` 顶点色排除白色/淡蓝刘海与侧发（`not (b >= r - 0.015 and lum > 0.72)`），再做 1 轮连通分量保留最大单脸片并补齐内部孤立小洞（保证瞳孔/睫毛/嘴完整包含、刘海 0 混入）；
     - 将选中面分离为独立对象 `Face`（约 `2,400–3,000` 顶、`4,500–5,200` 三角面），剩余对象重命名为 `Body`；
     - 对 `Face` 与 `Body` 均挂载 `DataTransfer(object=NormalSource, use_loop_data=True, data_types_loops={'CUSTOM_NORMAL'}, loop_mapping='POLYINTERP_NEAREST')` 并应用后删除 `NormalSource`，消除拆分接缝法线跳变；
     - 记录 `Face` 的开放边界顶点索引集 `boundary_verts` 并计算每个顶点到最近边界顶点的 3D 距离 `d_boundary`，生成光滑边界衰减因子 `edge_fade = smoothstep(clamp((d_boundary - 0.008) / 0.015, 0, 1))`——确保**所有 52 个形态键在距拆分边 ≤ `8 mm` 处精确衰减为 `0.0`**，杜绝任何形变裂缝。
  3. **绑定与蒙皮**：调用 `build_glb_armature()`；对 `Body` 调用 `assign_glb_skin_weights()`；对 `Face` 全部顶点赋 `J_Bip_C_Head = 1.0`（与 `Body` 拆分边同为 `J_Bip_C_Head = 1.0`，骨骼动画下严丝合缝）并挂载 `Armature` 修改器。
  4. **`build_procedural_arkit_52(face_obj, edge_fade)`**：
     - 创建 `Basis` 后按 `load_arkit_names()` 顺序创建全部 **52 个 ARKit 形态键**，基于实测 GLB 五官坐标（左眼中心 `(+0.075,-0.145,0.768)` `rx=0.044, ry=0.030`、右眼 `-X` 镜像、内眉 `(±0.048,-0.162,0.818)`、外眉 `(±0.092,-0.148,0.816)`、ω 嘴中心 `(0,-0.172,0.703)` 嘴角 `(±0.024,-0.170,0.703)`、下脸颊 `(±0.085,-0.155,0.688)`、鼻点 `(0,-0.179,0.730)`）施加平滑高斯/余弦局部形变场并全部乘以 `edge_fade`：
       - **核心高可见组（24 键）**：
         - `eyeBlinkLeft/Right`：上眼睑与睫毛带（`z > 0.742`）沿拱形轮廓下压至闭合线 `z = 0.746`（最大位移 `≥ 20 mm`），下睑微抬 `+4 mm`，上眼皮顺滑跟降；
         - `eyeSquintLeft/Right`（下睑+上颊上抬 `+9 mm`）、`eyeWideLeft/Right`（上睑上抬 `+10 mm`、下睑下移 `-5 mm`）；
         - `eyeLookUp/Down/In/Out`（Left/Right，8 键）：眼眶内虹膜盘切向 UV 位移（`±8 mm`，睫毛外框锚定不动）；
         - `browInnerUp`、`browDownLeft/Right`、`browOuterUpLeft/Right`：眉区垂直/内聚位移（`±10–14 mm`，零触碰刘海）；
         - `mouthSmileLeft/Right`（嘴角上提 `+11 mm` 外展 `+7 mm`）、`mouthFrownLeft/Right`（嘴角下拉 `-9 mm`）、`jawOpen`（下唇与下巴下拉 `-18 mm` + 嘴心内凹 `+10 mm`）、`mouthFunnel` / `mouthPucker`（嘴周前突 `-Y` 收窄）、`cheekPuff`（双颊外鼓 `+14 mm`）、`cheekSquintLeft/Right`（颊部上提 `+9 mm`）；
       - **次要完整覆盖组（28 键）**：`jawForward/Left/Right`、`mouthClose`、`mouthDimpleLeft/Right`、`mouthLeft/Right`、`mouthLowerDownLeft/Right`、`mouthUpperUpLeft/Right`、`mouthPressLeft/Right`、`mouthRollLower/Upper`、`mouthShrugLower/Upper`、`mouthStretchLeft/Right`、`noseSneerLeft/Right`、`tongueOut`——均赋予对应解剖区域的温和非零位移（峰值 `3–8 mm`），确保无零位移死键且无表面自穿插。
  5. 调用 `make_glb_actions(armature, 30)` 写入全部 8 个动作，重置姿态与形态键归零，保存 `work/glb-ab/minimate_glb_route1.blend`。

#### 5.3 `Assets/avatar/auto-build/scripts/build_glb_route2.py`（方案 2：保脸换件）
- **CLI 契约**：`blender --background --factory-startup --python scripts/build_glb_route2.py -- [--glb <path>]`
- **精确构建流水线**：
  1. 调用 `import_and_weld_glb()` 得焊接流形 GLB 壳（`49,888` 面）。
  2. **`cut_glb_face_window_and_decimate(body_obj, image0, target_tris: int = 38500)`**：
     - 精确切掉 GLB 前脸窗口多边形：`abs(c.x) < 0.138`、`c.y < -0.082`、`0.642 < c.z < 0.855`、`normal.y < -0.10` 且非白蓝头发色（保留 100% 刘海、侧发、后脑、颈部、猫耳、呆毛、全身服饰）；
     - 对切口最外一圈隐藏边缘顶点向内（`+Y` / 朝头心）轻收 `2.5 mm`，避免 3/4 视角在 VRoid `Face` 侧颊处露白边；
     - 创建保护顶点组 `DecimateMask`（切口边界 2 环内权重 `0.0`，其余躯干/后发/服饰权重 `1.0`），挂载 `Decimate(decimate_type='COLLAPSE', delimit={'UV'}, vertex_group='DecimateMask', ratio=target_tris / current_tris)` 并应用，使 `Body` 精确落于 `37,500–39,500` 三角面（为 `Face` `8,280` 面预留 `> 2,000` 面安全余量，总面 `< 50,000`）。
  3. **`append_vroid_face_from_phase1() -> bpy.types.Object`**：
     - 使用 `bpy.data.libraries.load(str(ROOT / "work" / "phase1" / "minimate_phase1.blend"))` 仅追加 `Face` 对象（零 VRM Add-on 依赖），断言 `len(verts) == 4709`、`len(tris) == 8280`、`len(shape_keys.key_blocks) == 125`；清除旧父级与旧 `Armature` 修改器，应用对象级世界变换到全部 `125` 个形态键块后将对象变换归零（`loc=(0,0,0), rot=(0,0,0), scale=(1,1,1)`）。
  4. **`restore_idle_mouth(face_obj, delta_amount: float = -0.12)`**：
     - 将 Phase 1 已烘入的 `0.15` `jawOpen` 基态回调 `-0.12`（全部 `125` 个键块同步叠加 `-0.12 * (jawOpen - Basis)`），保留 `0.03` 极轻自然微缝（静置闭合观感、张嘴无双嘴黑圈）。
  5. **`deform_vroid_face_to_chibi_baozi(face_obj)`（全 `125` 形态键一致 C² 光滑变形场 `F(p)`）**：
     - 源锚点 `c_src = (0.0, -0.0634, 0.9179)`（VRoid 双虹膜中心），目标锚点 `c_dst = (0.0, -0.1450, 0.7680)`（GLB 双虹膜中心）；
     - 定义纯解析、光滑可微（正雅可比、无折叠）变形函数 `F(p)`：
       1. 相对坐标 `dx, dy, dz = p - c_src`；
       2. 基础 Q 版宽脸缩放：`x' = dx * 1.50`，分段光滑纵向映射（眼带 `|dz| < 0.028` 局部放大 `1.36×`，额上压缩至 `1.00×` 藏入刘海，下颌区平滑过渡并抬短尖下巴：当 `dz < -0.055` 时以光滑核抬升 `+0.017 m` 并向两侧圆润展开下颌弧）；
       3. 包子颊膨隆：双侧高斯核 `(±0.062, -0.012, -0.052)` 外扩 `±X +0.016 m`、前突 `-Y -0.018 m`；
       4. 尖鼻压平：鼻梁高斯核 `(0.0, -0.034, -0.037, sigma=(0.016, 0.025, 0.024))` 向 `+Y` 回推 `+0.015 m` 成 Q 版小点鼻；
       5. 后脑与双耳内缩（严守 I-1 零删点）：对 `dy > +0.020` 的后颅/耳部顶点平滑插值缩向头心 `(0.0, +0.010, 0.780)`（缩放 `0.68×`），确保 **0 个 `Face` 顶点突出到 GLB 头发/颈部外侧**；
       6. 平移至 `c_dst`；
     - **核心不变量**：对 `face_obj.data.shape_keys.key_blocks` 中的 `Basis` 及全部 `124` 个目标形态键逐一执行 `co = F(co)`（同步更新 `mesh.vertices` 与 `Basis` 一致），保证闭合眼睑与嘴唇接触点保持 `F(p_k) == F(p_0)` 零裂缝。
  6. **`generate_route2_face_textures_and_pbr_materials(face_obj, glb_image0)`**：
     - 从 `glb_image0` 的颈部顶点采样真实 GLB 肤色均值 `skin_rgb`（实测约 `[0.963, 0.834, 0.803]` `#F6D5CD`），基于 `textures/phase0/_04.png` 生成 `textures/glb_ab/route2_face_skin.png`（整体色温/明度对齐 `skin_rgb` + 暖桃腮红 + 干净无黑唇环嘴区）；
     - 将 `Face` 全部 8 个材质槽的贴图固化落盘至 `textures/glb_ab/`（`_01` 口腔内壁、`_02` 暖琥珀虹膜、`_03` 高光自 `work/base/textures/_03.png` 或内存像素、`_06` 眼白、`_07` 柔平眉、`_08` 睫毛自 `work/base/textures/_08.png` 或内存像素、`_09` 眼线），并把全部 8 个材质重建为干净的 **`Principled BSDF` PBR 材质**（`Metallic = 0.0`，`Face_00_SKIN` 与 `MouthInner` 设为不透明 `Roughness = 0.78, Specular = 0.35` 对齐 GLB 颈部光感；`EyeIris`/`EyeHighlight`/`EyeWhite`/`FaceBrow`/`FaceEyelash`/`FaceEyeline` 连接贴图 Alpha 通道）。
  7. **绑定与蒙皮**：调用 `build_glb_armature()`；对 `Body` 调用 `assign_glb_skin_weights()`；保留 `Face` 既有的 `J_Bip_C_Head` / `J_Adj_L_FaceEye` / `J_Adj_R_FaceEye` 顶点组并挂载 `Armature` 修改器（`face_obj.parent = armature`）；调用 `make_glb_actions(armature, 30)` 写入与方案 1 **完全相同**的 8 个动作，保存 `work/glb-ab/minimate_glb_route2.blend`。

#### 5.4 `Assets/avatar/auto-build/scripts/export_glb_ab.py`
- **CLI 契约**：`blender --background --factory-startup --python scripts/export_glb_ab.py -- [--route route1|route2|all]`（默认 `all`）
- **核心契约**：
  - 复用 `ac.ACTION_NAMES`、`ac.export_usd`、`ac.build_animation_timeline`；
  - 对每个路由在独立 `tempfile.TemporaryDirectory(prefix=f"glb-ab-{route}-")` 中完成：① 逐个动作导出至 `temp_actions/{tag}.usdc`；② `build_animation_timeline` 合并单条 `actions` 时间线输出 `temp_stage/minimate_glb_{route}.usdc` + `.actions.json`；③ **`collect_and_relativize_textures(stage_usd, search_roots)`**：遍历 stage 全部 `Sdf.ValueTypeNames.Asset` 属性，**同时解析绝对路径与相对路径**（按 `stage_dir` 与各 `temp_actions` 目录查找源文件），拷贝到 `temp_stage/textures/<filename>` 并将属性统一写为 `textures/<filename>`；④ 强制白名单不透明材质（`Material_0`、`N00_000_00_Face_00_SKIN`、`MouthInner`）的 `UsdPreviewSurface.opacity = 1.0` 并清理可能混入的 `ReviewCamera*` / 冗余子集；⑤ glob `textures/*.png` + `textures/*.jpg`，若为空立即报错退出，调用 `usdzip` 打包至 `temp_stage/minimate_glb_{route}.usdz`；⑥ 仅将最终 `.usdz` 与 `.actions.json` 原子复制到 `Assets/avatar/auto-build/out/`，**严禁触碰 `out/textures/` 或 `out/minimate_phase1.*`**。

#### 5.5 `Assets/avatar/auto-build/scripts/validate_glb_ab.py`
- **CLI 契约**：`blender --background --factory-startup --python scripts/validate_glb_ab.py -- [--route route1|route2|all] [--blend <path>] [--usdz <path>]`（默认 `all`）
- **硬门禁断言集（任一项失败写报告并 `SystemExit(1)`）**：
  1. **通用契约（G-1 ~ G-6）**：`Face` 存在且含 52 个精确大小写 ARKit 名称；8 动作名称齐全；`Head`/`Neck` 骨骼存在；总三角面严格 `< 50,000`；所有贴图尺寸 `≤ 2048×2048`；USDZ 可由 `pxr.Usd.Stage.Open` 打开、唯一时间线名为 `actions` 且绑定 `skel:animationSource`、逐帧连续 `1..totalFrames` 与 `.actions.json` 一致、时间线不含 `blendShapeWeights`、`upAxis == "Y"`、`metersPerUnit == 1.0`、USDZ 含完整 52 ARKit 名称。
  2. **USDZ Zip 内部贴图完整性**：用 `zipfile.ZipFile` 检查 stage 中引用的每一个 `Sdf.AssetPath` 均存在于 `.usdz` 归档内且字节数 `> 0`。
  3. **骨骼轴向与蒙皮完整性**：USD `J_Bip_C_Head` 与 `J_Bip_C_Neck` 的 `bindTransforms` 旋转矩阵与 Phase 1 基准方向点积 `> 0.99`（确保 RealityKit 视线追踪无反向）；所有网格 `unweighted_verts == 0`、`max_influences <= 4`、每顶点权重和误差 `< 1e-4`；`z < 0.59` 区域零 `J_Bip_C_Head` 权重；`z < 0.21` 区域零跨腿权重。
  4. **方案 1 专属断言**：总面数 `== 49,888`；`Face` 拆分边界顶点在全部 52 键下最大位移 `< 1e-5 m`；全部 52 键最大位移 `> 0`（无死键）；核心表情位移下限达标（`eyeBlinkLeft/Right >= 15 mm`、`jawOpen >= 12 mm`、`mouthSmileLeft/Right >= 8 mm`、`browInnerUp >= 8 mm`、`cheekPuff >= 8 mm`）；USDZ 文件体积 `<= 10 MB`。
  5. **方案 2 专属断言**：严格 I-1 拓扑不变（`Face` 顶点 `== 4709`、三角面 `== 8280`、形态键块 `== 125`）；无 NaN/Inf 坐标；`eyeBlinkLeft=1.0` 与 `eyeBlinkRight=1.0` 时上下眼睑闭合正常（`EyeIris` 顶点未穿透闭合上睑前表面）；后脑/耳区（`y > 0.04`）无 `Face` 顶点突出到 GLB 头发外壳之外。
  6. **8 动作多帧防穿模断言**：在每条动作的 `25% / 50% / 75%` 关键帧求值 depsgraph，校验 `shyCover` 右手到脸最小距离 `>= 0.002 m`、`heart` 左右手间距 `>= 0.015 m`、`wave` 右手到脸/头最小距离 `>= 0.005 m`。
  - 输出结构化汇总报告至 `Assets/avatar/auto-build/reports/validation-glb-ab.md`。

#### 5.6 `Assets/avatar/auto-build/scripts/render_glb_ab.py`
- **CLI 契约**：`blender --background --factory-startup --python scripts/render_glb_ab.py -- [--quick] [--route route1|route2|all] [--use-usdrecord]`
- **渲染规范（Cycles CPU 沙盒安全）**：
  - 渲染引擎强制 `CYCLES` + `device = "CPU"`，默认 `samples = 20`（`--quick` 时 `12`）、`use_denoising = False`、`view_transform = "Standard"`、`exposure = -0.35`；中性工作室布光（世界底色 `(0.86, 0.87, 0.91)` strength `0.45`；Area Key `energy=75`、Fill `energy=35`、Rim `energy=50`），防高光过曝；
  - 对 `route1`、`route2` 分别输出到 `renders/glb-ab/route{1,2}/`：
    - 三视图：`model_front.png`、`model_side.png`、`model_back.png`（`512×640`）
    - 特写：`face_closeup.png`、`head_closeup.png`、`face_three_quarter.png`（3/4 视角重点审检方案 2 脸/颊/刘海/下巴接缝，`640×640`）
    - 8 情绪网格（直读 `expression-presets.json`）：`expressions/<emo>.png` + 拼图 `expression_grid.png`（`--quick` 模式跳过动作与滑杆，保留三视图+特写+核心 4 情绪）
    - 9 ARKit 关键滑杆冒烟网格：`arkit_smoke/<name>.png` + 拼图 `arkit_smoke_grid.png`（`eyeBlinkLeft`、`eyeBlinkBoth`、`jawOpen`、`mouthSmileBoth`、`mouthFrownBoth`、`mouthPucker`、`gazeLeft(eyeLookOutLeft+eyeLookInRight)`、`browInnerUp`、`cheekPuff`）
    - 8 动作抽帧表：`actions/<tag>_{0,1,2}.png`（起/峰/回 3 关键帧）+ 拼图 `actions_contact_sheet.png`
    - USDZ PBR 回读预览：通过 `bpy.ops.wm.usd_import` 导入成品 `.usdz` 后用相同 Cycles CPU 灯光渲染 `usd_preview_front.png`、`usd_preview_back.png`、`usd_preview_face34.png`（若显式传入 `--use-usdrecord` 则改调 `/usr/bin/usdrecord`）；
  - 生成 `Assets/avatar/auto-build/renders/glb-ab/review.html`：
    - 四列并排：**原画参考（`../../../reference/three-view.jpg`） | Phase 1 旧版（`../phase1/model_*.png`） | 方案 1（整模保留） | 方案 2（保脸换件）**；
    - 依次展示：① 指标总表（面数、USDZ 体积、形态键数、门禁结果、核心优缺点摘要）；② 三视图并排对比（正/侧/背）；③ 脸部特写 + 3/4 接缝特写对比；④ App 8 情绪预设网格对比（含 `../../../reference/expression-sheet.jpg`）；⑤ 9 ARKit 关键滑杆逐项并排对比；⑥ 8 动作抽帧对比；⑦ USDZ PBR 回读预览对比与 Quick Look 命令；⑧ 方案 1 vs 方案 2 勾选打分表（纯本地浏览器态，不写仓库）。

---

### 6. 原子化施工步骤（自底向上）

- **Step 0：准备 gitignored GLB 工作副本并记录基线校验**
  - 操作：创建 `Assets/avatar/auto-build/work/glb-ab/`，从 `/tmp/mini-mate-avatar-lite.glb` 复制一份只读副本至 `Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb`（验证被 `.gitignore` 忽略）；记录 `out/minimate_phase1.usdz` 与 `App/MiniMate/Resources/Avatar/minimate.usdz` 的 SHA-256 哈希基线。
  - 最小验证命令：
    ```bash
    mkdir -p Assets/avatar/auto-build/work/glb-ab && cp /tmp/mini-mate-avatar-lite.glb Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb
    shasum -a 256 Assets/avatar/auto-build/out/minimate_phase1.usdz App/MiniMate/Resources/Avatar/minimate.usdz
    git status --short
    ```

- **Step 1：实现共用底层 `glb_ab_common.py`（焊接 / 25 骨骨架 / 解剖蒙皮 / GLB 8 动作）**
  - 改动文件：`Assets/avatar/auto-build/scripts/glb_ab_common.py`
  - 改动要点：实现 §5.1 全部接口；内置 `--self-test` 冒烟入口（在内存中导入焊接 GLB、构建骨架、赋权重、生成 8 动作并打印焊接流形指标、权重统计、动作范围）。
  - 最小验证命令：
    ```bash
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/glb_ab_common.py -- --self-test
    ```

- **Step 2：实现方案 1 构建脚本 `build_glb_route1.py`**
  - 改动文件：`Assets/avatar/auto-build/scripts/build_glb_route1.py`
  - 改动要点：按 §5.2 拆出 `Face` / `Body`（`DataTransfer` 连续法线，总面 `49,888`）、绑骨、生成 52 个边界归零的程序化 ARKit 形态键与 8 动作，落盘 `work/glb-ab/minimate_glb_route1.blend`。
  - 最小验证命令：
    ```bash
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route1.py
    ```

- **Step 3：实现方案 2 构建脚本 `build_glb_route2.py`**
  - 改动文件：`Assets/avatar/auto-build/scripts/build_glb_route2.py`
  - 改动要点：按 §5.3 切脸窗口 + 保护边缘 UV 减面控面至 `~38,500`、导入 `minimate_phase1.blend` `Face`（不改拓扑）、回调 `jawOpen`、施加全 125 键一致 C² 包子脸变形场（含后脑内缩）、生成 GLB 校色贴图并转 `Principled BSDF` PBR、绑骨与 8 动作，落盘 `work/glb-ab/minimate_glb_route2.blend`。
  - 最小验证命令：
    ```bash
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route2.py
    ```

- **Step 4：实现统一导出 `export_glb_ab.py` 与确定性校验 `validate_glb_ab.py`**
  - 改动文件：`Assets/avatar/auto-build/scripts/export_glb_ab.py`、`Assets/avatar/auto-build/scripts/validate_glb_ab.py`
  - 改动要点：按 §5.4 临时目录安全导出两套 `.usdz` + `.actions.json`（不触碰 `out/textures/`）；按 §5.5 运行全量硬门禁并产出 `reports/validation-glb-ab.md`。若校验发现动作穿模、方案 2 接缝/眨眼间隙或方案 1 边界漏位移，立即回到对应 `build_glb_route{1,2}.py` 或 `glb_ab_common.py` 调参至全项绿灯。
  - 最小验证命令：
    ```bash
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/export_glb_ab.py
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/validate_glb_ab.py
    ```

- **Step 5：实现 Cycles CPU 对比渲染与 `review.html` 生成脚本 `render_glb_ab.py`**
  - 改动文件：`Assets/avatar/auto-build/scripts/render_glb_ab.py`
  - 改动要点：按 §5.6 先跑 `--quick` 快速检查三视图、脸部与 3/4 接缝特写并肉眼读图核对（如发现方案 2 五官偏移/色差/接缝露洞或方案 1 闭眼/微笑不自然，立即迭代修参重跑 Step 2–4），肉眼确认达标后再跑全量渲染产出完整 `renders/glb-ab/review.html`。
  - 最小验证命令：
    ```bash
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/render_glb_ab.py -- --quick
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/render_glb_ab.py
    ```

- **Step 6：补充文档与全量回归验收**
  - 改动文件：`Assets/avatar/auto-build/README.md`
  - 改动要点：在 `README.md` 末尾补充 GLB A/B 管线说明与命令，不改动既有 Phase 0 / Phase 1 段落；执行 §7.2 完整门禁（含 Phase 1 防回归校验、错误路径负例测试、SHA-256 基线比对与 `git status` 检查）。
  - 最小验证命令：见 §7.2。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标脚本/命令 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `glb_ab_common.py --self-test` | 正例 | GLB 焊接 + 25 骨骨架 + 解剖蒙皮 + 8 动作 | 焊接后 `verts == 24908`、`tris == 49888`、`boundary_edges == 0`、`non_manifold == 0`；`unweighted == 0`、`max_influences <= 4`、`abs(sum - 1.0) < 1e-4`；`actions == 8` |
| `validate_glb_ab.py --route route1` | 正例 | 方案 1 `.blend` + `.usdz` + `.actions.json` 全门禁 | 全部 G-1–G-6 通过；`tris == 49888 < 50000`；`Face` 52/52 ARKit 精确匹配；USDZ zip 内 100% 贴图存在且 `<= 2048²`；`actions` 单时间线连续且无 `blendShapeWeights`；`USDZ <= 10 MB` |
| `validate_glb_ab.py --route route2` | 正例 | 方案 2 `.blend` + `.usdz` + `.actions.json` 全门禁 | 全部 G-1–G-6 通过；总面数 `44000 <= tris < 50000`；`Face` 严格 I-1 不变（`verts == 4709`、`tris == 8280`、`key_blocks == 125`、52/52 ARKit）；USDZ zip 内全部 `Body` + `Face` 贴图存在且 `<= 2048²` |
| `validate_glb_ab.py`（两路由） | 边界 | 骨骼轴向、权重隔离、形变边界与多帧防穿模 | USD `Head`/`Neck` `bindTransforms` 与 Phase 1 方向点积 `> 0.99`；`z < 0.59` 无 `Head` 权重；`z < 0.21` 零跨腿权重；方案 1 `Face` 边界 52 键最大位移 `< 1e-5 m` 且核心键满足最小位移下限；方案 2 闭眼无虹膜穿透且后脑 0 点突出；`shyCover` 手脸距 `>= 0.002 m`、`heart` 双手距 `>= 0.015 m`、`wave` 手脸距 `>= 0.005 m` |
| `build_glb_route1.py --glb /nonexistent.glb` | 异常反例 | 缺失 GLB 输入路径 | 立即返回非零退出码（`rc != 0`），输出明确错误提示，且不生成或损坏既有 `.blend` |
| `export_glb_ab.py --route route1`（缺失 `.blend` 临时指向） / `validate_glb_ab.py --blend /nonexistent.blend` | 异常反例 | 缺失上游产物或非法参数 | 立即返回非零退出码（`rc != 0`），不清空 `out/textures/`，不产生空/损坏 `.usdz` |
| `render_glb_ab.py` | 正例 | 全套 A/B 审核图与 `review.html` 完整性 | `renders/glb-ab/review.html` 存在；HTML 内所有本地 `<img src="...">` 相对路径均指向存在的非空文件（`size > 1024 B`），涵盖参考图、Phase 1、方案 1、方案 2 |
| `validate_phase1.py` + SHA-256 比对 + `git status` | 兼容回归 | 既有 Phase 1 与 App 资产零破坏 | `validate_phase1.py` 输出 `VALIDATION_OK`；`out/minimate_phase1.usdz`、`App/MiniMate/Resources/Avatar/minimate.usdz` SHA-256 与 Step 0 完全一致；`git status` 中无任何未忽略的 `.glb`/`.blend`/`.usdz`/`.png` 产物 |

#### 7.2 完整门禁命令清单
```bash
# 1. 共用模块冒烟自检
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/glb_ab_common.py -- --self-test

# 2. 双路线完整构建 + 导出 + 硬门禁校验
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route1.py
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route2.py
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/export_glb_ab.py -- --route all
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/validate_glb_ab.py -- --route all

# 3. Cycles CPU 全套 A/B 对比渲染与 review.html 链接完整性校验
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/render_glb_ab.py -- --route all
python3 -c '
import re
from pathlib import Path
html_path = Path("Assets/avatar/auto-build/renders/glb-ab/review.html")
text = html_path.read_text(encoding="utf-8")
imgs = re.findall(r"<img[^>]+src=\"([^\"]+)\"", text)
assert len(imgs) >= 16, f"too few imgs: {len(imgs)}"
missing = [s for s in imgs if not (html_path.parent / s).resolve().exists() or (html_path.parent / s).resolve().stat().st_size < 1024]
assert not missing, f"missing/empty review images: {missing}"
print(f"REVIEW_HTML_LINKS_OK count={len(imgs)}")
'

# 4. 异常反例负向门禁（必须返回非零退出码）
! blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route1.py -- --glb /tmp/does-not-exist-minimate.glb
! blender --background --factory-startup --python Assets/avatar/auto-build/scripts/validate_glb_ab.py -- --blend /tmp/does-not-exist.blend

# 5. Phase 1 零回归 + 基线哈希 + 仓库干净度检查
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/validate_phase1.py
shasum -a 256 Assets/avatar/auto-build/out/minimate_phase1.usdz App/MiniMate/Resources/Avatar/minimate.usdz
git status --short
```

---

### 8. 项目附加产出要求
- 落盘纯文本验证报告：`Assets/avatar/auto-build/reports/validation-glb-ab.md`（由 `validate_glb_ab.py` 生成，包含方案 1 与方案 2 全部定量指标对比表与逐项 ✅/❌ 结果）。
- 更新 `Assets/avatar/auto-build/README.md`：在末尾追加 GLB A/B 对比管线运行顺序、产物路径与打开 `renders/glb-ab/review.html` 方式。
- 待用户最终明确确认验收并进入收口时，同步更新 `docs/CODEBASE_MAP.md`（补充 `Assets/avatar/auto-build/scripts/` 下的 GLB A/B 对比管线入口）与 `docs/HANDOFF_LEDGER.md`（记录本次 A/B 交付与拍板结果）。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、高斯形变核半径/幅度与 Cycles 曝光/相机边距的精细视觉调优、注释与格式调整（不改变对外脚本 CLI、产物路径、硬门禁断言底线与只读边界）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定接口/契约与仓库现状冲突（如 `minimate_phase1.blend` 缺失或 `Face` 顶点数与 `4,709` 不符）；
  2. 需要修改 §4.1 文件改动表之外的文件（尤其是 `App/`、`Packages/`、`avatar_common.py` 或 Phase 1 脚本/产物）；
  3. 需要放宽 `< 50,000` 面数、52 ARKit 名称、8 动作、I-1 `Face` 拓扑不变性或贴图完整性等任一硬门禁；
  4. 需要放宽隐私、只读或沙盒隔离红线；
  5. 实测发现方案 2 变形场或方案 1 程序化形变出现无法通过调参消除的严重视觉破面/穿模阻断。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **复审通道**：单节点独立只读高思考审查员 `reviewer`（模型：`Gemini 4 Neon (High)`），共 **3 轮**，**一致通过（阻断项 = 0）**，每轮送审前后均通过纯只读整树指纹核验零修改，审查节点已回收。
- **Round 1（需修改：4 阻断 / 4 非阻断）**：
  - 阻断 #1：`glb_ab_common.py` 卫衣下摆误绑手臂骨导致 `wave`/`shyCover` 扯起下摆（`278.6 mm`）→ 增加 `arm_sep_x` 躯干-袖管解剖斜线锁与拉普拉斯屏障，复测双路由 `max_hem_arm_w=0.0000`、`hemLift=0.0mm`。
  - 阻断 #2：`build_glb_route1.py` `eyeBlink` 与 `mouthFunnel` 产生 62 个翻转三角面 → 改为保序单调压缩映射与光滑线性收缩，复测 52 键 `flipped={}`。
  - 阻断 #3：`validate_glb_ab.py` 闭眼虹膜穿透断言在 `Basis` 假阳性、空集返回 `999.0`、缺翻转面与全 125 键有限值检查 → 全面补齐硬断言并实测反证 `Basis` 确定性失败。
  - 阻断 #4：`render_glb_ab.py` 指标总表硬编码过期数字、`--use-usdrecord` 漏生成 `face34` → 改为动态解析报告并补齐 3 视角。
  - 4 项非阻断建议（死代码、`route2` 孤立对象清理保持骨架名 `Armature`、`expression-sheet.jpg` 移至第 4 节、清理旧 PNG）一并完成。
- **Round 2（需修改：1 阻断 / 1 非阻断）**：
  - 阻断 #1：`render_glb_ab.py:244` 正则未匹配 `validation-phase1.md` 中的 `triangles=39032` → 修正为 `r"triangles\s*=\s*([0-9,]+)"` 并禁止静默回退 `"-"`，重生成 `review.html` 实测 `<td>39,032</td>`。
- **Round 3（通过：0 阻断 / 1 非阻断）**：
  - 全部 6 类攻击面通过；剩余 1 项非阻断建议（`--use-usdrecord` 沙盒外可选参数区分三视角相机 prim）留待后续按需处理。
- **最终验收实测证据**：
  - `glb_ab_common.py --self-test`：`SELF_TEST_OK verts=24908 tris=49888 bones=25 textures=3 actions=8 arkit=52 presets=8`
  - `validate_glb_ab.py --route all`：`GLB_AB_VALIDATION_OK`（`reports/validation-glb-ab.md` 共 **37 项 ✅**：route1 19/19，route2 18/18；route1 `49,888` 面 / `4.81 MB`，route2 `46,780` 面 / `10.57 MB`）
  - `render_glb_ab.py --route all` + 链接检查：`REVIEW_HTML_VERIFIED count=61 phase1=39,032`
  - 异常反例测试：`NEGATIVE_TESTS_OK`；Phase 1 零回归：`validate_phase1.py` `VALIDATION_OK triangles=39032`；两份 `minimate*.usdz` SHA-256 维持 `07d42665c8a7908c53633c3417b0ae4f6f141e978f5bcc6bca8a30865072fc6d`。
- **验收收口台账待办（待用户明确确认验收后落盘）**：
  - `docs/HANDOFF_LEDGER.md`：记录 `002-m1-avatar-glb-ab-compare` 已产出双候选 USDZ 与 `renders/glb-ab/review.html`、新增 2 个环境陷阱（GLB 宽大卫衣下摆需解剖斜线隔离防手臂权重泄漏；VRoid `Face` 从 `minimate_phase1.blend` 追加后需自动检测 `+Y` 翻转 180° 并清理未链接孤立对象）、非阻断待办（`--use-usdrecord` 按需补三视角 USD 相机）。
  - `docs/CODEBASE_MAP.md`：在 `Assets/avatar/auto-build/scripts/` 节补充 GLB A/B 对比管线 6 个新脚本入口与 `reports/validation-glb-ab.md`。
