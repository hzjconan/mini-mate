# 003-006 口型平滑保持 + 无嘴死区根治 执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `a584d18`（**重要**：工作区当前包含尚未提交的 `003-m2-phase8-us6` 与 `006-avatar-mouth-transition-fix` 改动，共 12 个已修改文件 + 6 个未跟踪文件；本任务直接在其基础上叠加修复，待验收后与 US6 / 006 一并收尾提交，实施方严禁清理或回滚 §4.2 所列保护文件）
- **关键基线**：
  - Swift 6 严格并发 + Swift Testing（`Packages/MiniMateKit` 纯逻辑单测）；
  - 本机 Blender：`5.3.0`（`/opt/homebrew/bin/blender`，内建 Python + `mathutils.bvhtree.BVHTree` + `pxr` + NumPy 2.x）；
  - 源资产：`Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb`（2.8 MB）与参考基线 `Assets/avatar/auto-build/out/minimate_phase1.usdz`；
  - 音频采样与映射契约：`AVAudioEngineIO` 以 `40 Hz`（`25 ms`/帧）驱动 `OutputLevelSmoother`，`RuleBasedEmotionStateMachine` Step 4 映射 `jawOpen = level * 0.80`、`mouthFunnel = level * 0.35`；005 CV-2 契约要求 `assistantCue` 期间支持 `assistantAudioLevel` 驱动口型。
- **拍板决议摘要**：`1A + 2A + 3A + 4A`（用户确认全部按推荐项施工：1A `OutputLevelSmoother` 短停顿小口托底 + 柔落；2A 资产层 `max_dead == 0 && max_body_dead == 0` + 状态机 Step 1 过滤 `jawOpen`；3A `assistantAudioLevel` 守卫放行 `.speaking` 与 `isCueActive`；4A `validate_glb_ab.py` 收紧零死区门禁 + 重建同步 USDZ + 重跑 `render_glb_ab.py`）

> **红线声明**
> - 完整继承 `AGENTS.md` 全部红线：
>   - **开发 / Debug 隐私红线**：严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；
>   - **密钥与语音样本红线**：API Key 仅存 Keychain（App）或环境变量（`mm-probe`），严禁写入仓库、日志或测试夹具；严禁读取或提交 `Assets/voice-samples/`；
>   - **只读素材保护**：严禁修改 `Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/` 与 `docs/handoffs/` 历史执行单；
>   - **工程约束**：零新增第三方依赖；Swift 6 严格并发；测试用 Swift Testing；
> - **保护未提交工作区**：严禁对 §4.2 所列未提交的 `003-m2-phase8-us6` 与 `006-avatar-mouth-transition-fix` 保护文件执行修改、`git checkout`、`git restore` 或 `git clean`；
> - **设计 / 收口红线**：设计阶段仅创建本执行单；实施完成且未经用户明确确认验收前，不得勾选任务清单，不得 `git commit`，不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：联合根治真机实测的两项口型/嘴部缺陷——① 慢速说话与字间 100–250 ms 短停顿下 `ω ↔ O` 反复硬切（`MMAudio` `OutputLevelSmoother`）；② 对话结束后偶发「嘴巴彻底消失」（`006` Route 1 资产无嘴死区 + `MMEmotion` 状态机两处路径），同步收紧自动化 BVH 门禁与单测覆盖，重建并同步 App 打包 `minimate.usdz`。
- **选择理由**：主会话已定题——两项缺陷均在 `003-m2-phase8-us6` 与 `006-avatar-mouth-transition-fix` 真机联调中由用户复现并确认根因，且在 `jawOpen ∈ [0.04, 0.13]` 区间强耦合（平滑释放速度与托底阈值须精准落在 006 资产无死区且无外翼黑线的区间之上），合并一次根治后即可与在途 US6 / 006 改动统一收尾提交。已核验全部前置依赖：`minimate_glb_route1.blend`、Blender 5.3.0、`Packages/MiniMateKit` 单测环境及全部调用方/测试均在位可用，无阻断项。
- **摸底关键发现（全仓零信任搜索 + Blender 5.3 2,284 帧只读内存实测）**：
  1. **「嘴巴彻底消失（`debug/image2.png`）」的精确几何真相**：实测现行 `minimate_glb_route1.blend` 在 `base_happy_0.3`（`jawOpen = 0.06`）下 `omega = 0/50`、`cavity = 0/19`、`rim = 0/18`，仅最浅且与肤色近同的淡粉 `tongue` 露出 `7/12` 顶点 **`0.07 mm`**（屏幕上不足 1 像素，肉眼等同完全无嘴）；且 `speak:happy`（`jawOpen ∈ [0.046, 0.058]`）、`speak:playful`（`[0.046, 0.056]`）、`speak:neutral`（`[0.048, 0.052]`）与 `fade:pout`（`mouthPucker ∈ [0.065, 0.090]`）存在彻底的 `omega = 0/50, disc = 0/49` 双隐藏死区。原门禁只检查 `disc_all == 0` 且放宽 `max_dead <= 2`，未能拦截「仅露浅粉舌点」与低步长死区。
  2. **资产层 `max_dead == 0` 且 `max_body_dead == 0` 已在 Blender 5.3 内存中实测达成**：将 `omega_ribbon` 的 `jawOpen`/`mouthPucker` 退隐曲线升级为「中心慢收 + 外翼高斯陡升 + 二次单调尾项」并微调 `rest_clear` 与 `open_mouth_disc` 分层深度（配方 Z4b），在 **2,284 帧**（含 `0.001` 步长全 8 情绪说话/纯 `jawOpen`/跨情绪中点、`0.005` 步长 `fade:pout`、全部 `base_*_0.3`/`0.45`）实测全项归零：`all_52_flips = {}`、`whiskers = 0`、`covis_outer = 0`（`disc` 刚露头时外翼已藏 `+0.072 mm`）、`rim_only = 0`、`closed_leak = 0`（`dmin = +0.46 mm >= 0.40 mm`）、**`max_dead = 0`**、**`max_body_dead = 0`**（`omega` 与珊瑚 `cavity` 主体永不断档，最极限帧仍露出 `-0.027 mm`）、`open_static_ok = True`（`omin = +1.15 mm >= 1.00 mm`）、`max_float = 8.82 mm <= 9.00 mm`。
  3. **既有 `MMEmotionTests` 与 005 CV-2 兼容性核查（关键避坑！）**：
     - 全仓搜索证实 **005 CV-2 契约**（`specs/005-voice-photo/contracts/photo-flow.md:151`）与 2 条锁定测试（`AvatarCueTests.swift:236-248, 404-427`）要求在 `assistantCue` 期间（`.reacting(let r) where r.isCue`）接收 `assistantAudioLevel(> 0)` 驱动口型并在 `0.0` 时释放回 cue 预设嘴形——因此状态机守卫**必须同时放行 `.speaking` 与 `isCueActive`**，严禁收窄为仅 `guard case .speaking`；
     - `ConversationTransitionTests.swift:254` 在 `.listening` 注入 `assistantAudioLevel(0.8)` 后转 `.thinking` 断言嘴键全 0，加守卫后 100% 兼容；
     - 全仓 `MMEmotionTests` **零条用例**断言 Step 1 底色层（`baseEmotion == .happy` 或 `cooldownBoost`）输出非零 `jawOpen`（冷却增强测试仅断言 `mouthSmileLeft`）。

