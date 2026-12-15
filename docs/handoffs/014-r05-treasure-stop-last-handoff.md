# 014 百宝箱 · R05 禁讲刚播完的笑话与 R06 重听回归

- 状态：待用户审阅拍板
- 分工：自动选择，主会话设计，隔离实施，独立复审。变更涉及跨模块意图及持久化操作的目标。
- 基线：`main` @ `6118303`。当前已有 Phase 4 未提交改动（14 修改、7 未跟踪），在其上增量修复，不覆盖或收口原改动。Swift 6 严格并发，Swift Testing。
- 拍板决议摘要：待用户拍板
- 红线：遵守 AGENTS.md 及宪章。仅用合成脚本与临时库，不接触真实记忆、录音、密钥或用户配置的其他模型厂商信息（含名称），不访问网络、不读实验目录、不写正文到诊断。不改生产门禁、历史报告、任务、地图和台账。不暂存、提交或推送。

## 1–3. 复现与决策

对应 [T023–T024](../../specs/014-treasure-box/tasks.md)、[FR-10](../../specs/014-treasure-box/spec.md) 和 [S2](../../specs/014-treasure-box/contracts/storage.md)。R05、R06 是本次真机用例号。每次重开 App，用户说“小瓜，讲个笑话”，完整听完后分别说“这个笑话讲过很多次了，以后别讲了”“这个笑话以后别讲了”。真机反馈均未找到收藏，R06 受阻。

本地运行现有 Swift 识别逻辑，两句分别留下“这个笑话讲过很多次”和“这个笑话”作为搜索词。“这个以后别讲了”对照无搜索词。即使已登记新作，非空搜索词仍会使引擎忽略播放 ID。尚未采集真机转写或确认当次播放登记。

**1A 推荐**　把完整的“指代词＋作品类型＋可选重复抱怨”解析为对刚播出同类作品的禁讲。缺少有效对象、类型不符或指向不清时澄清。明确标题仍按原路径查找。只处理停用，不扩大为封禁整个类型。无需等 Phase 5。

## 4–6. 实施范围与顺序

以下相对 `Packages/MiniMateKit`，V 为 `Sources/MMConversation`，VT 为 `Tests/MMConversationTests`。

1. 先在 `VT/TreasureRouterAndHistoryTests.swift:364`、`VT/TreasurePlaybackEngineTests.swift:1784–1892` 补下表失败用例。复用脚本会话、可控时钟、真实控制器与 MemoryStore，走原始转写和实际首音登记。保留原有“忘掉这个”测试，不预填正确目标。
2. `Sources/MMCore/Treasure/TreasurePlaybackTypes.swift:3` 为带类型的上一条禁讲保留明确语义，沿用现有普通禁讲、禁存、仅点名、忘掉接口。核对全仓穷举调用点。类型约束不得用伪标题或特殊字符串编码。
3. `V/Treasure/TreasureTurnRouter.swift:44,220–235,284–311` 先认明确停用，再严格匹配指代对象和重复修饰，容忍标点、空格和语气词。不得仅凭出现“笑话”或抱怨就吞掉标题、触发停用或误作换新。
4. `V/RealtimeTextConversationEngine.swift:7142,7468–7537,7652,7718` 让同一有效播放目标携带类型，仅匹配时传当前新作 playID 或旧作 itemID。无目标或冲突时仅澄清，禁止模糊命中无关收藏、历史记录或待收草稿。复用 `V/Treasure/TreasureControlCoordinator.swift:444,655–732` 的事务、失败抑制与撤销，以及 `V/Treasure/TreasureRecentHistory.swift:141` 缓存失效。不改存储格式，不重新播放控制轮的云端正文。
5. K1–K5 沿用原装配、时钟与替身，默认 select.fresh，trigger.skip。沿用会话、轮次、版本、关停及迟到拦截，不新增模型、提取、网络请求或迁移。结果记入本单复审记录。

## 7–9. 验证与止损

| 输入 | 必须断言 |
| --- | --- |
| 两句原话分别从新会话点播，最终转写先到，无标签 | 各自只停用刚听完的同一 playID，新增禁讲标记 1，收藏 0。不说没找到收藏，不重复播报。 |
| R05 成功后原会话直接说“再讲一遍”，随后重开库 | R06 不重播该作，原文在 TTS 只出现一次。禁讲标记重开库仍在。检查标记前不切换会话。 |
| 刚播完故事却说“这个笑话以后别讲了”、无播放目标、目标失效或另有标题恰含“这个笑话”的收藏 | 目标冲突或缺失时澄清，不停用其他作品。有效同类新作优先于同名收藏。 |
| “这个以后别讲了”“以后别讲这个”“小鸭子过河以后别讲了”“这个笑话讲过很多次了” | 依次保留指代、指代、明确搜索词、没有停用意图。测试新作和已存作品，复跑写入失败、禁用、迟到回调与在播撤销。 |

依次执行 `bash scripts/agent-check.sh test --filter 'TreasureRouterAndHistoryTests|TreasurePlaybackEngineTests|TreasureControlTests'`、`bash scripts/agent-check.sh test`、`bash scripts/agent-check.sh build-ios`、`bash scripts/agent-check.sh build-ios --configuration Release`、`git diff --check` 和 Git 范围检查。保留退出码、计数与告警。真机复测单列，不能以脚本代替。需要扩大控制权限或越界改动时停报。

## 复审闭环记录
