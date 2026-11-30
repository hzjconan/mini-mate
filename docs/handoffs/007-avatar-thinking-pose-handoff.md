# 007-avatar-thinking-pose 执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `5c6593e`（工作树干净，`006-avatar-glb-upgrade` Route 1 资产已合入 `App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}`）
- **关键基线**：
  - 本机 Blender `5.3.0`（`/opt/homebrew/bin/blender`）；源 GLB `Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb`（焊后 `24,908` 顶点 / `49,888` 三角面）
  - 方案 1（Route 1）当前资产基线：`49,614` 三角面 / `5.51 MB` USDZ / `52` ARKit 形态键 / `25` 骨 / `8` 动作 `326` 帧 / `max_hem_arm_w = 0.0000`
  - SwiftPM 纯逻辑单测基线：`222 tests / 32 suites` 全部通过（iOS 26+ / Swift 6 严格并发 / Swift Testing）
- **拍板决议摘要**：全按推荐项拍板（`1A` 28 骨含右手 3 指骨 + `2A` 2.0s 完整骨架片段与 `thinkingHeadRollRadians` 保持 + `3A` `ActionTag.thinking` 纳入 `allCases` 与 `<act:thinking>` 标签协议）。

> **红线声明**
> - 完整继承 `AGENTS.md` 与 `.specify/memory/constitution.md`：严禁读取或提交 `Assets/voice-samples/`；严禁擅自读取用户配置的其他模型厂商信息；API Key 仅存 Keychain 或环境变量，严禁写入仓库/日志/测试夹具；严禁引入第三方依赖。
> - 严禁破坏 RealityKit 骨架动画防飞出铁律（`RealityKitAvatarRenderer` 的 `guard playback == nil else { return }` 及整骨架 `jointTransforms` 契约）；严禁修改历史只读资产（`Assets/avatar/reference/`、`minimate_phase1.*`、`docs/handoffs/` 历史执行单）。
> - 设计阶段仅编写本执行单；未经用户明确确认验收，不得勾选 `tasks.md`、不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：`007-avatar-thinking-pose` — 将小瓜 3D 形象的 `thinking` 思考姿态升级为参考图中的**“右手手指轻点右下方下巴 + 微歪头思考”**造型，同时在 `.thinking` 状态下**严格保持默认静息 `ω` 嘴形**（不出现下弯小嘴、笑嘴、张嘴或抿嘴），并同步产出对应 SDD 文档（`specs/007-avatar-thinking-pose/` 与 `specs/README.md` 索引）。
- **选择理由**：`specs/006-avatar-glb-upgrade/spec.md:17` 已明确将 `thinking`（手指点下巴）动作拆分为 006 之后的独立需求；前置依赖（Route 1 方案上线 `main @ 5c6593e`、工作树干净、222 项单测全绿、本机 Blender 5.3.0 与源 GLB 就绪）均已逐项核验无阻断冲突。
- **摸底关键发现**：
  1. **右手网格天然有 5 根独立手指几何，但现有 25 骨未拆手指骨**：对 `minimate_glb_route1.blend` 实测确认，右手有 `345` 个肤色顶点，距腕部 `u > 78 mm` 处天然分离为 4 个独立拓扑连通分量（食指 `23` 顶 / 中指 `36` 顶 / 无名指 `30` 顶 / 小指 `17` 顶）+ 前侧大拇指（`57` 顶）；右臂总触达半径 `30.9 cm` 远大于肩至下巴距离 `20.7–23.1 cm`，且抬手到下巴时卫衣下摆 `hemLift = 0.00 mm`。当前 25 骨只有整块 `J_Bip_R_Hand`，若不加手指骨则手掌永远张成平掌，难以呈现参考图“握小拳、竖食指轻点下巴”的标志性形态。
  2. **现有 `.thinking` 状态会主动破坏 `ω` 嘴形且不触发任何骨架动作**：`RuleBasedEmotionStateMachine.swift:603-617` 在 `.thinking` 时对 `neutral` 叠加 `gentle × 0.35`（含 `mouthSmileLeft/Right = 0.175`），对非中性 `baseEmotion`（如 `<user:sad>` → `.concerned`）叠加 `basePreset × 0.65`（含 `mouthFrownLeft/Right = 0.4875`）；而在 Route 1 的 2D 卡通嘴部挂件中，任意 `mouthSmile*` / `mouthFrown*` / `jawOpen` 均会改变或隐藏静息 `ω` 线。因此必须在 `.thinking` 姿态合成阶段显式滤除全部嘴部/下颌/舌头形态键（`mouth*` / `jaw*` / `tongueOut`），并相应更新既有旧口径单测 `ConversationTransitionTests.thinkingPoseExpressionAndUpwardGaze`。
  3. **既有单测与 Phase 1 管线的隐蔽耦合点**：① `ConversationTransitionTests.swift:115-143` 在 `userSpeechEnded` 后不调用 `pose(at:)` 直接切至 `assistantSpeechEnded` 并断言 `pose.action == nil`，因此离开 `.thinking` 时必须清理未消费的非助手 `.play(.thinking)`；② `avatar_common.py` 的 `ACTION_NAMES` 同时被 Phase 1（8 动作）与 GLB 管线共享，必须通过新增 `GLB_ACTION_NAMES` + 可选参数隔离，零破坏 Phase 1 历史脚本。

### 2. 待用户拍板的决策清单

<!-- 下篇正文一律按全部推荐项（1A + 2A + 3A）写成无条件分支终态；若用户全选推荐项，主会话直接更新顶部元信息即可定稿。 -->

1. **右手“手指轻点下巴”的骨骼与手型方案**
   - **1A（推荐）**：骨架由 `25` 骨扩至 `28` 骨，仅在 `J_Bip_R_Hand` 下新增 3 根右手变形骨（`J_Bip_R_Thumb` / `J_Bip_R_Index` / `J_Bip_R_Fingers`[合并中/无名/小指]）。在 `thinking` 动作中卷起三指（`~95°–105°`）与轻收拇指（`~35°–45°`），伸直食指轻点右下方下巴（距 Face 表面 `4–12 mm`）。**零增面**（仍 `49,614 < 50,000`），其余 8 个既有动作中 3 根新骨保持单位四元数零退化，Top-4 蒙皮与 `RealityKitAvatarRenderer` 动态骨骼完全兼容。
   - **1B**：严格维持 `25` 骨不新增手指骨，仅通过 `J_Bip_R_Hand` 整手抬至下巴旁配合微歪头。改动最保守，但手掌保持五指微张平掌，与 `shyCover` 视觉区分度较弱。*差量：若选 1B，下篇 §4.1/§5.4/§6 撤销 `BONE_SPECS` 3 骨新增与 `assign_glb_skin_weights` 手指分区逻辑（维持 `25` 骨），`write_thinking` 仅对 `r_sh/r_ua/r_la/r_ha/neck/head` 写关键帧，`validate_glb_ab.py` 保留单骨 `J_Bip_R_Hand` 掩码且移除食指伸出/三指弯曲校验，仅保留 `thinking` 手-脸防穿模、贴近下巴与下摆稳定门禁。*

