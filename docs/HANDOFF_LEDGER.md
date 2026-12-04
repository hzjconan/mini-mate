# Handoff Ledger

> 滚动活体台账（严格 ≤ 100 行）。仅作上下文承接种子线索，已解决待办立即删除，过旧契约滚动裁剪。

## 1. 未清零遗留待办（非阻断项 / 已知限制）

- `[002-m1-us4 / issue-001]` 真机偶发观察：静止注视时约每 14–15 s 向左下方低头约 3 s 后回平视（2026-11-27 10 分钟 SC-006 压测期间未复现，继续观察），排查线索与取证步骤见 `docs/issues/001-periodic-bottom-left-head-drop.md`。
- `[002-m1-avatar]` `Assets/avatar/auto-build/scripts/validate_phase1.py` 动作防穿模目前仅校验第 15 帧（独立全帧 `1..35` 实测无穿模），后续修改动作轨道时可按需扩至多帧抽检。
- `[002-m1-polish]` 极轻优化备忘：`AvatarDebugPanel` 表情预设导出 JSON 可按需增加缓存；`AvatarScreen.swift:491` 非热态中断回传可用 `min(currentThermal, .fair)` 替代 `.nominal` 避免 `.fair` 态多出 1 对瞬态跳变。
- `[003-m2-phase3b]` Bailian realtime 握手阶段尚无内部超时（依赖外部取消/close）；connect 失败后 output stream 已 finish 但 session 未显式 closed；fixture prompt 略旧但不影响解码回放；doubao watchdog 竞态回归测试的 150ms 超时在极端 CI 调度下有低概率假阳性窗口。
- `[003-m2-realtime-manual]` 非阻断遗留：ProbeRunner `finishUserTurn()` 尚未纳入 response timeout 总 deadline；pause/system interruption 早退时 reconnect diagnostics 可进一步规范化；public API 多帧 append 与并发 finish 的原子性可后续细化。
- `[003-m2-tts-halfdead-retry]` 非阻断遗留：DEBUG TTS 网络探针仍是临时诊断功能，根因稳定后应移除 package runner、App 接线与面板入口；server-error 不重试测试可补显式 `connectCount == 1` 断言；超时测试仍沿用 50ms 真实睡眠低概率 CI 假阳性窗口；prewarm / idle reset / WebSocket ping 待真机频率数据决定。
- `[003-m2-tests]` 非阻断观察：既有 `RealtimeTextEngineTests` 的 `B-4 / R2-1` spin 等待在 2026-12-03 高负载全量首轮出现 1 次疑似调度敏感假阳性超时，随后多次全量测试均通过；若后续复现或影响 CI，应另起任务根治。
- `[006-avatar-glb-upgrade / issue-002]` `mini-mate-avatar-lite.glb` 原生右眼睫毛偏厚且上方自带浅褐色折痕（高清 62 MB 源无此瑕疵），已归档至 `docs/issues/002-glb-lite-right-eye-baking-artifact.md`，待后续择机基于高清源减面修复；`render_glb_ab.py --use-usdrecord` 沙盒外可选参数待按需补充三视角 USD 相机 prim。

## 2. 已实测的环境与第三方依赖陷阱

