# 014 小瓜的百宝箱 · Phase 1 增量工程验证执行单

- **状态**：已实施并验收（仅限 Phase 1 工程验证）
- **Git 基线**：`main` @ `22773ed`。实施前复核 [任务清单](../../specs/014-treasure-box/tasks.md) 最新范围。
- **关键基线**：Swift 6、Swift Testing。T005、T005d（1B，`d576106`）已验收。
- **拍板决议摘要**：已选 1A，先核重，仅为缺失且可观测的行为补最小测试，缺接口记受阻。仅限离线工程验证和证据汇总。

> 遵守 [宪章](../../.specify/memory/constitution.md) 和 [AGENTS.md](../../AGENTS.md)。设计期只写本单。禁止读取用户配置的其他模型信息（包括名称）、真实记忆、样音及密钥。只用合成事件、内存库与本地替身，不外发，不记录内容原文。验收前不勾任务、不提交、不推送。

## 上篇 · 用户决策

### 1. 目标与选择理由

只做 **T007、T008 的新增工程验证，T013 汇总**。先问现有接口能否在首句入队前交接选择、在普通记忆写入前隔离待判定材料。两处都直接影响无口令自动收藏和无工具随机重温。首版两项均保留。

T005 前置已满足。[收口评估](../../specs/014-treasure-box/experiment-closeout.md) 已记录 RT-1、M3/M4 的局限，T005d 已覆盖策略替换与权限。只查是否还有未验证的接口顺序，不重做任何实验。

### 2. 待拍板

**1A（推荐）** 先逐项核重，只为缺失且能真实观测的行为补最小测试，缺接口直接记受阻。**1B** 仅做静态核重与 T013 记录，删去下篇新增测试及其运行步骤，所有未实测时序保留未知。两项均不授权生产接入。

## 下篇 · 实施工图

### 3. 现状与证据差异

以下路径相对 `Packages/MiniMateKit/`，E 指 `Sources/MMConversation/RealtimeTextConversationEngine.swift`，M 指 `Sources/MMMemory/`。

| 范围 | 可直接引用 | 仅需核实的差异 |
|---|---|---|
| T007 | E:3726–3759、3911–3957 接收转写、解析流式输出、分句入队。E:333 的测试钩子在 firstSentenceAt 之后、queue.enqueue 之前。现有 `Tests/MMConversationTests/RealtimeTextEngineTests.swift:835–854,1043–1109` 已测入队中断、转写覆盖与事件顺序。 | 无工具、无命令时，真实暴露的信号能否在首次可播前交接选择并抑制晚到。T005d 从已知请求开始，不能证明该交接。 |
| T008 | E:5702–5723 发出 turnFinished。仓库根 `App/MiniMate/AppComposition.swift:1007,1031,1078–1080,1149` 直接 enqueue，rolling 携 recorder，sessionEnded 提交后才调 final。M `TurnRecorder.swift:20–80` 串行写入，`MemoryMaintenance.swift:172–188` 先 flush 再读快照。现有 `Tests/MMMemoryTests/MemoryMaintenanceTests.swift:44–75,182,215` 已测整理、失败、去重和排队。 | 同一组合成事件在 enqueue 前暂留未决轮，rolling 与 final 实际各读到什么，普通事实与顺序能否保持。M3 的 final 信号无法逆转先前写入。 |
| T013 | T006 只引用已有基线和实时缺口。T009–T012e 全部后置，仅引用已有结论。 | 只判断隔离工程开发是否具备前置条件，模型能力与集成效果不作新结论。 |

### 4. 文件边界

- T007 仅在 `Tests/MMConversationTests/RealtimeTextEngineTests.swift` 追加必要用例，复用同文件私有 `makeEngine`（538）、受控会话、假时钟、假 TTS 和事件记录器。
- T008 仅在 `Tests/MMMemoryTests/MemoryMaintenanceTests.swift` 追加必要用例，复用该文件 7–28 行的 `ScriptedTextLLMProvider`、内存库及合成普通事实。需要时仅在测试文件内加私有记录器或闭包。
- T013 只在 `specs/014-treasure-box/research.md` 决策记录区补简表。不新增报告、协议、框架或公共接口，不改 App、生产代码、CLI、旧探针、历史证据、测试预期或任务状态。
- 不运行、回放、复刻或调参任何旧实验，不做模型调用、设备操作、人工盲评、检索矩阵或异步复核。保留 [K1–K5](../../specs/014-treasure-box/contracts/capabilities.md)、[C1](../../specs/014-treasure-box/contracts/conversation.md) 和 [S1.1](../../specs/014-treasure-box/contracts/storage.md) 的约束。

### 5. 接口与判定契约

**T007** 从 `ControlledRealtimeSession` 投递原始 `.userTranscript(_, isFinal:)` 与分片 `.textDelta`，走现有引擎。使用 `setSentenceEnqueueHookForTesting(_ hook: @escaping @Sendable () async -> Void) async` 只记录首次入队边界，禁止延长窗口。按同一事件序号记录可见 final、选择请求、入队和迟到事件。不得以注入端时间、事后指标或首音代替消费者观察。分开报告转写可见、意图成立、选择交接、播出权四个环节。