2. **`.thinking` 状态下的动作播放周期与离开收尾策略**
   - **2A（推荐）**：`thinking` 设计为 `2.0 s`（`60` 帧 @ 30 fps）完整骨架片段（`0.40 s` 抬手歪头 → `1.10 s` 轻点下巴微幅呼吸保持 → `0.50 s` 自然放手回正）。进入 `.thinking` 时以非助手优先级边沿触发 `.play(.thinking)`；期间若来新动作（如 `<act:nod>`）由既有 `0.2 s` `actionFadeIn` 平滑接管；若提前切入 `.speaking` 且无新动作则自然播完优雅收手（避免 `stop(blendOutDuration: 0)` 导致手臂 1 帧瞬移抽搐，且不阻塞口型 BlendShape 同步张嘴）；若思考超过 `2.0 s` 放手后，由 `RuleBasedEmotionStateMachine` 新增的 `thinkingHeadRollRadians`（`+9°`）继续维持微歪头微仰思考神态；若未消费 `.play(.thinking)` 前即离开 `.thinking`，自动清理未消费动作防错播。零改动 `RealityKitAvatarRenderer.swift` 与 `ActionClipManifest` 格式。
   - **2B**：将 `thinking` 拆为三段式状态动作（`enter` / `hold` 循环 / 离开 `.thinking` 时播 `exit` 收手），无论思考持续多久都一直举手点下巴、离开瞬间立即收手。*差量：若选 2B，需扩展 `ActionClipManifest` schema（增段元数据）、`ActionCommand`（增循环/收尾语义）与 `RealityKitAvatarRenderer` 播放状态机（管理多段衔接，需额外真机验证以防 RealityKit 跨片段切换 1 帧骨架闪烁），并扩充对应 `MMAvatar` 单测与真机验证项。*

