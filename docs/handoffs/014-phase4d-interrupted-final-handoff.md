# 014 P07 用户继续说话时保留已完成的转写

- 2026-12-16 用户确认 P07 真机复测通过，独立复审首轮通过。本次验收仅覆盖 P07 接话丢失谜面的修复。
- 主会话设计，隔离实施，独立标准档复审。基线 feature/014-memory-refactor @ 20bee5f，原整树 6e02cd90。保留原有 4D 工作。
- 用户确认只修已收到且归属明确的用户终稿被助手回答打断状态连带排除的问题。禁止访问用户配置的其他模型厂商信息（含名称）、真实对话、凭据、录音。不调用在线模型、不部署、不暂存、提交、推送、勾任务或更新台账和地图。

## 上篇
### 1. 目标与依据

4D 首轮真机反馈中，P07 显示「已整理，无提案」。用户逐轮等小瓜回答，两次均 N=4 且收藏成功。仓外合成引擎回放中，独立开场后谜面已收到终稿，此时新语音抢占思考，普通整理有全部四轮，独立提取只有开场、错答、更正三轮。若谜面和错答同轮，也会出现 N=3，但谜面在。不能从计数推定历史真机事件。

### 2. 已决范围

仅限个人 Debug 的 4D 独立提取。用户继续说话抢占思考或打断正常播报，且上一轮已收到非空、可归属的最终转写时，允许原话沿用既有配对校验。保留真正的打断事实。不放宽其他取消和异常分支。原有授权、次数、提示、阈值及其他业务保持不变。

## 下篇
### 3. 现状锚点

Packages/MiniMateKit/Sources 中 MMConversation/RealtimeTextConversationEngine.swift:3287、3585、3622、3989、6031–6086 区分用户接话与其他退出。MMCore/Treasure/TreasureListeningTypes.swift:4 承载监听事件。MMMemory/TreasureFinalBridge.swift:117、147 与 TreasureFinalCollection.swift:127、132 均拒绝打断，任一遗漏均会丢轮。AppComposition.swift:1441、1461 配对普通记录，普通记忆的 wasInterrupted 不得修改。

### 4. 文件范围

上述四个包源文件，必要的 Tests/MMConversationTests、Tests/MMMemoryTests，以及 specs/014-treasure-box 下相关当前契约、计划及 quickstart。App 装配只读。禁止变更 P02、按钮、首选项、Release、普通摘要、数据库、历史实验、语义规则和执行单。

### 5. 行为契约

只从真实引擎的明确用户接话路径传递瞬时原因，无信号默认拒绝打断轮。监听事件和实际记录须一致，现有会话、连接、顺序、终稿、归属、时间、原文字节、非独占、许可、截止和保存校验均保留。缺终稿、迟到歧义、同轮冲突、静音、系统中断、断连、撤回、专属或隔离内容不可借此获准。普通停止、停口令、清理资源等路径不主动授予例外。旧监听及 inline 不扩权。

### 6. 顺序

先按用户流程写失败测试，复用 TreasurePlaybackEngineTests 的真实引擎、模拟流、TurnRecorder、内存库和替身。再实现最小事件变化及两层核验，最后更新当前契约与复测步骤。

### 7. 验证

- 开场、完整谜面、未等回答就说错答、再更正，提取实际请求中保留所有获准原话，普通记录保留真实打断，合成有效引用保存一条，答案只有梳子。覆盖思考抢占和正常播放时用户打断。合并分轮及各轮等待也应正常。
- 无明确接话原因、缺失终稿、冲突、事件与记录不匹配、撤回、断线等不得越过旧检查。不得增加模型调用或发送助手文本。旧断言不弱化。
- 依次运行 bash scripts/agent-check.sh test --filter 'Treasure|MemoryMaintenanceTests|RealtimeTextEngineTests'、全量 test、build-ios、build-ios --configuration Release。检查 git diff --check、文档链接与任务行。

### 8. 验收

更新 P07 说明，区分合并轮和丢轮。真机仍由用户验收，不把替身结果当作云端成功率。

### 9. 止损

不删除全局打断保护，不改写普通历史，不尝试从文字推断归属。若需新增存储、扩大外发或突破授权范围则上报。

## 复审闭环记录

原生隔离实施员 Medium、独立只读审查员 High，具体模型名未核实。首轮标准档通过，审前审后整树、状态与暂存指纹一致。实际暂存区为空。

修复前，思考和播放中接话均漏掉题面。修复后，四种分轮时序及八类拒绝的合成回归通过。串行运行 `bash scripts/agent-check.sh` 的 `test --filter 'Treasure|MemoryMaintenanceTests|RealtimeTextEngineTests'`、`test`、`build-ios`、`build-ios --configuration Release` 均退出 0。定向 361 项、全量 1255 项，无跳过或预期失败。两种构建仅有既有 AppIntents 元数据和 AvatarScreen 不可达代码警告。本次增量空白、链接与任务行检查通过。相对 HEAD 另有 10 个前期实验脚本的末尾空行，本次未改。

### P07 验收结论

- 引擎把明确接话原因传给 TreasureListeningEvent。仅独立提取沿用可归属的已完成转写，普通记录保留打断事实。
- TreasureFinalBridge 与 TreasureFinalCollection 复核同一轮的转写、时间、连接、打断状态和现有许可。无明确原因的打断仍拒绝。
- 用户确认 P07 通过，未分别报告各打断时机的结果。N 只表示已配对的轮数，验收看题面和最终谜底。四种时序的逐项结果来自合成回放。
- 直接停播口令不授予例外。若先触发声学接话，后确认新轮仅为停播口令，则只丢弃新轮，上一轮仍可能参与收藏。该组合未专项验证，停播与撤回收藏分别处理。
