# Research: M3 记忆、离线与预置短句

**Feature**: `004-m3-memory-offline` | **Date**: 2026-11-20

## 决策

### D1. 本地存储用 SwiftData

- **Decision**：SwiftData `@Model`，单个 `ModelContainer`。
- **Rationale**：系统框架，iOS 26 成熟；数据量小；测试可用内存容器。
- **Alternatives considered**：SQLite 手写（工作量大）；文件 JSON（并发与查询不便）。

### D2. 不做向量检索，按类别 + 时间截断

- **Decision**：长期事实全部候选，按"未过时 → 最近确认时间 → 类别优先级"排序，在 500 token 预算内截断。
- **Rationale**：个人用量下事实条目预计在数百条以内，排序截断足够；避免引入向量库与 embedding 调用（宪章 VI）。
- **触发重新评估**：事实超过约 300 条，或 SC-001 回忆率下降。

### D3. 摘要与事实抽取一次调用、JSON 输出

- **Decision**：会话结束后用同厂商文本模型一次调用，输出 `{summary, facts[], obsolete[]}`（contracts/memory-extraction.md）。
- **Rationale**：非流式场景 JSON 最便于解析；一次调用减少延迟与费用。

### D4. token 估算按字符

- **Decision**：中文字符按 1 token / 字、ASCII 按 1 token / 4 字符估算，留 10% 余量。
- **Rationale**：临时本地长度控制，不能保证真实窗口；第二阶段必须校准厂商真实计数、输出预留与误差。人格800仅诊断参考，不得因超过800/1000裁剪或阻断。

### D5. 离线识别依 001 结论

| 001 结论 | 离线转写 | 离线意图匹配 |
|---|---|---|
| `SpeechTranscriber` zh-CN 可用 | `SpeechTranscriber` | 关键词 + `NLEmbedding`（若可用） |
| 不可用 | `SFSpeechRecognizer`（`requiresOnDeviceRecognition`） | 同上 |
| 两者都不可用 | 无 | 只响应手势与表情 |

若 001 结论为 Foundation Models 可用且支持中文，可把意图匹配升级为 `@Generable` 分类（M4 前的可选改进，不在本 feature 范围）。

### D6. 垫场阈值 1.2 s

- **Decision**：首个文字超过 1.2 s 未到达才播放垫场。
- **Rationale**：003 的 M_answer 预算中"端点 + 首个文字"常态约 0.6–1.4 s；1.2 s 能覆盖慢的轮次又不会每轮都播。以 003 实测的首个文字 p75 为准调整。

## 待实测项

| 问题 | 验证方式 |
|---|---|
| 摘要与事实抽取质量 | SC-001 回忆测试；人工检查 10 次会话的抽取结果 |
| `NLEmbedding` 意图匹配阈值 | 每个意图 5 种说法 + 20 条负样本，选取阈值；001 冒烟测试显示区分度弱（近义 0.37–0.49，3 组中 1 组颠倒），若误命中率过高则去掉该层 |
| 垫场阈值是否合适 | 对照 003 的首个文字耗时分布，统计触发率 |
| 预合成短句音色一致性 | 与在线回答主观对比 |

## 实测结果

| 项 | 结果 | 备注 |
|---|---|---|
| SC-001 回忆正确数 / 10 | 待填 | |
| SC-002 摘要耗时 | 待填 | |
| SC-004 离线指令正确数 / 10 | 待填 | |
| SC-005 恢复在线耗时 | 待填 | |
| SC-006 短句播放延迟 | 待填 | |
| SC-007 垫场触发情况 | 待填 | |
| `NLEmbedding` 阈值 | 待填 | |
| SC-009 快速指令 p50（可选） | 待填 | |

## 第一阶段工程实测（2026-12-05）

- 完整内置Persona经Swift `makeInstructions()` + TokenEstimator实测877本地估算单位；只记录超800参考提示，成功保留完整人格和标签协议，不当作真实token。
- 固定疲惫情绪句含标题/前置双换行实测51本地单位，超过默认50，按契约省略整段；首段还需计尾注。趋势计算、可调预算注入及N/N-1边界测试通过；当时保留限制未擅改预算/模板；后续用户已裁决默认150/最小100的Debug调节，解决记录见末节。
- 纯逻辑先红灯后实现：`/tmp/minimate-m3-red.log`为builder/趋势/合并业务断言失败；`/tmp/minimate-m3-maintenance-red.log`为维护/Mock失败；`/tmp/minimate-m3-refresh-red.log`为刷新钩子业务断言失败。最终门禁见下方，初次编译缓存长耗时不构成服务耗时数据。
- 暂未做真机Mock验收、未读取真实厂商配置/凭证、未发真实模型调用。SC-001真实≥8/10、SC-002真实≤60秒与厂商token/窗口校准全部待第二阶段，Mock数据不可替代。