3. **LLM 标签协议（`Persona` / `<act:thinking>`）可见性**
   - **3A（推荐）**：`ActionTag.thinking` 纳入常规 `ActionTag.allCases`，`Persona.tagProtocolInstructions` 与 `TagParser` 自动支持 `<act:thinking>`（与既有状态机自触发动作 `notice` / `lookAround` 保持一致；用户语音说“做个思考的样子”时 LLM 也可主动触发，且零改动 `Persona.swift`、`TagParser.swift` 与 `FoundationalTests`）。
   - **3B**：仅作为状态机内部动作，从 `Persona.tagProtocolInstructions` 的 `<act:...>` 取值列表中隐藏 `thinking`（防止 LLM 在说话时主动插入 `<act:thinking>`）。*差量：若选 3B，需在 `ActionTag` 新增 `llmCallableCases`（排除 `.thinking`），修改 `Persona.swift:105` 改用 `llmCallableCases`，并同步调整 `FoundationalTests.swift:152` 断言及 `specs/003-m2-voice-conversation/contracts/tag-protocol.md` 备注。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ActionTag` | `Packages/MiniMateKit/Sources/MMCore/ActionTag.swift:2-11` | 动作枚举（当前 8 项，`CaseIterable` / `Codable` / `Sendable`）；`rawValue` 必须与 USDZ/actions.json 逐字一致 |
| `RuleBasedEmotionStateMachine`（thinking 常量与转换） | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:11-14`, `195-274`, `603-706`, `1271-1280` | 当前 `.thinking` 常量含 pitch(`-4°`)/yaw(`+2°`)/eyeTarget(`(0.15, 0.45)`) 但无 roll；`userSpeechEnded` 切 `.thinking` 未触发动作；`pose(at:)` 会叠 `gentle × 0.35` 或 `baseEmotion × 0.65`（含嘴部权重） |
| `BlendShapeIndex.arkitNames` | `Packages/MiniMateKit/Sources/MMAvatar/BlendShapeIndex.swift:7-29` | 52 个规范 ARKit 名称唯一事实源：嘴/颌/舌共 28 键，全部精确匹配 `mouth*` / `jaw*` / `tongueOut` |
| `ActionClipManifest` | `Packages/MiniMateKit/Sources/MMAvatar/ActionClipManifest.swift:32-58` | 按 `ActionTag.allCases` 遍历 `clips[tag.rawValue]` 换算 `start`/`duration`，自动兼容第 9 个动作，**无需修改** |
| `RealityKitAvatarRenderer` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:233-259`, `417-569` | 动态读取 `actions.json` 裁剪动作并动态遍历 `skeleton.joints`；`guard playback == nil else { return }` 为防飞出铁律，**无需修改** |
| `AvatarScene.processConversationEvent` / `tick` | `App/MiniMate/Screens/AvatarScreen.swift:668-708`, `1058-1088` | 消费对话事件后立即求值 `pose` 并转发 `pose.action` 至 `pendingStateMachineAction`，**无需修改** |
| `AvatarDebugPanel.actionLabel` | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:676-687` | 全仓唯一对 `ActionTag` 做穷举 `switch` 的函数，新增 `case .thinking` 后调试面板动作网格/Cue 选择器/助手动作快捷按钮均自动生效 |
| `Persona.tagProtocolInstructions` | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:102-118` | 动态拼接 `ActionTag.allCases.map(\.rawValue)`，自动纳入 `thinking` |
| `ConversationTransitionTests` | `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift:109-143`, `173-201`, `326-335` | ① `115-143` 未调 `pose` 直接跑完整轮对话后断言 `pose.action == nil`；② `173-201` 旧测试断言 `.thinking` 含 `mouthSmileLeft`/`mouthFrownLeft`，须随本需求升级 |
| `avatar_common.py` | `Assets/avatar/auto-build/scripts/avatar_common.py:17-26`, `50-58`, `563-724` | `ACTION_NAMES`（8 动作）被 Phase 1 与 GLB 共用；`build_animation_timeline` 强制断言每动作首末帧回到静置（`<= 1°`）、最大偏差 `>= 5°`、零四元数翻转 |
| `glb_ab_common.py` | `Assets/avatar/auto-build/scripts/glb_ab_common.py:257-290`, `341-585`, `592-779`, `918-941` | 定义 25 骨 `BONE_SPECS`、Top-4 蒙皮与下摆隔离 `torso_core_lock`、8 个 Q 版动作 `make_glb_actions` 与 `--self-test` |
| `export_glb_ab.py` / `validate_glb_ab.py` / `render_glb_ab.py` | `Assets/avatar/auto-build/scripts/{export,validate,render}_glb_ab.py` | 当前均硬引用 `ac.ACTION_NAMES`；`validate_glb_ab.py:80-94,259` 仅按 `J_Bip_R_Hand` 统计手部掩码与下摆泄漏 |

#### 3.2 环境与第三方依赖实测陷阱
- **沙盒内 `swift test` Clang Module Cache 权限**：默认缓存目录在沙盒内不可写 → 必须使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（本机终端常规执行直接 `swift test`）。
- **Swift 6.4 `Swift.Clock` 命名冲突**：测试与源码中引用时钟协议必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **坐标系与歪头方向对齐（已实测推导）**：
  - Blender（Z-up，面向 `-Y`，观众位于 `-Y` 看向 `+Y`）：画面左侧 = 角色右侧（`-X`），画面右侧 = 角色左侧（`+X`）。参考图中右手（`-X`）抬起轻点右下方下巴、头顶向画面左侧（`-X`）微歪 `~9°–10°` → 绕世界 `+Y` **负向旋转**（`world_euler.y < 0`，如 `head ≈ -0.14 rad`、`neck ≈ -0.04 rad`）。
  - RealityKit（USD 经 `up=Y, forward=-Z` 转换后，正面朝向 `+Z`，画面左侧 = `-X`，上方 = `+Y`）：绕 `+Z` 旋转将头顶 `(0, 1, 0)` 旋至 `(-sin θ, cos θ, 0)` → `headRotation.z > 0`（`thinkingHeadRollRadians = +9 * .pi / 180`）与 Blender 歪头方向完全一致，切勿写反符号。
- **右手手指几何实测坐标与 Top-4 蒙皮陷阱**：
  - 在 `minimate_glb_route1.blend` 中，以 `J_Bip_R_Hand` `head = (-0.245, 0.008, 0.345)` 为原点、手轴 `e_along = (-0.5065, 0, -0.8622)`、前向 `e_front = (0, -1, 0)`、手背法向 `e_palm = (-0.8622, 0, 0.5065)`：食指位于 `u ∈ [0.062, 0.096], v ∈ [+0.0135, +0.0296]`，中/无名/小指位于 `u ∈ [0.058, 0.104], v ∈ [-0.0430, +0.0100]`（食指与中指分界槽在 `v ≈ +0.0115`），大拇指位于 `u ∈ [0.025, 0.074], v ∈ [+0.024, +0.044]`；绕世界 `Y` 负旋使三指向掌心（`-e_palm`）卷起成拳。
  - **严禁在 `assign_glb_skin_weights` 写完顶点组后再直接拆分 `J_Bip_R_Hand` 权重**（实测会产生 `max_inf = 5` 触发 Top-4 门禁失败）→ 必须在 `assign_glb_skin_weights` 的 NumPy 矩阵 `W` 内、Step 6 Top-4 截断与归一化**之前**完成手指骨权重分配。
- **Blender 5.3 NumPy 2.x 兼容**：严禁使用已移除的 `ndarray.ptp()`，统一用 `np.ptp(arr)`。
- **`validate_glb_ab.py` 多骨手掩码陷阱**：拆分 `J_Bip_R_Hand` 至 3 根手指骨后，若 `hand_mask` 只读 `J_Bip_R_Hand >= 0.45`，会漏检食指指尖穿模 → 必须将右手掩码改为 `J_Bip_R_Hand` + 3 根右手手指骨权重之和 `>= 0.45`，下摆泄漏检查亦同步纳入 `Thumb` / `Index` / `Fingers`。
- **Route 1 `omega_ribbon` 与 `open_mouth_disc` 联动事实**：在 Route 1 中，只要 `mouthSmileLeft/Right`、`mouthFrownLeft/Right`、`jawOpen`、`mouthPucker`、`mouthFunnel` 中任一键非零，静息 `ω` 嘴形都会变形或隐藏 → `.thinking` 必须保证全部 28 个 `mouth*` / `jaw*` / `tongueOut` 权重严格为 `0`。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMCore/ActionTag.swift` | 修改 | 新增第 9 个枚举值 `case thinking`（rawValue `"thinking"`） |
| `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift` | 修改 | 新增 `thinkingHeadRollRadians`；进入 `.thinking` 触发 `.play(.thinking)` 并清 `activeAudioLevel`；离开 `.thinking` 清理未消费的非助手思考动作；`.thinking` 姿态强清全部嘴/颌/舌形态键保持静息 `ω` 嘴形并叠加歪头 roll |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | `actionLabel(_:)` 补齐 `case .thinking: "思考"` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 修改 | 升级 `thinkingPoseExpressionAndUpwardGaze` 为 `ω` 嘴形锁定 + 歪头 + `.play(.thinking)` 断言；补齐未消费思考动作清理、`<user:sad>`/`<user:happy>` 上半脸共情且嘴部归零、打断/被 `assistantAction` 覆盖等测试 |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ActionClipManifestTests.swift` | 修改 | 增加包含 `thinking` 的 9 动作解析顺序与真实 `minimate.actions.json` 兼容用例 |
| `Packages/MiniMateKit/Tests/MMEmotionTests/AnimationNameMatcherTests.swift` | 修改 | 增加 `thinking` 精确匹配回归用例 |
| `Assets/avatar/auto-build/scripts/avatar_common.py` | 微调 | 为 `_remove_generated_actions`、`_merge_attr_frames`、`build_animation_timeline` 增加可选参数 `action_names: tuple[str, ...] = ACTION_NAMES`，保持全局 `ACTION_NAMES`（8 动作）不变以保护 Phase 1 |
| `Assets/avatar/auto-build/scripts/glb_ab_common.py` | 修改 | 定义 `GLB_ACTION_NAMES`（9 动作）；`BONE_SPECS` 扩至 28 骨（右手 3 指骨）；`assign_glb_skin_weights` 增加右手三指分区蒙皮（Top-4 截断前）；`make_glb_actions` 新增 `thinking`（60 帧 = 2.0 s，食指轻点下巴 + 三指握拳 + 微歪头）；更新 `--self-test` |
| `Assets/avatar/auto-build/scripts/export_glb_ab.py` | 修改 | 改用 `gc.GLB_ACTION_NAMES` 并透传给 `ac.build_animation_timeline(..., action_names=gc.GLB_ACTION_NAMES)` |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py` | 修改 | 改用 `gc.GLB_ACTION_NAMES`；右手掩码与下摆检测纳入 3 根手指骨；新增 `thinking` 多帧防穿模、食指贴近下巴、食指伸出/三指弯曲辨识度与下摆稳定硬门禁 |
| `Assets/avatar/auto-build/scripts/render_glb_ab.py` | 修改 | 动作总览切至 `gc.GLB_ACTION_NAMES`（9 行 × 3 列）；新增 `thinking_closeup_front.png` 与 `thinking_closeup_34.png` 特写渲染（带静息 `ω` 嘴形） |
| `App/MiniMate/Resources/Avatar/minimate.usdz` | 替换 | 从验证通过的 `Assets/avatar/auto-build/out/minimate_glb_route1.usdz` 字节同步 |
| `App/MiniMate/Resources/Avatar/minimate.actions.json` | 替换 | 从验证通过的 `Assets/avatar/auto-build/out/minimate_glb_route1.actions.json` 字节同步（9 片段 / `388` 帧） |
| `specs/007-avatar-thinking-pose/{spec,plan,research,quickstart,tasks}.md` | 新增 | 007 完整 SDD 文档套（含 Constitution Check、实测门禁数据与真机验收清单） |
| `specs/README.md` | 修改 | 里程碑表新增 `007-avatar-thinking-pose` 索引行 |
| `specs/002-m1-presence/contracts/emotion-state-machine.md` | 微调 | 第 73 行同步备注 007 演进（Thinking 保持静息 `ω` 嘴形、触发 `thinking` 动作与微歪头） |
| `specs/003-m2-voice-conversation/contracts/tag-protocol.md` | 微调 | 第 67 行 `<act:动作>` 枚举列表补充 `thinking` |

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改**：`Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift`、`Packages/MiniMateKit/Sources/MMAvatar/ActionClipManifest.swift`、`Packages/MiniMateKit/Sources/MMEmotion/Resources/expression-presets.json`、`App/MiniMate/Screens/AvatarScreen.swift`、`Packages/MiniMateKit/Sources/MMConversation/Persona.swift`、`Packages/MiniMateKit/Sources/MMConversation/TagParser.swift`。
- **严禁修改**：`Assets/avatar/auto-build/scripts/build_glb_route1.py`（Face 网格与 52 ARKit 形态键已于 006 验收定型，007 不改动面部网格与 `ω` 嘴形几何）、`build_glb_route2.py`（历史对照留档，007 只构建和校验 `--route route1`）、`build_phase1.py`、`export_phase1.py`、`validate_phase1.py`、`validate_avatar.py` 及 `out/minimate_phase1.*`。
- **严禁修改**：既有 8 个动作（`nod` / `wave` / `spin` / `heart` / `shyCover` / `leanBack` / `lookAround` / `notice`）的关键帧与手型（007 不顺手重做其他动作的手指形态）。
- **严禁修改/读取**：`Assets/avatar/reference/`、`Assets/voice-samples/`、`docs/handoffs/` 中任何既有历史执行单。