### 2. 待用户拍板的决策清单

1. **慢速说话 / 字间停顿口型平滑策略（`OutputLevelSmoother`）**
   - **1A（推荐）**：引入「短停顿小口托底 + 柔和释放」——`attackAlpha = 0.65`（快起不变）、`releaseAlpha = 0.30`、`holdFloor = 0.16`（对应 `jawOpen = 0.128`，全 8 情绪稳定呈完整小圆嘴 `o`）、`holdFrames = 11`（40 Hz 下约 `275 ms`）。单字结束后 ~100 ms 平滑收小至迷你 `o` 并覆盖 100–275 ms 字间停顿（慢数 1–10 零 `ω ↔ O` 硬切），保留 `0.16 ↔ 0.70+` 明显音节起伏；句内 `> 300 ms` 长停顿在 150 ms 内柔和闭嘴回 `ω`；整句播完/打断仍由 `AudioIO` `reset()` 立即 0 ms 合嘴；仅当平滑电平曾达 `holdFloor` 才武装，底噪绝不误抬张嘴。
   - **1B**：不引入 `holdFloor`/`holdFrames`，仅将 `releaseAlpha` 从 `0.45` 降至 `0.20` 做纯慢指数衰减。权衡：改动最简，但快说音节起伏变平、轻声（`raw ≈ 0.35`）超过 150 ms 仍会跌穿切回 `ω`，且句内长停顿收嘴拖尾较长（~450 ms）。*差量：若选 1B，下篇 §5.1 保持 `OutputLevelSmoother.init` 既有 3 参数签名并将默认 `releaseAlpha` 改为 `0.20`，删除 `holdFloor`/`holdFrames`/`remainingHoldFrames` 字段与托底逻辑；§6 Step 1 与 §7.1 仅验证 `releaseAlpha = 0.20` 衰减曲线与归零吸附。*

2. **对话结束后 `baseEmotion` 底色层是否滤除 `jawOpen`（`RuleBasedEmotionStateMachine` Step 1）**
   - **2A（推荐）**：资产层 `max_dead == 0 && max_body_dead == 0` 硬兜底 + 状态机 Step 1 底色层（含 `cooldownBoost` 冷却增强）滤除 `jawOpen`。理由：回到 `.attending`/`.idle` 时 `baseEmotion = .happy` 应呈现笑眼 + 微微上扬的完整闭合微笑 `ω` 嘴（保留 `mouthSmileLeft/Right`、`cheekSquint*`、`browInnerUp`），而非静止注视期长驻 `jawOpen = 0.06` 的微型半开嘴；不影响 `.reacting(.happy)` / `.speaking(.happy)` 的完整开心 `D` 嘴，且零破坏既有单测。
   - **2B**：仅做资产层 `max_dead == 0` 与 `assistantAudioLevel` 状态守卫，保留 Step 1 底色层的 `jawOpen`（`0.06`）。权衡：不改动 Step 1 权重合成规则，但 `baseEmotion = .happy` 在静止注视期会长期停在 `jawOpen = 0.06` 过渡微张点。*差量：若选 2B，移除下篇 §5.2 中 Step 1 / `cooldownBoost` 过滤 `jawOpen` 的契约、§6 Step 2 对应修改，以及 §7.1 中 `baseEmotion == .happy` 底色 `jawOpen == 0` 的单测断言。*

3. **`assistantAudioLevel` 状态守卫与 005 CV-2 / 调试面板边界**
   - **3A（推荐）**：允许 `.speaking` 与 `isCueActive`（`.reacting(let r) where r.isCue`）接收 `assistantAudioLevel`，其余所有非说话/非 Cue 状态一律忽略并清零 `activeAudioLevel = nil`；同时在 `pose(at:)` Step 4 加同口径防御守卫。理由：彻底堵死非说话态残余/乱序电平锁死嘴部的漏洞，100% 保持 005 CV-2 契约与 `AvatarCueTests` 兼容。（注：`AvatarDebugPanel` 手动拖口型滑杆需先点「助手开始说话」或「发送 assistantCue」，与同面板 `<user>`/`<emo>` 保持一致。）
   - **3B**：仅允许 `.speaking` 态接收口型电平（拒绝 `assistantCue` 态）。权衡：会直接违背 005 CV-2 规格并破坏 `AvatarCueTests.swift` 2 条既有锁定用例，强烈不推荐。*差量：若选 3B，需同步修订 `specs/005-voice-photo/contracts/photo-flow.md` CV-2 契约、修改 `AvatarCueTests.swift:236-248, 404-427`，并将下篇 §5.2 守卫收窄为仅 `case .speaking`。*