### 工程门禁与日志

从仓库根执行（缓存仅指向临时构建目录，不读取环境变量内容）：

```bash
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --package-path Packages/MiniMateKit --disable-sandbox --filter 'SessionContextBuilderTests|FactMergerTests|MoodTrendTests|MemoryMaintenanceTests|MockTextLLMProviderTests'
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --package-path Packages/MiniMateKit --disable-sandbox --filter RealtimeTextEngineTests
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --package-path Packages/MiniMateKit --disable-sandbox
```

首轮实施前两项实测exit0，分别27项（25记忆+2Mock）与63项Realtime；日志`/tmp/minimate-m3-targeted.log`、`/tmp/minimate-m3-realtime.log`。全量日志`/tmp/minimate-m3-full.log`；SwiftData在沙盒输出store changed notification诊断，持久重开/事务断言通过，不读取用户存储。
App Debug/Release无签名模拟器构建由主会话在获得系统缓存/模拟器权限后执行，日志`/tmp/minimate-m3-final-debug.log`、`/tmp/minimate-m3-final-release.log`。初次沙盒构建exit74是系统缓存/模拟器服务拒绝，非代码门禁通过；此前Sendable捕获编译错误已用组合根MainActor隔离修复。未做真实设备、真人对话、厂商网络/耗时验收。

首轮实施全量实测exit0，426项（各target为6+35+29+86+14+25+179+52）；`git diff --check` exit0。此前构建反馈报告exit0，但“日志无输出”的表述经独立复审发现不准确：Release日志仍含SwiftCompile异常文本及AppComposition恒false分支warning，该无输出结论作废。本轮已将状态初始化也放入`#if DEBUG`分支消除新增warning，下面两项仍须由主会话在返工完成后串行重新实测并核对日志，不能沿用此前通过结论：

```bash
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-app build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-memory-release build CODE_SIGNING_ALLOWED=NO
```

工程代码已具备独立复审条件；当时默认情绪段预算50与固定模板估算51的冲突等待用户选择；后续已按用户裁决改为默认150并追加Debug调节，旧待决状态仅作历史记录。真机Mock隔离/冷启动/20轮/重连演示尚待用户设备验收。

### 独立复审返工的工程证据

已复现rolling刷新悬停期间输出结束后、整理再失败却保留死连接，以及旧后台stop恢复后给前台安装过期计时器。`/tmp/minimate-m3-r1-red.log`为先写回归后的业务红灯（exit1），无真实网络请求。
引擎现在记录输出结束所属session代际，刷新失败仅保留健康旧连接；输出正常结束/网络失败×刷新成功/失败四组合均应重连，仍保留单纯rolling失败到另20轮才重试的行为。场景复用MMCore `SceneLifecycle`的活动状态与代际双重判定，阻止旧后台stop在前台或后一次后台调度过期工作；可控stop屏障覆盖两种交错。
补齐摘要段含标题/尾注的N/N-1，以及超长rolling/首final跳过、收第二final且不补第三会话的确定性断言。该轮情绪默认50的预算决议当时待用户；后续已获默认150/最小100滑块裁决并实施，见末节。
本轮targeted实测31项（27记忆、2生命周期、2Mock）、Realtime64个测试（含四组合case）exit0，日志`/tmp/minimate-m3-r1-targeted.log`、`/tmp/minimate-m3-r1-realtime.log`；返工全量日志`/tmp/minimate-m3-r1-full.log`。最终App Debug/Release构建待主会话串行执行、核验新日志，不沿用首轮构建反馈。

### 返工后的构建核验（主会话）

