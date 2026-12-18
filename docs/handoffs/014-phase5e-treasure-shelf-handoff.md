# 014 Phase 5E · 语音列举、按来源点播与 Release 随机重温

- 状态：已实施，独立复审两轮通过，用户已确认个人版验收。
- 分工：同 Story 用户指定主会话实施与返工，独立只读复审。
- 基线：main @ ee941e8，实施前工作树 64de710。5C、5D 和后续修复已单独提交为 4a20028。
- 红线：不读取用户配置、厂商信息、凭据、历史库或语音，不发真实模型请求。无新增外发对象，不发历史候选。5E 验收前不提交本阶段、不推送、不勾选、不改台账。

## 1–3. 目标与依据

按 FR-07、FR-08 和 C1、C2、K3 补全日常个人版。5C 已按线索找回故事和笑话，5D 可承接一次选择。问“我讲过哪些故事”应给出可用总数及最多两条可区分线索。明确要求“讲一个我教你的笑话”可直接选一件获准作品。谜题列表只报类别与数量，互动待 5F。偏好、改编、公开发布和正式 R9–R11 仍待后续验证。

## 4–6. 范围与契约

- MMCore/AssistantCommand.swift、Treasure/TreasureLookup.swift、MMConversation/Treasure/TreasureInstructions.swift、Song/SongCoordinator.swift。增加列表与来源点播专用实时标记。复用 5C 一轮一次当轮终稿的查询预算，模型确认意图和可选类别。条件复杂、否定、无授权或不明均不猜测。保持旧精确查询和普通点播分流。
- MMMemory/MemoryMaintenance.swift 及 App/MiniMate/AppComposition.swift 复用已批准服务、两开关和请求边界。MMConversation/RealtimeTextConversationEngine.swift 的 5C 入口配对终稿并独占回答，无匹配不得拿新作充当旧作。
- MMConversation/Treasure/TreasurePlaybackDependencies.swift、TreasureReference.swift 及列表逻辑。过滤停用、无证据、会话压制，按首次收藏时间倒序，最多两条线索，保留顺序和版本。列表不计交付。无安全区别时请补信息。主动选择或明确要求自己教过的作品允许仅点名，偏向未播和较久未播的作品，重新走 named 权限和首音登记。不向列表透露谜底、作品全文或设备标识。
- TreasureRecallSampler.swift 和组合根共用普通随机抽样。Release 仅正常档，Debug 保留试用。普通点播要求有效信号，遵守 14 天、同类最近两次与连续旧作强制换新。未开放改编时该份额归新作，正常档不注入调试时钟。
- 同步 specs/014-treasure-box 下 spec、plan、research、data-model、contracts、quickstart 和 tasks。纯逻辑先复现失败再实现。更新 MMCoreTests 指令全集，MMConversationTests 验证提示、权限及真实引擎，MMMemoryTests 验证请求体和授权。

## 7–9. 验证与止损

- 覆盖按照类型和不限类别的枚举、零件/单件/多件、题面防泄底、二选一、来源点播、过期、重复、撤权和越权。普通抽样在 79、80、94、95 及冷却边界验证；两种构建均有日常入口，只有 Debug 有试用档。
- 运行 bash scripts/agent-check.sh 的 test --filter 'Treasure|AssistantCommand'、test、build-ios、build-ios --configuration Release，另查 git diff --check、Release 产物与无提前收口。未获单独授权不做 live。
- 实际语音标记遵循率、自然入库复述、误触、时延待真机。若需扩大外发、取消来源或权限复核则停止相关分支。

## 复审闭环记录

同 Story 主会话实施和返工，独立只读子会话标准档复审两轮，前后工作树和暂存区均未被审查员修改。5E 前快照为 64de710036e383f85a2d594a48bee25468df4eb9，供联合验收时拆分提交。

1. 首轮发现短作品的主体可能与整篇正文相同，造成列举时念出全文。单件、双件、标题内嵌全文、未播片段选择和确认答复共五处断言先失败。统一核对线索后，原断言通过。
2. 第二轮通过。主会话及审查员各自通过专项 341、全量 1350，跳过和已知问题均为零。Debug 和 Release 模拟器构建通过，既有警告计数 1、21。两种产物均含语音列表标记及查询格式，Release 未带试用档位。

按[真机验收步骤](../../specs/014-treasure-box/quickstart.md#5e-列举和来源点播)分别核对语音列举、下一轮选择、主动指定来源和普通随机重温。可增加两条开头仅有标点差异的故事，观察线索是否能听出区别。未跑真实模型或真机，T033 仍待正式验证。

## 个人版验收

2026-12-18 用户反馈测试通过。按个人版范围验收语音列举、按来源点播与 Release 正常抽样，不推定每个场景的实测次数。T030a、T030b、T031 和 T033 的完整验证仍保留。后续 5F 处理互动挑战。
