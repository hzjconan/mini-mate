# 014 Phase 6 · T035-P 个人版日常接梗执行单

- 本单为首轮实施后补记，个人版已收口。后续提取、标记位置与提示词以[单件派生](014-phase6-treasure-derived-handoff.md)和[D 版真机验收](014-phase6-treasure-gag-position-handoff.md#个人版验收)为准。百宝箱和在线收藏现已固定开启，忽略旧开关值。
- 分工为自动升级的隔离实施，主会话设计，独立实施与只读复审。
- 基线为 main @ 8bb16c7。文字匹配修正前的工作树为 e316b7b，包含先前未提交的个人版改动。
- 已拍板的核心是自然单回复、最多 50 条、独立软冷却、由模型判断语义。用户允许漏接和偶尔重复，不能因接梗丢失正常回复。
- 遵守项目宪章和[现行架构决策](../../specs/014-treasure-box/contracts/capabilities.md#现行架构决策)。不读私人配置、真实收藏或录音，不补传历史，不为梗点新增模型请求。验收确认前不勾任务、不改台账、不提交或推送。

## 上篇

### 1. 范围与证据

[T035-P](../../specs/014-treasure-box/tasks.md#个人版日常接梗) 独立于正式 T035 的依赖验收。本次只覆盖日常接梗。主动邀请、通用偏好评分、个性化创作和正式 R8 仍保留。

[实验记录](../../specs/014-treasure-box/research.md#个人版日常接梗)涉及合成作品提炼和实时语音小样。模型会改写，也会漏标、迟标和误标。由此允许软冷却偶有误差，禁止凭标签单独改变真实权限。实验未覆盖合入生产整理后的提炼质量或真实用户的态度反馈。

### 2. 决议与偏差

- **已确认**　新收藏中允许自动使用的笑话、脑筋急转弯可直接参与。无重复引用门槛。模型按聊天语境选择、自然改写或放弃，用户可以继续玩同一个梗。
- **已纠正**　原实现以整句包含、字符归一化和短梗最少字数二次判断接梗。删除这些判断，不以字面重合补全或否决模型的语义判断。原作入库的逐字引用校验保留，它只验证来源。
- **1A（当前实现）**　不喜欢对应「仅点名时讲」，明确要求停用对应「停用」。新反馈标签只触发作品详情页建议，用户操作后生效。误标不会直接改权，代价是需要手动确认。既有明确语音控制仍走原控制器。
- **备选 1B**　实现最初讨论的口头反馈自动收紧。需另验误标、转述、歧义、撤权和误改恢复，并按宪章 III 建立可靠授权依据。当前未开启此行为。

## 下篇

### 3. 现状锚点

以下源码路径相对 `Packages/MiniMateKit/Sources/`。编号只在生成该轮指令的快照内有意义。刷新会洗牌，不得用新清单反查旧编号。连接后异步更新，最早一轮可能还没有梗点。

### 4. 文件与边界

| 位置 | 改动 |
| --- | --- |
| MMCore/Treasure 下的 TreasureCapabilities、TreasureTypes、TreasureGag | 可空字段、格式与可用性校验 |
| MMMemory 下的 TreasureIndependent、TreasureFinalBridge、MemoryStore、MemoryStore+Treasure、Models/TreasureModels | 同请求提炼、存储、提交通知、许可与冷却 |
| MMConversation 下的 TagParser、RealtimeTextConversationEngine、OfflineConversationEngine | 流式标记、连接、送播、记忆与撤权 |
| MMConversation/Treasure 下的 TreasureGagDeck、TreasurePlaybackDependencies、TreasureControlCoordinator | 抽样、编号映射、回调和控制失败抑制 |
| App/MiniMate 下的 AppComposition、Screens/Settings/TreasureBoxView | 开关、服务、作品校验与建议展示 |

### 5. 接口与行为（首轮实现记录）

1. `TreasureIndependent.swift:67` 在现有独立提取中要求可空 `gag`。建议 20 字，最多 30 字。缺失或非法只舍弃梗点。旧库字段为空，作品修订清空梗点和使用时间。
2. `TreasureGagDeck.swift` 先按双开关、服务许可、来源、版本、用途、停用与冷却过滤，按作品 ID 去重，均匀洗牌后取前 50 条。新梗立即可用，距上次登记满 7×24 小时可再入选。整作重温独立。
3. `RealtimeTextConversationEngine.swift` 的 `refreshTreasureGags` 在连接和新增收藏后更新。挑战等待不注入，收紧权限撤旧连接。更新故障在当前生命周期停止继续注入，保住进行中的普通回复。可能接梗的普通直答开始送播时退役旧隐式控制对象，明确标题控制保留。
4. `TagParser` 收到单一合法前置标记（如 `<gag:G01>`）后，`TreasureGagDeck.key(for:)` 按当轮范围映射到作品 ID 和版本。普通记忆排除该轮助手文字。无标、迟标、冲突或越界不靠文本猜测，沿用既有记忆隔离。漏标的梗可能进入普通记忆。
5. `finishGag` 核对发声、轮次、有效终稿与许可后登记冷却。紧邻下一轮可用 `<gagFeedback:dislike>` 或 `<gagFeedback:disable>` 表达反馈。歧义连接、过期对象、失效许可不建立建议。建议本身不写权限。

### 6. 修复顺序

在真实引擎测试中先复现「改写后反馈丢失」和「无标原句被隔离」，再将普通记忆与反馈的文字匹配统一换成快照编号映射。维持原有送播、控制和权限测试，最后核对文档和构建。

### 7. 测试矩阵与门禁

| 用例 | 输入与预期 |
| --- | --- |
| MMMemoryTests/TreasureFinalCollectionTests.gagOptionalProposal | 合格梗点随原作保存，无效梗点为空，作品仍在 |
| MMConversationTests/TreasureGagTests | 同文不同 ID 按编号分别找到作品。缺失、0、越界编号无对象。满七天可用，冷却中不抽取 |
| MMConversationTests/TreasurePlaybackEngineTests.gagLiveReply | 有效编号下「鸡蛋听了会笑裂」与「别给鸡蛋讲笑话，小心它裂开」均可关联。无标原句不关联。正常发声，实际权限不变 |
| gagBoundaries、gagFailedScopeWriteSuppresses | 覆盖改写、指令更新、打断、终稿歧义、控制确认与写入失败，禁止误改旧作 |

以下命令从仓库根目录执行。

```bash
bash scripts/agent-check.sh test --filter 'gagLiveReply|gagBoundaries|TreasureGagTests'
bash scripts/agent-check.sh test
bash scripts/agent-check.sh build-ios
bash scripts/agent-check.sh build-ios --configuration Release
git diff --check
```

### 8. 文档与真机复核

对齐 014 的 spec、plan、tasks、data-model、research、contracts/capabilities、[对话契约](../../specs/014-treasure-box/contracts/conversation.md#个人版日常接梗)和[真机步骤](../../specs/014-treasure-box/quickstart.md#个人版日常接梗)。验收确认后再更新地图和台账。

### 9. 止损条件

若接梗导致普通回复中断、撤权后仍注入、挑战泄底或误改权限，暂停对应路径并保留合成复现证据。禁止用端侧语义启发式补救。新增真实模型实测单独授权。

## 复审闭环记录

初版经三轮独立复审，修复重连循环、授权不一致、控制确认被打断、歧义反馈及旧作误停用。用户随后指出逐字匹配与架构冲突，本次按第 6 节重新验证，前次结论不覆盖该修正。

纠偏增量通过一轮标准档独立只读复审。定向回归先复现两类错误，修正后 7 项通过。全量 1,369 项通过，包含 13 个边界场景，无跳过或已知失败。模拟器 Debug 和 Release 构建成功，仅见既有 AvatarScreen 和 AppIntents 提示。复审员核查测试和构建日志，未独立重跑。最终个人版保留 1A，负反馈准确性未单独实测。