- **Swift 6.4 `Swift.Clock` 命名冲突**：裸写 `any Clock` 会与标准库 `Swift.Clock` 歧义报错 → 所有源码与测试引用 `MMCore` 时钟协议必须显式写 `any MMCore.Clock`。
- **沙盒内 `swift test` Clang Module Cache 权限**：默认 `/var/folders/.../C/clang/ModuleCache` 不可写 → 沙盒内运行单测须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（常规本机终端直接 `swift test`）。
- **ARKit `ARFrame.timestamp` 与 `Clock.now` 时间基不一致**：`ARFrame.timestamp` 为 `systemUptime` 单调秒数，与 `timeIntervalSinceReferenceDate` 相差约 8 亿秒 → `ARKitPerceptionSource` 须以 `systemUptime - frame.timestamp` 差值换算至 `clock.now.timeIntervalSinceReferenceDate` 并做单调递增保护。
- **ARKit 真机 `BlendShapeLocation.rawValue` 带 `_L`/`_R` 后缀**：真机返回 `"mouthSmile_L"` 等非标准键名 → 已在 `ARKitPerceptionSource` 用 52 键显式映射表规范为 camelCase `Left`/`Right`，并在 `FaceSignalDeriver` 保留 `_L`/`_R` 兼容兜底。
- **Swift 6 `CVPixelBuffer` 非 `Sendable` + 前置横向缓冲区**：跨 `gestureQueue` 禁止持有 `ARFrame`（会耗尽帧池），须仅传 `UncheckedBox(frame.capturedImage)` + 单飞行丢帧；`VNImageRequestHandler` 必须显式传 `orientation: .leftMirrored`。
- **RealityKit 骨架动画防飞出铁律（`docs/avatar-action-binding-issue.md`）**：严禁删除 `RealityKitAvatarRenderer` 的 `guard playback == nil else { return }`，且 `FromToByAnimation<JointTransforms>` 必须传完整 `skeletonJointNames` 整骨架数组。
- **SwiftPM `.process("Resources")` 扁平化路径**：`expression-presets.json` 位于 `Bundle.module` 根目录 → 必须用 `Bundle.module.url(forResource:withExtension:)`，严禁传 `subdirectory: "Resources"`。
- **Blender 5.3 / Phase 1 资产管线**：内建 NumPy 2.x 已移除 `ndarray.ptp()`（须用 `np.ptp(arr)`）；手指骨骼反向且枢轴错位，严禁对骨骼执行 `armature_apply`（改为网格空间解剖枢轴变形）；`build_phase1.py` 保存前须调用 `ac.make_actions` 防回退旧动作；Phase 1 脚本零依赖 VRM Add-on 可在沙盒直跑。
- **`M_feedback` 与 SC-006 FPS 在全屏调试面板下的采集**：`NavigationDestination` 推入全屏 `AvatarDebugPanel` 时底层 `RealityView` `tick()` 暂停 → `M_feedback` 面板开启态直接记录；SC-006 压测必须在 `setDebugPanelPresented(_:)` 中 `pause`/`resume` 防止恢复后产生假 0 fps。
- **`AvatarScene` `@MainActor deinit` 与前后台防锁屏**：严禁在 `@MainActor` 类 `deinit` 访问 `UIApplication.shared`；`isIdleTimerDisabled` 须在 `startPerception` / `stopPerception` / `handleBackground` / `handleForeground` 成对维护并配合 `isSceneActive` 防挂起竞态。
- **`AVAudioConverter` 48k→16k FIR 延迟与路由切直通**：48k→16k 单块 4,800 帧会滞留 240 帧（15 ms）→ 须循环拉取 + `flush()`（`.endOfStream`）排空，且同率直通切换时须清空旧转换器状态防残留旧路由样本。
- **Swift 6.4 `~`/`～` 非标点与枚举键字典 JSON 编解码**：`Character("~").isPunctuation` / `Character("～").isPunctuation` 均为 `false`（Unicode `Sm` 类），可播内容判定须用 `isLetter || isNumber`；`JSONDecoder` 对 `[EmotionTag: V]` 默认按交替数组解析，须经 `[String: V]` 手动对象编解码且 `JSONScalar` 按 `Bool → Double → String` 顺序解码。
- **系统 `zlib` / `.copy("Fixtures")` / 流式 PCM 对齐与短凭证遮罩**：`import zlib` 须在 `Package.swift` 声明 `linkerSettings: [.linkedLibrary("z")]`；SwiftPM `.copy("Fixtures")` 保留子目录，须传 `subdirectory: "Fixtures"`；流式 TTS PCM 奇数字节跨帧须经 `PCMByteAligner` 拼接防声道错位；短凭证（≤ 4 字符）须全遮罩为 `"****"`；静态密钥/厂商残留扫描须覆盖未跟踪文件（`grep` 而非仅 `git grep`）。
- **doubao 双向流式 TTS 长会话陷阱**：`voice_settings` 是 init/连接级配置，非 neutral 情绪的 per-sentence speed/volume/pitch/instructions 不能安全随句变化；alignment 常晚于 `TTS_STREAM_FINAL_REASON_FLUSHED`，须用空 flush barrier + 双 final + alignment coverage/grace；取消/超时 watchdog 必须带 job ownership 与 per-job runtime state，避免 obsolete worker 污染 replacement job。
- **阿里 realtime `server_vad` 与 PV-1 本地隐私闸门冲突**：`server_vad` 适合客户端持续发送音频的场景；本项目闸门关闭后立即停发，服务端拿不到完整静音尾，可能长时间不 commit/不回答。Manual 模式下必须由本地闸门 close 显式 commit + response.create，并在 interrupt/route/reconnect 边界 clear/reset 输入。
- **Doubao TTS 长连接无法可靠探活**：复用前 socket 可能已半死（如 `Socket is not connected`）；当前安全边界是同一 FIFO job 内、尚未产出任何音频前最多整句重试一次。已产出音频后重试会造成重复播报，严禁放开。
- **macOS/iOS 26–27 `Speech.framework` 禁止纯 `SpeechDetector`-only worker（V3 实测约束）**：`SpeechAnalyzer(modules: [detector]).prepareToAnalyze(in:)` 会触发系统库不可捕获 `SIGTRAP`（`Cannot create SpeechDetector-only worker; use with a transcriber module`），且 `bestAvailableAudioFormat(compatibleWith: [detector])` 返回无效 `0 ch, 0 Hz`。未搭配端侧 Transcriber 前须安全阻断独立启动并保持 `EnergyVoiceGate` 回退。
- **GLB Q 版自动绑骨与 VRoid Face 融合陷阱**：GLB 宽大卫衣下摆须按解剖斜线 `arm_sep_x` 锁定躯干骨并设拉普拉斯屏障防手臂权重泄漏成“蝙蝠翼”；从 `minimate_phase1.blend` 追加 VRoid `Face` 须自动检测 `+Y` 翻转 180° 并 `orphans_purge` 孤立对象；方案 1 `eyeBlink`/`mouthFunnel` 须用保序单调映射防三角面法线翻转。
- **`GENERATE_INFOPLIST_FILE = YES` 与 `SFSpeechRecognizer` 离线流式陷阱**：App 无独立 `Info.plist`，新增隐私权限必须写入 `App/MiniMate.xcodeproj/project.pbxproj` 的 Debug/Release `INFOPLIST_KEY_*`；`SFSpeechAudioBufferRecognitionRequest().nativeAudioFormat` 实测为 `16 kHz / 1ch / Int16 / interleaved=true`，须经 `resolveValidAudioFormat` 转为非交错格式后再喂 `makePCMBuffer`；须挂专用串行后台 `OperationQueue`，且严禁在持有 `OSAllocatedUnfairLock` 期间调用 `endAudio()`/`cancel()`/`append(_:)`（会同步回调 `resultHandler` 自锁）。
- **US5 慢连唤醒补发与猫耳/捂嘴骨骼陷阱**：静音唤醒慢连补发期收到云端 `.speechStarted` 会误杀已入 `.thinking` 的唤醒轮，须以 `wakeReplayTurnID` 守卫并在 `setMuted`/`setGazeDecision(.paused)` 首个 `await` 前先同步递增值与清状态防 Actor 重入；`J_Opt_L/R_CatEar` 在 USDZ 经 Head 局部系四元数左乘合成（`q_z(∓0.72) * q_x(0.15)`）且蒙皮须加 `y` 轴带限防泄漏到刘海/发箍；`shyCover` 的 `local_y_roll` 必须右乘防间隙塌陷。

