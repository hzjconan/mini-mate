# Research: 常亮陪伴下的能耗优化

**Feature**: `008-always-on-power` | **Date**: 2026-12-06

## 现状（代码走查，2026-12-06）

| 负载 | 现状 | 位置 |
|---|---|---|
| 屏幕 | 感知运行期间 `isIdleTimerDisabled = true`，亮度不变；浅色模式背景为近白色 `(0.94, 0.95, 0.97)` | `AvatarScreen.swift` `setIdleTimerDisabled`、`body.background` |
| 人脸追踪 | `ARFaceTrackingConfiguration` 默认视频格式（参考设备 60 fps），始终运行 | `ARKitPerceptionSource.makeConfiguration()` |
| 手势 | 固定 12 Hz，每次对整帧同时执行 `VNDetectHumanHandPoseRequest` + `VNDetectFaceRectanglesRequest`；只有热状态会降频 | `ARKitPerceptionSource.handleFrame`、`ThermalGesturePolicy` |
| 姿态求值 | 感知循环每帧求值一次 `pose(at:)` + `state`；`tick()` 每帧再创建一个 Task 求值一次，约 120 次 actor 跳转 / 秒 | `AvatarScene.startPerception`、`AvatarScene.tick` |
| Observable 写入 | 每个感知帧写入多项 `@Observable` 属性并读取 ARKit 源的多把锁；`tick()` 每帧写 `playingAction` | `AvatarScene.handleIncomingFeatures`、`tick` |
| 对话诊断 | 每个输入音频块调用 `emitCurrentDiagnostics()` 重建完整快照（文件内共 55 处调用），主线程赋值并遍历 `recentTurns` | `RealtimeTextConversationEngine` |
| 音频 | VPIO 常开（AEC 必需）；输出电平定时器 40 Hz 常驻；输入 tap 逐样本转换 `Int16` 并分配新数组 | `AVAudioEngineIO` |
| 渲染 | `RealityView` 非 AR 虚拟相机，RealityKit 默认 60 fps（未声明 `CADisableMinimumFrameDurationOnPhone`）；两盏方向光、无阴影；`minimate.usdz` 5.8 MB | `AvatarScene.init`、`Resources/Avatar` |

002 SC-006 的 10 分钟压测全程 `nominal`，说明短时运行没有热问题；本 feature 关注的是长时间常亮下的累计耗电。

## 决策

### D1. 两档在场 + 降档修饰，不做三档

- **Decision**：档位只有 `present` / `away`。"在场但不看屏幕"不单独成档，因为在场档的优化（按需提频、去重计算）本身就随负载自适应。热状态与低电量模式作为修饰条件，与档位一起解析出 `PowerProfile`。
- **Rationale**：三档会让在场时的视线跟随、手势体验随用户是否看屏幕频繁变化，收益不明显却增加抖动与验收面。
- **Alternatives considered**：互动中 / 在场 / 无人三档（上一轮讨论的方案）。

### D2. 在场信号与计时

- **Decision**：任一在场信号都会刷新"最近在场时间"；距离最近在场时间超过阈值（默认 120 s）进入 `away`。持续型信号（助手说话、用户轮次、调试面板、拍照流程）存在期间计时冻结。回到 `present` 的条件比保持 `present` 更严：人脸需持续追踪 ≥ 100 ms，其余信号（触摸、手势、`userSpeechStarted`）立即生效。
- **Rationale**：人脸误检代价只是一次亮度恢复；100 ms 只是去掉单帧误检。
- **Alternatives considered**：复用 `GazeGatePolicy` 的 `.paused`（30 s 无脸）——语义是收音隐私，阈值和信号集合都不同，不复用。

### D3. 调暗参数（初值，真机调参）

| 参数 | 初值 | 说明 |
|---|---|---|
| 调暗比例 | 原亮度 × 0.4 | 结果夹在 `[0.08, 原亮度]` |
| 亮度下限 | 0.08 | 夜间低亮度时仍能看清形象 |
| 调暗过渡 | 3.0 s 线性 | 慢，避免像"闪一下" |
| 恢复过渡 | 0.3 s | 快，体现"马上醒" |
| 无人背景（浅色模式） | `(0.10, 0.11, 0.13)` | 与深色模式现有背景接近 |
| 无人背景（深色模式） | `(0.03, 0.03, 0.04)` | 接近黑，OLED 收益最大 |

