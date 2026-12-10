# 005-voice-photo Phase 9（Polish 收尾）执行交接文档

- **Feature / Phase**：`005-voice-photo` · Phase 9 / Polish（T051–T053）
- **起草日期**：2026-12-10
- **代码基线**：`main` @ `d7aad37`（`feat(photo): complete US6 multi-person face fusion, maxFaceCount tracking, and T049 tests`）
- **状态**：已验收收口（决策：1A / 2A）

---

## 上篇：面向用户决策（决策摘要）

### 1. 本阶段目标与用户可感价值

完成 `005-voice-photo` 最后一个阶段 **Phase 9: Polish（T051–T053）**，对边界稳定性、零图像隐私日志与文档实测回写做收口，使 `005-voice-photo` 具备全量完结条件：
- **T051（边界情况）**：验证热状态 `serious` / `critical` 下小窗预览与口型检测降频、倒数中途断网不受影响、系统相册授权弹窗期间（`.inactive`）流程不被取消。
- **T052（日志与导出隐私审计）**：确认拍照链路与调试导出零图像数据（满足 FR-019、RN-7）。
- **T053（文档回写）**：将 US1–US6 实测结论如实写入 `specs/005-voice-photo/research.md`；在 `docs/tech-selection.md` §4.12 保留“前置自拍不属于看图”的界定并回写取帧、离屏快照与口型融合的实测结论（升至 `v3.13`）。

### 2. 现状摸底（只读审计已完成）

#### T052 零图像日志审计（已通过，无需改代码）
- 全量静态扫描 `Packages/MiniMateKit/Sources/MMPhoto`、`App/MiniMate/Photo`、`App/MiniMate/Screens/Debug/PhotoDebugPanel.swift`、`ARKitPerceptionSource+PhotoCapture.swift`、`ARKitPerceptionSource+MouthActivity.swift`：
  - **0 处** `Logger`、`os_log`、`NSLog`、`print(`、`debugPrint`、`dump(`、`base64`、`pngData`、`jpegData` 调用；
  - `PhotoDebugPanel.swift` 全部 3 个导出方法（`exportMarkdown()`、`exportPhotoAttemptLines()`、`exportMouthSampleLines()`）均只输出分辨率、帧率、耗时 ms、错误文本、`PhotoAttempt` 指标和口型数值样本（`t` / `channel` / `trackID:openness`），**零图像数据**。

#### T051 边界条件代码级核查（全部已就绪，待真机手测确认）
| 边界场景 | 代码锚点 | 实测策略 / 行为 |
|---|---|---|
| 热态 `serious` / `critical` 小窗降频（D2） | `ARKitPerceptionSource+PhotoCapture.swift:260-266` | `.nominal`/`.fair` 按请求上限（`15 fps`）；`.serious`/`.critical` 自动钳制至 **`10 fps`** |
| 热态 `serious` / `critical` 口型降频（D11） | `MouthVisionRatePolicy.swift:5-16` & `ARKitPerceptionSource+MouthActivity.swift:64-65` | Vision 口型通道 `.nominal`/`.fair` `12 Hz` → `.serious` **`8 Hz`** → `.critical` **`0 Hz`**（关闭 Vision，仅留零额外视觉开销的 ARKit 单脸） |
| 倒数中途断网 | `PhotoFlowCoordinator.swift:136-163` | 倒数语音（`PresetCountdownVoice`）、喊停识别（`OnDeviceCountdownKeywordListener` 离线模式 + 口型）、取帧、离屏快照、合成与写相册**全部端侧执行**，且倒数期主动暂挂云端拾音，断网不影响完成拍摄与保存 |
| 授权弹窗期间不被取消（RN-6 / D9） | `AvatarScreen.swift:2640`、`AvatarScreen.swift:815` | `.onChange(of: scenePhase)` **仅**在 `newPhase == .background` 时触发 `handleBackground()` / `.interrupted`，系统授权弹窗产生的 `.inactive` **不会**取消流程；同时 008 电源锁保持 `isPhotoFlowLocked = true` |

### 3. 待拍板决策清单

请就以下 **2 项** 拍板（括号内为推荐默认项，回复「按推荐」即可直接执行 T053 文档回写并进入独立复审）：