---

### 5. 精确接口与行为契约

#### 5.1 `ActionTag`（`Packages/MiniMateKit/Sources/MMCore/ActionTag.swift`）
- **精确定义**：在末尾追加 `case thinking`，保持原有 8 项声明顺序不变：
  ```swift
  public enum ActionTag: String, CaseIterable, Codable, Sendable {
      case nod
      case wave
      case spin
      case heart
      case shyCover
      case leanBack
      case lookAround
      case notice
      case thinking
  }
  ```
- **兼容性约束**：`Codable` rawValue 严格为 `"thinking"`；所有基于 `ActionTag.allCases` 的调用方（`ActionClipManifest`、`RecordingAvatarRenderer`、`Persona`、`AvatarDebugPanel` 列表与 Picker）自动兼容。

#### 5.2 `RuleBasedEmotionStateMachine`（`Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`）
- **新增公开常量**：
  ```swift
  public static let thinkingHeadRollRadians: Float = 9 * .pi / 180
  ```
  保留既有常量 `thinkingHeadPitchRadians = -4 * .pi / 180`、`thinkingHeadYawRadians = 2 * .pi / 180`、`thinkingEyeTarget = SIMD2<Float>(0.15, 0.45)` 不变。
- **新增私有辅助方法**：
  ```swift
  private static func isMouthOrJawBlendShape(_ name: String) -> Bool {
      name.hasPrefix("mouth") || name.hasPrefix("jaw") || name == "tongueOut"
  }

  private func clearPendingThinkingActionIfNeeded() {
      if !pendingActionIsAssistant, pendingAction == .play(.thinking) {
          pendingAction = nil
      }
  }
  ```
- **状态转换与动作调度契约（`handle(_ event: ConversationEvent)`）**：
  1. `case .userSpeechEnded`：通过 `canTransition` 校验后，执行 `snapshotCurrentReactingIfNeeded(at: now)`、`activeReactionKey = nil`、**`activeAudioLevel = nil`**，切至 `.thinking`，并调用 **`setPerceptionAction(.thinking)`**（非助手优先级，确保同帧随后到达的 `assistantAction(...)` 可无条件覆盖它）。
  2. `case .userSpeechStarted`、`case .assistantSpeechStarted`、`case .assistantSpeechEnded`：在切离当前状态时调用 **`clearPendingThinkingActionIfNeeded()`**，确保若 `.play(.thinking)` 在 `pose(at:)` 消费前就已结束思考，不会把过期动作泄漏到后续状态；且不误删显式发出的 `assistantAction(.thinking)`（因为后者 `pendingActionIsAssistant == true`）。
  3. `resetToIdle(at:)`：保持既有 `pendingAction = nil` 与 `pendingActionIsAssistant = false` 不变。