4. **006 资产门禁升级与离线对比图重渲染**
   - **4A（推荐）**：将 `validate_glb_ab.py`（`route1`）嘴部过渡硬门禁从 `max_dead <= 2` 收紧为 `max_dead == 0` 且新增 `max_body_dead == 0`（`omega > 0 || disc_cavity > 0`），并加入精细过渡步长与 `base_*_0.3`/`0.45` 回归用例；重建同步 `minimate.{usdz,actions.json}` 后直接重跑 `render_glb_ab.py -- --route route1`（不改脚本）刷新 `mouth_transition_grid.png` 与 `review.html`。
   - **4B**：收紧 `validate_glb_ab.py` 并重建同步 `minimate.{usdz,actions.json}`，跳过 `render_glb_ab.py` 离线重渲染（省约 1–2 分钟 Cycles CPU 时间）。*差量：若选 4B，跳过下篇 §6 Step 5 与 §7.2 中的 `render_glb_ab.py -- --route route1` 命令。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `OutputLevelSmoother` | `Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift:95-125` | 当前仅 3 参数（`attackAlpha = 0.65`, `releaseAlpha = 0.45`, `zeroSnapThreshold = 0.02`），40 Hz 下 4 帧（100 ms）即跌穿切换阈值。`AVAudioEngineIO` 仅用默认无参构造 `OutputLevelSmoother()`（`AudioIO.swift:612`），且所有结束/打断/暂停分支已调用 `.reset()`（`AudioIO.swift:725, 775, 810, 881, 972, 1001, 1039`），**无需修改 `AudioIO.swift`** |
| `OutputLevelMeterTests` | `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift:127-165` | 当前为未提交 US6 新增单测，锁定了旧默认 `releaseAlpha = 0.45`；本任务显式授权更新该测试并新增短停顿保持、长停顿归零、底噪不误武装、纯衰减（`holdFrames: 0`）回归测试 |
| `RuleBasedEmotionStateMachine.handle(_: ConversationEvent)` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:378-389` | 当前 `.assistantAudioLevel` 在 `clamped > 0` 时无状态守卫直接写入 `activeAudioLevel`。须同时兼容 `.speaking` 与 `isCueActive`（`.reacting(let r) where r.isCue`） |
| `RuleBasedEmotionStateMachine.pose(at:)` Step 1 & Step 4 | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:722-750`, `:862-867` | Step 1 底色层（`0.3 + 0.15 * boostFactor`）与 `cooldownBoost`（`0.25 * boostFactor`）未过滤 `jawOpen`；Step 4 口型层当前仅判 `if let level = activeAudioLevel` |
| `RuleBasedEmotionStateMachine.isCueActive` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:1532-1537` | 既有私有计算属性，直接复用；禁止重复判断 `case .reacting(let r) where r.isCue` 分散口径 |
| `AvatarCueTests`（005 CV-2 锁定回归） | `Packages/MiniMateKit/Tests/MMEmotionTests/AvatarCueTests.swift:236-248`, `:404-427` | 锁定 `isCueActive` 期间 `assistantAudioLevel(0.5/0.6)` 驱动 `jawOpen`/`mouthFunnel`、`0.0` 恢复 `happy` 预设 `jawOpen(0.2)`、非持久 cue 过期清空 `activeAudioLevel`——**严禁修改或破坏** |
| `ConversationTransitionTests`（Step 4 & Thinking 锁定回归） | `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift:239-264`, `:475-523` | 锁定 `.speaking` 下 `0.5`/`0.0`/NaN/结束释放与 `.thinking` 强清嘴键——**严禁修改既有断言，仅追加新用例** |
| `append_2d_mouth_rig_to_face` | `Assets/avatar/auto-build/scripts/build_glb_route1.py:511-606` | 构造 Part 1 `omega_ribbon`（`:524` `rest_clear`）与 Part 2 `open_mouth_disc`（`:548-554` `rest_depth_map`）；Part 3 `EyelidLash`（`:607-639`）**严禁触碰** |
| `build_procedural_arkit_52` | `Assets/avatar/auto-build/scripts/build_glb_route1.py:871-1017` | 计算 `jawOpen`（`:872-902`）、`mouthSmileLeft/Right`（`:913-945`）、`mouthFrownLeft/Right`（`:948-970`）、`mouthFunnel`（`:972-988`）、`mouthPucker`（`:990-1016`）；`mouthSmile`/`mouthFrown`/`mouthFunnel` 已动态读取 `meta["rest_clear"]` 与 `meta["rest_depth"]` |
| `_evaluate_route1_mouth_transitions` | `Assets/avatar/auto-build/scripts/validate_glb_ab.py:184-431` | Route 1 嘴部过渡 BVH 硬门禁；当前 `max_dead_frames <= 2` 且未检测 `cav_vis` 主体断档、未含精细过渡步长与 `base_*_0.3` 回归 |
| `render_glb_ab.py`（5b 嘴部过渡网格） | `Assets/avatar/auto-build/scripts/render_glb_ab.py:235-261` | 已含 `mt_levels = (0.00, 0.04, 0.08, 0.12, 0.25, 0.60)`（其中 `0.08` 精准对应原死区 `jawOpen = 0.064`）——**只运行不修改** |

#### 3.2 环境与第三方依赖实测陷阱

- **沙盒内 `swift test` Clang Module Cache 权限**：默认缓存目录不可写，沙盒内运行单测须带环境变量：
  `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`
- **Swift 6.4 `Swift.Clock` 命名冲突**：新增测试中时钟协议必须显式写 `any MMCore.Clock`（严禁裸写 `any Clock`）。
- **沙盒内 Blender 渲染器限制**：macOS 沙盒无 Metal 上下文，`BLENDER_EEVEE` 与 `/usr/bin/usdrecord` 会触发 SIGSEGV（exit 139）→ 运行 `render_glb_ab.py` 时严禁传 `--use-usdrecord`。
- **Blender 5.3 内建 NumPy 2.x**：已移除 `ndarray.ptp()`，极差计算用 `np.ptp(arr)` 或 `max - min`。
- **工作区保护**：`git status` 中存在未提交的 `003-m2-phase8-us6` 与 `006-avatar-mouth-transition-fix` 改动，全程严禁对 §4.2 所列保护文件执行任何修改或还原操作。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift` | 修改 | 升级 `OutputLevelSmoother` 支持短停顿小口托底与柔和释放（`releaseAlpha = 0.30`, `holdFloor = 0.16`, `holdFrames = 11`），`reset()` 同步清零 hold 状态 |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 修改 | 更新 `OutputLevelSmoother` 默认参数测试并新增慢速字间停顿托底、超窗柔落归零、底噪不误武装、`holdFrames: 0` 纯衰减兼容回归与 `reset()` 清 hold 测试 |
| `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift` | 修改 | ① `handle(.assistantAudioLevel)` 与 Step 4 双重守卫仅放行 `.speaking` 与 `isCueActive`；② Step 1 底色层与 `cooldownBoost` 滤除 `jawOpen` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 修改（仅追加用例） | 新增非说话/非 Cue 态忽略 `assistantAudioLevel` 并清零、以及 `baseEmotion == .happy`（及 `cooldownBoost(.happy)`）在 `.attending`/`.idle` 下 `jawOpen == 0` 且保留笑眼与 `mouthSmile*` 的确定性单测 |
| `Assets/avatar/auto-build/scripts/build_glb_route1.py` | 修改 | 采用 Blender 5.3 实测 Z4b 参数更新 `omega_ribbon` `rest_clear`、`open_mouth_disc` `rest_depth_map`，以及 `jawOpen`/`mouthPucker` 的中心-外翼单调退隐与浮出常量 |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py` | 修改 | 收紧 `_evaluate_route1_mouth_transitions`：`max_dead == 0`、新增 `max_body_dead == 0`（`omega > 0 || cav > 0`），扩充精细过渡步长、`fade:pout` 0.01 步长与 `base_*_0.3`/`0.45` 回归帧 |
| `Assets/avatar/auto-build/reports/validation-glb-ab.md` | 更新（脚本产出） | 运行 `validate_glb_ab.py -- --route route1` 刷新 `route1` 校验报告（保留 `route2` 基线） |
| `App/MiniMate/Resources/Avatar/minimate.usdz` | 更新（同步产出） | 从 `Assets/avatar/auto-build/out/minimate_glb_route1.usdz` 逐字节复制并校验 SHA-256 一致 |
| `App/MiniMate/Resources/Avatar/minimate.actions.json` | 校验/同步产出 | 与 `Assets/avatar/auto-build/out/minimate_glb_route1.actions.json` 比对 SHA-256（预期与旧版字节一致，若不一致须同步并核查原因） |
| `specs/006-avatar-glb-upgrade/research.md` | 追加小节 | 追加第 5 节记录本次「无嘴死区根治（`max_dead=0, max_body_dead=0`）」参数、24/24 门禁指标与新产物 SHA-256 |

#### 4.2 明确不做清单（Non-Goals）

- **严禁修改任何未提交工作区保护文件**：
  - `App/MiniMate/Screens/AvatarScreen.swift`
  - `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - `Assets/avatar/auto-build/scripts/render_glb_ab.py`（仅运行刷新本地预览图，不改脚本）
  - `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`（`AVAudioEngineIO` 已默认使用 `OutputLevelSmoother()` 且全停播路径均已 `reset()`）
  - `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`
  - `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - `Packages/MiniMateKit/Sources/MMConversation/ActionTimingResolver.swift`
  - `Packages/MiniMateKit/Tests/MMConversationTests/ActionTimingResolverTests.swift`
  - `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
  - `docs/handoffs/003-m2-phase8-us6-avatar-sync-handoff.md`
  - `docs/handoffs/006-avatar-mouth-transition-fix-handoff.md`
