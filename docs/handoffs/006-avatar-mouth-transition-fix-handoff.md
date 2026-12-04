# 006-avatar-mouth-transition-fix 执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `a584d18`（**重要**：工作区当前含尚未提交的 `003-m2-phase8-us6` 改动，共 6 处已修改文件 + 5 个未跟踪文件，见 §4.2，待本嘴部修复完成后与 US6 一并收尾提交，实施方严禁清理、回滚或触碰这些文件）
- **关键基线**：
  - 本机 Blender：`5.3.0`（`/opt/homebrew/bin/blender`，内建 Python + `mathutils.bvhtree.BVHTree` + `pxr` + NumPy 2.x）
  - 源资产：`Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb`（2.8 MB）与参考基线 `Assets/avatar/auto-build/out/minimate_phase1.usdz`（用于 Head/Neck 骨骼轴向点积门禁）
  - 打包工具：macOS 系统 `/usr/bin/usdzip`
  - 运行时契约基线：`RuleBasedEmotionStateMachine.swift`（`lipSyncJawOpenScale = 0.80`、`lipSyncMouthFunnelScale = 0.35`）、`expression-presets.json`（8 情绪）、`InternalExpressionPreset.defaultPout`（`mouthPucker = 0.85, cheekPuff = 0.35`）
- **拍板决议摘要**：`1A + 2A + 3A`（用户确认全部按推荐项施工：1A 纯 006 资产层根治 + 同步 `minimate.{usdz,actions.json}`；2A `jawOpen == 0` 严格隐藏 `open_mouth_disc`；3A `validate_glb_ab.py` 新增连续口型过渡 BVH 硬门禁 + `render_glb_ab.py` 增补 `mouth_transition_grid.png` 挂入 `review.html`）

> **红线声明**
> - 完整继承 `AGENTS.md` 全部红线：
>   - **开发 / Debug 隐私红线**：严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；
>   - **密钥与语音样本红线**：API Key 仅存 Keychain / 环境变量，严禁写入仓库/日志/夹具；严禁读取或提交 `Assets/voice-samples/`；
>   - **只读素材保护**：严禁修改 `Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/` 与 `docs/handoffs/` 历史执行单；
>   - **技术约束**：零新增第三方依赖；Swift 6 严格并发；
> - **保护未提交 US6 工作区**：严禁对 §4.2 所列 `003-m2-phase8-us6` 未提交文件执行修改、`git checkout`、`git restore` 或 `git clean`；
> - **收口红线**：设计阶段仅创建本执行单；实施完成且未经用户明确确认验收前，不得勾选任何任务清单，不得 `git commit`，不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：彻底根治小瓜 3D 形象（006 Route 1 `minimate.usdz`）在嘴巴开合过渡期间（说话音节起伏、轻声 `gentle`、微笑情绪过渡等）出现的「嘴角两根黑线」视觉瑕疵，同步补齐自动化连续过渡硬门禁与对比渲染，重构建并同步 App 打包资产。
- **选择理由**：主会话已定题——该问题在 `003-m2-phase8-us6` 真机验收中普遍复现（常规音量与轻声 `gentle` 下均明显可见），直接影响 US6 口型同步观感，需在 US6 验收收尾提交前一并根治。已核验全部前置依赖：`mini-mate-avatar-lite.glb`、`minimate_phase1.usdz`、Blender 5.3.0 与 Route 1 导出/校验管线均在位可用，无阻断项。
- **摸底关键发现（基于 `minimate_glb_route1.blend` 真实三角网格 BVH 射线实测）**：
  对当前打包资产按 `RuleBasedEmotionStateMachine` 真实口型轨迹（`jawOpen = level * 0.80`、`mouthFunnel = level * 0.35`，叠加全部 8 情绪预设）做逐顶点精确法向深度测量（`clearance = y_overlay - y_skin_exact`，负值=露在皮肤前方可见，正值=藏于皮肤后方不可见），定位出 **5 个叠加几何成因**，与真机现象 100% 吻合：
  1. **`mouthSmileLeft/Right` 在闭嘴态（`jawOpen = 0`）直接把 `open_mouth_disc` 拽出皮肤表面，导致 `ω` 与 `D` 长期同屏叠加（`gentle` / `happy` / `playful` / `shy` 头号元凶）**：`build_glb_route1.py:830-856` 中，`mouthSmile` 把嘴周皮肤向上提拉 `+6 mm`，将后收的下巴皮肤带入 `z = 0.703` 区域，导致嘴部中心皮肤后退 `+1.03 mm`（`gentle`）至 `+1.57 mm`（`happy`）；同时却把 `open_mouth_disc` 水平拉宽 `+0.52 * rx`（双侧合计 `+1.04 * rx`）并向下拉伸，且 **`d[vi, 1] = 0`（零曲面深度补偿）**。实测结果：即便在 **`level = 0.00`（`jawOpen = 0` 完全闭嘴）**，`gentle` 已有 `14/18` 外圈顶点露出皮肤 `-1.67 mm`（现有静态渲染图 `gentle.png` / `shy.png` / `mouthSmileBoth.png` 中已肉眼可见 `ω` 线下方露出粉红舌/嘴盘），`happy`（说话停顿 `level = 0` 时）更有 **`18/18` 全部顶点露出 `-2.83 mm`**，而宽度达 `±27.3..30.1 mm` 的 `omega_ribbon` 也完整露在皮肤前（`-2.68..-0.88 mm`）——两翼直接从 `D` 嘴左右两侧伸出，形成两根醒目的深褐色嘴角黑线！且每次音节起落（`level` 穿越 `0.00 ↔ 0.14`）都在「`D` 嘴 + 嘴角双黑线」与「纯 `D` 嘴」间反复闪烁。
  2. **`_surface_y_sampler` 的 `8 mm` 高斯平滑产生 `1.33 mm` 中心-嘴角深度偏置，导致 `omega_ribbon` 中心先消失、嘴角两翼后隐藏（`neutral` / `sad` / `concerned` 与所有开合过渡帧的普遍元凶）**：`build_glb_route1.py:421-433` 用 `sigma = 0.008 m` 高斯平均近似曲面，削平了鼻唇中线的凸起，导致 `Basis` 静息态下 `omega_ribbon` 中心（`x = 0`）仅浮在真实皮肤前 **`-0.14 mm`**，而左右嘴角（`|x| = 15..22.5 mm`）竟浮在皮肤前 **`-1.47 mm`**（相差 **10.5 倍**！）；`mouthFrown`（`:872`）再用常量 `d[y] = -1.2 mm` 叠加，令 `sad`/`concerned` 嘴角浮出 `-1.65 mm` 而中心仅 `-0.17 mm`。于是只要 `jawOpen` 微微张开（`level = 0.04..0.12`），`omega_ribbon` 中心率先沉入皮肤（`+0.57..+1.29 mm`），而**左右两翼在 `|x| = 7.5..22.5 mm` 处仍悬在皮肤前方（`-0.94..-0.20 mm`）**，在脸颊两侧形成两根孤立黑线！
  3. **`mouthFunnel` 在 `omega_ribbon` 上反向施力（`-7.5 mm` 向前拉）且推前中心皮肤（`-5.5 mm`），直接与 `jawOpen` 拔河**：`build_glb_route1.py:875-882` 中，`mouthFunnel` 把 `omega_ribbon` 向 `-Y`（前方）拉 `-7.5 mm`，恰好与 `jawOpen`（`+22 mm` 向后藏）方向相反，抵消了说话期约 `15%` 的退隐速度；同时把中心皮肤向前推 `-1.92 mm`（`mouthFunnel = 0.35`），既加速吞没 `omega` 中心（放大嘴角双黑线），又压住无 `mouthFunnel` 补偿的 `open_mouth_disc`，拖慢张嘴出现时机。
  4. **`open_mouth_disc` 在 `Basis` 采用平面 `rest_y` 且缺少 `mouthFrown` 追踪，导致 `neutral` 半露、`sad`/`concerned` 出现无嘴死区**：`Basis` 时 `disc` 底边仅藏 `+0.16 mm`（舌尖甚至 `-0.02 mm` 刚触皮），顶边却藏 `+1.79 mm`，`neutral` 开口时底边先露而顶边直到 `level = 0.40` 才完整露出；`sad`/`concerned` 下皮肤前移 `-1.15..-1.45 mm`，将 `disc` 深埋 `+1.92..+2.23 mm`，造成 `level ∈ [0.10, 0.30]` 整段无嘴空白区（此外 `pout` 静态也有 `3/18` 顶边描边顶点微埋 `+0.15 mm`）。
  5. **纯资产层即可 100% 根治（已在 Blender 5.3 内存中完成 1,267 帧全组合实测验证）**：采用精确三角网格 BVH 皮肤采样 + 嘴角优先内收退隐 + `open_mouth_disc` 全表情严格贴合曲面隐藏 + `mouthFunnel` 刚体同向追踪后，实测全 52 键 **0 三角面翻转**，全部 8 情绪 `level ∈ [0, 1]` 说话扫描 + 8 情绪淡入斜坡 + `pout` 淡入斜坡均达成 **0 嘴角孤立黑线**、**0 闭嘴漏盘**、**0 棕色描边先于口腔露头**、**3/4 视角最大前突 `<= 8.38 mm`**，且无需改动任何 Swift 状态机代码或破坏既有锁定单测。

