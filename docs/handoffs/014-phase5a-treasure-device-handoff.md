# 014 Phase 5A · 真机试用普通重温与启动收藏

- 状态：2026-12-16 用户确认个人版 5A 收口。短故事复测与转写修复见[补充执行单](014-phase5a-treasure-signal-handoff.md)
- 任务分工：沿用 US3 用户指定主会话实施及返工，验收前独立只读复审。
- Git 基线：main @ 758abf9，工作树干净。Swift 6.2，个人版日常库。
- 拍板决议摘要：用户同意 5A 真机试用，并要求 Debug 和 Release 均默认开启在线整理时收藏，长说明仅 Debug。已选 1B，偏好跨启动保留。
- 红线：不读取用户配置的其他模型厂商信息或密钥，不发真实请求，不查看或改动日常库，不清库、不导入覆盖。只用合成数据与替身。验收确认前不勾任务、不提交推送、不改台账及地图。

## 上篇

### 1. 范围与证据

[上一批](014-phase5-treasure-sampling-handoff.md)已验收 T030 和 T031 普通抽样。本批接入个人 Debug 普通点播，允许在真机用新收藏测试，Release 仍只播新作或明确重听。用户要求的启动收藏规则同时适用于两种编译模式。个人版在线整理成功后，可能把获准的用户原话和权限指令再发给同一模型一次，可能增加费用。总开关、在线整理可用性及 [S1](../../specs/014-treasure-box/contracts/storage.md#s1-输入与隔离) 的范围、撤销和失效约束继续生效。

[宪章 III](../../.specify/memory/constitution.md#iii-度量先于假设) 核对见 [4D 证据](../../specs/014-treasure-box/research.md#按问题查证据)。只复用个人版已试用的独立提取与同轮信号，保留失败时普通整理和直答。R7 尚无正式放行证据，Debug 只复述获准原文，不生成改编。个人 Release 构建不代表公开发布。不以本批替代 T028a、T029a、T033 或 R9–R11，不加端侧语义规则、词表、模型调用或存储迁移。

### 2. 启动开关

**1B 已确认。** 仅缺少偏好记录时默认开。沿用百宝箱独立 UserDefaults 域，显式开关写布尔值，跨启动保持。关闭总开关、不可用或重载服务只影响实际许可。

## 下篇

### 3. 现状锚点

以下 App 路径相对 `App/MiniMate`，包路径相对 `Packages/MiniMateKit`。

- `MiniMateApp.swift:8–17` 和 `AppComposition.swift:616–623` 各有一道 Debug 限制。后者 :298–325、717、980–1048 在初始化和重载时清授权。总开关独立持久化，未设置时为关。只改属性初值不会启用实际收藏。
- `Screens/Settings/TreasureBoxView.swift:65–82` 同时展示开关和长说明。`Screens/AvatarScreen.swift:2965` 按实际启用状态显示进度。不要在不可用时展示正在处理。
- `Sources/MMMemory/TreasureFinalBridge.swift:61–65、83–96、171–185` 持有评估版本和会话许可。重复 setEnabled 会清掉活跃会话。实际写入从 AppComposition:1441、1631 进入 bridge，仍须只接受开启后新会话。
- `AppComposition.swift:1468–1522` 按会话装配播放依赖。`Sources/MMConversation/RealtimeTextConversationEngine.swift:4306、7228–7350` 当前由收藏会话决定是否要求模型信号，按同类最近交付强制换新，使用能力时钟进行选择与超时。首音存储使用引擎时钟。切勿用试用时间写库。

### 4. 文件边界

| 路径 | 改动 |
| --- | --- |
| `specs/014-treasure-box/` 下 spec、plan、contracts/{capabilities,storage,conversation}、quickstart、tasks、research | 明确个人版 5A 现行范围、宪章检查、历史 4D 口径与试用步骤，保留旧证据及未测项 |
| `Sources/MMCore/Treasure/TreasureTypes.swift`、`Sources/MMMemory/TreasureSettingsStore.swift` | 在设置快照和持久化、内存实现中分别管理总开关与收藏偏好 |
| `Sources/MMMemory/TreasureFinalBridge.swift`、`Tests/MMMemoryTests/TreasureSharedLibraryTests.swift` | 复用实际评估版本，验证启动偏好和会话撤回 |
| `Sources/MMConversation/Treasure/TreasureRecallSampler.swift`、`TreasurePlaybackDependencies.swift`（同目录）、实时引擎 | Debug 能力工厂、普通点播策略和模型信号约束 |
| `Tests/MMConversationTests/TreasureRecallSamplingTests.swift`、`TreasurePlaybackEngineTests.swift` | 合成模式、真实宿主和内存库播放回归 |
| MiniMateApp、AppComposition、TreasureBoxView | 真实启动与设置接线，试用模式仅 Debug |

### 5. 行为契约

1. 真实启动在两种编译模式均提供独立提取桥，沿用 threshold 40。预览、离线校准、显式注入能力不启用日常桥。启动偏好与实际就绪分开。偏好缺键为 true，已有 false 优先，只有用户操作改变，不能由重载方法覆盖。实际启用要求偏好、总开关、日常桥、存储、支持该功能的在线整理均可用。关闭或重载时先撤销在途会话，重新就绪只接受后续新会话。绝不重启旧会话或补发历史。
2. 页面开关改为“允许在线整理时收藏”，绑定持久化偏好，状态展示以实际就绪为准。长说明只在 #if DEBUG 中编译，删除过时的“重启后需重新授权”，说明选择会保留。Release 只保留简短用途与费用提示。总开关仍按原偏好独立生效。
3. 仅在个人 Debug 构建的日常会话装配抽样。复用桥上的只读策略版本，保持能力注入隔离。普通模式独立取均匀桶 0…99 和票 0..<2520，d=0，改编未开时 95…99 回新作。沿用 K3、C2、版本与首音复核。普通抽样即使未开启收藏或未开始记录也须有同轮有效模型信号。工具与终稿配对、控制、重听、迟到与单次播出沿用既有规则。
4. 设置页仅 Debug 提供本次运行的三档选择，下次新会话生效。默认正常抽样，另有跳过冷却的随机抽样与跳过冷却的定向复述（固定桶 80，条目仍从允许集合抽取）。只对抽样时钟的 now 加 14 天，sleep 原样转交。既不改变真实日期、库记录、首音时间，也不绕过最近两次、上次旧作换新、许可、版本、抑制或撤回。Release 不编译试用入口。

### 6. 施工顺序

先更新现行规格、计划、契约与真机步骤，明确上版口径。按 §7 先写失败测试，再实现包内策略、组合根与设置。检查两种编译的实际产物。实际声音、切会话与撤回由用户在个人设备按 quickstart 试用，不上传私人文本或凭据。

### 7. 验证

| 用例 | 输入与断言 |
| --- | --- |
| 启动与重载 | 默认偏好开，总开关关、缺库或未就绪均不收。就绪后新会话可收。手动关再重载、重启仍关，手动打开重启仍开。关开总开关、切换服务后旧许可和迟到回包不可用 |
| 试用时钟 | 新作在正常时间未冷却，试用两档可入池，强制桶 80 可复述。校验 79/80/94/95、独立样本、旧策略、停用、仅点名、近期窗口与已用旧作。交付记录时间等于真实测试时钟 |
| 引擎 | 使用实际工厂。关闭收藏后无信号只播直答，有标签和同轮终稿可单播合格库存。换新、重听、打断、在播撤回回归。Release 不装配随机重温 |
| 两种构建 | 检查启动开关两者均有，长说明和试用入口只在 Debug，旧授权提示两者均无。禁止查看运行时用户配置 |

仓根执行 `bash scripts/agent-check.sh test --filter 'Treasure|MemoryMaintenanceTests'`、`bash scripts/agent-check.sh test`、`bash scripts/agent-check.sh build-ios`、`bash scripts/agent-check.sh build-ios --configuration Release`。核对退出码、测试收集、跳过、预期失败与警告，按 AGENTS.md 管理日志。核对 `git diff --check`、HEAD、status -uall 及 diff --stat。

### 8. 附加产出

单列正常抽样和加速试用结果，标明未测真机项。验收后更新地图、台账及任务状态。

### 9. 偏差止损

不得更改历史测试预期、替换模型、扩大原话范围、弱化控制或更改公开发布门槛。遇到上述需要或依赖阻断时先上报。

## 复审闭环记录

2026-12-16，主会话按 1B 实施和返工，独立审查员按标准档只读复审。两轮审前审后工作区指纹一致。

- 初次 `bash scripts/agent-check.sh test --filter phase5a` 使用占位实现退出 1，四个测试共 28 项断言失败。接入后相同命令退出 0，4/4 通过。
- 第一轮发现空终稿可与标签或工具配对。先跑 `bash scripts/agent-check.sh test --filter phase5aEmptyFinalCannotAuthorizeRecall` 退出 1，8 组共 32 项断言失败，空终稿误播旧作并登记交付。引擎在转交路由前过滤空白终稿后，原断言 8 组全过，退出 0。补充连续旧作强制换新的试用提示。
- 第二轮无遗留阻断。双方均跑过 §7 的四项门禁，最终专项 293/293、全包 1,277/1,277，零跳过、零已知问题。Debug 和 Release 模拟器构建均通过，保留既有 AppIntents 和 AvatarScreen 警告。两版二进制均含开关及偏好键，长说明和试用选项仅 Debug，均无旧的重启授权提示。
- 返工后前两次全包运行分别发生一次 TreasureProbeLive.realtime 返回码不符、recordingArbitratesReversiblePauseAndMute 未取得录制轮次。未调整超时、断言或代码，二者合跑、后续全包及独立串行复跑均通过，偶发原因未确认。
- 未访问真实服务或日常库，未验证真机听感、实际跨会话自动入库与播放中撤回。按[真机步骤](../../specs/014-treasure-box/quickstart.md#5a-个人版真机试用)分别记录定向和正常抽样。

### 短故事真机反馈

用户反馈已选优先复述，三件短故事均显示允许自动重温，其中一件刚收藏，实际未听到三件中的任一件。此前未保留本轮信号与抽样结果，无法从收藏列表还原原因。未验收。

在原试用页面补充实际档位和最近三轮的阶段、类别及可用数，不显示转写、原作、标识符或服务信息，不写库、不外发。复测见[短故事步骤](../../specs/014-treasure-box/quickstart.md#5a-短故事复测)。

- 主会话合成三件短故事，真实引擎回放同一句普通点播。无标记时保留直答，带标记时三件可用并完整复述一件，紧接同类点播强制换新。诊断缺失和过滤原因两组断言先分别失败 6 项、4 项，补齐后 2/2 通过。未改模型提示词和播放规则。
- 第三轮标准档独立复审发现若正式读取才看到上次同类旧作，可能误报抽中新作。`bash scripts/agent-check.sh test --filter phase5aTrialModesUseRealHostAndOnlyAdvanceCooldown` 两档均先失败，退出 1。改为按正式快照复核后相同命令退出 0。
- 第四轮独立复审通过，双方最终专项 295/295、全包 1,279/1,279，无跳过或已知问题。两种模拟器构建均通过，原有警告不变。两轮指纹均一致。产物核对确认诊断仅在 Debug 出现。尚未获得失败当轮的真机证据。
