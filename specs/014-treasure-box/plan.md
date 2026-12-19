# Implementation Plan · 小瓜的百宝箱

## 个人版主动邀请

Constitution Check 通过。I 普通对话优先，II 人脸只作本机门控，III [合成对照](research.md#个人版主动邀请)仅支持个人试用，IV 复用原记忆服务、实时会话和语音队列，V 先测频率、协议与真实引擎，VI 无新依赖，VII 当前授权与普通轮白名单，邀请正文不入库。Debug 仅多出调试控制和内存预览。

## 个人版单件派生

Constitution Check 通过。I 陪伴优先，II 不涉及感知，III [小样对照](research.md#个人版单件派生)仅支持个人版可选派生，不能作为可靠语义判断或正式 R8 依据，IV 复用现有模型边界，V 先测请求和部分失败，VI 无新依赖，VII 只发获准单件并复核许可及版本。


## 个人版日常接梗

Constitution Check 通过。I 先陪伴，II 无感知外传，III 见 [提炼与实时小样](research.md#个人版日常接梗)，仅依赖可选软线索，模型误标不授予权限，IV 复用独立提取和实时协议，V 先测纯逻辑，VI 无新依赖，VII 服务授权、来源、版本和作品权限均有效才传短梗，撤权清会话。日常设置固定开启，隔离测试另注入开关。Debug 预览复用会话内存，只有实时指令确认后才更新，真机复核见 quickstart。

## Phase 5 个人版收口

保留 5A–5E 和 5F-1/2 的交付范围，5F-3 暂缓。按 [Q3 与 W3](quickstart.md#q3--us3) 补跨会话自动收藏和真实抽样入口的离线集成子集。Constitution Check 通过。只使用临时合成库、固定时钟和模型替身，不改变生产授权、存储、模型请求或挑战行为。合成验证不替代正式 R7、T033 及检索注入实验。

## 5F 库存挑战

按[执行单](../../docs/handoffs/014-phase5f-treasure-challenge-handoff.md)从结构协议、状态与录入到引擎和双构建接线依次测试。Constitution Check 通过个人隔离试用范围。III 依据见[证据边界](research.md#5f-库存挑战)，真实 R7 待测。无有效判定不揭底，不登记。IV–VII 使用现有模型适配器与权限，判题随在线收藏启用，不增加依赖。[方案 A](contracts/capabilities.md#现行架构决策)通过个人试用 Constitution Check。III 依据见[合成对照与局限](research.md#方案-a-猜谜确认)，只在个人试用中依赖第二版确认，公开发布前仍需独立验证。按[验收步骤](quickstart.md)复测真机重猜及改口，出现错配时暂停采信助手猜测。普通 Final 仅追加评分。首次成功提交达标后，在原截止和许可内对实时批次至多追加一次双向猜谜确认，分别标明题面起始轮、最终唯一猜测轮和确认轮，独立提取仅见用户文本和已确认标记，端侧回查原文。III 仍限个人验证，线上准确率待测。用户亲口揭晓时保留原有用户引用契约，仅在请求含核验通过的确认标记时追加助手猜中规则。冷启动不发送双向确认。无本地猜谜底逻辑，不变更存储与策略版本。

## 5E 列举和来源点播

按[执行单](../../docs/handoffs/014-phase5e-treasure-shelf-handoff.md)先验证查询字段和列表排序、来源及权限，再接入语音标记和 Release 正常抽样。Constitution Check 通过个人试用范围。III 见[证据边界](research.md#5e-列举和来源点播)，无标记保留普通聊天，指定来源失败不虚构。IV–VII 沿用单次问句、服务边界及检索约束，不引入依赖或外发历史。

## 整理链路预览

按[执行单](../../docs/handoffs/014-phase5-memory-request-preview-handoff.md)仅在 Debug 接入每个实际请求，先测隐私、顺序和失败分支，再接界面。Constitution Check 通过。复用现有服务、脱敏和原文验证，无新模型依赖、无音频和感知数据、无新外发，不改提取结果。

## 长对话整理与宪章检查

按[执行单](../../docs/handoffs/014-phase5-memory-batch-limit-handoff.md)和[故障复现](research.md#长对话复现)先测用户原话预算与批次边界，再测播放回执、受控重建与撤权，最后接两种构建。Constitution Check 通过个人验证范围。无新增语义判定、依赖或外发对象。控制背景语音造成的单批原话规模，保留模型原文校验。长输入质量、耗时及请求总费用需另测。

## 5D 跨轮指代与宪章检查

按[执行单](../../docs/handoffs/014-phase5d-treasure-followup-handoff.md)先验证结构化选择、记录交接和撤权，再接入受控播放。Constitution Check 通过个人双构建试用范围。III 证据见[研究](research.md#5d-验证范围)，无可靠信号不使用旧候选。IV–VII 复用模型和播放边界、测试先行，无新依赖和凭据，无历史内容外发。

## 5C 点名找回与宪章检查

按[执行单](../../docs/handoffs/014-phase5c-treasure-lookup-handoff.md)的 1A，先验证本地匹配和按版本写回，再接同轮语音与受控播放。Constitution Check 通过个人验证范围。III 依据为[合成文本](research.md#5c-静态-k-与查询-q)和[独立主体提取对照](research.md#5c-独立主体提取)。保留三阶段，K 只生成主体，失败保留原作。语音标记和端到端尚待真机验证。模型不授予权限，无信号保留聊天，已受理失败则说明缺口。两种构建仅在现有授权下试用，保留关停路径，公开发布门槛不变。VII 不新增依赖或凭据存储，不记录检索明文。

## Phase 5C 主体归一化对照

延续[首轮小样本](experiments/kq-pilot.md)。在相同作品与问句上比较原文截取和主体归一化，沿用原本的三个检索字段、入库时间和精确匹配。见[协议](contracts/retrieval.md#5c-主体归一化对照)。先冻结合成题和金标，验证解析及计分，再按当次授权运行。

**Constitution Check**　I 对歧义追问。II 合成文字，不涉及感知。III 仅验证开发假设，逐题记录失误，不以同题一次运行推断泛化。IV 复用 TextLLMProvider。V 先写 Swift Testing 回归。VI 不增加向量、别名字典或依赖。VII 仅保存合成样本的结构化字段，不接触日常库和私人配置。

## Phase 5C 作品静态 K 与查询 Q 小样本实验

先按[执行单](../../docs/handoffs/014-phase5c-treasure-kq-pilot-handoff.md)验证模型独立读作品和问句能否得到一致字段。沿用[派生检索数据](data-model.md#派生检索数据实验后按获选路线落地)，只在探针内存中加类型、单个主体、首次入库时间的投影。处理顺序为冻结样本、离线验算、两轮限额请求、同批离线计分。见[实验协议](contracts/retrieval.md#5c-静态-k-与查询-q)和[证据范围](research.md#按问题查证据)。

**Constitution Check**　I 保留澄清和不命中。II 仅用合成文本。III 按[原检索结论](experiment-closeout.md#证据如何改变实现)做开发探索，按轮报告误选及缺失，不以本组数据放行检索、实时模型或生产提取。IV 复用 TextLLMProvider 隔离传输。V 先验证解析、查询与限额。VI 不引入依赖。VII 只读本次获准的探针环境键，不输出原始请求、回包、凭据。App 和真实库无变化。

## Phase 5B 空闲整理与冷启动恢复

[执行单](../../docs/handoffs/014-phase5b-treasure-idle-handoff.md)。引擎只结束记录批次，下一在线轮才创建新批，保持语音和重听状态。普通 Final 仍由提交事件排队。冷启动使用一次性待整理 ID 集合和现有普通用户轮，复用独立提取与事务校验，收紧权限。

**Constitution Check**　I 保留对话连续性。II 计时只依赖程序状态。III 沿用[4D 证据及局限](research.md#按问题查证据)，新时机不判定作品完整性，不新增模型判断，真实效果待验证。IV 复用时钟和桥接函数。V 先用合成记录、手动时钟和临时库验证。VI 不迁移数据库或引入依赖。VII 按用户决议只对冷启动未完成 Final 的会话增加有条件的提取，开关关闭仍只整理普通记忆。禁止新增原文日志和备份。

## Phase 5A 个人版试用

[执行单](../../docs/handoffs/014-phase5a-treasure-device-handoff.md)原按 1B 分开持久化收藏偏好和总开关，个人版现已撤销这两项设置。重载时撤销在途许可，仅向新会话应用当前设置。两种编译均接独立提取桥，只有 Debug 日常播放按桥的策略版本注入基础抽样，并单独要求同轮模型信号。试用时钟只影响候选冷却，首音使用真实时间。

**Constitution Check**　按 III、IV、V、VII 核对[已有证据及局限](research.md#按问题查证据)。不增加模型判断、依赖或外发范围。个人版沿用 4D 独立提取和失败回退，改变偏好的初值和存续期。用合成快照、内存库、独立偏好域先测。R7 未正式放行，仅 Debug 试用直接原文，实际质量和公开发布仍须独立验收。

## Phase 5 接线现状

以 2026-12-16 的 `main` 为起点。先看[任务依赖](tasks.md)和[现行架构决策](contracts/capabilities.md#现行架构决策)。以下记录 T030 之前的基线。5A 以本页首节为准。

| 位置 | 已有行为与缺口 |
|---|---|
| [AppComposition](../../App/MiniMate/AppComposition.swift) → [TreasureFinalBridge](../../Packages/MiniMateKit/Sources/MMMemory/TreasureFinalBridge.swift) | Debug 授权后使用 `independent(threshold: 40)`，入库策略版本为 `final-c2-x-v1-40`。Release 未启用该路径。旧 inline 仅供对照。 |
| [TreasureCapabilities 与 TreasurePolicyHost](../../Packages/MiniMateKit/Sources/MMCore/Treasure/TreasureCapabilities.swift) | App 默认播放能力仍为 `disabledBaseline`，选择器始终返回 `.fresh`。现有 `evaluateRecall` 和 `filterAllowedCandidates` 已做候选过滤和播前核验。检查 [isEligibleForAutomaticRecall](../../Packages/MiniMateKit/Sources/MMCore/Treasure/TreasureTypes.swift) 要求的策略版本相等条件。默认播放版本 `phase2-baseline-v1` 与 4D 入库版本不同。须验证匹配版本可达、过期版本被拒，不能靠去掉校验让旧作入池。 |
| [实时引擎](../../Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift) → [引擎测试](../../Packages/MiniMateKit/Tests/MMConversationTests/TreasurePlaybackEngineTests.swift) | 从 `resolveTreasureRecall` 追到 `recordTreasureFirstAudibleDeliveryIfNeeded`。区分请求未到、候选被过滤、抽中新作、播放被取消。首音登记与完整交付分别验证，保留无双播、迟到退让和在播撤销。 |
| [存储与关联](contracts/storage.md#共同经历与作品) | 作品 ID、修订、来源和权限是事实依据。4D 独立提取不建立新的摘要关联，不能要求每件可重温作品都带关联。P02 不同 ID 的同梗仍可能绕过近期窗口。 |

### 4D 个人 Debug 试用（历史）

引擎在隔离前登记权限指令，桥接层配对终稿后按序插入独立提取输入。权限行不参与普通整理或证据引用。复用 K2 的授权与证据检查，通过后在原事务内逐件收紧保存权限。用合成回放核对前后置限制和同会话后续作品。

依次实现严格评分、编号引用、K2 inspect 与原作品事务，最后在 Debug 组合根选择独立提取。普通维护队列提交后释放，原等待者独占后续请求。保留可注入的 inline，失败不自动切换。

[P07](quickstart.md#p07-改谜底) 用合成流分别验证等待回答、合并分轮、思考中接话和播报中打断。仅独立提取按 [S1](contracts/storage.md#s1-输入与隔离) 保留接话前明确归属的终稿。旧监听和 inline 仍排除打断轮。

### 4C-2 既有范围

以下为切换到独立提取之前的 inline 路径，保留作对照。

Debug 改用日常库，复用一次普通 final，增加独立关联表和同事务清理。无依赖、无第二次外发，使用合成测试及旧十模型库升级核验，遵循下文宪章检查。Release 不自动收藏。

4C-1 仅包内合成会话验证[当次 final](contracts/capabilities.md#4c-1-包内-final)。沿用 FIFO 与两次独立事务，先测后改，无依赖及权限扩张，宪章检查沿用下文。4C-2 追加的存储与接线见下表。

## Phase 2–4 迁移清单

以下表格及紧随其后的请求范围记录 4C 历史方案。4D 个人 Debug 按上文授权，允许同一记忆模型增加一次提取请求。

| 阶段 | 保留与现状 | 替换或退出 |
|---|---|---|
| 2 | MemoryStore 作品、来源与 revision，012 排除百宝箱 | 新增独立 TreasureEventLink 表，十模型库轻量迁移，不回填历史 |
| 3 | TreasureTurnRouter 的轮次和播出权、交付历史与去重 | 手写意图和指代判断退出目标链路，待验证信号接替 |
| 4 | 沿用 TreasureRecordingGate 和 TurnRecorder，普通结束回调启动 final | Debug 将 TreasureFinalBridge 接至真实整理接口。取消独立库、专用设置与额外提取。旧内存关联仅用于原隔离试验，P01 等待真机 |

沿用原 Constitution Check。新入口使用值与闭包，不增模型调用、依赖或外发请求，独立引用表不含正文。未来若扩展到诗歌，仍按授权来源、结构化完整性和用途验证，另评估分行与播放契约。

014-treasure-box · 2026-12-14 · 个人首版 Draft · [规格](spec.md) · [研究](research.md) · [模型](data-model.md) · [能力契约](contracts/capabilities.md) · [对话契约](contracts/conversation.md) · [存储契约](contracts/storage.md) · [验收](quickstart.md) · [任务](tasks.md)

## 个人版闭环和依赖方向

首版同时交付自然分享后的自动收藏、普通点播时的随机重温、指定重听和用户管理。T005d 已按 [K1–K5](contracts/capabilities.md) 离线验证策略替换，无需重复。每次实现、执行单和复审以[收口评估](experiment-closeout.md)区分“候选技术”和“已通过”。T013 仅决定隔离工程开发边界，R0 等未齐的证据留到相应功能集成验收，启用条件不变。W3/W4 使用建成的实际链路，不能反过来要求先有产品才能写探针。

**职责边界。** 遵守[现行架构决策](contracts/capabilities.md#现行架构决策)。从 S1 到播放，语义信号由可替换模型提供。宿主只做确定性校验与执行，缺少安全信号时标明受阻环节，不扩大输入范围。

**数据流。** 最终转写先经 S1 分流，正常接话独立进行。授权且未失效的分享片段交给 trigger；需要时 extract，已有合格候选时跳过额外提取。相同 assess 入口归一化证据。宿主约束通过才允许 MemoryStore 按版本提交。重温侧先校验当前请求与用户设置，查询可用候选，再由 select 提议，宿主复核并取得唯一播出权。判断实现无权改变授权范围。

**默认候选。** 实时链路保留当前模型默认采样。后台复用已授权 TextLLMProvider。独立提取优先，M3 信号必须通过 S1 时序验证后才可用于发现。M4 的证据和评分只作输入，未放行的阈值不写入产品。不可要求实时模型同轮完成提取，不把工具调用设为唯一重温入口。

**验证实现替换。** AppComposition 持有实际依赖；测试传入假时钟、随机样本、版本快照、可控回调和副作用记录器。切换实现只改变装配；同一契约覆盖跳过、独立、内联、缺失、撤销、离线、迟到和返回越权 ID。替换检索、意图来源或模型适配器时须重跑受影响的 R、Q，不沿用旧模型质量结论。未来本地实现和更严的公开版策略可在此边界替换；不预建路由服务或远程插件框架。

## Phase 1 范围

以[精简任务清单](tasks.md)为准。只补 T007 无工具时的播出权交接、T008 普通记忆落库前隔离两处缺口，T013 汇总。先查现有实现与测试，证据够用即停止。T006 不单独采集，T009–T012e 均不在本轮实验范围。模型调用、盲评、真机和检索建库预算均为零。

## 先验证，再决定生产路径

[探针契约](contracts/probe.md) 规定合成样本、对照、评分及脱敏。Phase 0–1 只开发探针和测试。T013 按 [研究矩阵](research.md) 逐项给出证据；下文是候选实现，已有 [R9-dev 小样本](experiments/retrieval-pilot.md)，未通过正式选型验证。

| 能力 | 模型负责 | 应用必须保证 | 对应启用与验收证据 |
|---|---|---|---|
| 听懂当前角色 | 从语音判断点播、原创、复述、改编、分享与反馈，回应笑点 | 轮次归属、指令互斥、取消与超时 | R0、R1、R6 |
| 记得准确 | 结构提取与来源线索 | 证据校验、敏感过滤、事务与撤销 | R2，集成后 R4 |
| 提供新鲜内容 | 直接生成与内容反馈 | 同类近期来源排除、抽样和单次播出 | R3 |
| 重温与玩梗 | 自然改述、提示、情境判断 | 授权、谜底隔离、禁用与邀请频控 | R7、R8，集成后 R5 |

## US6 原创与个性化

[对话路由](experiments/conversation-routing.md)分开表示任务、素材依赖和换新约束。[C5](contracts/conversation.md)规定直接原创沿用当前生成请求，普通点播走来源选择，必要材料缺失时先澄清。首版以直接原创、来源隔离和去重为基础。个性化是额外能力，只有验证通过的场景才启用。历史 R-B 是自动分流诊断，旧评分不用于放行 US6。

- 先按 [P6](contracts/probe.md) 验证路由和首句前的娱乐识别，再分别验证指定素材、选材与事实隔离。仅使用合成夹具，冻结输入和判分，人工盲评独立于工具协议回放。
- MMCore 传递任务、用途和版本。MMMemory 提供限用途的最小素材。MMConversation 负责将原创正文交给受控播放、执行 C2 并防止旧上下文污染。若实时通道无法做到开播前判定、撤销或去重，将对应路径标为受阻。普通闲聊不被娱乐候选缓冲拖慢。
- 宪章检查沿用下表。新增验证包含可选记忆的额外等待、首音前拒绝重复与中断清理。无新服务或依赖，不扩展多厂商路由、后台常驻、历史访问或存储全文。共享角色长期续写另立规格。

## 后续检索分支（本阶段不启动）

[P5](contracts/probe.md) 独立探索全量 Prompt 识别。固定 50 条合成正文，dev 两轮只改顺序和临时编号。单独报告，结束即停，不用于选型或解锁 T005c。

按 [设计说明](experiments/retrieval-design.md) 和 [R9–R11](contracts/retrieval.md) 先验证结构化词法检索，再比较端侧多视角向量与融合、提示词消融和本轮注入。T005a–b 已完成 [macOS 人工字段实验](experiments/retrieval-results.md)，质量未通过。T005c 暂缓至候选路线在新留出集双轮达到适用质量门槛；T012a–c 以真实提取结果复核。在对应集成阶段按实际证据冻结路线。R9 约束模糊检索，R10 约束表达，R11 约束实时注入。失败不阻断独立的空箱去重。

通过后由 MMMemory 维护本地索引和检索，MMCore 承载查询与带来源的候选，MMConversation 负责最终许可和提示拼装。预检索只在本地进行，检索失败或向量不可用走通过验证的词法路径。暂不改造 004 普通事实与 011 歌本检索。

## 技术上下文与设计

iOS 26+ iPhone，Swift 6 严格并发、SwiftUI、SwiftData、Swift Testing。沿用实时文字对话与情感 TTS。先用合成材料验证消息顺序、内容质量、时延与隐私隔离，再决定是否进入依赖实现。

1. **MMCore** 承载跨模块使用的值类型、娱乐指令和轮次标识。延续既有 ConversationEngine 边界，协议变更同步在线、离线、切换器和 fake。MMMemory 与 MMConversation 保持平级，由 AppComposition 注入读写闭包。
2. **MMConversation** 在 Persona、TagParser 与 RealtimeTextConversationEngine 接入娱乐指令。点播和直接原创都走受控播放，库存按 C2 在首句前复核，直接生成不为语义查重阻塞首音。直接原创能否在普通语音流内及时识别并缓冲，须按 P6 和 R11 验证。普通闲聊和用户分享继续流式回应。分享完成后由 App 注入后台提取函数，原话片段必须能映射到用户轮次。纯策略接收时间、随机样本与快照。每次 await 后复核轮次及数据版本。
3. **MMMemory** 在 MemoryStore 同库增加独立模型与事务，收藏不挂在会话级联删除链上。短期去重记录与长期收藏分离。同步修改普通记忆写入前的过滤和清空路径，保留 012 归档格式。
4. **App/MiniMate** 在 AppComposition 中按 S1 保留普通录音和专属轮隔离，Debug 将合规终稿与转交 TurnRecorder 的实际轮次配对，由会话结束提交回调启动一次 final。 在 Screens/Settings/MemoryView 接入管理页。形象页沿用情绪状态机、普通打断和播放互斥；主动邀请与 009、005、011 互斥，优先级最低。先做对话内玩梗，再启用独立邀请。
5. **交付顺序** 探测 → 存储与用户控制 → 空箱去重与直接原创 → 倾听收藏 → 复述与挑战 → 经验证的个性化创作 → 玩梗偏好与邀请 → 回归。每个故事可用独立夹具验收。任何持久化入口启用前先完成 US4。详见任务依赖。

## Constitution Check · v1.2.0

[4D 发现与授权证据](research.md#4d-实验结论与下一步)覆盖了已见样本上的评分、候选发送范围与受控回包去向。C2 仅作发现候选，个人版[独立提取输入范围](contracts/capabilities.md#现行架构决策)已确认。混合对话中的正文定位、禁存与撤回保护仍需验证。按 III、IV、V、VII，个人 Debug 在明确授权后复用既有开发证据、同一服务和合成测试，发送前后及保存前重验限制。未做新模型实验，真实混合对话质量待核。

按原则 III 复核，[4D-1S 拆分提取](research.md#phase-4d-1s-拆分提取)只在已筛选正例上观察到提取改善，完整路径的发现能力不足。片段定位、作品去重、最终答案识别与重温权限判断仍缺独立新题证据。[评估草案与历史证据](research.md#phase-4d-2-评估草案)仅支持开展隔离对照。新方案不得作为正式依赖。该阶段 Release 未启用自动收藏，5A 个人版见本页首节。失败或证据不足时不得用手写语义规则补判。

P5 通过 III–VII 检查。逐轮记录质量、费用代理指标和分路径 p50/p90。只依赖既有文本协议，先以假时钟、假服务验证。无新依赖，手动授权隔离测试，发送和使用前均校验全部合成材料的权限，禁用时原问也不发送。无 App 改动。

| 条款 | 设计检查 |
|---|---|
| I 陪伴 | 通过既有情绪与动作事件回应，形象由状态机驱动 |
| II 本地感知 | 即时倾听反馈独立于网络；在场和可打扰判定只在本地执行，不向模型发送感知数据 |
| III 度量 | T007、T008 先核接入边界，R 项按对应分支补齐，未达标不启用。Q6 对照报告 p50/p90，失败先修订设计 |
| IV 可替换边界 | 沿用感知、对话、渲染与文本协议；业务层不接触鉴权和端点 |
| V 纯逻辑 | 包内先写失败测试，注入时间、随机数、事件和假存储 |
| VI 简单优先 | 使用系统框架和现有模块，无新服务、第三方库、后台常驻或向量库 |
| VII 隐私 | 保留人声闸门、收音指示和一步静音；密钥仅 Keychain，调试仅合成数据，禁止读取用户其他模型配置 |

**K1–K5 宪章复核。** I–II 保留形象状态机与本地感知，III 以独立替换夹具与实际验收区分规则和质量，IV 通过装配边界替换实现，V 纯逻辑先测，VI 只增加必要的值类型和函数依赖，VII 限制发送及日志。个人版不新增后台常驻任务。公开发布前必须完成代理与隐私复核。S1 的控制隔离、普通恢复和语义质量仍需真机验收，生产自动收藏保持关闭。

**Complexity Tracking** 设计检查通过，无宪章例外。新增持久化实体用于独立保留与删除，须验证旧库升级。沿用签名能力和常驻内存 <1.5 GB 目标。设计通过不代表探测已通过。开工前另走项目执行单和复审流程。