- **姿态合成与 `ω` 嘴形锁定契约（`pose(at time: TimeInterval)`）**：
  1. Step 2 `case .thinking`：维持既有上半脸情绪表达规则——`baseEmotion == .neutral` 叠加 `presets[.gentle] × 0.35`，`baseEmotion != .neutral` 叠加 `presets[baseEmotion] × 0.65`（含 `.shy` 时 `shyFactor = max(shyFactor, 0.65)`）。
  2. **`.thinking` 静息 `ω` 嘴形强约束**：在 Step 4（口型层）之后、Step 5（眨眼）之前，若 `case .thinking = currentState.kind`，执行：
     ```swift
     if case .thinking = currentState.kind {
         weights = weights.filter { !Self.isMouthOrJawBlendShape($0.key) }
     }
     ```
     此步骤同时清零来自 Step 1 底色层（`baseEmotion` / `cooldownBoost`）、Step 2 状态层（`gentle` / `basePreset`）、`fadingLayers` 残留淡出层与异常 `activeAudioLevel` 的全部 28 个嘴/颌/舌形态键，确保最终 `AvatarPose.expressionWeights` 中所有 `mouth*`、`jaw*`、`tongueOut` 键均为缺省（即渲染值为 `0.0`，Route 1 严格呈现 Basis 静息 `ω` 嘴形），同时完整保留眼/眉/颊/视线/眨眼系数。
  3. Step 6 头部旋转：新增 `var gazeRoll: Float = 0`，在 `if case .thinking = currentState.kind` 分支设置 `gazeRoll = Self.thinkingHeadRollRadians`；最终合成：
     ```swift
     let headRotation = SIMD3<Float>(
         Self.clamp(gazePitch + idleMotion.headRotation.x, -maxAngle, maxAngle),
         Self.clamp(gazeYaw + idleMotion.headRotation.y, -maxAngle, maxAngle),
         Self.clamp(gazeRoll + idleMotion.headRotation.z, -maxAngle, maxAngle)
     )
     ```
- **边界与兼容口径**：
  - `userSpeechEnded` 仍于 0 ms（严格 `< 100 ms`）内进入 `.thinking`，不变式 S-4 与 `M_feedback` 完全不受影响；
  - 所有权重仍经末尾 `[0, 1]` 夹紧（不变式 S-6）；非 `.thinking` 状态（`idle` / `attending` / `listening` / `speaking` / `reacting`）行为 100% 不变。

#### 5.3 `AvatarDebugPanel`（`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`）
- **位置与修改**：`actionLabel(_ action: ActionTag) -> String`（Line 676）补齐 `case .thinking: "思考"`。

#### 5.4 Blender 3D 资产构建、导出、校验与渲染管线契约

1. **`Assets/avatar/auto-build/scripts/avatar_common.py`**
   - 保持模块级 `ACTION_NAMES` 为既有 8 元组不变。
   - 修改以下 3 个函数签名（向后 100% 兼容）：
     - `def _remove_generated_actions(armature, action_names: tuple[str, ...] = ACTION_NAMES) -> None:`
     - `def _merge_attr_frames(tracks: dict, layout: dict, name: str, gap_frames: int, action_names: tuple[str, ...] = ACTION_NAMES):`
     - `def build_animation_timeline(exports: dict[str, str], output_path: str, gap_frames: int = ANIMATION_GAP_FRAMES, action_names: tuple[str, ...] = ACTION_NAMES) -> None:`
   - 函数体内全部循环与索引改用参数 `action_names` 替代硬编码的 `ACTION_NAMES`。

2. **`Assets/avatar/auto-build/scripts/glb_ab_common.py`**
   - 新增常量：
     ```python
     GLB_ACTION_NAMES: tuple[str, ...] = (*ac.ACTION_NAMES, "thinking")
     RIGHT_HAND_BONES: tuple[str, ...] = (
         "J_Bip_R_Hand",
         "J_Bip_R_Thumb",
         "J_Bip_R_Index",
         "J_Bip_R_Fingers",
     )
     ```
   - **`BONE_SPECS`（25 骨 → 28 骨）**：在 `J_Bip_R_Hand` 之后紧接追加 3 根右手变形子骨（`parent = "J_Bip_R_Hand"`, `roll = 0.0`, `use_deform = True`, `use_connect = False`），坐标按实测指根/指尖设定：
     - `("J_Bip_R_Thumb", "J_Bip_R_Hand", (-0.263, -0.016, 0.314), (-0.244, -0.036, 0.273), True)`
     - `("J_Bip_R_Index", "J_Bip_R_Hand", (-0.278, -0.013, 0.282), (-0.285, -0.016, 0.257), True)`
     - `("J_Bip_R_Fingers", "J_Bip_R_Hand", (-0.277, 0.015, 0.283), (-0.290, 0.018, 0.253), True)`
     *(实施时可根据渲染特写微调指根起止 ±3 mm，须保持在右手肤色几何内且零影响 `Head`/`Neck` 轴向)*
   - **`assign_glb_skin_weights`**：
     - 将 `"J_Bip_R_Thumb"`、`"J_Bip_R_Index"`、`"J_Bip_R_Fingers"` 纳入 `arm_bone_indices`（确保受 `torso_core_lock` 强锁零权重，`max_hem_arm_w == 0`）；
     - 在 Step 5 拉普拉斯平滑之后、**Step 6 Top-4 截断与归一化之前**，对右手远端顶点（`(x < -0.225) & (z < 0.345)`）从 `W[:, bone_idx["J_Bip_R_Hand"]]` 中按局部手坐标系 `(ru, rv)`（以 `J_Bip_R_Hand` `head` 为原点、`e_along` 沿手轴、`e_front = (0, -1, 0)`）平滑切分至三根手指骨：
       - `w_index = _smoothstep((ru - 0.062) / 0.012) * _smoothstep((rv - 0.0095) / 0.004) * (1.0 - _smoothstep((rv - 0.030) / 0.006))`
       - `w_fingers = _smoothstep((ru - 0.058) / 0.014) * _smoothstep((0.0130 - rv) / 0.004)`
       - `w_thumb = _smoothstep((rv - 0.022) / 0.008) * _smoothstep((ru - 0.025) / 0.012) * (1.0 - _smoothstep((ru - 0.068) / 0.008))`
       - 归一化截断 `tot = w_index + w_fingers + w_thumb <= 1.0`，从 `J_Bip_R_Hand` 权重按比例转出至 3 根手指骨，再进入原有 Step 6 Top-4 截断与行归一化，数学保证 `unweighted == 0`、`max_influences <= 4`、`max_sum_err < 1e-4`、`max_hem_arm_w == 0.0000`。
   - **`make_glb_actions`**：
     - 调用 `ac._remove_generated_actions(armature, GLB_ACTION_NAMES)`；
     - 保留原有 8 个动作关键帧完全不变（新 3 指骨在既有 8 动作中不插非零键，严格维持静息姿态）；
     - 新增第 9 个动作 `thinking`（**`60` 帧 = `2.0 s` @ 30 fps**）：
       - 帧 `1` 与帧 `60`：全关节点归零（rest pose），满足 `_read_track` 首末误差 `<= 1°` 硬断言；
       - 帧 `1 → 12`（`0.40 s` 抬手歪头入位）：抬起右肩/右大臂/右小臂/右手腕，使食指指尖精准抵达歪头后的右下方下巴/颊缘前侧（距 Face 表面目标 `4–12 mm`，零穿模）；同时 `J_Bip_R_Fingers` 绕世界 `Y` 负向卷曲 `~ -1.75 rad`（`-100°`，向掌心握拳）、`J_Bip_R_Thumb` 轻收（向掌心内扣 `~ -0.65 rad`）、`J_Bip_R_Index` 保持伸直微翘（`~ +0.12 rad`）；`J_Bip_C_Head` 绕世界轴约 `(-0.05, -0.14, 0.04)`（微仰 `-3°` + 向画面左侧歪头 `-8°` + 微转）、`J_Bip_C_Neck` 约 `(-0.02, -0.04, 0.02)`（合计微歪头约 `10°`，与参考图同向）；
       - 帧 `12 → 30 → 45`（`1.10 s` 轻点下巴微幅呼吸思考保持）：在保持食指贴近下巴（始终 `>= 2 mm` 且 `<= 15 mm`）的前提下，于第 `30` 帧给头部与手腕加入极柔和微幅呼吸律动（±`0.015 rad`），避免“石化僵直”；
       - 帧 `45 → 60`（`0.50 s` 自然放手回正）：所有关节平滑回归 rest pose；
       - 实施方须通过 `render_glb_ab.py` 生成的正脸/3/4 侧特写实图复核姿态并微调欧拉角直至贴近参考图且全部硬门禁 PASS。
   - **`_run_self_test`**：更新断言 `assert len(armature.data.bones) == len(BONE_SPECS)`（`28`）与 `assert set(durations.keys()) == set(GLB_ACTION_NAMES)`（`9`）。

