# Research & Verification Record: 007 — `thinking` 思考姿态升级

## 1. 右手几何与 28 骨可行性实测

- 对 `Assets/avatar/auto-build/work/glb-ab/mini-mate-avatar-lite.glb`（Route 1 `minimate_glb_route1.blend`）实测：
  - 右手包含 `345` 个肤色顶点，距腕部 `u > 78 mm` 处天然存在 4 个独立拓扑连通手指分量（食指 `23` 顶 / 中指 `36` 顶 / 无名指 `30` 顶 / 小指 `17` 顶）+ 前侧大拇指（`57` 顶）；
  - 在 `J_Bip_R_Hand` 下新增 3 根变形骨（`J_Bip_R_Thumb` / `J_Bip_R_Index` / `J_Bip_R_Fingers`）并于 `assign_glb_skin_weights` Step 6 Top-4 截断前分配权重后，`unweighted = 0`、`max_influences = 4`、`sum_err = 4.7e-08`、`max_hem_arm_w = 0.0000`。

## 2. 坐标系与歪头方向对齐推导

- **Blender（Z-up，角色面向 `-Y`）**：头顶向画面左侧（`-X`）微歪对应绕世界 `+Y` 负向旋转（`neck.y = -0.04 rad`，`head.y = -0.14 rad`，合计约 `-10.3°`）。
- **RealityKit（Y-up，USD 经 `up=Y, forward=-Z` 转换后角色面向 `+Z`）**：绕 `+Z` 正向旋转将 `(0, 1, 0)` 旋至 `(-sin θ, cos θ, 0)`，因此 `thinkingHeadRollRadians = +9 * .pi / 180` 与 Blender 歪头方向完全一致。

## 3. Route 1 离线门禁实测结果（21/21 PASS）

运行 `validate_glb_ab.py -- --route route1`（产出 `GLB_AB_VALIDATION_OK`）：

| 指标 | 门禁要求 | 实测值 | 结果 |
|---|---|---|---|
| 总三角面 | `[48000, 50000)` | `49,614` | PASS |
| 骨骼数 / Head&Neck 对齐 | 28 骨，`dot > 0.99` | `28` 骨，`Neck=0.9933`, `Head=0.9991` | PASS |
| ARKit 52 形态键 | 52/52、0 死键、0 翻转 | `52/52`、`dead=0`、`flipped={}` | PASS |
| 蒙皮完整性 & 下摆隔离 | `max_inf<=4`, `max_hem_arm_w<=0.05` | `max_inf=4`, `max_hem_arm_w=0.0000` | PASS |
| 既有动作防穿模 & 下摆 | `shy>=2`, `heart>=15`, `wave>=5`, `hemLift<25` | `shy=86.7mm`, `heart=126.2mm`, `wave=50.7mm`, `hemLift=0.0mm` | PASS |
| `thinking` 防穿模 & 下摆 | `hand_face>=2mm`, `hemLift<25mm` | `hand_face=13.9mm`, `hemLift=0.0mm` | PASS |
| `thinking` 轻点下巴 & 手型 | `index_chin<=18mm`, `fingers>=75°`, `index<=30°` | `index_chin=10.4mm`, `fingers=100.3°`, `index=6.9°` | PASS |
| USDZ 体积与时间线 | `<= 10 MB`, 9 片段 `1..388`, 9 贴图 | `5.54 MB`, `frames=1..388` / `clips=9`, 9/9 贴图 | PASS |

## 4. App 资产同步与构建实测

- `App/MiniMate/Resources/Avatar/minimate.usdz` SHA-256：`4d68889ef862c5337c36a8ce69fcdc2e0259b9a0aca523372d16f2cbcb7973a2`（与 `out/minimate_glb_route1.usdz` 逐字节一致）
- `App/MiniMate/Resources/Avatar/minimate.actions.json` SHA-256：`cd22cd7c8539d8fdfbfcb7f4220f265aa5f8a58b326e6e4e8c2dd4a9a9b04758`（与 `out/minimate_glb_route1.actions.json` 逐字节一致）
- SwiftPM 全量单测：227/227 tests（32 suites）全部通过
- Xcode iOS Simulator 构建：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO` → `** BUILD SUCCEEDED **`