- **严禁修改 `expression-presets.json`、`InternalExpressionPreset.swift`、`RealityKitAvatarRenderer.swift` 与任何既有 `MMEmotionTests` 断言**（`AvatarCueTests.swift`、`ExpressionReactionTests.swift`、`GestureReactionTests.swift` 等原封不动）。
- **严禁修改 `build_glb_route1.py` 中的 Part 3 `EyelidLash`、`eyeBlink*`、骨骼/蒙皮、9 动作时间线或网格拓扑顶点数**（`Face` 保持 `orig_n` 皮肤 + 50 `omega` + 49 `disc` + 68 `EyelidLash`，总面数维持 `49,614`）。

---

### 5. 精确接口与行为契约

#### 5.1 `OutputLevelSmoother`（`Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift`）

- **位置与精确签名**：
  ```swift
  /// 非对称快起、短停顿小口托底与柔落口型电平滤波器（40 Hz 下覆盖 100–275 ms 字间停顿防 ω ↔ O 硬切）。
  public struct OutputLevelSmoother: Sendable, Equatable {
      public let attackAlpha: Float
      public let releaseAlpha: Float
      public let zeroSnapThreshold: Float
      public let holdFloor: Float
      public let holdFrames: Int
      public private(set) var current: Float = 0
      private var remainingHoldFrames: Int = 0

      public init(
          attackAlpha: Float = 0.65,
          releaseAlpha: Float = 0.30,
          zeroSnapThreshold: Float = 0.02,
          holdFloor: Float = 0.16,
          holdFrames: Int = 11
      )

      public mutating func process(_ target: Float) -> Float
      public mutating func reset()
  }
  ```
- **参数消毒口径**：
  - `attackAlpha`：有限值夹紧 `[0, 1]`，否则回退 `0.65`；
  - `releaseAlpha`：有限值夹紧 `[0, 1]`，否则回退 `0.30`；
  - `zeroSnapThreshold`：有限值夹紧 `[0, 1]`，否则回退 `0.02`；
  - `holdFloor`：有限值夹紧 `[0, 1]`，否则回退 `0.16`；
  - `holdFrames`：`max(0, holdFrames)`。
- **精确步进逻辑（`process(_ target: Float)`）**：
  ```swift
  public mutating func process(_ target: Float) -> Float {
      let clamped = target.isFinite ? min(1, max(0, target)) : 0
      let alpha = (clamped >= current) ? attackAlpha : releaseAlpha
      var next = current + (clamped - current) * alpha

      let holdEnabled = holdFrames > 0 && holdFloor > 0
      var holdingActive = false
      if holdEnabled {
          if clamped >= holdFloor {
              if next >= holdFloor {
                  remainingHoldFrames = holdFrames
              }
          } else if remainingHoldFrames > 0 {
              remainingHoldFrames -= 1
              next = max(next, min(holdFloor, current))
              holdingActive = true
          }
      }

      if clamped == 0 && !holdingActive && next < zeroSnapThreshold {
          next = 0
      }
      current = next
      return current
  }

  public mutating func reset() {
      current = 0
      remainingHoldFrames = 0
  }
  ```