### 2. 待用户拍板的决策清单

1. **修复边界：纯 006 资产层根治 vs 资产层 + 状态机运行时微调**
   - **1A（推荐）**：仅在 006 资产管线（`build_glb_route1.py` / `validate_glb_ab.py` / `render_glb_ab.py`）根治几何与形态键成因，重构建并同步 `App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}`，**零改动 Swift 业务代码与既有单测**。理由：一次性覆盖说话、情绪淡入淡出、静态 `gentle`/`shy`、`pout` 过渡及调试面板手动滑杆全部路径；不破坏 `MMEmotionTests` 对 `jawOpen = level * 0.80` / `mouthFunnel = level * 0.35` 的精确锁定断言；且与当前未提交的 `003-m2-phase8-us6` 改动文件零交集、零冲突。
   - **1B**：资产层根治 + 在 `RuleBasedEmotionStateMachine` Step 4 口型层额外增加小音量滞回/死区（或调整 `lipSyncMouthFunnelScale`）。*差量：若选 1B，需在下篇 §4 文件改动表新增 `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift` 与对应 `MMEmotionTests`（`ConversationTransitionTests.swift` / `AvatarCueTests.swift`），在 §5 增加 Step 4 滞回/缩放契约，并在 §7 调整既有单测断言。建议优先采纳 1A，真机复测如仍觉得轻声下 `ω ↔ D` 音节切换过频再另行评估滞回。*

2. **`gentle` / `shy` 静态闭嘴微笑的视觉形态（`jawOpen == 0` 语义）**
   - **2A（推荐）**：严格遵守 `jawOpen == 0` 为闭嘴态的契约——`open_mouth_disc` 在 `jawOpen == 0` 且 `mouthPucker == 0` 时全情绪 100% 隐藏于皮肤后方，静态 `gentle` / `shy` / `mouthSmileBoth` 呈现纯粹干净的微笑 `ω` 弧线（消除旧渲染图中 `ω` 线下意外露出的粉红舌点）；而 `happy`（`jawOpen = 0.20`）与 `playful`（`jawOpen = 0.15`）完整保留可爱的 `D` 型大笑嘴。
   - **2B**：保持资产层 `jawOpen == 0` 干净契约，同时在 `expression-presets.json` 给 `gentle` 显式增加 `jawOpen: 0.14` 使其静态呈现微张 `D` 嘴。*差量：若选 2B，需在 §4 文件改动表新增 `Packages/MiniMateKit/Sources/MMEmotion/Resources/expression-presets.json`，在 §5 补充 `gentle` 预设权重变更，并在 §7 核对 `ExpressionPresetTests.swift` 断言。*

3. **自动化门禁与离线渲染验收扩展**
   - **3A（推荐）**：在 `validate_glb_ab.py`（`route1`）新增「嘴部开合连续过渡几何门禁」（覆盖全部 8 情绪 `level ∈ [0, 1]` 扫描、跨情绪中点 `happy→sad`、8 情绪及 `pout` 淡入斜坡、静/动态完整回归），并在 `render_glb_ab.py`（`route1` 非 `--quick`）增补 4×6 口型开合过渡特写对比图 `renders/glb-ab/route1/mouth_transition_grid.png` 并挂入 `review.html`。
   - **3B**：仅在 `validate_glb_ab.py` 新增确定性硬门禁，不修改 `render_glb_ab.py`。*差量：若选 3B，从 §4 文件改动表移除 `Assets/avatar/auto-build/scripts/render_glb_ab.py`，并在 §6/§7 省略 `mouth_transition_grid.png` 生成与核查。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `_surface_y_sampler` | `Assets/avatar/auto-build/scripts/build_glb_route1.py:421-433` | 现用 `sigma = 0.008` 高斯曲面采样；**保留供 Part 3 `EyelidLash` 使用及兜底**，嘴部挂件改用精确 BVH 皮肤采样 |