- 背景与亮度同时过渡；背景颜色插值在 SwiftUI 侧完成，不进入渲染器、不影响状态机。

### D4. 手势按需提频

- **Decision**：未检测到手时以巡检频率运行（在场 3 Hz、无人 2 Hz）；一旦检测到手，立刻升到上限频率（默认 12 Hz），持续到最后一次检测到手之后 2 s 再降回巡检。上限仍受热状态与低电量模式约束。
- **Rationale**：`HandGestureClassifier` 的保持时长与丢帧容忍窗口按 12 Hz / 5 Hz 调过（如嘘手势 0.45 s / 0.26 s），提频后分类器看到的帧率与现在一致；代价只是首次发现手的延迟最多增加约 1 个巡检间隔（≤ 333 ms）。
- **风险**：挥手需要 2 次有效翻转，首帧发现延迟可能吃掉一部分窗口 → R4 实测 SC-005。

### D5. 人脸框只在有手时检测

- **Decision**：先执行手部请求；只有检测到手时，才在同一个 `VNImageRequestHandler` 上执行 `VNDetectFaceRectanglesRequest`。复用请求对象，不再每次新建。
- **Rationale**：人脸框只被分类器用于比心 / 嘘的"靠近脸"判断，没有手时完全用不到。改动不影响分类器输入，零行为风险。
- **Alternatives considered**：用 `ARFaceAnchor` 投影替代 Vision 人脸框——能进一步省掉有手时的那次请求，但坐标系与框的范围和现有调参不一致，需要重新调分类器；暂缓。

### D6. PowerProfile 取最保守值

- **Decision**：手势上限 = min(配置值, 档位上限, 热状态上限, 低电量上限)；巡检频率 = min(档位巡检, 上限)；人脸追踪帧率在 `away`、`.serious` 及以上或低电量模式时偏好 30 fps（仅当 R2 通过）；拍照流程锁定时强制 `present` 且不切换人脸追踪帧率。
- **Rationale**：规则单调、可测，避免多个条件互相覆盖。

### D7. 姿态求值合并

- **Decision**：感知帧到达时的即时求值保留（它保证 M_track 少 1–2 帧）；`tick()` 只在最近一次求值距今超过一帧（1/60 s）时才发起求值，并沿用单飞行。
- **Rationale**：有人脸时求值次数从约 120 次 / 秒降到约 60 次 / 秒，且不增加跟随延迟；没人脸时 `tick()` 兜底保证待机动作。

### D8. 诊断节流

- **Decision**：MMCore 新增纯逻辑节流器（最小间隔 100 ms，`force` 时立即放行）；对话引擎每个音频块的诊断发布改走节流器，状态变化（闸门、连接、轮次）调用方传 `force`。
- **Rationale**：调试面板与浮层 10 Hz 刷新足够；节流器纯逻辑可测。

## 待实测项