- **核心数学不变量**：
  1. **下降单调不增**：当 `clamped < current` 时，因托底取 `min(holdFloor, current)`，输出恒满足 `next <= current`（绝不出现输入降低而输出反跳）；
  2. **底噪/微弱脉冲不误张口**：若输入从未使 `next >= holdFloor`，`remainingHoldFrames` 保持 `0`，绝不凭空抬升至 `0.16`；保持期内遇到低于 `holdFloor` 的轻微气声/底噪不会刷新 `remainingHoldFrames`，倒计时正常耗尽；
  3. **慢说短停顿覆盖**：正常/轻声发声（如 `0.37` 或 `1.0`）后连续 `11` 帧（`275 ms` @ 40 Hz）输入 `0.0`，全程保持 `current >= 0.16`（`jawOpen >= 0.128`）；第 12 帧解除托底后按 `0.70` 柔落，于第 17 帧（`425 ms`）精确吸附 `0.0`；
  4. **纯衰减向后兼容**：`OutputLevelSmoother(attackAlpha: 0.65, releaseAlpha: 0.45, zeroSnapThreshold: 0.02, holdFloor: 0, holdFrames: 0)`（或仅 `holdFrames: 0`）与旧版纯非对称 IIR 滤波器行为完全等价；
  5. **`reset()` 完全清态**：重置后立刻等价于全新 `OutputLevelSmoother` 实例（`current == 0` 且 `remainingHoldFrames == 0`）。

#### 5.2 `RuleBasedEmotionStateMachine` 状态守卫与底色层过滤（`Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`）

1. **`handle(_ event: ConversationEvent)` `.assistantAudioLevel` 分支（`:378-389`）**：
   ```swift
   case .assistantAudioLevel(let rawLevel):
       guard rawLevel.isFinite else { return }
       let clamped = min(max(rawLevel, 0), 1)
       switch currentState.kind {
       case .speaking:
           activeAudioLevel = clamped
       case .reacting(let reaction) where reaction.isCue:
           activeAudioLevel = clamped > 0 ? clamped : nil
       default:
           activeAudioLevel = nil
       }
   ```
   - **边界口径**：非有限值（`NaN` / `±inf`）直接忽略不修改现状（兼容既有 S-6 行为）；`.speaking` 态 `0.0` 保持 `activeAudioLevel = 0` 以覆盖情绪预设的 `jawOpen`/`mouthFunnel` 闭嘴；`isCueActive` 态 `0.0` 置 `nil` 以恢复 cue 预设嘴形（005 CV-2）；`.idle` / `.attending` / `.listening` / `.thinking` / 普通感知 `.reacting(isCue: false)` 一律忽略非零值并清零 `activeAudioLevel = nil`。

2. **`pose(at:)` Step 1 底色层过滤 `jawOpen`（`:737-750`）**：
   ```swift
   if currentState.baseEmotion != .neutral,
      let basePreset = presets[currentState.baseEmotion] {
       let baseStrength: Float = 0.3 + 0.15 * boostFactor
       for (name, value) in basePreset.weights {
           guard name != "jawOpen" else { continue }
           weights[name] = value * baseStrength
       }
   } else if let boost = cooldownBoost,
             boostFactor > 0,
             let boostPreset = presets[boost.emotion] {
       let strength: Float = 0.25 * boostFactor
       for (name, value) in boostPreset.weights {
           guard name != "jawOpen" else { continue }
           weights[name] = max(weights[name] ?? 0, value * strength)
       }
   }
   ```
   - **兼容性**：Step 2（`.reacting` / `.speaking` / `.thinking`）与 `fadingLayers` / Step 3.5 `pout` 均不受影响；`.reacting(.happy)` 与 `.speaking(.happy)` 仍完整呈现 `jawOpen = 0.20` 开心 `D` 嘴；`.attending` / `.idle` 下 `baseEmotion = .happy` 完整呈现笑眼 + `mouthSmileLeft/Right = 0.24` 微笑 `ω` 嘴（`jawOpen == 0`）。

3. **`pose(at:)` Step 4 口型层双保险防御（`:862-867`）**：
   ```swift
   // Step 4：口型层（仅 Speaking / assistantCue 生效；严格覆盖 jawOpen / mouthFunnel 并移除 mouthClose）
   let allowsLipSync: Bool
   if case .speaking = currentState.kind {
       allowsLipSync = true
   } else {
       allowsLipSync = isCueActive
   }
   if allowsLipSync, let level = activeAudioLevel {
       weights["jawOpen"] = level * Self.lipSyncJawOpenScale
       weights["mouthFunnel"] = level * Self.lipSyncMouthFunnelScale
       weights.removeValue(forKey: "mouthClose")
   }
   ```
   - **复用约束**：必须复用既有私有属性 `isCueActive`（`:1532`）。

#### 5.3 006 Route 1 嘴部几何零死区配方 Z4b（`Assets/avatar/auto-build/scripts/build_glb_route1.py`）

以下精确常量已通过 Blender 5.3 只读内存 2,284 帧全量实测（零翻转、全门禁归零、全线留有安全裕度），实施方须**逐字精确填入，严禁擅自微调**：

1. **`append_2d_mouth_rig_to_face` — Part 1 `omega_ribbon` Basis 贴合余量（`:524`）**：
   ```python
   rest_clear = 0.00096 - 0.00034 * (u * u)
   ```
   （中心 `-0.96 mm`，嘴角 `-0.62 mm`；其余 `(x, z_center, half_w)` 造型、拓扑 50 顶 48 面不变）

2. **`append_2d_mouth_rig_to_face` — Part 2 `open_mouth_disc` Basis 分层藏皮深度（`:548-554`）**：
   ```python
   rest_depth_map = {
       "tongue": 0.00058,
       "tongue_c": 0.00058,
       "center": 0.00062,
       "inner": 0.00064,
       "outer": 0.00070,
   }
   ```
   （拓扑 49 顶不变，仍严格满足 `outer > inner > center > tongue` 防描边先露与 Z-fighting）