| `append_2d_mouth_rig_to_face` | `Assets/avatar/auto-build/scripts/build_glb_route1.py:436-631` | 构造 Part 1 `omega_ribbon`（50 顶 48 面）、Part 2 `open_mouth_disc`（49 顶：1 center + 18 inner + 18 outer + 1 tongue_c + 11 tongue）、Part 3 `EyelidLash`（**严禁改动 Part 3 任何坐标与常量**） |
| `build_procedural_arkit_52` | `Assets/avatar/auto-build/scripts/build_glb_route1.py:643-1014` | 计算全部 52 个 ARKit 形态键；末尾 `:976` 统一乘 `edge_fade[:, None]`；重点重构 `jawOpen`（`:792-816`）、`mouthSmileLeft/Right`（`:827-856`）、`mouthFrownLeft/Right`（`:859-873`）、`mouthFunnel`（`:875-882`）、`mouthPucker`（`:883-902`） |
| `gc.load_expression_presets` / `gc.compose_grid` | `Assets/avatar/auto-build/scripts/glb_ab_common.py:98` | 加载 `expression-presets.json` 8 情绪权重与拼图工具；`validate_glb_ab.py` 与 `render_glb_ab.py` 必须复用，禁止硬编码重复预设 |
| `validate_route`（route1 分支） | `Assets/avatar/auto-build/scripts/validate_glb_ab.py:335-400` | 现有 `route1` 形态键校验（面数 `[48000, 50000)`、边界零位移 `<1e-5 m`、52 键零翻转、无死键且核心位移达标）；在此区块末尾追加新的连续口型过渡门禁 |
| `render_route` / `generate_review_html` | `Assets/avatar/auto-build/scripts/render_glb_ab.py:151-238`, `:271-473` | Cycles CPU 离线批量渲染与 `review.html` 生成；`route1` 非 `--quick` 分支追加 `mouth_transition_grid.png` |
| `export_route` | `Assets/avatar/auto-build/scripts/export_glb_ab.py:148-235` | 导出单时间线 USDZ + `actions.json`（只运行不修改） |
| `RuleBasedEmotionStateMachine.pose(at:)` Step 4 | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:862-867` | 只读参考：`jawOpen = level * 0.80`、`mouthFunnel = level * 0.35`；本任务**严禁修改** |
| `InternalExpressionPreset.defaultPout` | `Packages/MiniMateKit/Sources/MMEmotion/InternalExpressionPreset.swift:27-40` | 只读参考：`mouthPucker = 0.85, cheekPuff = 0.35`（加眉/眼权重）；本任务**严禁修改** |
| `RealityKitAvatarRenderer` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:168-249` | 只读参考：逐帧写回 52 ARKit 形态键权重（阈值 `0.001`）；本任务**严禁修改** |

#### 3.2 环境与第三方依赖实测陷阱

- **沙盒内 Blender 渲染器崩溃**：macOS 沙盒无 Metal 上下文，`BLENDER_EEVEE` 与 `/usr/bin/usdrecord` 会触发 SIGSEGV（exit 139）→ 必须继续使用 `render_glb_ab.py` 默认的 Cycles CPU + `wm.usd_import` 回读模式（**严禁传 `--use-usdrecord`**）。
- **Blender 5.3 内建 NumPy 2.x**：已移除 `ndarray.ptp()`，所有极差计算必须用 `np.ptp(arr)` 或 `float(np.max(arr) - np.min(arr))`。
- **`edge_fade` 禁止双重相乘**：`build_procedural_arkit_52` 末尾 `:976` 会对 `compute_delta(name)` 返回值统一乘 `edge_fade[:, None]`。预计算对称双侧皮肤形变构建 BVH 采样器时，须先以 `d_raw[:orig_n] * edge_fade[:orig_n, None]` 构造变形皮肤网格，但在 `compute_delta` 内部赋值给 `d[:orig_n]` 时必须使用**未乘 `edge_fade` 的原始皮肤增量 `d_raw[:orig_n]`**，避免皮肤形变被二次衰减。
- **沙盒内 `swift test` Clang Module Cache 权限**：默认缓存目录在沙盒内不可写 → 沙盒内运行 `swift test` 须带：
  `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`
- **`validate_glb_ab.py -- --route route1` 历史段保留**：脚本已支持单路线运行时保留 `validation-glb-ab.md` 中的 `route2` 记录；无需重建 `route2`。
- **工作区含未提交 `003-m2-phase8-us6` 改动**：详见 §4.2，全程严禁触碰或清理。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Assets/avatar/auto-build/scripts/build_glb_route1.py` | 修改 | 新增精确三角网格 BVH 皮肤采样器；将 `omega_ribbon` / `open_mouth_disc` Basis 改为精确曲面贴合；重构 `jawOpen` / `mouthSmileLeft/Right` / `mouthFrownLeft/Right` / `mouthFunnel` / `mouthPucker` 嘴部增量 |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py` | 修改 | 在 `route1` 校验分支新增确定性「嘴部开合连续过渡与防嘴角黑线」BVH 几何门禁（全 8 情绪说话扫描 + 跨情绪中点 + 9 淡入斜坡 + 静/动态回归 + 悬空上限） |
| `Assets/avatar/auto-build/scripts/render_glb_ab.py` | 修改 | 在 `route1`（非 `--quick`）新增 4×6 口型过渡特写网格图 `mouth_transition_grid.png` 并在 `review.html` 展示 |
| `Assets/avatar/auto-build/reports/validation-glb-ab.md` | 更新（脚本产出） | 运行 `validate_glb_ab.py -- --route route1` 自动刷新 `route1` 硬门禁报告（保留 `route2` 基线） |
| `App/MiniMate/Resources/Avatar/minimate.usdz` | 更新（同步产出） | 从 `Assets/avatar/auto-build/out/minimate_glb_route1.usdz` 逐字节同步（校验 SHA-256 一致） |
| `App/MiniMate/Resources/Avatar/minimate.actions.json` | 更新（同步产出） | 从 `Assets/avatar/auto-build/out/minimate_glb_route1.actions.json` 逐字节同步（校验 SHA-256 一致，预期与既有时间线 388 帧一致） |
| `specs/006-avatar-glb-upgrade/research.md` | 追加小节 | 记录本次嘴部开合过渡修复的实测根因、门禁指标与新产物 SHA-256 |