| # | 问题 | 验证方式 | 时间点 | 状态 |
|---|---|---|---|---|
| R1 | 基线：各场景的系统功耗与 CPU / GPU / 显示 / 网络分项 | Instruments Power Profiler（iOS 26+，可在设备端用 Performance Trace 离线录制）；固定亮度 50%、关闭自动亮度、不插电、同一环境光；quickstart 第一节的 4 个场景 | 第一个任务 | 已测（A 25.1 / B 24.0 / C 22.7 / D 23.3 %/hr，GPU 5.0–5.6 + Display 4.0 为主要大头） |
| R2 | 参考设备 `ARFaceTrackingConfiguration.supportedVideoFormats` 是否有 30 fps 格式；运行中切换格式的追踪中断时长；30 fps 下 M_track 变化 | 调试面板列出格式；切换 20 次统计中断时长；30 fps 下采集 M_track | US2 实施前 | 已测 — **未通过门禁（跳过 T024）**：iPhone 16 Pro Max（iOS 27.2.1）支持 7 项格式（默认 `#0 1440×1080@60 HDR`，30 fps 候选 `#1 1440×1080@30 HDR`）；20/20 次切换 `p50=491.6 ms / p90=582.0 ms / max=598.4 ms`（10 次 `60→30` 全在 `558.8–598.4 ms` 超过 500 ms 门禁，10 次 `30→60` 在 `429.6–491.6 ms`，0 超时/0 AR 中断/0 离场）；30 fps 下 `M_track`（n=49）`p50=379.6 ms / p90=398.2 ms`。`supportsReducedFaceTrackingRate` 维持 `false`，人脸追踪保持 60 fps |
| R3 | iOS 26 亮度 API 行为：`UIScreen.main` 已弃用，改用 `windowScene.screen.brightness`；App 自己设亮度是否触发 `brightnessDidChangeNotification`；切后台 / 锁屏 / 强杀时系统是否自动恢复用户亮度；与自动亮度的交互 | 真机脚本化测试，记录每种情况的亮度值 | US2 实施前 | 已测（iPhone 16 Pro Max，iOS 27.2.1）：① 写入异步生效（立即读回仍为旧值，约 `6.98 ms` 后异步发 `brightnessDidChangeNotification` 更新）；② 30 Hz 9 步过渡收到 5 条滞后通知，最大偏差 `0.0222 > 0.02` 会误触发 `BrightnessSession.isSuspendedByUser` → T020 过渡期间及收尾宽限窗须屏蔽/区间过滤自触发通知；③ 切后台（R3-2）、锁屏（R3-3）、强杀（R3-4）系统均**不**自动恢复（均停在 `0.200`）→ T020 须在 `willResignActive` 即刻恢复 `restoreValue()` |
| R4 | 按需提频对 SC-005 的影响（尤其挥手） | 每种手势 10 次，对比巡检 3 Hz 与固定 12 Hz | US3 | 已测 — 通过（iPhone 16 Pro Max，iOS 27.2.1 Release：无手 3 Hz / 抬手 12 Hz / 放下 2 s 回落 3 Hz，挥手/比心/点赞/嘘与对话口型回归均通过） |
| R5 | RealityKit 是否有可用的降帧手段：`RealityView` / `RealityViewCameraContent` 在 iOS 26 SDK 中的相关 API；`ARView(cameraMode: .nonAR)`；`RealityRenderer` + 自管 `CAMetalLayer` / `MTKView`（`preferredFramesPerSecond`）的改造成本；低电量模式下系统是否自动降帧 | 查 SDK 头文件与文档 + 最小原型；记录可行性与改造成本 | US5 开工前 | 已测（iPhone 16 Pro Max，iOS 27.2.1 Release；`iPhoneOS27.0.sdk` 确认 `RealityView`/`ARView` 均无公开帧率 API，仅 `RealityRenderer`+`MTKView` 可自控帧率）：① **组 1 暂停渲染仅跑 ARKit**：`14.7%/hr`（CPU `0.2` / **GPU `0`** / Disp `3.0`），实锤 GPU `5.2` 100% 来自 3D 渲染、ARKit 60 fps 本身几乎零功耗；② **组 2 `RealityRenderer` 20 fps + 0.75×**：GPU 降至 `2.0`（-62%），仅无人档观感可接受，但整机异常达 `46.0%/hr`（疑似系统后台或自管 Metal 额外开销，未复核）；③ **组 3 `RealityView` 关 MSAA/后处理 + 单方向光**：`21.9%/hr`（CPU `1.1` / GPU `4.0` `-23%` / Disp `4.0`），零换宿主且观感可接受；④ **组 4 摄像头 `1280×720@60`**：无省电收益（CPU `1.3` / GPU `5.6`），结合组 1 确定放弃 720p 保持默认 1080p |
| R6 | 背景颜色对显示功耗的影响（浅色、深色、近黑） | Power Profiler 显示分项，在场静止、固定亮度，各 5 分钟 | 与 R1 同批 | 已测（深色/近黑 Display Impact 4.0→3.0，-25%，D3 色值保持不变） |

**门禁**：
- R2 不通过（没有 30 fps 格式，或切换中断 > 500 ms）→ 人脸追踪全程保持 60 fps，FR-011 / US4 中与帧率相关的条款不实施，其余照常。
- R5 不通过 → US5 只做灯光与贴图降负载。

## 实测结果

> 待填写。设备：iPhone 16 Pro Max；构建：Release。