3. **`Assets/avatar/auto-build/scripts/export_glb_ab.py`**
   - Line 161 / 175 改用 `gc.GLB_ACTION_NAMES`；
   - Line 195 改为 `ac.build_animation_timeline(exports, str(merged_usdc), action_names=gc.GLB_ACTION_NAMES)`；
   - 预期产出：`minimate_glb_route1.actions.json` 包含 9 个片段、`totalFrames = 388`（`326 + 2 + 60`）。

4. **`Assets/avatar/auto-build/scripts/validate_glb_ab.py`**
   - 所有 `ac.ACTION_NAMES` 替换为 `gc.GLB_ACTION_NAMES`（检查项标签同步为 `G-2 Blend 9 动作齐全` 与 `9 动作多帧防穿模与下摆稳定`）；
   - `hand_mask` 改为支持多骨集合：右手使用 `gc.RIGHT_HAND_BONES` 权重之和 `>= 0.45`（确保食指指尖纳入 `shyCover` / `heart` / `wave` / `thinking` 全部距离检测），并额外提取 `r_index_m`（`J_Bip_R_Index >= 0.45`）用于指尖精确测距；
   - Line 259 卫衣下摆手臂权重泄漏检查令牌扩展为 `("Shoulder", "UpperArm", "LowerArm", "Hand", "Thumb", "Index", "Fingers")`；
   - `_evaluate_action_clearances` 新增 `thinking` 多帧抽检（`25%, 40%, 50%, 60%, 75%`）：
     - `thinking`（全右手到 Face 最小距离，全部抽检帧最小值）：硬门禁 **`>= 2.0 mm`**（防穿模）；
     - `thinking_chin_reach`（峰值 `50%` 帧食指 `r_index_m` 到 Face 下巴区 `z < 0.70` 最小距离）：硬门禁 **`<= 18.0 mm`**（防止手悬空太远，确保确实轻点下巴）；
     - `thinking_finger_pose`（峰值 `50%` 帧核验 `J_Bip_R_Fingers` 相对 rest 旋转角 `>= 75°` 且 `J_Bip_R_Index` 相对 rest 旋转角 `<= 30°`）：硬门禁确保三指卷拳 + 食指伸直，不退化成平掌；
     - `thinking_hem_lift`（全部抽检帧右卫衣下摆最大 Z 抬升）：硬门禁 **`< 25.0 mm`**。
   - **独立报错口径**：任一检查项失败均打印 `[route1] FAIL ...` 并以退出码 `1` 终止，严禁放宽既有 37 项阈值或跳过校验。

5. **`Assets/avatar/auto-build/scripts/render_glb_ab.py`**
   - 动作总览循环（Line 208）改用 `gc.GLB_ACTION_NAMES`（产出 9 行 × 3 列 `actions_contact_sheet.png`）；
   - 当 `action == "thinking"` 存在且 `not quick` 时，额外渲染 2 张高清视觉验收特写（保持全零形态键即默认静息 `ω` 嘴形，定格在 `thinking` 峰值第 `30` 帧）：
     - `out_dir / "thinking_closeup_front.png"`（正面上半身特写，`target=(0.0, -0.04, 0.68)`, `offset=(0.0, -2.6, 0.0)`, `ortho_scale=0.68`, `640×640`）
     - `out_dir / "thinking_closeup_34.png"`（右前 3/4 侧特写，清晰检查指尖与下巴间隙与握拳手型，`target=(-0.02, -0.04, 0.68)`, `offset=(-1.2, -2.2, 0.12)`, `ortho_scale=0.68`, `640×640`）
   - `review.html` 中同步标注 9 动作，并在动作区附上 `thinking_closeup_front.png` 与 `thinking_closeup_34.png` 预览卡片。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：TDD 先行编写/升级纯逻辑测试（红灯基线）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift`、`Packages/MiniMateKit/Tests/MMEmotionTests/ActionClipManifestTests.swift`、`Packages/MiniMateKit/Tests/MMEmotionTests/AnimationNameMatcherTests.swift`
  - 改动要点：
    1. 在 `ConversationTransitionTests.swift` 升级 `thinkingPoseExpressionAndUpwardGaze`：断言进入 `.thinking` 首帧 `pose.action == .play(.thinking)`、全部 28 个嘴/颌/舌形态键均为 `0`（无论 `baseEmotion` 为 `.neutral`、`.concerned` 或 `.happy`，均严格保持静息 `ω` 嘴形）、上半脸眉眼系数仍按规则生效（`neutral` 保留 `eyeSquintLeft/Right`、`concerned` 保留 `browInnerUp`/`browDown*`）、头部保持微仰（`headRotation.x < 0`）+ 微歪头（`abs(headRotation.z - RuleBasedEmotionStateMachine.thinkingHeadRollRadians) < 1e-4`）+ 思索眼位（`eyeTarget.y > 0`）；
    2. 新增测试覆盖：① 刚从 `.reacting(.happy)` 切入 `.thinking` 时 `fadingLayers` 中的嘴部权重也被完全滤除；② 异常残留 `activeAudioLevel` 在 `userSpeechEnded` 进入 `.thinking` 时被清零；③ 未消费 `.play(.thinking)` 前收到 `userSpeechStarted` / `assistantSpeechStarted` / `assistantSpeechEnded` 时自动清空未消费动作，但同帧显式 `assistantAction(.wave)` 或 `assistantAction(.thinking)` 不被覆盖或误清；
    3. 在 `ActionClipManifestTests.swift` 与 `AnimationNameMatcherTests.swift` 增加 `.thinking` 片段映射与路径名匹配断言。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMEmotionTests`（预期编译失败/红灯，确认测试先于实现）。