3. **`build_procedural_arkit_52` — `jawOpen`（`:880-901`）**：
   - `omega_ribbon`（中心慢收 + 外翼高斯陡升 + 全域严格单调二次尾项，零平区、零孤立黑线、与 `disc` 中心无缝接力）：
     ```python
     for vi, meta in zip(omega_indices, omega_meta):
         au = abs(meta["u"])
         wing = 1.0 - math.exp(-((au / 0.24) ** 2))
         d[vi, 0] = -meta["x"] * 0.62
         d[vi, 1] = 0.0124 + 0.0180 * wing + 0.0220 * (au * au)
     ```
   - `open_mouth_disc` 前突分层偏移（`:892-897`）：
     - `"tongue"` / `"tongue_c"`：`y_off = -0.0109`
     - `"outer"`：`y_off = -0.0105`
     - `"center"` / `"inner"`：`y_off = -0.0107`

4. **`build_procedural_arkit_52` — `mouthPucker`（`:997-1016`）**：
   - `omega_ribbon`：
     ```python
     for vi, meta in zip(omega_indices, omega_meta):
         au = abs(meta["u"])
         wing = 1.0 - math.exp(-((au / 0.24) ** 2))
         d[vi, 0] = -meta["x"] * 0.62
         d[vi, 1] = 0.0060 + 0.0170 * wing + 0.0180 * (au * au)
     ```
   - `open_mouth_disc` 前突分层偏移（`:1007-1012`）：
     - `"tongue"` / `"tongue_c"`：`y_off = -0.0076`
     - `"outer"`：`y_off = -0.0072`
     - `"center"` / `"inner"`：`y_off = -0.0074`

5. **`mouthSmileLeft/Right`、`mouthFrownLeft/Right`、`mouthFunnel`**：已有代码动态读取 `meta["rest_clear"]` 与 `meta["rest_depth"]`，无需更改公式。

#### 5.4 `validate_glb_ab.py` 零死区与主体不断档硬门禁（`Assets/avatar/auto-build/scripts/validate_glb_ab.py`）

在 `_evaluate_route1_mouth_transitions(face)`（`:184-431`）中做如下精确升级：

1. **定义口腔主体顶点集**：`disc_cav = [disc_center] + disc_inner`（共 19 顶；不含淡粉 `tongue` 与深棕 `outer`），在 `inspect_frame(w)` 中同步统计 `cav_vis_cnt = sum(1 for vi in disc_cav if clr[vi] < 0.0)` 并返回四元组 `(omega_vis_cnt, disc_vis_cnt, cav_vis_cnt, clr)`；
2. **扩充确定性测试轨迹与回归帧**：
   - 现有 `speak:<emo>`（8 情绪）与 `speak:happy_sad_mid`：在原 51 步（`lvl = i * 0.02`）基础上合并过渡段精细步长 `jawOpen = round(k * 0.004, 4)`（`k = 0..30`，对应 `[0.000, 0.120]`，配套 `mouthFunnel = jawOpen * 0.35 / 0.80`），去重按升序排列；
   - 新增 `purejaw:<emo>`（全部 8 情绪，去除 `jawOpen`/`mouthFunnel`/`mouthClose` 后单独扫 `jawOpen = round(k * 0.004, 4)`，`k = 0..30`，验证无 `mouthFunnel` 的静态/淡入淡出/滑杆过渡路径）；
   - `fade:pout` 步长由 `0.04`（26 帧）加密至 `0.01`（101 帧，精确覆盖 `mouthPucker ∈ [0.06, 0.11]` 原死区）；
   - `static_frames` 末尾追加 6 个底色/低开度关键回归帧：
     - `base:happy_0.3`（`happy * 0.3`）、`base:happy_0.45`（`happy * 0.45`）
     - `base:playful_0.3`（`playful * 0.3`）、`base:playful_0.45`（`playful * 0.45`）
     - `base:surprised_0.3`（`surprised * 0.3`）
     - `base:concerned_0.3_jaw006`（`concerned * 0.3` + `jawOpen: 0.06`）
3. **收紧硬门禁判定条件（`:415-430`）**：
   - 统计 `max_dead_frames`（全部轨迹与全部 `static_frames` 中 `o_vis == 0 and d_vis == 0` 的帧数）与 `max_body_dead_frames`（`o_vis == 0 and cav_vis == 0` 的帧数）；
   - 将原 `max_dead_frames <= 2` 严格收紧为：
     ```python
     and max_dead_frames == 0
     and max_body_dead_frames == 0
     ```
   - 其余硬门禁阈值保持不变（`ray_misses == 0`、`whiskers == 0`、`covis_outer == 0`、`rim_only == 0`、`closed_disc_leak == 0`、`open_static_ok == True`、`max_float_mm <= 9.0`）；
   - `detail` 报告字符串追加 `, max_body_dead={max_body_dead_frames}`。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：升级 `OutputLevelSmoother` 并更新/补齐 `OutputLevelMeterTests`**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift`、`Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift`
  - 改动要点：按 §5.1 实现带 `holdFloor = 0.16` / `holdFrames = 11` / `releaseAlpha = 0.30` 的 `OutputLevelSmoother` 与 `reset()`；按 §7.1 更新并补齐 `OutputLevelMeterTests`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter OutputLevelMeterTests
    ```

