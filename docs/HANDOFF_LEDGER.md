# Handoff Ledger

> 滚动活体台账（严格 ≤ 100 行）。仅作上下文承接种子线索，已解决待办立即删除，过旧契约滚动裁剪。

## 1. 未清零遗留待办（非阻断项 / 已知限制）

- 014 [5E 语音列举和来源点播](handoffs/014-phase5e-treasure-shelf-handoff.md)及 [5F-1/2 库存出题和判题](handoffs/014-phase5f-treasure-challenge-handoff.md#个人版验收)个人版已验收。判题随在线收藏启用。用户出题时可亲口揭晓或明确确认小瓜的最终猜测。[Phase 5 个人版已收口](../specs/014-treasure-box/research.md#phase-5-个人版收口)。5F-3 中途换角色暂缓，不扩展胜负记录。正式 R7 待验。
- 014 [5C 点名找回](handoffs/014-phase5c-treasure-lookup-handoff.md)及 [5D 跨轮指代](handoffs/014-phase5d-treasure-followup-handoff.md)个人版已验收。新作独立提取单主体，类型和时间沿用入库值，旧作不补传。下一轮最多承接两个已播线索。合成文本 15/18 仅为开发集结果。
- 014 [长对话整理](handoffs/014-phase5-memory-batch-limit-handoff.md)和 [Debug 整理预览](handoffs/014-phase5-memory-request-preview-handoff.md)已验收。用户原话默认 6000 字切批，完整播放不撤销收藏。Debug 前台自动记录，点形象页「自动收藏」查看最新批次。多轮分享偶发“证据不符”，复测通过，原因未明，暂缓排查。
- 014 [5A 普通重温](handoffs/014-phase5a-treasure-signal-handoff.md)和 [5B 空闲整理与重启补收](handoffs/014-phase5b-treasure-idle-handoff.md#真机验收)个人版已验收。空闲 15 秒只切记忆批次，语音连接及本地禁讲状态保留。冷启动补收最多仅点名。提前触发与当前会话原文预览仅 Debug。长停顿续讲与请求成本待量化。T031 完整找回、T032 挑战、T033 正式验收仍待办，R9 未放行。

- `[014 Phase 4]` 个人 Debug 倾听与收藏已收口。[按作品停用](handoffs/014-phase4d-work-disable-handoff.md#真机验收结论)在同一会话取消 A 后继续收藏 B，用户复测通过。[P02](issues/007-treasure-retelling-duplicates.md) 同义重讲可能生成独立副本，停用状态不会自动覆盖其他 ID。正式 Q2 和 Q4/R4 见[独立待办 T028a、T029a](../specs/014-treasure-box/tasks.md#正式验收待办)。

- `[014-treasure-box]` Phase 0 已验收，Phase 0B 已完成本地探索与计分复核。R9-v2 将库外 offer、clarify 均计为误召回，独立 EOff 在未冻结时自行校准。旧冻结失效，需重新校准、冻结并用全新家族做四档双轮验证，T005c 真机暂缓，未放行生产接入。
- `[014 实验续接]` [首版结论](../specs/014-treasure-box/experiment-closeout.md)保留自动收藏和随机重温，独立提取仍需解决误标原创、二次发送前拦截与敏感内容误放。[T005d](handoffs/014-t005d-treasure-policy-probe-handoff.md)（22/22）、[Phase 1](handoffs/014-phase1-treasure-handoff.md)（1/1）、[Phase 2](handoffs/014-phase2-treasure-foundation-handoff.md)（T014–T019，31/31、全包 1,106/1,106）与 [Phase 3](handoffs/014-phase3-treasure-playback-handoff.md)（T020–T024，105/105、全包 1,128/1,128，含外审 7 项闭环）均已验收；总开关仍默认关闭，5A 已更新个人版收藏与 Debug 重温接线，真机 R0/R1/R3 采数与完整 R4 端到端待后续阶段/T029a 联合验证，后续工作见[任务清单](../specs/014-treasure-box/tasks.md)。仅复现实验时查[进度索引](../specs/014-treasure-box/experiments/experiment-progress.md)。

- `[011-singing 上架前置]` 正式上架或对外分发前必办：核实小瓜音色商用授权、复核火山豆包音乐大模型生成内容商用条款、将直连 AK/SK 迁至自建后端代理、补齐 AIGC 生成内容标识。
- `[011-singing 后续迭代]` 已记账需求：小瓜主动提议唱歌（复用 009 主动发言管线 + 提前缓存 + 每日频控 + 未演唱不入歌本）、歌曲前后呼应（赛后追问/庆祝安慰）、小瓜标志性旋律动机、农历节日支持；另 T045/T046 正式 10 次真机量化分布采样（R2/R3/R5/R8）后续按需补采。
- `[013-release-automation]` 非阻断后续：release token 正则偏保守，长 URL/路径可能被安全误判；`.env` 命中后的恢复文案可细化；可补普通发布端到端 fake-runner 测试；fallback 条数例外可在文档中写得更显性。
- `[005-voice-photo]` 非阻断后续：R10 后续正式场景按 quickstart 完整时长复测；预览实测 13 fps 略低于 15 fps 目标，后续按需优化。

- `[010-debug-panel]` 非阻断可选后续：设置页隐藏调试入口关闭时对话停止经 unstructured `Task` 触发（`SettingsView.swift` `.onDisappear`），当前由 `ConversationLifecycleCoordinator` 单槽 FIFO 兜底无实际风险，后续可提供显式同步停止 seam 与项目离页生命周期纪律完全对齐。
- `[008-phase4-us2]` 极轻 UI 观察：`present` 态完成一次恢复后若通过控制中心二次改亮度，调试面板短暂显示“用户覆盖”标签直至下次进 `away` 调用 `beginDimCycle()` 自愈，不影响行为。

- `[004-m3-polish]` 极轻非阻断 UI 观察：`AppComposition.recoverMemory()`（`App/MiniMate/AppComposition.swift:820-827`）在 `committed == 0 && failed == 0` 时未清除历史遗留的「待下次前台重试」提示文本，属纯显示粘滞，不影响实际补齐与回忆。
- `[004-m3-us3]` 非阻断可选后续：`AppComposition` 预置短句自动静默生成调度状态机目前位于无单测 target 的 `App` 层，后续如需继续演进可抽离轻量策略/协调器到 `MMConversation` 补齐纯逻辑单测。
- `[009-greeting]` 009 US1–US3 已按用户真机验收收口；`issues/model-valued-closing-tags.md` 已落地 Prompt 约束 + `TagParser` 静默剥离双轨修复，待真机多轮观察 `TagParser.warnings` 频次变化后关闭。
- `[009-greeting-us3]` 非阻断观察：极端会话停止/重启时旧 DEBUG 点播结果理论上可能短暂保留，后续可在 detach/start 时主动失效；`StopPhraseMatch.detectedAt` 仍是识别回调 wall-clock 时间，后续若再遇 1b 边界问题可改为显式 window generation/token。
- `[004 US2 离线对话]` 已按用户当前验收结果收口：19 项目标测试、549 项全量测试通过，iOS 模块及 Debug/Release 构建通过，Round 2 独立复审零阻断。iPhone 16 Pro Max（iOS 27.2.1）句向量盲验未增加命中，生产继续使用关键词与固定 fallback。「笑一个/笑一下」端到端命中偏低，原因未定位；SC-004 报告 9/10、SC-005 目测约 5 s。在线/离线混合延迟已采集 n=7（Manual commit n=5）；分模式延迟、M_bargein 与逐次网络恢复分布未采集。后续可定位两条说法的转写、匹配或动作反馈环节，再做分模式采样。
- `[002-m1-us4 / issue-001]` 真机偶发观察：静止注视时约每 14–15 s 向左下方低头约 3 s 后回平视（2026-11-27 10 分钟 SC-006 压测期间未复现，继续观察），排查线索与取证步骤见 `docs/issues/001-periodic-bottom-left-head-drop.md`。
- `[002-m1-avatar]` `Assets/avatar/auto-build/scripts/validate_phase1.py` 动作防穿模目前仅校验第 15 帧（独立全帧 `1..35` 实测无穿模），后续修改动作轨道时可按需扩至多帧抽检。
- `[002-m1-polish]` 极轻优化备忘：`AvatarDebugPanel` 表情预设导出 JSON 可按需增加缓存；`AvatarScreen.swift:491` 非热态中断回传可用 `min(currentThermal, .fair)` 替代 `.nominal` 避免 `.fair` 态多出 1 对瞬态跳变。
- `[003-m2-phase3b]` Bailian realtime 握手阶段尚无内部超时（依赖外部取消/close）；connect 失败后 output stream 已 finish 但 session 未显式 closed；fixture prompt 略旧但不影响解码回放；doubao watchdog 竞态回归测试的 150ms 超时在极端 CI 调度下有低概率假阳性窗口。
- `[003-m2-realtime-manual]` 非阻断遗留：ProbeRunner `finishUserTurn()` 尚未纳入 response timeout 总 deadline；pause/system interruption 早退时 reconnect diagnostics 可进一步规范化；public API 多帧 append 与并发 finish 的原子性可后续细化。
- `[003-m2-tts-halfdead-retry]` 非阻断遗留：DEBUG TTS 网络探针仍是临时诊断功能，根因稳定后应移除 package runner、App 接线与面板入口；server-error 不重试测试可补显式 `connectCount == 1` 断言；超时测试仍沿用 50ms 真实睡眠低概率 CI 假阳性窗口；prewarm / idle reset / WebSocket ping 待真机频率数据决定。
- `[003-m2-tests]` 非阻断观察：既有 `RealtimeTextEngineTests` 的 `B-4 / R2-1` 与 `gazeNormalToRaisedWhileGateOpenPreservesUploadingWithoutDroppingFrames` 在高负载并发全量首轮偶发 1 次调度敏感假阳性，重跑均通过；若后续影响 CI 应另起任务加固等待条件。
- `[003-m2-phase8-us6]` 非阻断观察：`AvatarScreen.setOutputLevelHoldDuration` 与 `setPlaybackGain` 沿用每次拖动起独立 `Task` 模式，极端快速拖动下存在 actor 重入乱序可能，后续可统一串行合并同步；`render_glb_ab.py` 的 `mt_rows` 内联 4 组简化权重字典，后续若调 `expression-presets.json` 可改复用 `gc.load_expression_presets()`。
- `[006-avatar-glb-upgrade / issue-002]` `mini-mate-avatar-lite.glb` 原生右眼睫毛偏厚且上方自带浅褐色折痕（高清 62 MB 源无此瑕疵），已归档至 `docs/issues/002-glb-lite-right-eye-baking-artifact.md`，待后续择机基于高清源减面修复；`render_glb_ab.py --use-usdrecord` 沙盒外可选参数待按需补充三视角 USD 相机 prim。
- `[003-m2-phase10 / issue-003]` M2b 实测 `M_answer`（常态 1541.4 ms / 晚间对比 1532.5 ms，>1500 ms，800 ms 本地拖尾占 >50%）与常态 `M_feedback`（108.4 ms vs 100 ms；晚间对比 98.9 ms）略超预期，用户确认 003 里程碑放行收口并归档原始 CSV 至 `docs/issues/003-m2b-latency-threshold-overshoot.md` 待后续专项优化；另保留 2 条低优先级微调（`RealtimeTextConversationEngine.swift:1033-1039` 提前求值估算停声点、补 1 条唤醒/flush close 正向单测）。
- `[004 US1 生产适配]` 低优先级非阻断备忘：`MemoryMaintenance.complete` 与 `BailianTextLLMProvider.completeJSON` 均使用 30 s 超时，真实 30 s 超时时外层通常略早取消内层，对外仍正确抛 `TextLLMError.timedOut`，仅 Debug 遥测可能记为 `失败(cancelled)`。
- `[004 US4 记忆管理]` 极轻 UI 备忘：`MemoryView.swift:102-110`「已过时」胶囊可按需补 `.fixedSize()` 防极长文本挤压；`SettingsView.swift:261-265` `#Preview` 可补内存库注入。
- `[app-icon]` 非阻断遗留：当前 App Icon 由 `expression-sheet.jpg` 左上角单格（约 384×384）上采样至 1024×1024，视觉略软；后续若获取高分辨率源图可重裁替换。

## 2. 已实测的环境与第三方依赖陷阱

- [014 P07 接话丢轮](handoffs/014-phase4d-interrupted-final-handoff.md#p07-验收结论) 于 2026-12-16 通过真机复测。用户继续说话会打断小瓜，但上一轮可能已有可归属的转写终稿。4D 独立提取保留该终稿，普通记录保留打断标记。轮数相同也可能对应合并轮或丢轮，核对实际题面和谜底。P02 同义重讲去重另行处理。

- `[agent-check]` SwiftPM 会先输出空 XCTest 汇总，再分批报告 Swift Testing 结果。使用 [验证脚本](../scripts/agent-check.sh) 汇总全部批次，勿仅取最后一行。原命令成功但零收集或缺少计数时，脚本返回非零。先看摘要，异常再按日志路径定位。

- **GitHub release 目标仓库与公开 notes 敏感信息陷阱**：`gh` 在 triangular remote 下可能解析到非 `origin` 仓库，`gh release view/create` 必须显式 `--repo <owner/repo>`；公开 release notes 的 token 扫描须覆盖 `/+`、`.`、`=` 分隔的高熵密钥，宁可安全失败也不能放行典型密钥格式。
- **Prompt 长度规则作用域陷阱**：功能指令里的“简短/只说一句”必须显式限定适用场景，否则模型可能泛化到普通聊天；固定口播或小瓜主动提议后的“好呀”不是字面用户明确要求，instructions 必须桥接为“接受讲笑话/故事/编内容提议”。
- **005 真机取帧 / 方向 / 口型陷阱**：当前 iPhone `ARFaceTrackingConfiguration` 的 7 个 supported formats 全部 `isRecommendedForHighResolutionFrameCapturing=false`，D1 采用 `currentFrame`；前置竖屏预览方向为 `.right`、照片输出方向为 `.leftMirrored`（R5 真机验证）；微笑开始/结束的单调大幅变化可满足纯幅度阈值，`SpeakingMotionDetector` 必须保留显著方向反转条件。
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
- **iOS `installTap` 100 ms 钳制与 006 双挂件无嘴死区陷阱**：iOS `AVAudioNode.installTap` 会被系统静默钳制至 ~100 ms（且位于 `playbackGain` 之后）→ 须改用 `OutputLevelEnvelope` 预增益 20 ms 对数包络 + `AVAudioEngineIO` 40 Hz 定时器采样，且所有归零 `yield(0)` 须统一经 `outputLevelQueue.async` 序列化防多线程乱序导致句间张嘴卡死；`RuleBasedEmotionStateMachine` 处理 `assistantAudioLevel` 须双放行 `.speaking || isCueActive`（兼顾 005 CV-2）且 Step 1 底色层须滤除 `jawOpen`；006 2D 嘴部（`omega_ribbon` / `open_mouth_disc`）须用精确三角网格 BVH 采样与 Z4b 配方保证 `max_dead == 0 && max_body_dead == 0`。
- **Manual 模式 `TurnMetrics` 埋点与口径陷阱**：Manual 模式下服务端不提供 `speechEnded`，`userStoppedAt` 位于 800 ms 本地拖尾之后；`M_answer` 起点须为 `estimatedSpeechEndAt ?? userStoppedAt`（仅 Energy 本地 close 使用 `processInputChunk` 顶部 `now - closeSilenceDuration`，非 Energy/唤醒上限/flush 兜底/服务端事件一律保持 `nil` 禁止用 `userStoppedAt` 伪造 `0 ms`）；`M_feedback` 起点保留本地端点确认（SC-004 达标 ≠ 用户说完 100 ms 内见 Thinking）；`turn_first_text` 含 `turn_manual_commit`，各分段之和 ≠ `M_answer`。
- **iOS `AVAudioEngine` VPIO 构图顺序与离页泄漏陷阱**：严禁在 `AVAudioSession` 激活且 `setVoiceProcessingEnabled(true)` 成功前访问 `engine.mainMixerNode` 或连接播放节点，否则切换 VPIO 重建图边时 `_AVAE_CheckAndReturnErr` 直接抛 Swift 无法捕获的 ObjC `NSException`；清理路径的 `playerNode.stop` / `removeTap` / `engine.stop` / `engine.reset` 须逐一独立包裹 `ObjCExceptionBridge.catching` 防半清理泄漏；`AvatarScene` 离页严禁用 `Task { [weak self] in await self?.stopConversation() }`，须同步取消流任务并移交 `AppComposition.conversationLifecycle`。

- **TTS 流式 continuation 锁反转陷阱**：`FakeTTSProvider` / `DoubaoTTSProvider` 严禁在持有 `OSAllocatedUnfairLock` 时调用 `continuation.yield`，否则 stream termination handler 取同一把锁可形成死锁；锁内只取/检查 continuation 与状态，出锁后再 yield。
- **1b 停口令与 greeting teardown 线性化陷阱**：`playback1b` 窗口须携带 `startedAt`，迟到 match 必须属于当前 turn 和当前窗口；greeting 在入口与创建伪轮前都须等待旧 1a/1b input-discard teardown 完成，避免旧全局 flush 清掉新音频。
- **iOS 27.2.1 `windowScene.screen.brightness` 异步生效与不自动恢复陷阱（008 R3 实测）**：写入 `screen.brightness` 立即读回仍为旧值，约 `6.98 ms` 后异步派发 `brightnessDidChangeNotification`；30 Hz 过渡期间滞后通知偏差可达 `0.0222 > 0.02` 误触发 `BrightnessSession.isSuspendedByUser`，过渡及收尾宽限窗须屏蔽/区间过滤自触发通知；切后台/锁屏/强杀系统均**不**自动恢复亮度，必须在 `willResignActive` 即刻恢复 `restoreValue()`。
- **005 US2/US4 真机四类陷阱**：`CapturedPhoto.timestamp` 为 `referenceDate`（2001）基准，进入 `PhotoFlowRunner`/相册 `creationDate` 前须转为 Unix（1970）基准防落盘 1995 年与 31 年指标偏移；共享 `AudioIO` 播外部预置语音时 `RealtimeTextConversationEngine` 须检查 `audioIO.isPlaying` 自动抬高 `voiceGate` 到 `.playback` 挡回声；`RealityKitAvatarRenderer` 连续替换非循环骨骼动画须用 `!isPlaying || elapsed >= duration + 0.35s` 兜底释放防头部追踪卡死；`RealityRenderer` 不带 `RealityView` 默认 IBL，离屏快照须为 `shadowRoot` 挂程序化工作室 `ImageBasedLightComponent` + `sRGB` 色彩空间防 PBR 暗部发黑。
- **012 SwiftData 未 save 事务与导出导入陷阱**：事务内尚未 `context.save()` 时直接 fetch `SessionSummary` 按 `session?.id` 归组防反向关系漏算；`IM-7` 的 `summariesNotRetained` 须同时检查 `deletedSummaryIDs` 与 `deletedSessionIDs`（占位会话级联删除）；`IM-5` 摘要去重按整秒截断对齐 `.iso8601` 保证本机回导幂等；导出须用纯内存 `FileDocument` 不落沙盒临时文件。
- **火山豆包音乐大模型与 `mm-probe` 参数陷阱（011 R1 实测）**：`v5.0` 为长期主线（4.x 将下线），实测接受 `Lyrics + Prompt` 并忽略结构化风格枚举，不支持清唱/分轨/声音复刻；`200028: APINoSource` 表示未开通后付费或无资源包；`MemoryTextProbeTests` 强制校验 `!ProbeArguments.usageText.contains("--key ")`，CLI 新增参数不得使用 `--key`。
- **SwiftData `@Attribute(.unique)` 静默 upsert 与并发桥接乱序陷阱（014 Phase 2 实测）**：SwiftData 插入冲突主键/唯一键时会静默覆盖既有记录，必须先显式 `find` 再 `insert` 防静默覆盖；`@MainActor` 与 actor 跨异步任务同步会话/开关状态时，须在同步守卫（如 `TreasureControlBridgeGuard`）内拆分 `sessionSequence` 与 `epoch` 并以原子快照作为单一会话真值，防快速开关叠加切会话乱序卡死旧会话。
- **014 Phase 3 播报首音、版本号自失效、调试脱敏与超时竞态陷阱**：`playFiller` 垫场会提前置 `hasPlayedAudio = true`，百宝箱必须独立追踪实质首音；`recordTreasureDelivery` 首音写库递增 `libraryVersion` 后须同步推进在播保留版本号，防止句 2 误自杀；`.textDelta` 须先 `TagParser.feed` 再记录 `debugRecords`（并在 `isBufferingTag` 时暂存），防同/跨分片 `<cmd:treasure>` 正文泄露；非阻塞超时竞态严禁 `try?` 吞掉 `CancellationError`，且首次 `readSnapshot()` 必须纳入同一超时边界。


## 3. 近期关键契约变更（滚动保留最近 5–8 项）

- `[014-phase3]` 按 1A 2A 3A 完成 US1 受控播放与空箱去重（T020–T024，专项 105/105、全包 1,128/1,128、iOS 三模块及 Simulator Debug/Release 全绿，经两轮独立复审 + 第三方外审 7 项返工 + `reviewer-v2` 两轮零阻断验收）：`MMCore` 新增 `AssistantCommand.treasure` 与 `TreasurePlaybackTypes`；`MMMemory` 新增 `markTreasureDeliveryCompleted`（防版本冲突/已删复活/停用新作误标完成）；`MMConversation` 落地 `TreasureInstructions`、`Persona` 开关、`TagParser.isBufferingTag`、`TreasureTurnSignalRouter`（上下文防误触、未开播 `.treasureFreshDirect` 升级、强制 1.0s 工具转写配对、005/009/011 互斥）、`TreasureRecentHistory`、空箱新作 `.forget` 停用与引擎受控播放（首音登记、残缺句不标完成、非阻塞快照+选择超时、句 2 预取撤销零泄漏与 `debugRecords` 脱敏）；`AppComposition` 接线弱引擎全路径在播撤销、娱乐轮次 S1.1 隔离与默认关闭/`disabledBaseline` 门禁。
- `[014-phase2]` 按 1A 2A 3A 完成 US4 用户控制与数据基础（T014–T019，专项 31/31、全包 1,106/1,106、iOS 模块及 Simulator Debug/Release 全部通过，经 3 轮第三方评审与独立复审零阻断验收）：`MMCore/Treasure` 确立 K1–K5 值类型、能力边界与 `TreasurePolicyHost`（含调用前校验、每次 `await` 取消复核与最严权限重算）；`MMMemory` 平坦 Schema 追加 6 张百宝箱 `@Model`（012 四表与 `MemoryTableCounts` 零破坏）、`MemoryStore+Treasure`（单源 `RecallPolicy`、播放事务权限复核、冷启动清理与同事务全清回滚并保留 `invitationsAllowed == false`）、`TreasureRecordingGate`（S1.1 `enqueue` 前分流隔离与批次级永久撤回）与 `TreasureSettingsStore`；`MMConversation/Treasure/TreasureControlCoordinator` 落地 FR-10 控制与 `TreasureControlBridgeGuard` 原子会话守卫；`AppComposition` 与 `MemoryView`/`TreasureBoxView` 完成离线管理与默认关闭门禁接线（未开放自动收藏写入与随机重温）。
- `[014-t005d]` 按 1B 完成百宝箱可替换决策离线探针（`MMProbeCore/TreasurePolicyProbe` 与 `TreasureProbePolicyTests` 22/22、全包 1074/1074，经两轮初审与外部评审返工复审零阻断通过）：验证 K1–K5 / P7 四个 `async` 注入点（`trigger`/`extract`/`assess`/`select`）独立替换与调用计数、`inline` 零提取、权限只收不放、14 天冷却与近期窗口、以及 5 处挂起点的撤回/删库/改版/取消与迟到回调拦截；无 CLI 扩展、不链 App。
- `[011-phase10]` 完成 011 唱歌 Phase 10 收尾（`T058`–`T063`）并获用户全量 `swift test`、iOS Simulator Debug/Release `xcodebuild` 与最终验收：`specs/011-singing/research.md` 回填 R1–R8、真机实测修订与 SC-001–SC-013 汇总；`docs/tech-selection.md` 升级至 `v3.14` 新增 §4.13「歌声生成」；`docs/HANDOFF_LEDGER.md` 记账上架前置与后续迭代；`specs/README.md` 置 `011-singing` 为 `Done`。
- `[011-phase9]` 完成 011 唱歌 Phase 9（US4 `T054`–`T057`）并获全量 `swift test` 与真机验收：`SongBookStore` 新增 `loadAudio(for:)`，`SongCoordinator` 实现 CO-8 `singAgain` 重放（等待引擎空闲起唱、更新 `lastPerformedAt`/`completedOnce` 且不新增条目）与空歌本 `songBookEmpty` 说明；抽取共享只播播放器 `AudioFileAuditionPlayer`（`PresetPhrasesView` 同步复用），落地设置页「小瓜的歌本」`SongBookView`（UI-1–UI-7、引用记忆删除联动、完整回听自动消「没唱完」标记与 DEBUG 哈希溯源校验）。
- `[011-phase8]` 完成 011 唱歌 Phase 8（US3 `T050`–`T053`）真机全量验收并提交（`842cd55`）：修复 5.3 唱后追问失忆问题——`SongInstructions` 限定第 7 条仅在答应唱歌阶段生效并强化 `SongContextNote.instructionsSuffix()`（明确 App 代唱不在对话历史中 + 逐句编号），`SongCoordinator` 改以 `\n` 拼接歌词，`ScriptedContextTracker` 拆分问候 1 轮 / 唱歌 6 轮追问保留上限（009 零回归），`RealtimeTextConversationEngine` 仅在 `activeNote == nil` 时清理同步；5.1–5.4 全部通过。
- `[011-phase7]` 完成 011 唱歌 Phase 7（US2 `T047`–`T049`）真机验收并提交（`f3ba86e`）：`AppComposition`/`ConversationDebugPanel` 新增仅内存态 DEBUG 注入情绪与 3 敏感 + 2 普通夹具记忆；`SongBriefBuilder`/`SongCoordinator` 落地标准主题键归一、歌本近期歌名与引用记忆联动去重、同非 `calm` 情绪连唱不误杀；`VolcMusicProtocol` 按歌词字数动态估算时长消除结尾截断；`TextLLMSongComposer` 强化去重与纯中文校验。

- `[012-memory-retention-portability]` 完成记忆保留策略与导出/合并导入（T001–T023）并获真机验收：`MMMemory` 新增纯函数 `MemoryRetentionPolicy`（`final` 提交/导入/冷启动自动清已整理 `rolling`、全局留 2 条 `final`、留 active/pending/近 3 个本地会话/持保留 `final` 会话，不动 `MemoryFact`）与 `minimate.memory` v1 编解码/导出/单事务合并导入（`MemoryArchiveCodec`、`MemoryStore.exportArchive`/`importArchive`）；`moodSessions()` 排除 `mode == "imported"` 占位会话；`MemoryView` 落地纯内存 `MemoryArchiveDocument` `.fileExporter` 与 security-scoped `.fileImporter`；不改 SwiftData schema，`MMMemoryTests` 65/65 通过。
- `[013-release-automation]` 完成 GitHub release/tag 自动化并获 4 轮独立复审通过：`scripts/release.py` 支持 alpha/beta/stable、0.x 预发布与首个 stable `v1.0.0`、persona notes 拼接、敏感信息拒绝、显式 `--repo`、三项质量门禁；只创建公开 tag/release，不上传 IPA、不做 OTA/TestFlight；`minimate-release` skill 统一中文并规定「新学会的小事」最多 5 条能力分组。


