# 014 Phase 5A 补充 · 短故事点播信号与对话调试面板

- 状态：2026-12-16 用户确认个人版 5A 验收通过。完整 R1、R7 与 T033 仍待验收。
- 分工：沿用 US3 用户指定主会话实施与返工，独立只读复审。
- 基线：main @ 758abf9，有未提交的 [5A](014-phase5a-treasure-device-handoff.md) 改动。代码与上一轮审查树 f5f80a4 一致，保留已有改动和复审记录。
- 拍板决议摘要：用户选择 1A，并在确认回归后要求一并修复实际转写查看。Debug 第 8 条使用“故事”，加入“给我讲个故事”。当前会话本机可查看转写和模型返回，区分有效转写、解析出的点播标签和实际选播结果。
- 红线：仅个人 Debug 做提示对照和本机查看。开发核验禁止读取真实配置、其他模型厂商信息、密钥或日常对话。除用户在当前会话面板查看外，通用诊断、上次会话、日志、导出不得带原文或标识符。不从库中取回内容。不增加请求、不绕过播放权限、不以转写直接接管、不增加本地语义规则。验收前不勾任务、改台账或提交推送。

## 上篇

### 1. 真机反馈与核查结论

本次截图确认实际模式是优先复述，显示“未收到点播信号”。[报告](../../Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureRecallSampler.swift) 的该分支表示引擎收到有效终稿，未观察到进入点播处理的标签或工具信号。本轮没走到抽样。该结果不能证明模型原始输出中一定没有标记，亦不能用来判定库存是否合格。

首张面板截图显示零轮次、零样本。设置页隐藏入口会启动新会话。用户复测从形象页右下角滑杆进入，面板保留一轮，但转写、助手文字和命令均为空。已核实查看转写的能力发生回归。842cd55 与 Phase 3 的 862ab08 将 debugRecords 直接投影。Phase 4 的 d656fda 改为只要装配了倾听回调就清空投影中的转写、助手文字、模型原文、标签警告和命令列表。e55a9ca 的日常 Debug 走该路径，5A 将该桥接入个人 Release。面板旧有的空串回退显示“未转写轮次”，不能证明识别失败。

### 2. 已拍板的范围

**1A** 同时验证明确点播时必须先发标记的 Debug 提示，恢复当前会话的实际识别文字和模型返回。上次非空会话只留脱敏标记结果。

## 下篇

### 3. 现状锚点

App 路径相对 `App/MiniMate/`，包路径相对 `Packages/MiniMateKit/`。