- **Step 2：实现 Swift 核心枚举、状态机逻辑与调试面板标签（转绿）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMCore/ActionTag.swift`、`Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`、`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：严格按 §5.1–§5.3 落盘 `ActionTag.thinking`、`thinkingHeadRollRadians`、`isMouthOrJawBlendShape`、`clearPendingThinkingActionIfNeeded`、`.userSpeechEnded` 触发 `.play(.thinking)` 与 `activeAudioLevel = nil`、`.thinking` 嘴部权重过滤与 roll 叠加，以及 `AvatarDebugPanel.actionLabel` 的 `case .thinking: "思考"`。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（全量单测转绿且零回归）。

- **Step 3：升级 Blender 离线构建、导出、校验与渲染脚本**
  - 改动文件：`Assets/avatar/auto-build/scripts/avatar_common.py`、`glb_ab_common.py`、`export_glb_ab.py`、`validate_glb_ab.py`、`render_glb_ab.py`
  - 改动要点：严格按 §5.4 实现 28 骨右手 3 指骨、Top-4 截断前手指分区蒙皮、`thinking` 60 帧动作、9 动作单时间线导出、多骨掩码 + `thinking` 四项专属硬门禁、以及 9 动作总览 + 2 张 `thinking` 特写渲染。
  - 最小验证命令：`cd Assets/avatar/auto-build && /opt/homebrew/bin/blender --background --factory-startup --python scripts/glb_ab_common.py -- --self-test`（预期输出 `SELF_TEST_OK ... bones=28 ... actions=9`）。

- **Step 4：重构建 Route 1 3D 资产、过硬门禁并审图精调**
  - 改动文件：离线产物 `Assets/avatar/auto-build/work/glb-ab/minimate_glb_route1.blend`、`out/minimate_glb_route1.{usdz,actions.json}`、`reports/validation-glb-ab.md`、`renders/glb-ab/route1/*`（均在 gitignore 或本地验证目录）
  - 改动要点：依次运行构建 → 导出 → 硬校验 → 渲染，亲自 `read_file` 检查 `thinking_closeup_front.png`、`thinking_closeup_34.png` 与 `actions_contact_sheet.png`；若食指指尖位置、握拳自然度或歪头角度与参考图有肉眼可改善偏差，仅微调 `glb_ab_common.py` 中 3 指骨坐标/权重区间或 `write_thinking` 欧拉角并重跑至视觉满意且全部门禁 PASS。
  - 最小验证命令：
    ```bash
    cd Assets/avatar/auto-build && \
    /opt/homebrew/bin/blender --background --factory-startup --python scripts/build_glb_route1.py && \
    /opt/homebrew/bin/blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1 && \
    /opt/homebrew/bin/blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1 && \
    /opt/homebrew/bin/blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1
    ```
    （预期输出 `GLB_AB_VALIDATION_OK` 且 `RENDER_ROUTE_OK route=route1`）。

- **Step 5：同步 Route 1 成品资产至 iOS App 并运行全量构建门禁**
  - 改动文件：`App/MiniMate/Resources/Avatar/minimate.usdz`、`App/MiniMate/Resources/Avatar/minimate.actions.json`
  - 改动要点：字节复制 `Assets/avatar/auto-build/out/minimate_glb_route1.{usdz,actions.json}` 至 `App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}`，确认 `shasum -a 256` 一致且 `minimate.actions.json` 含 9 个动作（含 `thinking`）；运行全量 `swift test` 与 iOS 模拟器无签名构建验证 `AvatarDebugPanel` 与 App 编包零错误。
  - 最小验证命令：见 §7.2 命令 1–4。

- **Step 6：补齐 `specs/007-avatar-thinking-pose/` SDD 文档与索引同步**
  - 改动文件：`specs/007-avatar-thinking-pose/{spec,plan,research,quickstart,tasks}.md`、`specs/README.md`、`specs/002-m1-presence/contracts/emotion-state-machine.md`、`specs/003-m2-voice-conversation/contracts/tag-protocol.md`
  - 改动要点：参照 `specs/006-avatar-glb-upgrade/` 体例，写入 007 规格、计划（含完整 Constitution Check）、实测指标 `research.md`（记录面数/体积/帧数/门禁实测数值）、真机验收步骤 `quickstart.md` 与任务清单 `tasks.md`（注意：用户确认验收前 `tasks.md` 暂不勾选为完成态，待收口勾选）；同步 `specs/README.md` 索引与两份共享契约微调。
  - 最小验证命令：`git status --short` 核对改动文件列表与 §4.1 完全一致。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 正例 | `Listening → userSpeechEnded → Thinking`（neutral / sad / happy 三种底色） | 首帧 `pose.action == .play(.thinking)`；次帧 `pose.action == nil`；对所有 28 个 `mouth*` / `jaw*` / `tongueOut` 键，`(pose.expressionWeights[k] ?? 0) == 0`；`neutral` 时 `eyeSquintLeft == 0.2 * 0.35 ± 1e-4`；`<user:sad>` 时 `browInnerUp >= 0.85 * 0.65 - 1e-4`；`headRotation.x == thinkingHeadPitchRadians ± 1e-4`、`headRotation.z == thinkingHeadRollRadians ± 1e-4`、`eyeTarget == thinkingEyeTarget` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 边界 | `fadingLayers`（刚打断 `.reacting(.happy)`）+ 残留 `assistantAudioLevel(0.8)` 后进入 `.thinking` | 进入 `.thinking` 后立即 `pose`，所有 28 个 `mouth*` / `jaw*` / `tongueOut` 键严格为 `0`（无微笑淡出残影、无张嘴口型残影） |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 边界 | 未消费 `.play(.thinking)` 前即离开 `.thinking`（收 `assistantSpeechStarted` 或 `userSpeechStarted` 或完整走到 `assistantSpeechEnded`） | 离开后 `pose.action == nil`（无过期 `.thinking` 泄漏）；若在 `.thinking` 同帧显式发 `assistantAction(.wave)` 或 `assistantAction(.thinking)`，则前者覆写为 `.play(.wave)`，后者不因切状态被误清 |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ActionClipManifestTests.swift` | 正例 / 兼容 | 解码含 9 个片段（含 `thinking`）的 manifest JSON | `clips.count == 9`，`clips.last?.tag == .thinking`，`start == (startFrame - 1) / 30.0`，`duration == (endFrame - startFrame) / 30.0` |
| `Packages/MiniMateKit/Tests/MMEmotionTests/AnimationNameMatcherTests.swift` | 正例 | 匹配 `"thinking"`、`"/root/Armature/Armature/thinking[0]"`、`"Armature|thinking"` 及负例 `"thinkingPose"` | 前三者精确返回 `.thinking`，`"thinkingPose"` 返回 `nil` |
| `Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift` & `TagParserTests.swift` | 兼容回归 | `Persona.makeInstructions` 与 `TagParser` 解析 `<act:thinking>` | `instructions` 自动包含 `thinking`，`TagParser` 正确产出 `.action(.thinking)` 且零 warning |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py -- --route route1` | 离线 3D 硬门禁 | Route 1 28 骨 / 9 动作 / 52 ARKit / USDZ 自包含校验 | 全部检查项 PASS：`total_tris < 50,000`（`49,614`）、`52/52` ARKit 无死键零翻转、9 动作时间线 `1..388` 连续、`max_inf <= 4`、`max_hem_arm_w <= 0.05`（实测 `0.0000`）、`thinking` 全手距 Face `>= 2.0 mm`、食指距下巴 `<= 18.0 mm`、三指弯曲 `>= 75°` 且食指 `<= 30°`、`thinking_hem_lift < 25 mm`、既有 `shyCover`/`heart`/`wave` 全绿、USDZ `<= 10 MB` |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标单测（Swift 6 纯逻辑）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter MMEmotionTests

