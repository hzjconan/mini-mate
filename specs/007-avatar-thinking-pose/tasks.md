# Tasks: 007 — 小瓜 3D 形象 `thinking` 思考姿态升级

- [x] **T001** TDD 红灯测试：升级 `ConversationTransitionTests.thinkingPoseExpressionAndUpwardGaze` 并新增 `fadingLayers`/残留音频电平过滤、未消费 `.play(.thinking)` 清理、`ActionClipManifestTests` 与 `AnimationNameMatcherTests` 9 动作回归用例
- [x] **T002** Swift 核心实现：`ActionTag` 新增 `.thinking`；`RuleBasedEmotionStateMachine` 落盘 `thinkingHeadRollRadians`、进入 `.thinking` 触发 `.play(.thinking)`、离开清理未消费思考动作、`.thinking` 强清全部 28 个嘴/颌/舌形态键保持静息 `ω` 嘴形；`AvatarDebugPanel` 补齐 `case .thinking: "思考"`
- [x] **T003** Blender 管线升级：`avatar_common.py` 增加可选 `action_names` 参数；`glb_ab_common.py` 扩展至 28 骨（右手 3 指骨 Top-4 截断前分配）与 9 动作（60 帧 `thinking`）；同步更新 `export_glb_ab.py`、`validate_glb_ab.py`（多骨掩码 + `thinking` 四项硬门禁）与 `render_glb_ab.py`（9 动作总览 + 2 张 `thinking` 特写）
- [x] **T004** Route 1 资产重构建与审图验收：运行构建、导出、21/21 硬门禁校验与 Cycles CPU 渲染，人工审图确认 `thinking_closeup_front.png` 与 `thinking_closeup_34.png` 食指点下巴手型、歪头角度与静息 `ω` 嘴形达标
- [x] **T005** App 资产同步与全量编译验证：同步 `minimate.{usdz,actions.json}` 至 `App/MiniMate/Resources/Avatar/`（核验 SHA-256），通过全量 `swift test` 与 iOS Simulator 无签名构建
- [x] **T006** SDD 文档与共享契约同步：补齐 `specs/007-avatar-thinking-pose/{spec,plan,research,quickstart,tasks}.md`、更新 `specs/README.md` 与 002/003 共享契约
- [x] **T007** 独立复审闭环与真机验收收口：通过 `task-review-loop` 独立复审并在真机确认效果后，勾选本清单、更新 `docs/CODEBASE_MAP.md` 与 `docs/HANDOFF_LEDGER.md`