- **Step 2：加固 `RuleBasedEmotionStateMachine` 状态守卫与 Step 1 底色过滤，追加 `ConversationTransitionTests` 用例**
  - 改动文件：`Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`、`Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift`
  - 改动要点：按 §5.2 修改 `handle(.assistantAudioLevel)`（放行 `.speaking` 与 `isCueActive`，其余置 `nil`）、Step 1 底色层与 `cooldownBoost` 滤除 `jawOpen`、Step 4 口型层加 `allowsLipSync` 防御守卫；在 `ConversationTransitionTests.swift` 追加 §7.1 回归用例（不改动任何既有测试断言）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "ConversationTransitionTests|AvatarCueTests|ExpressionReactionTests|GestureReactionTests"
    ```

- **Step 3：更新 006 Route 1 资产构建脚本与硬门禁校验脚本**
  - 改动文件：`Assets/avatar/auto-build/scripts/build_glb_route1.py`、`Assets/avatar/auto-build/scripts/validate_glb_ab.py`
  - 改动要点：按 §5.3 将 Z4b 常量精确写入 `build_glb_route1.py`；按 §5.4 升级 `validate_glb_ab.py` 零死区与 `max_body_dead == 0` 门禁。
  - 最小验证命令：
    ```bash
    python3 -m py_compile Assets/avatar/auto-build/scripts/build_glb_route1.py Assets/avatar/auto-build/scripts/validate_glb_ab.py
    ```

- **Step 4：端到端重建、导出、硬门禁验证并同步 App 打包资产**
  - 改动文件（产出更新）：`Assets/avatar/auto-build/reports/validation-glb-ab.md`、`App/MiniMate/Resources/Avatar/minimate.usdz`、`App/MiniMate/Resources/Avatar/minimate.actions.json`（仅当字节变化时同步）
  - 改动要点：依次运行 `build_glb_route1.py` → `export_glb_ab.py -- --route route1` → `validate_glb_ab.py -- --route route1`，确认 `24/24 PASS`、`GLB_AB_VALIDATION_OK` 且 `max_dead=0, max_body_dead=0, whiskers=0, covis_outer=0, rim_only=0, closed_leak=0, open_static_ok=True, flipped={}`；复制同步 `minimate.usdz` 并校验 `shasum -a 256` 与 `minimate_glb_route1.{usdz,actions.json}` 严格一致。
  - 最小验证命令：
    ```bash
    cd Assets/avatar/auto-build && \
      blender --background --factory-startup --python scripts/build_glb_route1.py && \
      blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1 && \
      blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1
    ```

- **Step 5：刷新离线对比渲染图并更新 006 研究记录**
  - 改动文件：`specs/006-avatar-glb-upgrade/research.md`（本地忽略目录同时刷新 `renders/glb-ab/route1/mouth_transition_grid.png` 与 `renders/glb-ab/review.html`）
  - 改动要点：运行 `render_glb_ab.py -- --route route1`（严禁传 `--use-usdrecord`）；在 `specs/006-avatar-glb-upgrade/research.md` 追加第 5 节记录本次根因、Z4b 参数、门禁指标（含 `max_dead=0, max_body_dead=0`）与新 `minimate.usdz` SHA-256。
  - 最小验证命令：
    ```bash
    cd Assets/avatar/auto-build && \
      blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1
    ```

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 正例 | 默认 `OutputLevelSmoother` 慢说字间短停顿（100–275 ms）与长停顿收嘴 | 首帧 `process(1.0) == 0.65`；随后连续 11 帧 `process(0.0)` 全程 `>= 0.16` 且第 4–11 帧精确 `== 0.16`；第 12 帧解除托底精确 `abs(next - 0.16 * 0.70) < 1e-6`，第 17 帧精确吸附 `== 0.0`；短停顿第 10 帧接下一字 `process(0.70)` 首帧立即 `abs(next - (0.16 + 0.54 * 0.65)) < 1e-6` |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 正例 | 轻声（`-30 dBFS` → `raw ≈ 0.37`）慢说 250 ms（10 帧）字间停顿 | `process(0.37)` 后连续 10 帧 `process(0.0)` 全程 `>= 0.16`（对应 `jawOpen >= 0.128` 稳住小圆嘴，0 次跌穿切换区） |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 边界 | 微弱输入/气声底噪（低于 `holdFloor`）不误武装、不锁死 hold、单调不增 | 从 `0` 输入单帧 `0.20`（首帧 `0.13 < 0.16`）再输入 `0.0`，第 2 帧精确 `abs(next - 0.13 * 0.70) < 1e-6`（绝不反向跳升到 `0.16`）；已托底 `0.16` 后连续输入 12 帧 `0.10`（低于 `holdFloor`）倒计时耗尽并平滑降至 `< 0.16` |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 异常反例 | NaN / ±inf / 负值 / 超 1.0 / 非法构造参数与 `reset()` 清 hold | `OutputLevelSmoother(attackAlpha: .nan, releaseAlpha: -1, zeroSnapThreshold: .infinity, holdFloor: .nan, holdFrames: -5)` 构造安全回退/夹紧；武装 hold 后调用 `reset()` 再输入 `0.0` 立即返回 `0.0`（不得残留旧 hold 抬升） |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 兼容回归 | `holdFrames: 0` 纯非对称 IIR 衰减模式 | `OutputLevelSmoother(attackAlpha: 0.65, releaseAlpha: 0.45, zeroSnapThreshold: 0.02, holdFloor: 0, holdFrames: 0)` 逐帧严格匹配 `expected *= 0.55` 直至 `< 0.02` 精确吸附 `0.0` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 异常反例 | 非说话/非 Cue 态（`.idle`、`.attending`、`.listening`、`.thinking`、普通感知 `.reacting(isCue: false)`）收到残余非零 `assistantAudioLevel(0.075)` 与 `(0.6)` | 全部 5 种状态下 `pose.expressionWeights["jawOpen"] ?? 0 == 0`（普通感知 `.reacting(.happy)` 保持自身 `0.20` 不被 `0.075*0.80=0.06` 覆写）且 `mouthFunnel ?? 0 == 0` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 正例 | 对话中收到 `userEmotion(.happy)` 后结束回到 `.attending` 与 `.idle` | `state.baseEmotion == .happy`；`.attending` 与 `.idle` 姿态均满足 `expressionWeights["jawOpen"] ?? 0 == 0`，同时保留 `abs((expressionWeights["mouthSmileLeft"] ?? 0) - 0.8 * 0.3) < 1e-4`、`abs((expressionWeights["cheekSquintLeft"] ?? 0) - 0.4 * 0.3) < 1e-4` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 边界 | 冷却期内再次微笑触发 `cooldownBoost(.happy)` 时不撑开 `jawOpen` | `expressionWeights["jawOpen"] ?? 0 == 0` 且 `expressionWeights["mouthSmileLeft"] ?? 0 > 0` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/AvatarCueTests.swift`（既有零改动） | 兼容回归 | 005 CV-2 `assistantCue` 期间 `assistantAudioLevel(0.5/0.6)` 驱动口型、`0.0` 恢复 `happy` `0.2`、非持久 cue 过期清零 | 既有全部用例原样 100% 通过 |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py` | 全量确定性几何门禁 | `route1` 24 项硬门禁（含 8 情绪精细说话/纯 `jawOpen`、`happy_sad_mid`、8 情绪与 `pout` 淡入、6 个 `base_*` 回归帧、4 个开嘴静态、全部闭嘴静态） | `GLB_AB_VALIDATION_OK`；24/24 PASS；`total_tris=49614`、`flipped={}`、`max_boundary_disp < 1e-5`、`whiskers=0`、`covis_outer=0`、`rim_only=0`、`closed_leak=0`、`open_static_ok=True`、`max_float <= 9.0mm`、**`max_dead=0`**、**`max_body_dead=0`**、`ray_miss=0` |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标纯逻辑单测
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter "OutputLevelMeterTests|ConversationTransitionTests|AvatarCueTests|ExpressionReactionTests|GestureReactionTests"

# 2. 全量纯逻辑单元测试（含全部 40+ suites）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. iOS 条件编译验证（MMAudio 含 AVAudioEngineIO + 全 App 模拟器无签名构建）
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 4. Route 1 3D 资产构建、导出、24/24 硬门禁与离线对比图
cd Assets/avatar/auto-build && \
  blender --background --factory-startup --python scripts/build_glb_route1.py && \
  blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1 && \
  blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1 && \
  blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1

# 5. App 打包资产逐字节同步与 SHA-256 核验
cp Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz
shasum -a 256 \
  Assets/avatar/auto-build/out/minimate_glb_route1.usdz \
  App/MiniMate/Resources/Avatar/minimate.usdz \
  Assets/avatar/auto-build/out/minimate_glb_route1.actions.json \
  App/MiniMate/Resources/Avatar/minimate.actions.json

# 6. 仓库状态与保护文件边界核验（严禁触碰 §4.2 保护清单；严禁 commit/push）
git status --short
```

