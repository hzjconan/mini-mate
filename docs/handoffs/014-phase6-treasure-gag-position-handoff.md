# 014 T035-P 接梗标记位置与接梗率

- 标记位置和 D 版提示词均已实施并通过独立复审。[个人版已验收](#个人版验收)。
- 沿用隔离实施与独立只读复审。main @ 8bb16c7，原工作树 43eb46e，保留原未提交改动。
- [现行架构决策](../../specs/014-treasure-box/contracts/capabilities.md#现行架构决策)优先。端侧不判断语义，不硬编码话题。不得读取用户配置、真实数据或录音，远端对照须单独授权。验收前不勾任务、不改台账、不提交或推送。

## 1–3 目标、决议与证据

模型已经接梗但把唯一完整的 `<gag:G01>` 放在回复末尾，原解析器在识别到口语后会拒绝编号。生产提示保留前置要求，消费端容忍位置偏差。登记率和实际说出有趣回应的频率分别计算。后者以普通陈述下的口语结果为准，保留不适合时自然放弃、不中断正常回复的原则。

## 4–6 改动与实现

- 先测 Packages/MiniMateKit/Tests/MMConversationTests 下的 TreasureGagTests 和 TreasurePlaybackEngineTests。仅调整与旧位置限制直接相关的断言。
- 在 Sources/MMConversation/TagParser.swift 的流式解析处放宽普通接梗编号位置。不改变反馈或其他标签的顺序要求。一次回复中仅允许单个完整合法编号，非法、重复、与反馈冲突的标记不生效。
- 核对 ConversationTurnPreview、RealtimeTextConversationEngine 的解析、普通记忆、完成播报后登记和紧邻下一轮的建议归属。沿用当轮指令快照、版本、许可和已发声门禁。未归属或未完整播出的回复不凭编号改权限。位置变化不延迟首句，不让 TTS 读标记。
- 同步 App/MiniMate/Screens/Debug/ConversationDebugPanel.swift、014 对话契约和 quickstart 的旧位置提示。无额外生产请求。保持 Debug 原文的生命周期及通用诊断脱敏。

## 7–9 验证与止损

- 句中、句尾、跨分片和前置编号均按快照归属。无标、重复、冲突、越界、清理、打断及停用保持原边界。若需放宽版本、反馈或权限规则，停报。
- 运行 `bash scripts/agent-check.sh test --filter 'gagLiveReply|TreasureGagTests|TagParserTests|gagBoundaries'`、全量 `bash scripts/agent-check.sh test`、`bash scripts/agent-check.sh build-ios` 及带 `--configuration Release` 的构建，核对 `git diff --check`。
- 接梗率试验比较现行提示和适宜性判断加短示例的候选提示。同题共用合成语音，样例与测题家族分开。单列自然接梗、误用、标记、普通回复。小样不能宣称泛化或代替真机验收。

## 追加决议与执行范围 · D 版真机试用

隔离实施，基线 c1b08de。40 次独立合成语音试验中，两组各 12 个适宜样本，原版自然接梗 6 次，D 版借用笑点 10 次、自然 9 次。两组各 8 个不适宜或无关样本均无明显接梗。D 版曾在赶时间的情境中无依据地推断钥匙的位置，标记也有偏差。真机需分别听回复和核对编号，留意凭空补充事实。

- 先在现有测试覆盖 D 版日常回应、示范与空清单边界。生产仅替换 `TreasureGagDeck.rules`，对齐实验 `minimate-gag-direct.klI8eKH3/D.txt`。Debug 与 Release 共用，保持清单、权限、冷却、解析、正常回复及请求次数不变。不追加示例或其他调优。
- 定向运行 `bash scripts/agent-check.sh test --filter 'TreasureGagTests|gagLiveReply'`，全量测试、两种构建与差异检查同上。复核实验原文，无需再调用模型。新会话有可用梗时，在调试面板核对接梗规则和实际清单。

## 复审闭环记录

一轮标准档独立只读复审通过。定向用例先复现错失编号、隔离和反馈问题，修复后 31 项通过。首次全量 AF-2 音频用例失败，未改相关代码，单跑及全量重跑 1,380 项通过。Debug 和 Release 模拟器构建成功，仅有既有警告。复审核对了实施方日志。

复核 ov81Knin 的日常组 33 轮。人工可辨的 15 次接梗里有 7 次有效前缀、6 次位置偏后、2 次无标。按新规则可识别更多既有编号。另有一次后置编号无明显笑点，不能从编号推断语义或授权。

D 版由隔离实施员（Medium）完成，独立只读审查员（High）轻量档一轮通过，无阻断。规则与实验原文逐字节一致。旧提示触发 4 条断言失败，替换后定向 11 项、全量 1,380 项通过。Debug 和 Release 模拟器构建成功，仅既有警告。已核对实施日志和复审前后工作树。

## 个人版验收

用户在真机试用 D 版后反馈成功率比之前高一些，当前够用，同意收口。保留 D 版，暂停进一步调优。此次反馈未量化命中率，也未单独验证负反馈标记的可靠性。继续允许漏接，正常回复优先。仅收口 [T035-P](../../specs/014-treasure-box/tasks.md#个人版日常接梗)，主动邀请留待后续讨论。
