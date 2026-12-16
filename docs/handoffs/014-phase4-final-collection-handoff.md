# 014 Phase 4C · 从会话整理结果到收藏

- 状态：4C-1 包内实现及独立复审已完成，待用户验收。4C-2 真机接入待拍板。
- 分工：主会话设计，隔离实施，独立复审。涉及 004 事务及新增作品的权限。
- Git 基线：feature/014-memory-refactor @ 20bee5f，工作树干净。Swift 6.4，SwiftData，Swift Testing。
- 范围：用户要求继续 Phase 4 重构，暂缓端侧 AI。只做不改变现有 App 数据路径的部分，使用合成会话和注入的离线替身。验收前不勾任务、不提交、推送或改台账。
- 红线：不访问真实对话、用户配置的其他厂商信息（含名称）、密钥及录音，不发起实际网络调用，不记录正文，不引依赖。

## 上篇
### 1. 目标和证据

按 [T026–T029](../../specs/014-treasure-box/tasks.md)、[现行决策](../../specs/014-treasure-box/contracts/capabilities.md#现行架构决策)继续。已有关联测试从人工给出的确认值开始，未验证 final 回包如何驱动真实存储。旧入口中 ShareDraft.complete 和 TreasureTextExtractor.locate 会在模型前后解释话语，不能成为新路径的兜底。M3 只证明了发现线索的价值，无法证明二次发送安全。

### 2. 边界与待决策项

本次完成包内 4C-1。模型提供作品判断和原话引用，宿主核对时机、逐轮授权、限制和事务。普通会话不变。新链路采用已有 K2 inline 分支作为无额外发送的可验证实现，保留独立提取替换点。历史 M1/M2 的质量风险仍然有效，合成成功不能证明线上可用。

后续 4C-2 需单独确认。推荐仅在 Debug 验收库、明确授权的本次合成会话试用，保持普通库关闭。需说明原话是否进入 004、rolling、恢复，经历摘要是否可随 012 备份，单删、明确遗忘如何区分。未确认前不改 App 或数据去向。

## 下篇
### 3. 入口与陷阱

以下源路径相对 Packages/MiniMateKit/Sources。MMMemory/MemoryMaintenance.swift:56、128、172–229 共享 FIFO，恢复和主动 final 均会经过 maintain。MMMemory/MemoryStore.swift:232 的 commitMemory 返回 committed，幂等或失败不能触发。MMCore/Treasure/TreasureDiscovery.swift:50 按宿主白名单和版本选择。MMCore/Treasure/TreasureCapabilities.swift:522、905、921 有 K2 守卫与证据校验。MMMemory/MemoryStore+Treasure.swift:278、362、406 的旧身份比较和修改推断需与新路径分离。App/MiniMate/AppComposition.swift:1632 尚未注入。MMConversation/Treasure/TreasureCollectionCoordinator.swift:58、TreasureTextExtractor.swift:111、156 属于旧路径，不用其规则给新信号授权。

### 4. 文件及不做清单

| 路径 | 边界 |
|---|---|
| MMMemory/MemoryMaintenance.swift、MMMemory/TreasureFinalCollection.swift（新增） | 显式选择当次 final、响应扩展、一次消费与事务协调。默认行为保持。 |
| MMCore/Treasure/TreasureDiscovery.swift、TreasureCapabilities.swift、TreasureListeningTypes.swift | 按需复用或最小扩充批次、权限与来源引用。保持已有调用兼容。 |
| MMMemory/MemoryStore+Treasure.swift、TreasureMemoryLinks.swift | 新路径仅精确身份和权限收紧，不按措辞修改已有作品。合格时复用原关联，不伪造普通锚点。 |
| MMMemory/MemoryStore.swift | 仅对新路径在实际保存前增加一次可选事务校验，原调用保持不变。 |
| Packages/MiniMateKit/Tests/MMMemoryTests/TreasureFinalCollectionTests.swift（新增）及相关包内新增用例 | 注入 provider、临时库、时钟，覆盖实际维护与存储。 |
| specs/014-treasure-box 下 contracts/capabilities.md、contracts/storage.md、plan.md、tasks.md、quickstart.md、research.md，按需 spec.md、data-model.md | 对齐 4C-1 行为、迁移与限制，保留旧任务、历史结果。 |

不接 App、端侧 AI、真实在线提取、跨会话播出或历史重扫。不更改普通存储格式、备份、留存、删除范围、既有测试断言、历史执行单和实验。不得为演示在普通记忆中新增放入隔离原文。

### 5. 接口与行为

1. 提供仅在包内由宿主显式附加到新鲜 final 的能力。使用可撤回的当次会话、批次、代次、策略和库版本以及获准用户终稿白名单。只绑定此次明确请求，不共享给恢复、rolling、并发合并的其他请求、失败重试的旧响应或已提交的重复 final。默认 004 调用、请求、返回、取消、重连与重试保持。不得为产生信号追加已隔离原话或查询旧会话。合成测试中可用本来就获准参与该次整理的用户轮。
2. 给显式 opt-in 的 final 提供严格响应 schema 和指令，原 summary、facts、obsolete 之外增加可拒绝的分享建议，仅引用编号、结构化用途及证据。模型判断完整性、类别、用户来源、风险、限制、拒绝和撤回。不得要求猜测原创。题面、答案、可选提示需能映射到真实用户片段。优先直接使用编号选取原话，允许拒绝无法精确映射的混合轮。不要输出/解析自由文本标签。无需手写任何中文模板去推断含义。M3 布尔值本身无权收录。
3. 仅当 004 有效 final 实际提交后，消费同一回包且仍有效的建议。即使分享字段缺失、损坏或写库失败，普通整理可独立完成，不能重试第二次发原话来补收藏。旧 provider、非选择参与的 final、rolling 和恢复不请求、不处理此字段。只传既有 004 输入，不向专项提取再发送正文。提案结构、风险及来源不明时零收藏。只接受来源可验证的用户终稿，排除助手、错会话、未完成、打断、重复错序及禁止用途。编号从请求快照映射，不能信任模型传入的 UUID。模型建议不能扩大宿主授权。
4. 复用 TreasureDiscovery 和 TreasurePolicyHost.evaluateCollection 的 inline、评估与当前守卫。得到唯一有效草案才在主线程复核并提交，复用真实 MemoryStore 事务、库版本、停用与幂等。不得直接把模型结果当成 SaveRequest，不能用伪造回执、任意裸 ID 或绕过守卫代替原授权。新路径精确去重不得执行 TreasureWorkPrefix、关键词撤回、更正或语义身份匹配，不覆盖现有内容或放宽用户限制。与旧路径共存时不得复活已禁内容。拒绝与失效返回可区分的阶段，日志无正文。
5. 每次异步后复核取消、截止、版本、授权及来源。启用、清空与撤回可使进行中操作作废。普通提交与专项写入分别原子，专项失败不得回滚已提交的普通结果。合成用同一真实调用触达 MemoryMaintenance、K2、MemoryStore，避免用测试手工拼装提交结果。若无受信普通锚点，不建边。处理时机和信号提供方可替换，不依赖模型名。

### 6. 实施顺序

先写现行契约及测试，验证失败，再完成回包与当次 final 接口、选择与入库、回归和检查。状态范围可用嵌套值、闭包和现有接口实现，避免平行复制整套维护或录音协调器。

### 7. 确定性验证

| 输入 | 断言 |
|---|---|
| 两轮鸡蛋笑话、中间有助手猜测，换成不含常见标志的改述 | 每次只发原 004 请求一次，采用合成结构化信号，普通摘要提交且仅用户原话按顺序保存，零额外提取。 |
| 普通聊天、无信号、显式否定、不完整、撤回、风险、越界编号或错误字段 | 普通结果保持，作品零写入，不能借词表补判。 |
| 错会话、迟到、并发等待、取消、库版本切换、重复 final、rolling、恢复、写入失败 | 无越权、无二次发送、无旧结果复活、已提交摘要不受影响。 |
| 重复、同名与停用、更正字样、仅点名 | 不擅改、不扩权，原文能精确追溯。 |
| 保存前撤回或超时、普通事实含额外字段 | 不创建作品、不收紧已有作品、不推进库版本，已提交的普通整理结果不回滚。 |

运行 bash scripts/agent-check.sh test --filter 'TreasureFinalCollectionTests|MemoryMaintenanceTests|TreasureDiscoveryTests|TreasureMemoryLinksTests'、bash scripts/agent-check.sh test、bash scripts/agent-check.sh build-ios 和同入口 --configuration Release。Swift 编译覆盖类型检查，无单独 lint。复核 git diff --check、链接、任务行及历史结果。长输出按 AGENTS 约定处理。

### 8. 附加产出

验收后再更新地图和台账，标清新入口的适用范围、隐私处理、与原 4B 的差异及未决的真机接入。

### 9. 止损

不得改变现有 App、扩大数据处理、放宽安全检查或挪用原有断言。接口私有命名可按实际调整。与现有守卫冲突或需新增持久化时立即报告证据。

## 复审闭环记录

2026-12-15，标准档，隔离实施，独立只读复审两轮。每轮复审前后的树、状态和真实暂存差异均一致。

- 第一轮发现实际保存前仍有撤回窗口，普通事实的未知字段也未阻断收藏。补充整轮大写提示校验。3 项回归修复前出现 28 个失败断言，修复后全部通过。保存前按事务内预期版本重验，失效仅回滚收藏事务，完整回包校验只作用于收藏。
- 第二轮通过。第 7 节定向 44 项、全量 1230 项通过，新套件 12 项，无跳过或已知问题。Debug、Release 模拟器编译通过，警告来自既有 AvatarScreen 不可达分支和 AppIntents 元数据。复审独立核对源码与实测日志。
- P01 两句原话使用合成回包通过。一次整理请求，零专项重发。只覆盖编号可精确映射的整轮，不证明实际模型质量、口语控制、纯分享的普通记忆关联或真机验收。当前 App 仍走 4B。
- 接入注意：`current()` 提供当次授权快照。事务内库版本前进一步由存储层核对，不得用这个未提交的新版本重建授权。宿主还需从实时引擎带出逐轮终稿证据，不能凭已落库的 RecordedTurn 推断。

### 下一步待确认

建议只在 Debug 验收库明确授权后的新会话试用合成对话。接入前须说明哪些原话会随 004 进入整理与恢复、哪些摘要会进入 012 备份，以及删除作品后是否保留不含正文的共同经历。普通库保持原边界。若获准，先对照普通路径和验收路径验证纯分享、混合对话、撤回与停用，再更新 P01–P12。新入口的 P01 应在会话结束并整理成功后核对库记录与来源，不能再以专项请求计数增加为成功条件。
