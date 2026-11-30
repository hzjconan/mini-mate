# Quickstart: 006 — 方案 1 资产重构建与真机集成验收

## 1. 离线重构建、校验与视觉预览（macOS）

前置条件：本机已安装 Blender 5.x，且原始输入 `mini-mate-avatar-lite.glb` 已放置在 `Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb`（或通过 `--glb <path>` 指定）。

```bash
cd Assets/avatar/auto-build

# 1) 构建方案 1 blend（含 2D 嘴部/闭眼挂件、52 ARKit 形态键与 8 动作）
blender --background --factory-startup --python scripts/build_glb_route1.py

# 2) 导出自包含 USDZ + actions.json
blender --background --factory-startup --python scripts/export_glb_ab.py -- --route route1

# 3) 运行全部 37 项自动化硬校验
blender --background --factory-startup --python scripts/validate_glb_ab.py -- --route all

# 4) 渲染全部视图/表情/动作并更新 review.html
blender --background --factory-startup --python scripts/render_glb_ab.py -- --route route1
```

本地查看：
- 对比页：`open Assets/avatar/auto-build/renders/glb-ab/review.html`
- 3D 交互预览：`qlmanage -p Assets/avatar/auto-build/out/minimate_glb_route1.usdz`

## 2. 集成到 iOS App（`main` 分支）

```bash
cp Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz
cp Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json

# 验证单测与 iOS 模拟器编译
cd Packages/MiniMateKit && swift test
cd ../.. && xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

## 3. 真机验收清单（iPhone）

1. **静止态与视线跟随**：启动 `AvatarScreen`，确认小瓜呈现 `ω` 嘴形、眼睛清晰无穿帮、头部与视线跟随自然。
2. **表情与口型**：在调试面板依次触发 `happy`（D 型嘴无黑线）、`playful`（左眼完全 wink 且高度自然）、`surprised`（圆口无脸部凹陷）、`sad`（`︵` 嘴）、`speaking`（开口说话口型正常）。
3. **手势与动作**：触发 `wave`（掌心朝前、小臂上抬、卫衣下摆不拉扯）与 `heart`（胸前比心并出现运行时粉色爱心特效）。
