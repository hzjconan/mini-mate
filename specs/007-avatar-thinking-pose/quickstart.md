# Quickstart & 真机验收指南: 007 — `thinking` 思考姿态升级

## 1. 离线构建与自动化校验

```bash
# 1. Blender 28 骨 / 9 动作自检
cd Assets/avatar/auto-build && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/glb_ab_common.py -- --self-test

# 2. 重建、导出、硬门禁校验与特写渲染（Route 1）
cd Assets/avatar/auto-build && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/build_glb_route1.py && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1 && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route route1 && \
  /opt/homebrew/bin/blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1

# 3. Swift 6 纯逻辑全量单测
cd Packages/MiniMateKit && swift test

# 4. iOS Simulator 编译验证
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

离线渲染特写审查路径：
- `Assets/avatar/auto-build/renders/glb-ab/route1/thinking_closeup_front.png`
- `Assets/avatar/auto-build/renders/glb-ab/route1/thinking_closeup_34.png`
- `Assets/avatar/auto-build/renders/glb-ab/route1/actions_contact_sheet.png`

## 2. iPhone 真机验收清单

1. 用 Xcode 将 `App/MiniMate.xcodeproj` 安装到 iPhone 真机并打开小瓜形象页。
2. **手动动作验收（调试面板）**：
   - 打开右上角调试面板 → 动作区点击 **`思考`**；
   - 确认右手自然抬至右下方下巴处、三指卷成小拳头、食指伸直轻点下巴、头向画面左侧微歪约 9°–10°、0.5 s 后平滑放手回正，全程无穿模、无手臂瞬移飞出、无卫衣下摆拉扯。
3. **对话态 `ω` 嘴形与状态衔接验收**：
   - 在调试面板“对话状态注入”依次点击：`开始听（Listening）` → `用户说完（Thinking）`；
   - 确认进入 `Thinking` 瞬间自动触发手指点下巴动作，**嘴形严格保持静息 `ω` 嘴形**（无笑嘴、无撇嘴、无张嘴），即便此前刚注入 `<user:sad>` 或 `<user:happy>` 或切离 `Speaking` 态亦如此；
   - 等待超过 `2.0 s` 放手后，确认头部仍保持微歪头微仰思考神态；
   - 接着点击 `开始说（Speaking）` 并注入音频电平，确认口型张嘴正常且手臂自然收完无抽搐。
4. **既有动作回归验收**：
   - 在调试面板依次点击 `点头` / `挥手` / `转圈` / `比心` / `害羞遮嘴` / `后仰` / `张望` / `注意到你`，确认 8 个既有动作表现与 006 一致、零退化。