## 3. 近期关键契约变更（滚动保留最近 5–8 项）

- `[003-m2-phase7-us5]` 完成 US5（T047–T052）+ 6 项需求补充 + `shyCover` 修复（2026-12-04 真机 12/12 通过）：`MMAudio` 新增 `GazeGatePolicy` 与 `VoiceCommandMatchers`（4A 分流：14 纯停播 + 13 静音词 + “小瓜”唤醒及同音容错）；`MMPerception` 新增 `.shush`（“嘘”手势，同 `VNImageRequestHandler` 并行人脸框 ROI + 1.5 s 遮挡缓存）；`MMConversation` 升级 5 态端侧识别窗口与 `PendingWakeTurn`/`wakeReplayTurnID` 实现仅「注视 + 小瓜」解除静音且连说不丢话；Route 1 USDZ 扩至 30 骨（新增双猫耳骨 + 修正 `shyCover`），`AvatarPose` 新增 `earDroop` 实现静音持续「嘟嘴 + 猫耳耷拉」；主界面取消静音按钮；全量单测基线 **352/352（40 suites）**。

- `[003-m2-phase5-us3]` 完成 US3“听得出语气”验收（T039–T041）：声学优先/语气优先 instructions 继续单点维护在 `Persona.tagProtocolInstructions`；新增 `<user>` 跨 `textDelta` 分片时 `userEmotion` 先于首个 `assistantSpeechStarted` 的确定性集成测试；2026-12-03 真机三种“我没事”语气实测 `<user>` 为 happy/calm/sad，用户确认 Thinking 神情、回答内容与标签播放均通过，instructions 未调整；另根修既有 T043 注视测试与 fire-and-forget 注视写入的手动时钟竞态（仅新增 internal 测试入口并更新测试调用，不改生产行为/public API）；全量单测基线 **335/335（38 suites）**。
- `[003-m2-phase6-us4]` 完成 US4 双轨打断与真机反馈打磨（T042–T046，并同步勾选已验收的 T038）：新增四桶最小剩余播放时长保护（默认 2.0 s 可调）、1a 注视插话（1.0 s 宽限 + 250 ms 声学 + 纯停口令拦截不发云端回复）与 1b 未注视端侧中文停口令（`SFSpeechRecognizer` 离线共享 AEC PCM + `StopPhraseAudioGain` 软限幅增益 + `PreRollBuffer.snapshot()` 补喂 + 18 词表 + 0.8 s 尾音抑制）；新增 `ConversationEvent.assistantSpeechInterrupted(BargeInReason)` 与 `MMEmotion` 内部 `pout` 嘟嘴覆盖层（默认 2.0 s，006 嘴部冲突键衰减）；`TagParser` 新增已知 4 标签缺冒号畸形容错（如 `<act>nod>`/`<act>leanBack>`）；全量单测基线 **334/334（38 suites）**。
- `[003-m2-tts-halfdead-retry]` Doubao TTS 在同一 FIFO job 内支持“未产出任何音频前”的一次性安全重试；形象页语音状态胶囊移至底部居中并由调试面板开关控制（默认关闭、会话内生效）；独立评审与真机联调阶段根修了 `SpeechDetectorGate` 防 `SIGTRAP`、iOS `AVAudioEngineIO` 代际队列与并发锁、`RealtimeTextConversationEngine` Actor 重入/E-2 抢占顺序/PV-2 与 `.thinking/.speaking` 阶段守卫、`TagParser` 尖括号容错、调试面板模型原文与警告展示，以及 `BailianRealtimeSession` 取消响应 FIFO 线性化与已取消响应迟到帧屏蔽；验收收口全量单测基线 **304/304（37 suites）**。
- `[003-m2-realtime-manual-turn]` 阿里百炼 realtime 从 `server_vad` 切换为 Manual 模式：本地闸门关闭后 flush PCM 尾音并显式 `input_audio_buffer.commit` + `response.create`；输入转写 partial 按 Qwen `text + stash` 累积快照，final 优先 `transcript`；interrupt/route/reconnect 边界补齐输入丢弃、clear/reset、FIFO/epoch 线性化与防孤儿 commit；`mm-probe` 与 Fake/Mock 同步接入 Manual。Round 4 独立复审阻断项清零，全量单测基线当时 **273/273**。
- `[003-m2-phase4-us2]` 初步落地免唤醒语音对话闭环：`MMAudio` 新增 `PreRollBuffer`、Energy/Speech 双闸门、`AudioSessionController` 与 iOS `AudioIO`；`MMConversation` 新增 `ConversationEngine`/`RealtimeTextConversationEngine`、`TurnCoordinator`/`TurnMetrics`；App 接入 `ConversationDebugPanel`（连接/闸门/轮次指标/调参/临时 TTS 网络探针）。Round 3 独立复审通过时全量单测基线 **248/248**；完整真机矩阵仍待补测。
- `[007-avatar-thinking-pose]` 完成小瓜 `thinking` 思考姿态升级：`ActionTag` 新增 `.thinking`；进入 `.thinking` 触发思考动作并叠加 `+9°` 头倾、强清嘴/颌/舌形态键保持静息 `ω` 嘴形；Route 1 骨架扩至 28 骨与 9 动作 `388` 帧（`5.54 MB`），21/21 硬门禁全过，零改动 `RealityKitAvatarRenderer`。
- `[006-avatar-glb-upgrade]` 完成方案 1 形象精修与 SDD 归档：修正 `wave`；实现 2D 卡通嘴部挂件与 `omega_ribbon`/`open_mouth_disc`；移除纯色眼睑贴片改用原生上眼皮下拉 + 眼下肌上提 + 窄幅 `EyelidLash` 封边；37 项门禁全过（49,614 面 / 5.51 MB / `flipped={}` / `max_hem_arm_w=0.0000`）。
- `[003-m2-phase3b]` M2a 主力云端组合验收：方案 B 跨厂商组合成立（阿里百炼 `qwen3.8-omni-flash-realtime` text-only realtime + 火山豆包 `doubao-seed-tts-3.0`）；`voiceID` 唯一事实源为 `ProviderProfile.voiceID`；最终 doubao mapping 为 gentle=`whispering`、surprised=`gasps`、shy=`[trembling] [stammering]`+`hesitantEllipses`、concerned=`tired`；真人样本两轮 V5/SC-002 3/3、V7 9/9，TTS 8/8 情绪 marks 17/17，TTFB p50 439.3ms。