1. **决策 1（`research.md` 中未另存量化 CSV 的指标写法）**
   - **选项 A（推荐）**：严格遵循实事求是原则——保留已有精确测量数据（R1 `1080×1440` 20/20 p50 `40.65 ms`、R3 预览 13 fps / 渲染 60 fps / CPU 56% vs 52%、R4 快照 10/10 p50 `142.25 ms` + IBL、US2 `shutter` 真机 `35–58 ms`），对已通过真机功能验收但未另存分布 CSV 的 `SC-002`–`SC-014` 诚实标注「功能真机验收通过（未另存量化分布 CSV）」，绝不编造数字。
   - **选项 B**：先暂缓 T053，由你补充一轮真机量化 CSV 采样后再回写精确分位数。

2. **决策 2（`docs/tech-selection.md` §4.12 回写粒度与版本递增）**
   - **选项 A（推荐）**：在 `§4.12` 原注基础上直接回写实测落地结论（D1 `currentFrame` `1080×1440` / 7 个格式均非高分辨率推荐、D3 离屏影子实体快照 + 程序化工作室 IBL、D12 ARKit 单脸 + 热降频 Vision 多人口型与存在融合），文档版本由 `v3.12` 升至 `v3.13` 并在附录 B 新增 `v3.13` 修订行。
   - **选项 B**：仅在 `§4.12` 一句话写明 `D1 = currentFrame`，不展开 D3/D12 结论，版本仍升至 `v3.13`。

---

## 下篇：面向实施方的零歧义施工图

### 4. 现状文档锚点表

| 文档 | 路径 | 精确锚点 |
|---|---|---|
| 005 调研记录 | `specs/005-voice-photo/research.md` | `实测结果` 表（`SC-002`–`SC-014` 当前为 `待填`）及文末新增 Phase 4–9（US2–US6 & Polish）实测总结小节 |
| 技术选型文档 | `docs/tech-selection.md` | 头部版本 `v3.12`；`:292` `### 4.12 云端多模态"看图"（不进 MVP）` 末尾注释；`:566` 附录 B 修订记录新增 `v3.13` |
| 005 任务清单 | `specs/005-voice-photo/tasks.md` | Phase 9 `T051`、`T052`、`T053`（**仅在用户确认 T051 真机验收通过后勾选**） |

### 5. 改动范围表

#### 拟修改文件（仅文档，不改动生产代码）
- `specs/005-voice-photo/research.md`：回填 `SC-002`–`SC-014` 实测状态（区分已量化实测数与功能验收通过项），补充 US2–US6 关键发现（含时间戳基准、回声抬升、离屏 IBL、15 s 权限横幅、US6 双源人脸融合与 T052 零图像日志审计结论）。
- `docs/tech-selection.md`：按决策 2 更新 `§4.12` 与 `v3.13` 版本号/修订记录。

#### 明确不做（Non-Goals）
- 不修改任何 Swift 业务代码（T051/T052 审计未发现代码缺陷；若后续 T051 真机手测暴露异常，再单独补修）。
- 未获用户确认 T051 边界真机手测前，不勾选 `specs/005-voice-photo/tasks.md` 的 `T051–T053`，不更新 `docs/HANDOFF_LEDGER.md`，不执行 `git commit`。
- 不触碰或暂存未跟踪的 `.claude/`。

### 6. 门禁与 T051 真机边界手测清单

#### 文档审查门禁
- 已完成 2 轮独立只读复审，结论 **`Approved`**（第 1 轮指出的 `|M_shutter|` 术语统一与 T051 静态核查/待真机手测边界标注均已修正并复审通过）。

#### T051 真机边界手测清单（供用户最终验收）
1. **倒数中断网**：发起语音拍照 → 说「好了」进入「3、2、1」倒数后立刻切换飞行模式/断网 → 确认倒数正常播完、快门正常触发、照片与合影正常落盘相册并展示缩略图。
2. **授权弹窗不被取消**：（可先在系统设置将 MiniMate 照片权限改为「无」或重装触发首次弹窗）发起拍照并完成倒数，系统弹出相册写入授权弹窗停顿 2–3 秒再点「允许」→ 确认弹窗 `.inactive` 期间流程未中断，点允许后照片正常保存。
3. **热态降频（可选模拟或自然发热观察）**：在 Xcode Debug Gauge → Devices & Simulators → Device Conditions 模拟 `Thermal State = Serious / Critical`（或连续使用发热至 `serious`）→ 在 `PhotoDebugPanel` 观察小窗预览上限降至 `≤ 10 fps`，口型 Vision 帧率降至 `≤ 8 Hz`（`critical` 降至 `0 Hz`），主渲染不卡死。
