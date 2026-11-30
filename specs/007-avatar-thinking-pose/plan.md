# Implementation Plan: 007 — 小瓜 3D 形象 `thinking` 思考姿态升级

- **Spec**: [`spec.md`](./spec.md)
- **Handoff**: [`docs/handoffs/007-avatar-thinking-pose-handoff.md`](../../docs/handoffs/007-avatar-thinking-pose-handoff.md)
- **Decisions Locked**: `1A`（28 骨含右手 3 指骨，0 增面）+ `2A`（`2.0 s` 完整片段 + `thinkingHeadRollRadians` 保持，零改动 `RealityKitAvatarRenderer`）+ `3A`（`ActionTag.thinking` 纳入 `allCases` 与 `<act:thinking>` 标签协议）

---

## 1. 技术架构设计

### 1.1 Swift 侧（MMCore / MMEmotion / App Debug）
1. **`MMCore/ActionTag.swift`**：末尾追加 `case thinking`（rawValue `"thinking"`），`ActionClipManifest`、`AnimationNameMatcher`、`Persona`、`TagParser` 经 `ActionTag.allCases` 自动兼容。
2. **`MMEmotion/RuleBasedEmotionStateMachine.swift`**：
   - 新增公开常量 `thinkingHeadRollRadians: Float = 9 * .pi / 180`（RealityKit 绕 `+Z` 正向旋转使头顶偏向画面左侧 `-X`，与 Blender 绕世界 `+Y` 负向歪头严格同向）；
   - `case .userSpeechEnded` 进入 `.thinking` 时清 `activeAudioLevel = nil` 并以非助手优先级触发 `setPerceptionAction(.thinking)`；
   - `case .userSpeechStarted` / `.assistantSpeechStarted` / `.assistantSpeechEnded` 切离状态时调用 `clearPendingThinkingActionIfNeeded()`，仅清除未消费的非助手 `.play(.thinking)`，绝不误删高优先级 `assistantAction`；
   - `pose(at:)` 在 Step 4（口型层）之后、Step 5（眨眼）之前，对 `.thinking` 状态滤除全部 28 个 `mouth*` / `jaw*` / `tongueOut` 键，同时保留上半脸共情与视线，并在 Step 6 叠加 `gazeRoll = thinkingHeadRollRadians`。
3. **`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`**：`actionLabel(_:)` 补齐 `case .thinking: "思考"`。

### 1.2 离线 3D 资产构建管线（Blender 5.3 + USD）
1. **`avatar_common.py`**：保留全局 `ACTION_NAMES`（8 动作）零破坏 Phase 1；为 `_remove_generated_actions`、`_merge_attr_frames`、`build_animation_timeline` 增加向后兼容的可选参数 `action_names: tuple[str, ...] = ACTION_NAMES`。
2. **`glb_ab_common.py`**：
   - 定义 `GLB_ACTION_NAMES`（9 动作）与 `RIGHT_HAND_BONES`（4 骨）；
   - `BONE_SPECS` 在 `J_Bip_R_Hand` 下追加 3 根右手变形骨（`J_Bip_R_Thumb` / `J_Bip_R_Index` / `J_Bip_R_Fingers`），总骨骼 25 → 28；
   - `assign_glb_skin_weights` 在 Step 5 拉普拉斯平滑之后、Step 6 Top-4 截断之前，于局部手坐标系 `(ru, rv)` 将右手远端顶点权重平滑分配至 3 根手指骨，并把 3 指骨纳入 `arm_bone_indices` 受 `torso_core_lock` 强锁零权重；
   - `make_glb_actions` 保持既有 8 动作零退化，新增 `thinking`（60 帧 = `2.0 s`：帧 1→12 抬手歪头入位，帧 12→30→45 轻点下巴微幅呼吸保持，帧 45→60 平滑放手回正）。
3. **`export_glb_ab.py` / `validate_glb_ab.py` / `render_glb_ab.py`**：
   - 切换至 `gc.GLB_ACTION_NAMES` 导出 9 片段 `388` 帧单时间线；
   - `validate_glb_ab.py` 将右手防穿模掩码扩展至 `gc.RIGHT_HAND_BONES`、下摆检查扩展至 3 指骨，新增 `thinking` 防穿模、食指贴近下巴、手型辨识度与下摆稳定硬门禁；
   - `render_glb_ab.py` 输出 9 动作总览及 640×640 `thinking_closeup_front.png` / `thinking_closeup_34.png` 特写。

---

## 2. Constitution Check

逐条对照 [`.specify/memory/constitution.md`](../../.specify/memory/constitution.md)（v1.1.0）核心原则：

| 原则 | 检查结果 | 说明 |
|---|---|---|
| I. 陪伴而非镜像（NON-NEGOTIABLE） | PASS | `thinking` 动作与微歪头/静息 `ω` 嘴形完全由 `RuleBasedEmotionStateMachine` 状态转移触发，严禁从 `rawBlendShapes` 镜像驱动 |
| II. 感知在本地，永不经过 LLM | PASS | `userSpeechEnded` 进入 `.thinking` 的本地即时反馈（0 ms 触发 `.play(.thinking)` 与微仰歪头）不依赖云端响应，感知特征零外发 |
| III. 度量先于假设 | PASS | 实施前实测 `minimate_glb_route1.blend` 右手 345 顶 5 指拓扑与触达半径；实施后 21 项 Blender 硬门禁、227 项单测与 SHA-256 全部实测写入 `research.md` |
| IV. 可替换边界 | PASS | 仅扩展共享枚举 `ActionTag` 与 `RuleBasedEmotionStateMachine` 实现，`PerceptionSource` / `ConversationEngine` / `AvatarRenderer` 协议与 `RealityKitAvatarRenderer` 零改动 |
| V. 纯逻辑可测（Test-First） | PASS | 先更新并新增 `MMEmotionTests` 红灯用例，再实施 Swift 源码转绿（227/227 macOS `swift test` 全绿）；依赖真机的部分由 `quickstart.md` 清单覆盖 |
| VI. 简单优先 | PASS | 零新增第三方 Swift/Python 依赖；复用单时间线 USDZ 与动态骨骼机制，不引入三段式动画状态机复杂度 |
| VII. 隐私与密钥 | PASS | 零触碰 Keychain、API Key、`Assets/voice-samples/` 或其他模型厂商配置 |

### Complexity Tracking

无宪章违反项，无需新增第三方依赖或额外抽象层。