> 注：`Assets/avatar/auto-build/{work/, out/, renders/, textures/}` 位于 `.gitignore` 忽略目录，构建/导出/渲染会自动刷新本地产物，不进入 `git status`。

#### 4.2 明确不做清单（Non-Goals）

- **严禁修改任何未提交的 `003-m2-phase8-us6` 文件**（必须原封不动保留）：
  - `App/MiniMate/Screens/AvatarScreen.swift`
  - `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
  - `Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift`
  - `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`
  - `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - `Packages/MiniMateKit/Sources/MMConversation/ActionTimingResolver.swift`
  - `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift`
  - `Packages/MiniMateKit/Tests/MMConversationTests/ActionTimingResolverTests.swift`
  - `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
  - `docs/handoffs/003-m2-phase8-us6-avatar-sync-handoff.md`
- **严禁修改任何 Swift 运行时代码或表情预设 JSON**：不改 `RuleBasedEmotionStateMachine.swift`、`RealityKitAvatarRenderer.swift`、`expression-presets.json`、`InternalExpressionPreset.swift` 及任何现有 `MMEmotionTests`。
- **严禁修改 Part 3 `EyelidLash`、`eyeBlinkLeft/Right`、骨架、蒙皮权重或 9 动作关键帧**：不改 `glb_ab_common.py`、`export_glb_ab.py`、`build_glb_route2.py`、`avatar_common.py`、`build_phase1.py`。
- **严禁增删 `Face` / `Body` 顶点或三角面数量**：`Face` 必须保持原有 `orig_n` 皮肤顶点 + `50` `omega_ribbon` 顶点 + `49` `open_mouth_disc` 顶点 + `68` `EyelidLash` 顶点，总面数维持 `49,614`（`< 50,000`）。

---

### 5. 精确接口与行为契约

#### 5.1 精确三角网格皮肤采样器（`build_glb_route1.py`）

- **位置与签名**：`Assets/avatar/auto-build/scripts/build_glb_route1.py` 新增内部辅助函数：
  ```python
  def _make_exact_skin_y_sampler(
      skin_coords: np.ndarray,
      skin_tris: list[tuple[int, int, int]],
      fallback_sampler,
  ):
  ```
- **精确实现**：
  - 导入 `from mathutils import Vector` 与 `from mathutils.bvhtree import BVHTree`；
  - 用 `BVHTree.FromPolygons([Vector((float(p[0]), float(p[1]), float(p[2]))) for p in skin_coords], skin_tris)` 构造当前皮肤曲面的精确 BVH；
  - 返回 `sample(x: float, z: float) -> float`：自 `Vector((float(x), -0.5, float(z)))` 沿 `+Y`（`Vector((0.0, 1.0, 0.0))`、最大距离 `1.0`）做射线投射，命中返回 `float(loc.y)`，未命中回退 `float(fallback_sampler(x, z))`。
- **拓扑约束**：
  - 在 `append_2d_mouth_rig_to_face(face_obj)` 开头（追加任何嘴部/睫毛挂件之前），对原始 `face_obj.data.polygons` 做扇形三角化收集 `skin_tris: list[tuple[int, int, int]]`（此时所有多边形均属皮肤壳），并随 `mouth_rig["skin_tris"] = skin_tris` 返回给 `build_procedural_arkit_52`。
  - **边界/异常口径**：若 `skin_tris` 为空，立即 `raise SystemExit("Face 皮肤三角面列表为空")`（禁止静默回退）。

#### 5.2 `append_2d_mouth_rig_to_face` Basis 曲面贴合契约（`build_glb_route1.py`）

- **Part 1 `omega_ribbon`（保持 24 段 50 顶 48 三角面，保留原 `(x, z_center, half_w)` 造型）**：
  - 使用 `exact_skin_y = _make_exact_skin_y_sampler(orig_co, skin_tris, surf_y)`；
  - 定义随横向坐标 `u ∈ [-1, +1]` 变化的嘴角收紧余量：
    $$\text{rest\_clear}(u) = 0.00080 - 0.00020 \cdot u^2$$
    （中心 `-0.80 mm`、嘴角 `-0.60 mm`，既杜绝 Z-fighting 又确保嘴角先于中心藏入皮肤）；
  - 对 `top_row`（`z_t = z_center + half_w`）与 `bot_row`（`z_b = z_center - half_w`）**分别**以各自真实 `(x, z_v)` 采样 `ys_t = exact_skin_y(x, z_t)`、`ys_b = exact_skin_y(x, z_b)`，设置：
    - `vt = bm.verts.new((x, ys_t - rest_clear, z_t))`
    - `vb = bm.verts.new((x, ys_b - rest_clear, z_b))`
  - 在 `omega_meta` 中为每个顶点记录 `"rest_clear": rest_clear`（以及既有 `"u"`, `"row"`, `"x"`, `"y_surf"`, `"z"`, `"half_w"`）。
- **Part 2 `open_mouth_disc`（保持 49 顶：1 center + 18 inner + 18 outer + 1 tongue_c + 11 tongue，`cx = 0.0, cz = 0.7015, rest_scale = 0.22`）**：
  - 定义按部件分层的严格藏皮深度 `rest_depth(kind)`（正值表示位于皮肤 `+Y` 后方）：
    - `"tongue"` / `"tongue_c"`：`0.00060`（`+0.60 mm`，与口腔保 `0.10–0.12 mm` 前后防 Z-fighting 间距，同时距皮肤安全隐藏 `0.60 mm`，修复旧版 `-0.02 mm` 舌尖触皮）
    - `"center"`：`0.00070`（`+0.70 mm`）
    - `"inner"`：`0.00072`（`+0.72 mm`）
    - `"outer"`：`0.00078`（`+0.78 mm`，严格深于 `inner`，确保棕色描边绝不先于珊瑚口腔露出）
  - **废弃平面 `rest_y = cy_surf + 0.0011`**，对全部 49 个顶点按各自实际 `(x_v, z_v)` 分别置于 `y_v = exact_skin_y(x_v, z_v) + rest_depth(kind)`，并在 `disc_meta` 中记录 `"rest_depth": rest_depth(kind)`。
- **Part 3 `EyelidLash`**：**逐字保留不变**（仍使用 `surf_y`）。

#### 5.3 `build_procedural_arkit_52` 嘴部 7 形态键精确增量契约（`build_glb_route1.py`）

在 `build_procedural_arkit_52` 内提取 `skin_tris = mouth_rig["skin_tris"]` 与 `surf_y = mouth_rig["surf_y"]`，并在进入 `compute_delta` 前预计算双侧对称皮肤形变（**未乘 `edge_fade` 的原始皮肤增量**）与对应精确变形皮肤采样器：

1. **皮肤辅助函数扩展**：
   ```python
   def mouth_corner_g(s: float, sx: float = 0.024, sz: float = 0.018, cx_abs: float = 0.024) -> np.ndarray:
       return _gauss3(base, (s * cx_abs, -0.170, 0.703), (sx, 0.030, sz))
   ```
   （保持默认 `cx_abs = 0.024`，零影响 `mouthDimple*`、`mouthPress*`、`mouthStretch*` 等既有调用方！）
2. **预计算对称微笑 / 撇嘴变形皮肤采样器**：
   - 微笑皮肤原始增量（每侧 `s ∈ {+1.0, -1.0}`，将脸颊上提中心微移至 `cx_abs = 0.036` 以稳定嘴心皮肤且保留脸颊酒窝上扬）：
     - `g_sk = mouth_corner_g(s, 0.024, 0.018, cx_abs=0.036) * skin_mask`
     - `d_sk_smile_raw[s][:, 2] = g_sk * 0.0055`
     - `d_sk_smile_raw[s][:, 0] = s * g_sk * 0.0040`
     - `skin_smile_both = base[:orig_n] + (d_sk_smile_raw[1.0][:orig_n] + d_sk_smile_raw[-1.0][:orig_n]) * edge_fade[:orig_n, None]`
     - `y_skin_smile_both = _make_exact_skin_y_sampler(skin_smile_both, skin_tris, surf_y)`
   - 撇嘴皮肤原始增量（每侧 `s ∈ {+1.0, -1.0}`，`cx_abs = 0.034`）：
     - `g_sk = mouth_corner_g(s, 0.022, 0.018, cx_abs=0.034) * skin_mask`
     - `d_sk_frown_raw[s][:, 2] = -g_sk * 0.0045`
     - `skin_frown_both = base[:orig_n] + (d_sk_frown_raw[1.0][:orig_n] + d_sk_frown_raw[-1.0][:orig_n]) * edge_fade[:orig_n, None]`
     - `y_skin_frown_both = _make_exact_skin_y_sampler(skin_frown_both, skin_tris, surf_y)`
3. **`jawOpen`**：
   - 皮肤：保持原下巴柔和下垂 `g_chin * 0.013`，构造 `y_skin_jaw = _make_exact_skin_y_sampler(base[:orig_n] + d[:orig_n] * edge_fade[:orig_n, None], skin_tris, surf_y)`；
   - `omega_ribbon`（**嘴角优先 + 内收退隐**）：
     - `au = abs(meta["u"])`
     - `d[vi, 0] = -meta["x"] * 0.62`（横向收缩至 `0.38x`，保正雅可比零翻转）
     - `d[vi, 1] = 0.0155 + 0.0285 * (au * au)`（嘴角 `+44.0 mm` 在 `jawOpen ≈ 0.014` 率先隐入，中心 `+15.5 mm` 在 `jawOpen ≈ 0.052` 最后隐入）
   - `open_mouth_disc`（**均匀精准浮出，3/4 防悬空**）：
     - `target_x = cx + rx * 1.12`，`target_z = cz + rz * 1.24 - 0.0020`（保持原张嘴比例）
     - `local_surf = y_skin_jaw(target_x, target_z)`
     - `y_off = -0.0104`（`tongue`/`tongue_c`）、`-0.0100`（`outer`）、`-0.0102`（`center`/`inner`）
     - `d[vi] = (target_x, local_surf + y_off, target_z) - base[vi]`
4. **`mouthSmileLeft` / `mouthSmileRight`**（`s = +1.0 / -1.0`）：
   - 皮肤：`d[:orig_n] = d_sk_smile_raw[s][:orig_n]`（未乘 `edge_fade`，交由末尾 `:976` 统一乘一次）；
   - `omega_ribbon`：保持原 `(dx, dz)` 甜美上扬弧线，并以精确对称变形皮肤分配 `d[vi, 1]`：
     - `sw_l = float(_smoothstep(np.array((u + 0.15) / 0.85)))`
     - `sw_r = float(_smoothstep(np.array((-u + 0.15) / 0.85)))`
     - `side_w = sw_l if s > 0 else sw_r`
     - `dx = s * side_w * 0.0095`、`dz = side_w * (0.0072 * au * au) - (1.0 - au) * 0.0008`
     - `tx_both = meta["x"] + (sw_l - sw_r) * 0.0095`
     - `tz_both = meta["z"] + (sw_l + sw_r) * (0.0072 * au * au) - 2.0 * (1.0 - au) * 0.0008`
     - `ty_both = y_skin_smile_both(tx_both, tz_both) - meta["rest_clear"]`
     - `d[vi, 0] = dx`、`d[vi, 1] = (ty_both - base[vi, 1]) * (side_w / max(sw_l + sw_r, 1e-9))`、`d[vi, 2] = dz`
   - `open_mouth_disc`（**保持 `D` 笑嘴形状，同时在 `jawOpen = 0` 下 100% 藏于皮肤后方**）：
     - `dx_side = rx * 0.52`、`dz_side = (-rz * 0.08) if rz > 0.0 else (rz * 0.28)`
     - `tx_both = base[vi, 0] + 2.0 * dx_side`、`tz_both = base[vi, 2] + 2.0 * dz_side`
     - `ty_both = y_skin_smile_both(tx_both, tz_both) + meta["rest_depth"]`
     - `d[vi, 0] = dx_side`、`d[vi, 1] = 0.5 * (ty_both - base[vi, 1])`、`d[vi, 2] = dz_side`
5. **`mouthFrownLeft` / `mouthFrownRight`**（`s = +1.0 / -1.0`）：
   - 皮肤：`d[:orig_n] = d_sk_frown_raw[s][:orig_n]`；
   - `omega_ribbon`：保持原 `︵` 委屈下弯弧线，以 `y_skin_frown_both` 精确贴合曲面：
     - `z_sad = 0.7042 - 0.0052 * (u * u) + meta["row"] * meta["half_w"]`、`x_sad = meta["x"] * 0.62`
     - `sw_l = 0.5 + 0.45 * float(np.clip(u, -1.0, 1.0))`、`sw_r = 0.5 + 0.45 * float(np.clip(-u, -1.0, 1.0))`
     - `side_w = sw_l if s > 0 else sw_r`
     - `tx_both = meta["x"] + (x_sad - meta["x"]) * 0.65 * (sw_l + sw_r)`
     - `tz_both = meta["z"] + (z_sad - meta["z"]) * 1.00 * (sw_l + sw_r)`
     - `ty_both = y_skin_frown_both(tx_both, tz_both) - meta["rest_clear"]`
     - `d[vi, 0] = (x_sad - meta["x"]) * 0.65 * side_w`、`d[vi, 1] = (ty_both - base[vi, 1]) * (side_w / max(sw_l + sw_r, 1e-9))`、`d[vi, 2] = (z_sad - meta["z"]) * 1.00 * side_w`
   - `open_mouth_disc`（**追踪撇嘴皮肤前移，消除 `sad`/`concerned` 说话无嘴死区**）：
     - `ty_both = y_skin_frown_both(base[vi, 0], base[vi, 2]) + meta["rest_depth"]`
     - `d[vi, 1] = 0.5 * (ty_both - base[vi, 1])`
6. **`mouthFunnel`**（**刚体同向追踪皮肤，彻底消除与 `jawOpen` 的拔河**）：
   - 皮肤：`g = mouth_center_g(0.030, 0.030, 0.020) * skin_mask`；`d[:, 1] -= g * 0.0015`、`d[:, 0] -= x * g * 0.14`；
   - 构造 `y_skin_fun = _make_exact_skin_y_sampler(base[:orig_n] + d[:orig_n] * edge_fade[:orig_n, None], skin_tris, surf_y)`；
   - `omega_ribbon`：`tx = meta["x"] * 0.75`、`tz = meta["z"]`；`d[vi, 0] = tx - base[vi, 0]`、`d[vi, 1] = (y_skin_fun(tx, tz) - meta["rest_clear"]) - base[vi, 1]`；
   - `open_mouth_disc`：`tx = base[vi, 0] - meta["rx"] * 0.12`、`tz = base[vi, 2]`；`d[vi, 0] = tx - base[vi, 0]`、`d[vi, 1] = (y_skin_fun(tx, tz) + meta["rest_depth"]) - base[vi, 1]`。
7. **`mouthPucker`**（**嘴角优先退隐 + 加固 `pout` 顶边描边余量**）：
   - 皮肤：保持原 `d[:, 1] -= g * 0.0035`、`d[:, 0] -= x * g * 0.16`，构造 `y_skin_puck = _make_exact_skin_y_sampler(base[:orig_n] + d[:orig_n] * edge_fade[:orig_n, None], skin_tris, surf_y)`；
   - `omega_ribbon`：`au = abs(meta["u"])`；`d[vi, 0] = -meta["x"] * 0.62`、`d[vi, 1] = 0.0090 + 0.0260 * (au * au)`；
   - `open_mouth_disc`：保持 `target_x = cx + rx * 0.44`、`target_z = cz + rz * 0.48 + 0.0005`；`local_surf = y_skin_puck(target_x, target_z)`；`y_off = -0.0066`（`tongue`/`tongue_c`）、`-0.0062`（`outer`）、`-0.0064`（`center`/`inner`）；`d[vi] = (target_x, local_surf + y_off, target_z) - base[vi]`。

#### 5.4 `validate_glb_ab.py` 新增嘴部连续过渡硬门禁契约

- **位置**：`Assets/avatar/auto-build/scripts/validate_glb_ab.py` 新增辅助函数 `_evaluate_route1_mouth_transitions(face: bpy.types.Object) -> tuple[bool, str]`，在 `validate_route` 的 `route == "route1" and has_face` 分支（`:400` 之后）调用并调用 `rec("方案 1 嘴部开合连续过渡无嘴角黑线与漏盘", ok, detail)`。
- **拓扑自发现（禁止硬编码顶点索引）**：
  - 按材质名识别：`FaceMaterial_R1` → `skin_tris`；`MouthCavity` → `disc_center`（连接面数 == 18 的中心点）与 `disc_inner`（18 顶）；`MouthTongue` → `disc_tongue`（12 顶）；`MouthLine` 中与 `disc_inner` 共面的 18 顶为 `disc_outer`，其余 50 顶为 `omega_verts`。
  - 严格校验 `len(omega_verts) == 50`、`len(disc_inner) == 18`、`len(disc_outer) == 18`、`len(disc_tongue) == 12`、`len(disc_all) == 49`（不满足直接判 FAIL）。
  - 将 `omega_verts` 按 Basis `x` 升序分组为 25 对 `(top, bot)`（索引 `0..24`，中心索引为 `12`），`disc_inner` / `disc_outer` 各自按极角 `atan2(z - cz, x - cx)` 排序以 1-to-1 配对。
- **确定性扫描用例**（复用 `gc.load_expression_presets()`）：
  1. **8 情绪说话扫描**（复用 `expression-presets.json` 全部 8 情绪的非嘴/笑/撇权重，即去掉预置 `jawOpen`/`mouthFunnel`/`mouthClose` 后按 Step 4 叠加 `jawOpen = lvl * 0.80`、`mouthFunnel = lvl * 0.35`，`lvl = 0.00..1.00` 步长 `0.02` 共 51 帧/情绪）+ **跨情绪中点说话扫描**（`mouthSmileLeft/Right = 0.4, mouthFrownLeft/Right = 0.3` × 51 帧）；
  2. **8 情绪淡入斜坡**（`0%..100%` 步长 `4%` 共 26 帧/情绪）+ **`pout` 淡入斜坡**（`{"mouthPucker": 0.85, "cheekPuff": 0.35}` × 26 帧）；
  3. **静态与停顿关键帧**：8 静态情绪预设 + `pout` 静态 + `happy(lvl=0)` + `playful(lvl=0)`。
- **必须同时满足的 6 条硬断言**：
  1. `whiskers == 0`：所有扫描帧中，若 `omega_ribbon` 有任意可见段（`y < skin_y`），可见索引集合必须包含中心 `12` 且连续无断裂（杜绝中心隐藏而两侧嘴角孤立残露）；
  2. `covis_outer == 0`：所有扫描帧中，当 `open_mouth_disc` 有任意可见顶点时，`omega_ribbon` 外翼 `|u| >= 0.25` 全部隐藏于皮肤后方（`y >= skin_y`）；
  3. `rim_only == 0`：所有扫描帧中，绝不允许任何角度 `k` 的棕色外描边 `disc_outer[k]` 在对应珊瑚口腔 `disc_inner[k]` 仍隐藏时抢先露出；
  4. `closed_disc_leak == 0`：所有 `jawOpen == 0` 且 `mouthPucker == 0` 帧中，`open_mouth_disc` 可见顶点数 `== 0` 且全部 `>= +0.40 mm` 藏于皮肤后方，`omega_ribbon` `50/50` 完整可见（`<= -0.25 mm`）；
  5. `open_static_ok == True`：静态 `happy`、`playful`、`surprised`、`pout` 满足 `omega == 0/50`（全部 `>= +1.0 mm` 藏于皮肤后）且 `disc == 49/49`（全部 `<= -0.35 mm` 露于皮肤前）；
  6. `max_float_mm <= 9.0`：所有扫描帧中 `open_mouth_disc` 最大前突 `<= 9.0 mm`，且单条轨迹无嘴死区帧数 `<= 2`（避免出现 `sad`/`concerned` 旧版 10+ 帧无嘴死区）。

#### 5.5 `render_glb_ab.py` 新增口型过渡网格图契约

- **位置**：`Assets/avatar/auto-build/scripts/render_glb_ab.py` 的 `render_route`（仅 `route == "route1" and not quick`）与 `generate_review_html`。
- **渲染规范**：
  - 4 行情绪：`neutral`（`{}`）、`gentle`（`mouthSmile = 0.5`）、`happy`（`mouthSmile = 0.8, cheekSquint = 0.4`）、`sad`（`mouthFrown = 0.6`）；
  - 6 列电平：`level = 0.00, 0.04, 0.08, 0.12, 0.25, 0.60`（叠加 `jawOpen = level * 0.80`、`mouthFunnel = level * 0.35`）；
  - 局部嘴部特写正交相机：target `(0.0, -0.06, 0.725)`、offset `(0.0, -2.5, 0.0)`、`ortho_scale = 0.22`、单格 `256 × 256`（Cycles 12 samples，执行前备份并恢复 `scene.cycles.samples`）；
  - 复用 `gc.compose_grid(imgs, cols=6)` 输出至 `out_dir / "mouth_transition_grid.png"`，并清理单帧缓存或归入 `out_dir / "mouth_transition/"`；
  - 在 `generate_review_html` 的表情对比区末尾（仅当 `not quick` 时）插入展示 `<figure><img src="route1/mouth_transition_grid.png" ...>`。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：重构 `build_glb_route1.py` 嘴部精确曲面贴合与 7 形态键增量**
  - 改动文件：`Assets/avatar/auto-build/scripts/build_glb_route1.py`
  - 改动要点：按 §5.1–§5.3 实现 `_make_exact_skin_y_sampler`，改造 `append_2d_mouth_rig_to_face` 的 Part 1/Part 2（严禁触碰 Part 3 `EyelidLash`），重构 `build_procedural_arkit_52` 的 `jawOpen` / `mouthSmileLeft/Right` / `mouthFrownLeft/Right` / `mouthFunnel` / `mouthPucker`（确保 `edge_fade` 仅乘一次）。
  - 最小验证命令：
    ```bash
    cd Assets/avatar/auto-build && /opt/homebrew/bin/blender --background --factory-startup --python scripts/build_glb_route1.py
    ```
    预期日志包含 `ROUTE1_MOUTH_RIG orig_verts=1423 new_verts=1590 omega_verts=50 disc_verts=49` 与 `SAVED .../minimate_glb_route1.blend`，退出码 `0`。

- **Step 2：导出 Route 1 USDZ 并扩展 `validate_glb_ab.py` 硬门禁**
  - 改动文件：`Assets/avatar/auto-build/scripts/validate_glb_ab.py`
  - 改动要点：按 §5.4 新增 `_evaluate_route1_mouth_transitions(face)` 并接入 `validate_route` 的 `route1` 检查表。
  - 最小验证命令：
    ```bash
    cd Assets/avatar/auto-build && \
      /opt/homebrew/bin/blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1 && \
      /opt/homebrew/bin/blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1
    ```
    预期输出 `EXPORT_OK route=route1` 与 `GLB_AB_VALIDATION_OK`（全部 `route1` 门禁 PASS，含新增嘴部连续过渡门禁），且 `reports/validation-glb-ab.md` 保留 `route2` 段落。

- **Step 3：扩展 `render_glb_ab.py` 生成口型过渡对比图并离线肉眼核对**
  - 改动文件：`Assets/avatar/auto-build/scripts/render_glb_ab.py`
  - 改动要点：按 §5.5 新增 `mouth_transition_grid.png` 渲染与 `review.html` 挂载。
  - 最小验证命令：
    ```bash
    cd Assets/avatar/auto-build && \
      /opt/homebrew/bin/blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1
    ```
    完成后直接查看 `renders/glb-ab/route1/mouth_transition_grid.png`、`expressions/gentle.png`、`expressions/happy.png`、`expressions/playful.png`、`expressions/sad.png`、`expressions/shy.png`、`arkit_smoke/mouthPucker.png`、`arkit_smoke/mouthSmileBoth.png`，确认零嘴角黑线、零闭嘴漏盘、静态大笑与眨眼无回归。

- **Step 4：同步 USDZ 与 actions.json 至 App 资源目录并补充 `research.md`**
  - 改动文件：`App/MiniMate/Resources/Avatar/minimate.usdz`、`App/MiniMate/Resources/Avatar/minimate.actions.json`、`specs/006-avatar-glb-upgrade/research.md`
  - 改动要点：将 `Assets/avatar/auto-build/out/minimate_glb_route1.{usdz,actions.json}` 同步覆盖到 `App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}`，校验 SHA-256 逐字节一致；在 `specs/006-avatar-glb-upgrade/research.md` 末尾追加本次修复实测记录与新 SHA-256。
  - 最小验证命令：
    ```bash
    cp Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz && \
    cp Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json && \
    shasum -a 256 Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz \
                  Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json
    ```

- **Step 5：运行全量包单测与 App 模拟器构建验证**
  - 改动文件：无（纯验证）
  - 最小验证命令：见 §7.2。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试/门禁 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `validate_glb_ab.py`（新增门禁） | 正例 | 8 情绪说话连续扫描（`level = 0.00..1.00`, step `0.02`, `jawOpen = 0.80*lvl, mouthFunnel = 0.35*lvl`） | `whiskers == 0`、`covis_outer == 0`、`rim_only == 0`、`max_float_mm <= 9.0`、单轨迹死区帧数 `<= 2` |
| `validate_glb_ab.py`（新增门禁） | 边界 | 闭嘴态（`jawOpen = 0, mouthPucker = 0`）叠加 `neutral`/`gentle`/`shy`/`sad`/`concerned`/`happy(lvl=0)`/`playful(lvl=0)` | `omega == 50/50` 且全部 `<= -0.25 mm`；`disc == 0/49` 且全部 `>= +0.40 mm`（零闭嘴漏盘） |
| `validate_glb_ab.py`（新增门禁） | 边界 | 跨情绪过渡中点（`mouthSmile = 0.4 + mouthFrown = 0.3`）说话扫描 + 8 情绪与 `pout` 淡入斜坡（`0%..100%`） | `whiskers == 0`、`covis_outer == 0`、`rim_only == 0` |
| `validate_glb_ab.py`（既有门禁） | 兼容回归 | 52 ARKit 形态键完整性、三角面翻转、边界位移、总面数、USDZ 体积、9 动作防穿模、30 骨猫耳无泄漏、Head/Neck 轴向对齐 | `total_tris == 49614 < 50000`、`flipped == {}`、`max_boundary_disp < 1e-5 m`、`usdz_mb <= 10.0`、`dead == 0`、`GLB_AB_VALIDATION_OK` |
| `validate_glb_ab.py`（新增门禁） | 兼容回归 | 静态开嘴表情（`happy` / `playful` / `surprised` / `pout`） | `omega == 0/50`（全部 `>= +1.0 mm` 隐藏）、`disc == 49/49`（全部 `<= -0.35 mm` 清晰可见） |
| `Packages/MiniMateKit` `swift test` | 兼容回归 | 全部纯逻辑单测（含 `MMEmotionTests` 口型覆盖/释放、`MMAvatar` 52 键清单、未提交 US6 单测） | 全部套件 100% PASS，零断言修改 |
| `MiniMate` iOS Simulator Build | 兼容回归 | 打包更新后 `minimate.usdz` 编译验证 | `xcodebuild` `BUILD SUCCEEDED` |

#### 7.2 完整门禁命令清单

```bash
# 1. 重构建 → 导出 → 确定性硬门禁校验（含新增嘴部连续过渡门禁）
cd Assets/avatar/auto-build && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/build_glb_route1.py && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1 && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1 && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1