# 2. 全量 SwiftPM 纯逻辑测试（预期 >= 225 tests 全部通过）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. iOS App 模拟器无签名编译验证（覆盖 AvatarDebugPanel 与资源打包）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 4. Blender Route 1 全量离线硬门禁校验 + 资产字节一致校验
cd Assets/avatar/auto-build && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/glb_ab_common.py -- --self-test && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1
shasum -a 256 \
  Assets/avatar/auto-build/out/minimate_glb_route1.usdz \
  App/MiniMate/Resources/Avatar/minimate.usdz \
  Assets/avatar/auto-build/out/minimate_glb_route1.actions.json \
  App/MiniMate/Resources/Avatar/minimate.actions.json

# 5. 仓库状态与禁改边界校验
git status
```

---

### 8. 项目附加产出要求
- **SDD 文档（本任务纳入 Step 6 交付）**：
  - 新增 `specs/007-avatar-thinking-pose/{spec,plan,research,quickstart,tasks}.md`；
  - 更新 `specs/README.md` 里程碑表；
  - 微调 `specs/002-m1-presence/contracts/emotion-state-machine.md`（第 73 行）与 `specs/003-m2-voice-conversation/contracts/tag-protocol.md`（第 67 行）保持共享契约与源码一致。
- **验收收口同步（待用户确认验收后再落盘，实施阶段先不改）**：
  - `docs/CODEBASE_MAP.md`：更新 `avatar_common.py` / `glb_ab_common.py` 条目，补充 Route 1 已为 28 骨（含右手 3 指骨）与 9 动作（含 `thinking`）；
  - `docs/HANDOFF_LEDGER.md`：在第 3 节记录 `[007-avatar-thinking-pose]` 契约变更与最新单测总数基线；
  - 勾选 `specs/007-avatar-thinking-pose/tasks.md` 全部任务项。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整、3 根右手手指骨坐标（±3 mm 内）与 `write_thinking` 欧拉角微调（以满足视觉效果与全部硬门禁且不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件（特别是 `RealityKitAvatarRenderer.swift`、`build_glb_route1.py`、`expression-presets.json` 或 Phase 1 脚本）；
  3. 需要改写除本单明确列出的 `ConversationTransitionTests.thinkingPoseExpressionAndUpwardGaze` 之外的任何既有测试预期断言；
  4. 需要放宽防穿模/下摆泄漏/面数预算/Top-4 蒙皮/安全隔离红线；
  5. 实测发现右手三指弯曲产生明显肉眼破面撕裂，或 Blender/USD 导出/iOS 编译出现新的环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **审查通道**：独立只读单节点审查员（`reviewer-007` Round 1 + `reviewer-007-r2` Round 2 · `gemini-4-neon-high` / `High`）
- **闭环轮次与结论**：2 轮一致通过（Round 2 阻断项 = 0，非阻断建议 = 0）
- **Round 1 发现与处置**：
  1. `[阻断项]` `specs/007-avatar-thinking-pose/plan.md` Constitution Check 未逐条核对 `.specify/memory/constitution.md`（v1.1.0）真实 7 条原则与 Complexity Tracking → 已按宪章 I–VII + Complexity Tracking 完整重写；
  2. `[阻断项]` `validate_glb_ab.py -- --route route1` 整文件覆写 `reports/validation-glb-ab.md` 删毁 `route2` 历史 18 项基线 → 已新增 `_parse_existing_report` 改为增量保留未重跑路线，并从 `HEAD` 还原 `route2` 后重跑验证；
  3. `[非阻断建议 1-3]` 补齐 `TagParserTests.parsesThinkingActionTag()`、统一 `spec.md`/`research.md` 为 `227/227 tests（32 suites）`、清理 `glb_ab_common.py` docstring 与 `render_glb_ab.py` `route2` 标注；
  4. `[观察备忘]` 右袖下摆跨锁折痕经实测确认为 006 单流形 `arm_sep_x` 既有现象，非 007 回归。
- **Round 2 核验结果**：上述修复全部根治无新回归；独立复跑 `swift test` **227/227 tests（32 suites）PASS**、`validate_glb_ab.py -- --route route1` **21/21 PASS**（同时完整保留 `route2` 18/18 基线）、`shasum -a 256` 逐字节一致、iOS Simulator 构建 `** BUILD SUCCEEDED **`。
- **验收收口待办（待用户明确确认验收后落盘再提交）**：
  - 勾选 `specs/007-avatar-thinking-pose/tasks.md` 全部 7 项任务并将 `spec.md` 状态与 `specs/README.md` 索引更新为 `Done`；
  - 更新 `docs/CODEBASE_MAP.md`（标注 Route 1 已为 28 骨含右手 3 指骨、9 动作含 `thinking`）；
  - 更新 `docs/HANDOFF_LEDGER.md` 第 3 节记录 `[007-avatar-thinking-pose]` 契约变更与最新单测基线 `227/227（32 suites）`。
