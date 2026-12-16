# 014 Phase 5 · 普通点播随机重温执行单

- 状态：2026-12-16 用户验收通过（T030、T031 基础抽样、重听修订校验）
- 任务分工：用户指定主会话实施与返工，验收前独立只读复审。
- Git 基线：main @ 9006ca4，起步工作树干净。Swift 6.2，Swift Testing。
- 拍板决议摘要：用户确认 1A + 2A，主会话完成 T030、T031 普通抽样和重听修订校验，维持 App 默认能力。
- 红线：设计只写本单。仅合成数据、假时钟、本地内存库与替身，不读取用户配置的其他模型厂商信息或密钥，不外发、不改 App 默认能力、不增加端侧语义判断。验收确认前不提交、推送、勾任务或改台账及地图。

## 上篇

### 1. 目标与依据

按 [Phase 5](../../specs/014-treasure-box/tasks.md#phase-5--us3-重温与挑战fr-0709依赖-t013先用合成快照启用前核-r7) 从 T030 开始。T013、T019 已验收，T028a、T029a 不阻塞基础抽样。目标是让一次有同轮模型信号的普通点播，在合成库存里经过真实宿主选中可用的旧笑话并只播一次。用同一条链路证明过期、停用、近期来源不会被选中。

遵守[宪章 III、V](../../.specify/memory/constitution.md)、[现行决策与 K3](../../specs/014-treasure-box/contracts/capabilities.md)、[C1、C2](../../specs/014-treasure-box/contracts/conversation.md#c2-选择与查重) 和 [Q0](../../specs/014-treasure-box/quickstart.md#q0--单测与构建)。[证据索引](../../specs/014-treasure-box/research.md#按问题查证据)中的 T005d 只证明探针行为。此次无新增模型依赖，合成信号不能证明真实路由准确率或自动入库质量。

### 2. 待拍板

- **1A（推荐）** 一起交付 T030 与 T031 的普通抽样部分。先跑红，再写可注入选择器并经引擎验证，保留 App 现状。**1B** 只做 T030 宿主现状和接口测试，暂存未满足的抽样需求，§4–7 去掉选择器实现、投影变更、引擎抽样集成和相应通过结论，后续另做 T031。
- **2A（推荐）** “再讲一遍”只重播刚刚完整播过的修订。若已纠正，告知该版已变更，不自动读新版。**2B** 本轮只测未变更、停用与删除，§4–7 去掉修订变化的引擎修复和回归，保留已知风险待单独处理。

## 下篇

### 3. 现状与陷阱

以下路径相对 `Packages/MiniMateKit/`，E 代表 `Sources/MMConversation/RealtimeTextConversationEngine.swift`，H 代表 `Sources/MMCore/Treasure/TreasureCapabilities.swift`。

- 仓根 `App/MiniMate/AppComposition.swift:617–623` 使用独立提取和默认播放能力。入库版本见 `Sources/MMMemory/TreasureFinalBridge.swift:61–65`，为 `final-c2-x-v1-40`。H:324–341 默认 `phase2-baseline-v1` 且恒选新作。`Sources/MMCore/Treasure/TreasureTypes.swift:220–229` 自动池要求有效来源及策略版本相等。不能去掉校验或给历史作品补版本。
- H:773–909、1011–1067、1089–1099、1146–1179 先过滤再投影，按 ID 与修订验证提议，在表达和播前重读。空池会短路。H:201–230 只投影展示层级，`TreasureTypes.swift:213–218` 的珍视、共同引用可能遮住明确喜欢标记。H:294–305 提供独立样本，默认均为 0。
- E:7228–7350 将上次同类使用旧作转为强制换新，过滤本地抑制，只有 replay 进入库存播报。E:7731、7814 保存首音和完成记录。`Sources/MMConversation/Treasure/TreasureRecentHistory.swift:69–129` 的旧测试策略未按桶选取，保留现有调用。
- E:7386–7459 重听查当前作品时遗漏已播修订。`Sources/MMMemory/MemoryStore+Treasure.swift:491–515、750–783` 纠正递增作品修订，权限变更只推进库版本。不能把无关库操作视作换版。

### 4. 改动范围

| 文件 | 动作 |
| --- | --- |
| `Tests/MMConversationTests/TreasureRecallSamplingTests.swift` | 新增合成快照、采样、宿主权限及检查点矩阵 |
| `Tests/MMConversationTests/TreasurePlaybackEngineTests.swift` | 复用 :277、357、1797、1913、3966 的测试设施，新增引擎回归。种子函数增加默认仍为 phase3-v1 的评估版本参数 |
| H | 候选增加明确喜欢标记，投影原值，保留其他选择器及默认值 |
| `Sources/MMConversation/Treasure/TreasureRecallSampler.swift` | 新增包内无状态 C2 普通抽样策略 |
| E | 仅修正已完成库存重听的修订复核和变更提示 |

不改持久化、App、路由、探针、旧测试预期或依赖。不接 T034 反馈写入，不处理 P02。不做按线索或来源找回、用户分享列表、改编生成、猜谜、T033 真机验收。R9 未通过，T030a/b 和检索注入保持待办。实际启用前复核 R7，T033 另需 T029a 等依赖。不得用这里的合成结果宣称 SC-3、Q3 或 W3 通过。

### 5. 接口与行为

1. H 的 `TreasureSelectableCandidate` 增加 `isUserLiked: Bool`，初始化器末参默认 false。仅从获准作品投影同名值，不附正文、标题、谜底、摘要或用户记录。保持 `TreasureCapabilities.select` 签名、检查点和调用计数。
2. `TreasureRecallSampler.select(_ input: TreasureSelectInput, recallBias: Int = 0) -> TreasureSelectionProposal` 用闭包注入已有 select。偏移由测试显式传入并限幅 −10…10，不猜测偏好键，不读写偏好。仅处理 ordinary，其余返回 noMatch。强制换新、同类最近首音为旧来源、非法桶或无合格项均返回 fresh。
3. 桶 0…99，低于 80−d 为新作，余下至 94 为复述，95…99 为改编。仅从宿主允许键中的同类 automatic 候选选择，改编先限 allowAdaptation。缺池归新作，不转桶、不重抽。改编仅在合成授权快照下验证提议和宿主决策，实际播放仍关闭。
4. 池内按 max(createdAt, lastUsedAt ?? createdAt) 升序，同刻按 UUID 字符串升序取前五。明确喜欢权重 2，其余 1。独立非负 selectionSample 对总权重取余，按累计权重区间命中，负数回新作，不对 Int.min 求绝对值。测试遍历完整权重周期。未来装配使用独立均匀样本，可取 0..<2520（1…10 的公倍数），本次不接生产随机源。
5. E 重听先保留现有撤回、抑制和证据复核。命中可用作品仍须 revision 等于已播记录才可保留并送正文。不同则只说“刚才那版已经改过啦。”，不创建库存播放保留、不送任一版正文、不登记新交付。已停用或缺失沿用原拒绝路径，不泄露是否改版。新作重听不变。

### 6. 实施顺序

先用 Swift Testing 在真实 `TreasurePolicyHost.evaluateRecall` 上验证已有约束。用旧策略作行为对照或最小恒新作占位跑出桶和加权断言失败，保留命令及失败证据，不能仅凭编译错误判红。实现投影和选择器后按相同断言转绿。接着用引擎验证单播，并先复现同 ID 改版误播再修 E。每步按 §7 运行相关过滤测试。

### 7. 确定性断言与门禁

| 用例 | 输入与必须观察的结果 |
| --- | --- |
| 桶 | 重置同一状态，三池齐备逐个断言 0…99 的结果和键。d=0、+10、−10 分别得新作/复述/改编 80/15/5、70/25/5、90/5/5，覆盖 ±5、越界限幅、79/80、94/95、99 及非法值 |
| 缺池 | 关闭改编或原创无本次许可，d=0 得 85/15/0。空库、全过滤、关开关、forceFresh 均回新作，零次 select 和取样。正常调用两种样本各取一次 |
| 权重 | 乱序六条、时间并列、喜欢且珍视、仅共同引用，断言排序前五、逐票对应 ID、喜欢两票、第六条零票。仅第六条可改编时改编桶可选中。非法独立样本安全处理 |
| 冷却与窗口 | 来源会话不同，收藏或最近使用距今 1,209,599 秒排除，1,209,600 秒可用。乱序同类最近两次含首音后打断、多来源及新作空格，排除主 ID 和所有引用，移到第三格恢复。异类不占格。最新同类旧作且另有可用作品时仍强制新作 |
| 权限与替换 | 保留一条合法诱饵，逐个混入 explicitOnly、disabled、异类、缺来源、策略过期、冷却、近期作品。断言允许键和投影不含禁项。替身确实被调用一次，强返过滤键、已删键、错修订或未授权改编 → rejectedUnauthorizedProposal 为 true、普通回 fresh、无表达或播放检查。按 ID 点名 explicitOnly 可越冷却与近期，禁用或缺失回 noMatch |
| 在途失效 | 选中后分别在 beforeExpression、beforePlay 撤权、改修订、换库版本或代次、关开关、撤销原创改编许可 → discarded，断言检查点顺序和无补选。任务取消后迟到不得再播 |
| 引擎 | 内存库与独立提取模式，合成同轮终稿和标签，无工具。版本均为 final-c2-x-v1-40，桶 80，唯一合规笑话仅播一次，直答零泄漏，首音记录来源与修订，完成后 completed=true。只换播放版本为 phase2-baseline-v1 时零次选择，只播新作。无模型信号不进选择，连续同类普通点播不连播旧作 |
| 重听 | 完整交付后同版可立即重听，停用、删除或本地抑制不播旧作。同 ID 改正文并递增修订，断言本轮 TTS 仅含变更提示、交付数不增。验证新作重听和未完成不入缓存的既有回归 |

从仓根运行，保留每项真实退出码与首尾测试计数，检查新用例实际执行、警告、跳过和预期失败。长输出按 AGENTS.md 管理，完成复审追溯后清理本轮日志。

```bash
bash scripts/agent-check.sh test --filter TreasureRecallSamplingTests
bash scripts/agent-check.sh test --filter 'TreasurePlaybackEngineTests|TreasureControlTests|TreasureRouterAndHistoryTests'
bash scripts/agent-check.sh test
bash scripts/agent-check.sh build-ios
bash scripts/agent-check.sh build-ios --configuration Release
git diff --check
git rev-parse --verify HEAD
git -c core.quotePath=false status --porcelain -uall
git diff --stat
```

### 8. 交付记录

区分合成测试、未启用分支和真实验收缺口。验收后按需更新地图中的选择器入口和台账，T031 只记录基础抽样进展。

### 9. 偏差止损

允许局部私有辅助函数与格式调整。涉及越界文件、既有断言变更、放宽权限、模型调用、新依赖或环境阻断时保留证据上报。

## 复审闭环记录

2026-12-16，主会话实施与返工，独立只读审查员按标准档复审，两轮审前与审后指纹均一致。

- §7 抽样专项在恒新作占位下退出 1，记录 216 个断言失败。接入选择器后同一命令退出 0，9/9 通过。
- `bash scripts/agent-check.sh test --filter 'TreasurePlaybackEngineTests.phase5'` 修复前退出 1。phase5RepeatStoredRevision 的 corrected 场景读出新版“企鹅滑冰。”，交付数从 1 增至 2。修复后同一命令退出 0，2/2 通过，覆盖普通点播 3 组、重听 4 组参数。换版只给提示，交付数保持 1。
- 首轮发现排序样本的 ID 顺序恰好与时间顺序相同。主会话调整夹具，第二轮独立确认只按 ID 或忽略最近使用时间都会触发断言，零遗留阻断。
- 最终双方均重跑 §7 门禁，抽样 9/9、相关回归 71/71、全包 10 批共 1,272/1,272，零跳过、零已知问题。模拟器 Debug、Release 均成功。警告来自 AppIntents 元数据处理和 Release 的 AvatarScreen 不可达代码。Git 差异检查通过。
- 仅在合成快照和内存库中注入，未改 App 默认选择器。T031 仅交付普通抽样部分，未做真实自动入库后跨会话随机重温、检索或挑战验收。