返工最终代码全量Swift为431项、Realtime64项、targeted31项，均exit0。Debug串行构建exit0，日志`/tmp/minimate-m3-r1-debug.log`为0字节。Release静默构建exit0，但`/tmp/minimate-m3-r1-release.log`为4965字节，仍有SwiftCompile的“failed with exit code 0”异常前缀及原有AvatarScreen恒false警告；未再出现本次新增AppComposition警告，不能称静默日志为空。
为核对最终状态，另以完整日志执行相同Release构建并保存结果包：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-memory-release -resultBundlePath /tmp/minimate-m3-r1-release.xcresult build CODE_SIGNING_ALLOWED=NO`。exit0，`/tmp/minimate-m3-r1-release-verbose.log`明确包含`** BUILD SUCCEEDED **`，结果包已生成。该核验只证明模拟器编译，未执行真机验收。

### 用户裁决追加：默认情绪150与DEBUG滑块

默认50导致模板被省略的历史缺口已按用户授权修正：`ContextBudget.mood`默认150，DEBUG组合根`memoryMoodBudget`默认150且仅内存保存。滑块100...500、步长10；setter只规范化赋值，不调模型、引擎或持久化。刷新闭包在实际`buildMemoryContext`时读取组合根最新值，下次组装生效，重启复位150；正常模式仍无Mock记忆注入，Release无调节入口。
先红灯后实现：`/tmp/minimate-m3-mood-red.log` exit1，精确复现旧默认省略及规范化缺失。六种情绪在仅情绪/前有事实/前有摘要三布局均验证完整模板，最小100也保留；完整情绪首段含尾注实测93本地单位，带前置分隔符的非首段51。100/150/500、越界、半步、NaN/正负无穷及极端有限Double有精确断言。人格完整估算877仅提示规则保持；这些数均非真实厂商token。
最终相关测试、Realtime与全量日志分别为`/tmp/minimate-m3-mood-targeted.log`、`/tmp/minimate-m3-mood-realtime.log`、`/tmp/minimate-m3-mood-full.log`。新App Debug/Release构建由主会话串行执行；滑块设备交互与真实服务token/质量/时效仍不能用纯逻辑结果替代。

本次追加相关门禁实测exit0：33项（29记忆+2生命周期+2Mock），Realtime64项（含rolling断线四组合case）。滑块拖动零调用与下次读取最新值的接线通过源码检查：setter仅调用纯规范化helper并赋内存字段，build时读取该字段；设备UI交互及冷启动复位未在本轮工具中实测。

本次追加最终门禁：全量433项（6+35+33+86+14+27+180+52）exit0。主会话串行Debug模拟器构建exit0，日志`/tmp/minimate-m3-mood-debug.log`为0字节；完整Release构建exit0，日志`/tmp/minimate-m3-mood-release.log`明确`** BUILD SUCCEEDED **`，结果包`/tmp/minimate-m3-mood-release.xcresult`。构建参数沿用前节工程/scheme/目标/derivedData，Release用新的结果包路径，非真机验证。

### 用户纠正追加：默认Debug启用Mock，滑块独立于provider

前节的“普通模式不注入Mock”描述记录的是当时启动参数切换实现，现行行为已按用户纠正替换：Debug构建直接启用独立持久`MemoryMock-v1/memory.store`与成功Mock维护，不再读取记忆启用启动参数；现有部署脚本默认Debug无需修改。Release继续原库录制、无Mock维护；不双写、不迁移库。
Debug记忆区的情绪预算滑块、当前值与下次生效说明已移到`isMemoryMock`保护之外；该保护仅包Mock标记、虚构说明和演示脚本。下一阶段移除Mock时仍保留滑块。默认150/最小100/步长10、仅内存保存、下次组装生效、人格仅诊断等规则不变。
本次仅初始化与UI边界差量，没有新增纯逻辑，未添加镜像实现的源码regex测试。最终Swift门禁日志使用`/tmp/minimate-m3-default-targeted.log`、`/tmp/minimate-m3-default-realtime.log`、`/tmp/minimate-m3-default-full.log`；App构建由主会话串行执行。未擅自运行真机、读取用户配置或请求真实模型。

默认Debug追加的相关门禁实测33项、Realtime64项，均exit0；仅验证工程逻辑，未据此声称真实模型或真机行为已验收。

默认Debug部署入口修正最终门禁：targeted33、Realtime64、全量433均exit0，日志`/tmp/minimate-m3-default-{targeted,realtime,full}.log`。主会话串行Debug构建exit0且`/tmp/minimate-m3-default-debug.log`为空；完整Release构建exit0，`/tmp/minimate-m3-default-release.log`明确`** BUILD SUCCEEDED **`，结果包`/tmp/minimate-m3-default-release.xcresult`。未运行deploy-ios.sh或安装/操作真机；本次默认可见与provider独立由实际源码和构建验证，设备交互仍待验。