- `AppComposition.swift:1223、1367、1394、1589` 在初连、刷新、恢复时追加第 8 条。`Sources/MMConversation/Treasure/TreasureInstructions.swift:6–11` 只要求“才可”附带标记，未规定明确点播必须发出。遵循 [C1](../../specs/014-treasure-box/contracts/conversation.md#c1-路由与播放所有权) 和[宪章 III](../../.specify/memory/constitution.md#iii-度量先于假设)，现有个人版提示作对照。新提示只在 Debug 试用，不能用替身证明模型遵循率。
- `Screens/AvatarScreen.swift:1210–1227、1559、3054–3073`、`Screens/SettingsView.swift:109–136` 分别负责停会话、替换快照和两个入口。`Screens/Debug/ConversationDebugPanel.swift:685–722` 仅展示当前快照。设置页重建行为早于 5A。
- `Sources/MMConversation/RealtimeTextConversationEngine.swift:3877、4053、6134–6146、7079、7094` 解析标签、脱敏及派发。继续保留 d656fda 的保护，不从调试文本倒推信号。`AppComposition.swift:1545` 每次重新构建引擎都会替换报告。

### 4–6. 改动、契约与施工顺序

1. 先在 `Tests/MMConversationTests/TreasurePlaybackEngineTests.swift`、`TreasureRecallSamplingTests.swift` 写失败回归。只用合成故事和假会话。
2. 在 TreasureInstructions 提供 Debug 专用第 8 条，明确普通点播四类作品必须在用户情绪标签后、助手正文前输出一次精确的 `<cmd:treasure>`，仍完整生成备用回答。用点播与用户正在分享的例子区分正反场景，不把点名找回、自由原创或普通闲聊扩入抽样。AppComposition 仅在日常 Debug 试用替换原第 8 条，沿用原注入点，不能叠加冲突指令。Release 保持现状。
3. 在实时引擎解析到真实命令时单独标记，在 TreasureRecallSampler 的 Debug 报告中区分已解析点播标记、工具信号和实际抽样阶段。只保留有限状态、类别和计数。AppComposition 轮换报告时仅保存上一份非空报告的脱敏快照，空会话不覆盖，有界内存、无落盘、无导出。总开关关闭或清空后清理，旧会话不得回填已清理信息。
4. 在 ConversationDebugPanel 的最近轮次区域区分本会话与上次有记录的会话，明确标记是否收到，说明当前零轮次及受保护字段。保留原始当前会话计数与指标，不复用旧数据冒充本轮。更新 [quickstart](../../specs/014-treasure-box/quickstart.md#5a-短故事复测)、[C1](../../specs/014-treasure-box/contracts/conversation.md#c1-路由与播放所有权) 及 [research](../../specs/014-treasure-box/research.md#按问题查证据)。
5. 在 MMConversation 增加仅 Debug 的当前会话本机预览，通过 TreasurePlaybackDependencies 和 AppComposition 注入，按轮次覆盖转写快照、拼接模型分片。沿用引擎最近轮次上限；结束会话或清空时释放。与脱敏报告和通用诊断完全分离。同步 S1 的本机预览边界。

### 7–9. 验证与止损

| 场景 | 预期 |
| --- | --- |
| 普通点播与用户自讲 | 初连、重连提示只含一份对应规则，全局关闭不追加，Release 仍用旧提示。合成测试只核对组装和宿主 |
| 同轮终稿与点播标记 | 有效标记、跨分片、迟到、仅工具、缺终稿、无标记分别显示实际状态。缺信号保持直答，迟到不抢播。收到标记不代表已抽中或已播出 |
| 两个入口与撤回 | 滑杆入口展开当前轮可见实际转写和模型原文；设置页启动空会话时分开展示上一非空会话的脱敏结果。停止后无原文，关闭和清空后无历史回显，Release 无此功能 |
| 真机复测 | 保持相同档位和库存，分别测普通短故事点播、用户分享、否定。记录是否收到信号及第一处中断。漏标、误触和迟到分别报告，未测不得认定 R1、W3 通过 |

按 AGENTS.md 运行 `bash scripts/agent-check.sh test --filter 'Treasure|MemoryMaintenanceTests'`、全包 `test`、`build-ios` 和 `build-ios --configuration Release`。核对实际产物、测试收集数、跳过、预期失败和警告，检查 git diff --check、HEAD 与工作树。触及新的用户数据、模型调用、权限放宽或新增依赖时停报。

## 复审闭环记录

- 主会话实现并返工，独立审查员按标准档复审。两轮工作区与暂存区指纹均匹配。保留原 5A 改动，未提前验收或提交。
- 合成回放 `bash scripts/agent-check.sh test --filter 'phase5aCurrentTurn|phase5aLocalTurn|phase5aDebugStory'` 先失败 24 项断言，接入本机预览、标记报告和新版提示后同一命令 3/3 通过。工具和标签各两种顺序与两种空终稿共八组另验通过。
- 首轮发现停止时仍会显示“已转写 · 展开查看”或“未转写轮次”。`bash scripts/agent-check.sh test --filter phase5aStoppedTurnDoesNotMasqueradeAsMissingTranscript` 提取原判定后先失败三项，统一标题和详情的显示条件后原断言通过。第二轮无遗留阻断。
- 双方终版专项 299/299、全包 1,283/1,283，无跳过或已知问题。Debug 和 Release 模拟器均编译通过，仅有 AppIntents 和 AvatarScreen 既有警告。仅 Debug 产物含新提示、本机预览、上一会话标题和清理说明。
- 实施时未访问日常会话或真实模型。用户随后确认真机有重温成功案例。另一次点播的转写、模型原文与标记正常可见，报告显示上一同类已复述，按 C2 强制换新。未统计覆盖率。后续按[短故事复测](../../specs/014-treasure-box/quickstart.md#5a-短故事复测)核验实际标记、转写与听感。停止或清理时，仍可见的旧轮次只显示原文不可查看及脱敏结果。