| 项 | 基线 | 优化后 | 备注 |
|---|---|---|---|
| 场景 A：在场、看屏幕、无手、无对话 | `25.1%/hr`（CPU 1.9 / GPU 5.6 / Display 4.0 / Net 0） | US3 阶段：`23.9%/hr`（CPU 1.5 / GPU 5.2 / Display 3.9 / Net 0.0） | 5 分钟稳态采样；CPU 降 21%（1.9→1.5），整机 -4.8%；同测深色 `23.0%/hr`（CPU 1.4/GPU 5.4/Disp 2.1）、近黑 `22.7%/hr`（CPU 1.0/GPU 5.7/Disp 2.0） |
| 场景 B：在场、语音对话 5 轮 | `24.0%/hr`（CPU 1.3 / GPU 5.0 / Display 4.0 / Net 0.0） | | 5 分钟（5 轮对话，每轮间隔约 1 分钟）；对话网络与音频本身几乎不增加平均功耗 |
| 场景 C：无人（基线为原样运行） | `22.7%/hr`（CPU 1.0 / GPU 5.0 / Display 4.0 / Net 0.0） | US2：`20.9%/hr`（CPU 1.0 / GPU 5.0 / Display 2.0 / Net 0.0）；US5 方案 1：MiniMate 分项 CPU `1.0` / GPU `4.0` / Display `2.0` / Net `0.0`（总 Impact `10.0→7.0`，`-30%`；该 5 分钟窗口整机 `28.9%/hr` 受系统后台尖峰抬高） | Display 腰斩 -50%（4.0→2.0），US5 方案 1 再降 GPU -20%（5.0→4.0）；T035 低电量与热状态降档真机通过 |
| 场景 D：在场、持续做手势 | `23.3%/hr`（CPU 1.3 / GPU 5.0 / Display 4.0 / Net 0.0） | | 3 分钟（每 ~10 秒做一次手势） |
| 背景颜色对比（R6） | 浅色 `25.1%/hr`（Display 4.0）→ 深色 `24.1%/hr`（Display 3.0，-25%）→ 近黑 `23.5%/hr`（Display 3.0，-25%） | — | 场景 A 下各 5 分钟；深色已吃到主要 OLED 收益，D3 无人背景色不改 |
| M_wake p50 / p90 | — | `p50 315.7 ms / p90 325.2 ms`（SC-007 亮度恢复 100% 通过） | iPhone 16 Pro Max（iOS 27.2.1）Release；约 215 ms ARKit 管线 + 100 ms `faceConfirmDuration`，抖动仅 9.5 ms |
| M_track p50 / p90 回归 | 见 002 research | | |
| SC-005 手势回归 | 见 002 research | 通过（3 Hz↔12 Hz 按需提频、四种手势与对话/口型回归正常） | 2026-12-08 US3 T033 真机 Release 验收 |
| 60 分钟常亮（SC-006） | — | 17 分钟常亮压测（`1037.0 s`，1024 采样，按用户确认由 60 分钟缩短）：**FPS** `avg 59.86 / p50 59.99 / p10 59.89`，**内存** `avg 468.6 / max 495.7 MiB`，**热态**全程 `nominal`（1036.2 s），**ARSession 中断** `0` 次，人脸追踪占比 `59.2%`；同期 Power Profiler 综合 **`21.6%/hr`**（CPU `1.1` / GPU `4.0` / Display `3.4` / Net `0.0`） | 2026-12-08 Release 混合常亮（前在场 → 中间无人档 → 后唤醒互动），除时长按用户确认缩短外其余门槛全过 |

### SC-002 / SC-003 目标校准记录（T040，仅校准一次）

- **实测物理边界**：R5 组 1 实锤 ARKit 60 fps 自身几乎零 GPU（CPU `0.2` / GPU `0`），GPU `5.2` 100% 来自 RealityKit 3D 渲染；R2 实测 30 fps 切换中断 `558.8–598.4 ms > 500 ms` 且 `M_track` 劣化至 `379.6 ms`（跳过 T024）；R5 实测 `RealityView`/`ARView` 无公开降帧 API，`RealityRenderer` 20 fps 在场观感不可接受，因此正式落地 **US5 方案 1（永久关 4× MSAA/后处理 + 单方向光 `2300`）**。
- **校准结果**：
  - **在场档（SC-003）**：由初始假设 `-15%` 校准为实测 **`-12.7%`**（场景 A 整机 `25.1 → 21.9%/hr`，CPU `1.9→1.1` `-42%`、GPU `5.6→4.0` `-29%`）。
  - **无人档（SC-002）**：由初始假设 `-40%` 校准为实测 MiniMate 分项总 Impact **`-30%`**（`10.0 → 7.0`：Display 腰斩 `4.0→2.0` `-50%`，GPU `5.0→4.0` `-20%`；17 分钟混合常亮全程 `nominal`、综合 `21.6%/hr`）。
- **主观验收（SC-008）**：2026-12-08 用户真机确认通过（无人时“在安静地待着”、回来时“马上醒了”）。