---

### 8. 项目附加产出要求

- **同步记录**：本次实施须在 `specs/006-avatar-glb-upgrade/research.md` 追加第 5 节记录本次无嘴死区根治实测数据与新 `minimate.usdz` SHA-256；`Assets/avatar/auto-build/reports/validation-glb-ab.md` 由 `validate_glb_ab.py -- --route route1` 自动刷新（保留 `route2` 基线）。
- **验收收口备忘（待用户真机确认验收后统一执行，实施阶段暂不改动）**：由于本次修复将与工作区未提交的 `003-m2-phase8-us6` 与 `006-avatar-mouth-transition-fix` 一并收尾提交，届时需同步更新 `docs/CODEBASE_MAP.md`（补充 `MMAudio/OutputLevelMeter.swift` 与 `MMConversation/ActionTimingResolver.swift` 条目）与 `docs/HANDOFF_LEDGER.md`（追加本次联合收尾契约记录）。

---

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约、Z4b 精确数值常量与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件（特别是 §4.2 所列未提交保护文件）；
  3. 需要改写既有 `MMEmotionTests`（如 `AvatarCueTests` / `ExpressionReactionTests` / `GestureReactionTests` / `ConversationTransitionTests` 旧用例）的预期断言；
  4. Z4b 重建导出后 `validate_glb_ab.py -- --route route1` 出现任何 1 项 FAIL（严禁放宽 `max_dead == 0`、`max_body_dead == 0`、`covis_outer == 0` 或其他任何硬门禁阈值）；
  5. 需要放宽安全、隐私、只读或隔离红线；
  6. 实测发现新的第三方库或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->


---

## 复审闭环记录（Task Review Loop）

- **实施通道**：隔离单节点 `implementer-lipsync-v2`（模型：`gemini-4-neon-medium` / Gemini 4 Neon (Medium)）
- **复审通道**：隔离只读高思考单节点 `reviewer-lipsync-v2`（模型：`gemini-4-neon-high` / Gemini 4 Neon (High)）
- **闭环结果**：**1 轮一致通过**（阻断项 = 0，非阻断建议 = 1（收口备忘），无未决分歧，已回收全部节点）

### Round 1（通过：0 阻断 + 1 收口备忘）
- **零修改指纹核验**：`HEAD`、`DIFF_HASH`、`CACHED_HASH` 与 7 个未跟踪文件 hash 与送审前逐字一致；§4.2 全部保护文件零触碰。
- **最终全量门禁实测**：
  - `swift test --disable-sandbox`：**375/375 tests in 42 suites passed**（零跳过、零失败；含 `OutputLevelMeterTests` 9/9、`ConversationTransitionTests` + `AvatarCueTests` 005 CV-2 全绿）；
  - `MMAudio` iOS、`MMEmotion` iOS 与 `MiniMate` iOS Simulator 构建均 `** BUILD SUCCEEDED **`；
  - `validate_glb_ab.py -- --route route1`（含独立 `pxr.Usd` 校验 `App/MiniMate/Resources/Avatar/minimate.usdz`）：**24/24 PASS**（`frames=1240, whiskers=0, covis_outer=0, rim_only=0, closed_leak=0, open_static_ok=True, max_float=8.82mm, max_dead=0, max_body_dead=0, ray_miss=0`）；
  - `shasum -a 256` 同步校验逐字节一致（`minimate.usdz`: `a8077e8f3490fce3c28b0b2f5a8b261462f7459e6f2a3a120a3fc5eb6837aa99`；`minimate.actions.json`: `cd22cd7c8539d8fdfbfcb7f4220f265aa5f8a58b326e6e4e8c2dd4a9a9b04758`）；
  - `render_glb_ab.py -- --route route1` 离线渲染 `mouth_transition_grid.png` 与 `usd_preview_face34.png` 双人视觉核验通过（`0.08` 原死区 4 情绪均清晰露出中心口腔主体、0 嘴角黑线、0 闭嘴漏盘、3/4 视角无浮空穿模）。
