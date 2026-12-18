# 014 Phase 5C · 个人版点名找回

- 状态：已实施并通过四轮复审，用户已确认个人版验收。用户选择 1A，明确个人 Debug 和 Release 均支持，仅调试展示与 5A 试用档位限 Debug
- 分工：按用户指定由主会话设计、实施和返工。验收前独立只读复审。
- 基线：main @ ee941e8，5A、5B 及两轮合成文本实验已验收。
- 红线：不读取私人配置、凭据、语音和真实库，不跑 live。不得回扫上传历史、手写语义规则或在诊断中新增正文、主体与问句。验收前不提交本阶段、不推送、不勾任务、不改台账。

## 上篇

### 1. 目标和证据

在个人 Debug 和 Release 语音对话中支持找回用户分享并收藏的故事、笑话。用[实测归一化提示](../../specs/014-treasure-box/experiments/kq-normalization.md)生成单主体 K 与查询 Q，在设备上按主体、类型和首次入库时间相交。18 问中 15 问结果正确，13 个单目标中命中 10 个。余下三次因叫法不同漏查。实时语音标记、实际库和长期质量待验，按宪章 III 隔离试用。保持 [C1/C2](../../specs/014-treasure-box/contracts/conversation.md)、[现行架构决策](../../specs/014-treasure-box/contracts/capabilities.md#现行架构决策)和正式 R9–R11 门槛。

### 2. 增加请求的范围

- **1A 已选**。沿用独立文本实验。个人 Debug 和 Release 均支持，在百宝箱及在线收藏均开启、同一记忆服务就绪时，每件合格新收藏最多一次正文请求，每轮明确找回最多一次问句请求。沿用现有授权开关，展示新增用途与费用。旧库不自动补传。

## 下篇

### 3. 代码锚点

路径以 Packages/MiniMateKit/Sources 为根。MMProbeCore/TreasureKQNormalization.swift:11 和 TreasureKQPilot.swift:113 提供实测提示和字段协议。正式模块不依赖探针。MMMemory/TreasureFinalCollection.swift:335 提交已校验批次。MemoryStore+Treasure.swift:327 当前仅返回批次布尔结果，需区分事务中真实新建和重复。更正在 :503 增加 revision。

MMConversation/Treasure/TreasureInstructions.swift:6 明确排除指定找回。RealtimeTextConversationEngine.swift:3915、4088 的隔离与分派要一起覆盖新信号。:7162、7181 配对终稿和信号，:7364 处理普通点播。TreasureRecallSampler.swift:155 只选普通请求。MMCore/Treasure/TreasureCapabilities.swift:1017 的 named 过滤允许仅点名，播放仍受版本和权限检查。App/MiniMate/AppComposition.swift:1081、1250、1509 分别装配记忆服务、会话提示和播放依赖。

### 4. 文件和职责

| 文件 | 操作 |
| --- | --- |
| MMCore/Treasure/TreasureLookup.swift、TreasureTypes.swift | 新增纯字段、解析、匹配与时间注入，快照主体可空，旧构造兼容 |
| MMProbeCore/TreasureKQNormalization.swift、TreasureKQPilot.swift | 共享获选提示或逐字等价测试，保留原组、字面校验和独立金标 |
| MMMemory/Models/TreasureModels.swift、MemoryStore+Treasure.swift | 可空派生字段、核对版本写入、修订失效。Debug 和 Release 共用库结构 |
| MMMemory/TreasureFinalCollection.swift、TreasureIndependent.swift、MemoryMaintenance.swift | 仅新建后安排 K，复用现有严格 JSON 服务，提供受授权约束的 Q |
| MMCore/AssistantCommand.swift、MMConversation/Song/SongCoordinator.swift | 两种构建均识别新标记，仅百宝箱消费。复用 TagParser 现有枚举解析 |
| MMConversation/Treasure/ 下 TreasureInstructions.swift、TreasurePlaybackDependencies.swift、TreasureRecallSampler.swift | 注入能力、明确找回信号、用途、匹配结果和脱敏诊断 |
| MMConversation/RealtimeTextConversationEngine.swift | 转写配对、独占播放、打断与过期。复用受控播放 |
| App/MiniMate/AppComposition.swift、Screens/Settings/TreasureBoxView.swift、Screens/Debug/ConversationDebugPanel.swift | 两种构建均装配并说明费用和用途 |
| Tests/MMCoreTests/{AssistantCommandTests,MMCoreTests,TreasureLookupTests}.swift、MMMemoryTests/{TreasureFinalCollectionTests,TreasureSharedLibraryTests}.swift、MMConversationTests/{TreasurePlaybackEngineTests,TreasureRecallSamplingTests,TreasureProbeNormalizationTests}.swift | 新增匹配覆盖，补协议、入库、端到端替身和回归断言 |

范围外包括谜题挑战、动态偏好、向量化、语义近似、历史补建、跨多轮省略指代和正式放行。

### 5. 行为契约

1. 按个人版独立提取提交结果仅处理本批实际新增、来源合法、未停用的用户故事和笑话，含获准的 5B 冷启动补收。复用同一已授权记忆服务，每件只送该件正文。提交完成后再做 K，失败不影响收藏，不补发。重复、停用、旧库、其他类型不发。发送前与写回时检查授权代次、有效版本、来源、作品 ID 和 revision。清空、撤销、更正或删除后丢弃迟到响应，禁止重新创建。按下述追加决议，只请求并写入可空派生主体，类型和首次 createdAt 沿用已保存值。
2. 日常 Debug 和 Release 提示将明确询问标为 `<cmd:treasureMention>`、明确要求复述标为 `<cmd:treasureReplay>`，均在正文前。普通点播仍用原标记，分享、引用、拒绝、新作不触发找回。新信号仅与当前轮有效终稿配对，支持两种先后顺序。直答已开始不替换。上下文占用、控制、静音、断线、关闭和取消优先。单轮只发一次 Q，仅送当轮用户最终问句，不带候选、作品、其他轮或时间。
3. K、Q 共用实验的主体归一化规则，各用自己的严格字段协议。主体仅去首尾空白、NFC 后按完整名称相等，限 1–16 汉字。不自行删字补词。Q 的 kind、subject、time 可分别为空，全空、非查询、格式错误、超时均不得选中。先限当前允许集合，剔除停用、压制、来源失效、非适用类型，再应用全部非空条件。无主体索引的旧作可按类型和时间查，不参与有主体的查询。today、yesterday 使用本地日历与真实时钟，latest 在其余条件之后取首次入库最晚的所有并列项。不得使用 5A 跳过冷却的偏移时间。
4. 唯一命中时，询问只短答确认，不朗读正文、不登记使用。明确复述绑定唯一 ID 与版本，走 named 和原受控播放，按 C2 越过普通冷却、最近两次及强制换新，仍在表达和首音前复核。多件给出最多两条安全区别或请补充线索。无匹配说明没找到，服务失败说明这次查不到。受理找回后不得回退到模型编造的故事。无信号不抢占聊天。等待有界，取消时释放队列并丢弃迟到结果。原始诊断预览遵循现有隔离，不新增明文记录。

### 6. 施工顺序

按 §8 先同步规格及宪章检查。每组先写测试，确认行为失败再实现。依次做纯匹配、落库、受控查询和引擎配对，最后接 App 和真机说明。仅离线替身，不复用实验请求授权。

### 7. 验证

| 输入 | 必须观察到 |
| --- | --- |
| 归一化实验存档和新提示 | 复现 15/18 和三次漏查。企鹅同主体跨类型两件保留，指定故事只剩一件，小熊猫和熊猫分开 |
| 同刻、跨午夜、夏令时、更新和使用、5A 第三档 | 只按首次入库日，先过滤再取最新，保留并列 |
| 旧库升级、新建与重复混合批次、冷启动、字段冲突、断网、迟到更正或删除 | 旧库仍可读，新增合格项各至多一次，精确核对请求体。K 失败收藏仍在，旧响应不能覆盖 |
| 标签跨片、终稿先后、重复与缺失、普通聊天、分享、控制和明确指定 | 明确找回仅发送一份有效终稿。其他零次。原有 5A/5B 和歌曲拍照不回归 |
| 询问、复述、并列、无匹配、仅点名、停用、过期、超时、直答已播 | 核对实际输出、是否登记与来源。仅合法复述登记一次，无双播，无错误换新 |
| 开关反复切换、清空、模型重载、打断、退出 | 不沿用旧许可或补发，不写回或晚播。两种构建都有找回入口，仅 Debug 有调试信息 |

运行 `bash scripts/agent-check.sh test --filter 'Treasure|AssistantCommand'`、`bash scripts/agent-check.sh test`、`bash scripts/agent-check.sh build-ios` 和 `bash scripts/agent-check.sh build-ios --configuration Release`，最后 `git diff --check`。真机先新收藏一篇企鹅故事，分别询问是否记得、明确再讲、按最近收藏找回，再加入同主体笑话验证澄清，最后停用验证不可复述。

### 8. 附加产出

同步 specs/014-treasure-box/ 的 spec、plan、research、data-model、contracts/{capabilities,retrieval,conversation,storage}、quickstart 和 tasks。仅用户验收后更新地图和台账。未经实测不勾正式门槛。

### 9. 止损

新增发送对象、范围、重试、历史回填、数据损失风险或新依赖均须先核实。不得为通过测试放宽控制、删除、隔离或首音复核。

## 追加决议 · 独立 K 只提取主体

- 已实施，独立复审通过，用户已确认个人版验收。用户指定主会话实施、独立只读复审。基线为 main @ ee941e8 的工作树 4388939，含待联合验收的 5C、5D。
- [实验](../../specs/014-treasure-box/research.md#5c-独立主体提取)发现重复分类会丢弃有效主体。保留普通 Final、独立收藏、独立 K 三阶段，不合并、不回扫、不重试。本次不访问远端或个人配置。
- MMCore/Treasure/TreasureLookup.swift:62–114 和 MMMemory/TreasureFinalCollection.swift:335–352 改为严格单字段响应。保留 canIndex、五秒上限、原有会话授权及写入复核。MemoryMaintenance.swift:70 的查询协议不变。
- MMProbeCore/TreasureKQPilot.swift 和 TreasureKQNormalization.swift 保留历史两字段实验。先在 TreasureFinalCollectionTests 模拟已收故事被重复判为笑话的情形。TreasureLookupTests 断言严格字段和非法输出。TreasureProbeNormalizationTests 验证历史格式及归一化字段回放。同步 014 范围、计划、证据、协议、验收和任务，不修改台账。
- 按 §7 跑专项、全包、双构建，验证无类型回包能按原类型与主体找回，异常回包不破坏已收作品。未经联合验收不提交。

### 独立主体修复复审

主会话实施，独立只读子会话一轮标准档复审通过。修复前，同一反转故事的替身回包在重复分类后造成主体丢失，回归测试七处断言失败。修复后原断言及历史实验回放均通过。主会话和审查员各自复跑专项 324 项、全包 1328 项，无跳过或已知问题。模拟器 Debug、Release 均通过，既有警告计数分别为 1、21。确认两个产物均只要求主体，K 详情仍仅限 Debug。此次未请求远端，真机验证请使用此前未入库的作品。

## 复审闭环记录

主会话实施与返工，独立只读标准档复审。四轮均核对审查前后的工作树和暂存区。

1. 查询取消、首音前撤权、旧表升级。四种时序复现七项失败。改用完整中断路径，询问与复述都复核在线许可。补测无主体列旧库迁移重开、混批去重和冷启动索引。
2. 前轮缺失和后续转写修订。五种时序复现十二项失败。归属不明不发 Q，已配对后内容变化即废弃，空白不消费匹配机会。
3. 普通记录与调试预览。五种时序复现六项失败。空终稿清除草稿，迟到草稿不可回填，保留已有及后到的有效终稿。
4. 原断言全部通过，无阻断。主会话和独立复跑各通过专项 314、全量 1318，跳过和已知问题均为零。Debug 和 Release 模拟器构建通过。既有警告计数分别为 1、21，涉及 App Intents 元数据和 AvatarScreen 不可达分支。一次全量录音暂停用例未等到记录，未装配本功能，原样单跑及两次全量复跑均通过。

已核对两个模拟器产物的提示、确认答复、费用说明和调试入口差异。未请求真实模型或使用私人数据。合成存档复现 15/18。真机步骤见[双构建验证](../../specs/014-treasure-box/quickstart.md#5c-双构建真机验证)。

## 个人版验收

2026-12-18 用户反馈测试通过，按个人版范围联合收口。正式质量门槛与集成验收另行跟踪。