没有实际意图适配器、同轮归属、可观测交接或抢占权限时，到最后一个可观测边界即停。钩子本身不能取消入队。不得给定已确认意图、按题号或关键词返回意图、手调 select、阻塞分句等待 final 或伪造成功。尚不能测的迟到抑制列为集成缺口。

**T008** 在测试中以与 App 相同的 `@Sendable (ConversationRecordingEvent) -> Void` 转发到 `TurnRecorder.enqueue(_ event: ConversationRecordingEvent)`。使用真实 `flush() async throws`、`MemoryMaintenance.maintain(sessionID:kind:recorder:)` 和内存库。对照直接转发与写入前短暂扣留一个未决事件，先走 rolling，再按 sessionEnded 已提交的实际顺序走 final，检查库与本地替身实际收到的请求。

扣留只模拟时序，不能证明识别。不得向被测链路喂分类标签、以哨兵内容决定分流、把全部输入丢弃或先写后删。无真实分流信号时明确标记自动识别受阻。无法安全拆分的用户和助手内容一并隔离，普通内容不能伪造、乱序或丢失。对话恢复、归档、真实识别及其他未观察出口留集成验证。

### 6. 最小施工顺序

1. 从仓库根执行 `rg -n 'setSentenceEnqueueHookForTesting|onRecordingEvent|turnFinished|maintain[(]sessionID:|TreasurePolicyProbe' Packages/MiniMateKit/{Sources,Tests} App/MiniMate/AppComposition.swift`，对照 §3 与既有测试。逐个比输入、观测点、断言。等价则引用路径和用例名，跳过该项；不可观测则记录阻断点，继续独立项。
2. T007 仅补缺失的确定性验证，命名以 `phase1Handoff` 开头。运行 §7 第一条。观察到缺口就如实保留，不为转绿写假适配器。
3. T008 同样核重，缺失用例以 `phase1Isolation` 开头。运行 §7 第二条。未决轮无法与普通轮安全并存时记录冲突，不扩展生产实现。
4. T013 按 §8 写简表，核对每条结论有证据或明确未知，执行 §7 最后两条。

### 7. 确定性断言与门禁

| 差异场景 | 仅在接口可观测且未覆盖时断言 |
|---|---|
| 无工具 final 先到，流式正文跨分片成句 | 实际交接必须在首个入队边界前且恰一次，同轮只有一个播出所有者。只有 final 记录不能判交接成功。 |
| 首句先到、final 迟到或缺失 | 已交付路径不被后到候选替换，额外交接及补播均 0。不存在候选接入时，零调用不能证明抑制成立。 |
| 未决轮跨 rolling 与 final | 直接转发对照定位首次可见点，扣留期间真实库及两次请求中未决双方哨兵命中 0。普通轮 ID、顺序、事实与仅普通内容的基准一致。不得把替身固定返回值当作事实保留的唯一证据。 |

仅运行实际新增的用例，确认选中数与新增数一致。使用有序事件、可控时钟和屏障，不靠 sleep 或抢调度。只记录数值和原因码，断言失败也不打印正文。

```bash
swift test --package-path Packages/MiniMateKit --filter phase1Handoff
swift test --package-path Packages/MiniMateKit --filter phase1Isolation
git diff --check
git status --short
```

### 8. T013 产出与复审

逐项记录“已有证据 / 新观察 / 仍受阻 / 后续集成验证”，给出是否足以另议隔离工程开发及理由。写入前隔离与普通记忆兼容性无证据时不得判该路径可用。独立分支分开判定，不把测试通过升级成模型验收、首版放行或 T014 开工授权。实施后按 task-review-loop 独立复审闭环，最多五轮。用户明确验收后按仓库流程同步台账，未变更公共入口无需改地图。

### 9. 偏差止损

可微调测试内私有命名、断言组织和注释。需改表外文件、公共契约或旧断言，需放宽安全限制，或遇新环境阻断，立即停止相关改动并上报。发现等价证据直接引用，不再重复验证。

## 复审闭环记录（实施后由 task-review-loop 追加）

- 1A 已实施并验收。实施与独立只读复审均使用当前会话同模型的隔离子代理，Medium。标准档一轮，阻断项 0，未决异议 0，复审前后工作树与暂存区指纹一致。
- T007 引用现有测试并核对实际接口，无可观测的同轮选择交接，未新增或重复测试。T008 只新增 `phase1IsolationBeforeEnqueueAcrossRollingAndFinal`，实施方执行 `swift test --package-path Packages/MiniMateKit --filter phase1Isolation`，1/1 通过。复审核对断言与证据，未重复运行。
- `git diff --check` 通过。未调用模型服务、未执行历史实验、全包测试或真机验证。T013 结论见 [研究决策表](../../specs/014-treasure-box/research.md)。不放行生产或自动启动 T014。