# 2. 逐字节 SHA-256 同步校验（回到仓库根目录）
shasum -a 256 \
  Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz \
  Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json

# 3. 全量 Swift 纯逻辑单测（沙盒内请加 CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache 与 --disable-sandbox）
cd Packages/MiniMateKit && swift test

# 4. iOS 模拟器无签名构建验证
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 工作区状态核验（确认仅改动 §4.1 所列文件，未误改或清空 §4.2 US6 未提交文件）
git status --short
```

#### 7.3 真机复测要点（由用户部署真机最终拍板）

1. `./scripts/deploy-ios.sh` 安装到真机；
2. 常规音量对话（触发 `neutral` / `happy` / `sad` 等情绪回复）：观察说话张闭嘴全过程，嘴角无两根黑线闪烁；
3. 轻声 `gentle` 对话（小音量/气声起伏）：观察小幅度开合嘴角无两根黑线，停顿瞬间为干净微笑 `ω` 线、开口为干净 `D` 嘴；
4. 调试面板验证：慢速拖动 `口型电平 (assistantAudioLevel)` 从 `0.00` 到 `1.00` 再回 `0.00`，并切查静态 `happy`、`playful`、`gentle`、`sad`、`surprised`、静音嘟嘴 `pout` 与思考 `thinking`，确认全部无回归；轻微偏转手机看 3/4 视角确认嘴盘无明显悬空。

---

### 8. 项目附加产出要求

- **同步 `specs/006-avatar-glb-upgrade/research.md`**：在末尾追加「4. 嘴部开合连续过渡修复实测记录」，写入根因总结、新增硬门禁实测数据与最新 `minimate.{usdz,actions.json}` SHA-256。
- **`docs/CODEBASE_MAP.md`**：本次未改变模块边界、外部入口或公共设施，无需修改 `CODEBASE_MAP.md`。
- **`docs/HANDOFF_LEDGER.md`**：按项目工作流约定，留待用户真机验收确认进入收口阶段时统一写入。

---

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约、几何常量与门禁底线）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件（特别是任何 §4.2 中的 US6 未提交文件或 Swift 业务源码）；
  3. 需要改写既有测试或既有 006 门禁的预期断言；
  4. 需要放宽安全、只读或隔离红线；
  5. 实测发现新的 Blender/USDZ 渲染或环境阻断问题（如新参数出现三角面翻转、闭眼回归、或离线渲染图中仍有肉眼可见嘴角瑕疵）。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->


---

## 复审闭环记录（Task Review Loop）

- **实施通道**：隔离单节点 `implementer-mouth`（模型：`gemini-4-neon-medium` / Gemini 4 Neon (Medium)）
- **复审通道**：隔离只读高思考单节点 `reviewer-mouth`（模型：`gemini-4-neon-high` / Gemini 4 Neon (High)）
- **闭环结果**：**1 轮一致通过**（阻断项 = 0，非阻断建议 = 1，无未决分歧，已回收全部节点）

### Round 1（通过：0 阻断 + 1 非阻断建议）
- **零修改指纹核验**：`HEAD`、`DIFF_HASH`、`CACHED_HASH` 与 6 个未跟踪文件 hash 与送审前逐字一致；11 个未提交的 `003-m2-phase8-us6` 文件 100% 未触碰。
- **非阻断建议（留待后续可选优化）**：`Assets/avatar/auto-build/scripts/render_glb_ab.py:235-241` 的 `mt_rows` 内联了 4 组简化情绪权重字典（与执行单 §5.5 一致），后续若修改 `expression-presets.json` 可改为复用 `gc.load_expression_presets()`。
- **最终全量门禁实测**：
  - `build_glb_route1.py` + `export_glb_ab.py -- --route route1` + `validate_glb_ab.py -- --route route1`：**24/24 PASS**（`frames=704, whiskers=0, covis_outer=0, rim_only=0, closed_leak=0, open_static_ok=True, max_float=8.40mm, max_dead=1, ray_miss=0`）；
  - `pxr.Usd` 独立校验 `App/MiniMate/Resources/Avatar/minimate.usdz`：52 个 BlendShape 全部存在，7 个改动嘴部键逐顶误差 `<= 4.66e-10 m`；`shasum -a 256` 与 `out/minimate_glb_route1.{usdz,actions.json}` 逐字节一致；
  - `render_glb_ab.py -- --route route1` 离线特写图 `mouth_transition_grid.png` 与 `gentle`/`happy`/`playful`/`sad`/`shy`/`mouthPucker`/`mouthSmileBoth` 实施方与审查员双人视觉确认 0 嘴角黑线、0 闭嘴漏盘、无静态表情回归；
  - `swift test --disable-sandbox`：**368/368 tests in 42 suites passed**；
  - `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`：`** BUILD SUCCEEDED **`。
