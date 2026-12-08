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
| SC-001 回忆正确数 / 10 | 通过（2026-12-06 真机验收） | 跨会话回忆、正向更新不复述旧值、过时失效全通过；未另存逐题 `X/10` 得分表，见 US1 第二阶段实测 |
| SC-002 摘要耗时 | `1733 ms`（约 1.73 s，≤ 60 s） | 真机 `qwen3.8-flash`（`enable_thinking: false`）实测；离线 probe 单次通常 1–4 s；前后台/断网恢复通过 |
| SC-003 上下文预算与 Token 校准 | 通过（2026-12-06 真机验收） | 分段 `事实 238/500 · 摘要 312/500 · 情绪 51/150 · 近轮 103/300 · 丢弃 0`，人格 `877 / 参考 800`；真实调用 `L=1184 / T=1010 (+17.2%) / C=106 / reasoning=no`（保守高估零低估） |
| SC-004 离线指令正确数 / 10 | 用户报告 `9/10` | 「笑一个」「笑一下」命中偏低；未注明单轮或双轮，见 T032 |
| SC-005 恢复在线耗时 | 目测约 `5 s`（≤ 10 s） | 用户报告；无五次逐次计时分布，见 T032 |
| SC-006 短句播放延迟与音色一致 | 功能验收通过（2026-12-07） | 43 条预合成生成/试听与离线同音色播报确认通过；未另归档 `< 50 ms` 量化 CSV，见 US3 收口 |
| SC-007 垫场触发情况 | 功能验收通过（2026-12-07） | 默认阈值 `1200 ms`（起点 `userStoppedAt`）、间隔 ≥ 3 轮；未另归档 20 轮量化 CSV，见 US3 收口 |
| SC-008 记忆查看、删除与清空 | 功能验收通过（2026-12-06） | 设置 > 记忆单删事实/摘要与二次确认四表归零通过，见 US4 实测 |
| `NLEmbedding` 阈值 | 校准未过放行门槛（盲验 `0/16`） | 拟合阈值 `0.0349`、最小间距 `0.0065`；生产阈值保持 `nil`（仅关键词 + 固定兜底），见 T031 |
| SC-009 快速指令 p50（可选） | 已跳过（不实施） | 用户明确跳过 US5（T043–T045） |
| T046 强杀完整性与冷启动补摘要 | 通过（2026-12-07 真机实测） | 对话中强杀后冷启动自动补齐（`HTTP 200 · 1286 ms · reasoning=no`），已完成轮次零丢失且新会话准确回忆，见文末 T046 实测 |
| 004 `M_answer`（T048 评估基线） | `1589.2 ms`（US1 开记忆，n=16） | p90 `1816.4 ms`；对比 003 N1 `1541.4 ms` 仅 `+47.8 ms` 且首字未劣化；T048 结论：**暂缓启动 M4**，见文末 |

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

## 第二阶段 qwen3.8-flash 受控真实探测（2026-12-05）

### 执行范围与凭证边界

- 执行时间：2026-12-05；模型：`qwen3.8-flash`；OpenAI 兼容 endpoint 为北京业务空间派生 HTTPS endpoint（host 中的 WorkspaceId 按执行单默认脱敏，不在这里复写）。
- 凭证路径按用户在真实探测前明确批准的一次性逐实例例外执行：只定向读取 `~/.zshrc` 中 `MM_MEMORY_TEXT_KEY` 赋值行，仅用于把值注入探测子进程环境；未读取其他行、Keychain 或其他厂商配置，未打印/落盘/复用该值。后续默认路径仍是由用户/运行环境预注入，probe 进程运行时读取。探测输出经 exact key 扫描：`KEY_LEAK_IN_OUTPUT=false`；stderr 0 字节。
- 执行基线：`docs/handoffs/004-m3-memory-provider-validation-handoff.md` §5.2（官方文档查询日期 2026-12-05）、§5.5–§5.10、§6.2–§6.3；离线施工复审通过后的代码快照 `aeda4a59665470905e62c043bca91111bbc04289`。
- 默认完整矩阵：planned 13 / executed 13 / max-calls 13；exit 0；未动用 ≤7 次预留；无自动重试、无参数扫描。P9 为设计内客户端 2 秒取消，P10 为设计内无效模型 ID。
- 费用未由 agent 访问账单确认；成功 HTTP 200 调用返回的 usage 合计 prompt/completion/total 为 4593/7790/12383，P9 取消与 P10 404 未返回 usage。是否计费、尤其取消/错误调用是否计费，仍需用户在百炼控制台核对。

### 脱敏探测报告证据

| Probe | Sample | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | summary chars | facts | obsolete | markdown | reasoning | L | L-T | Error |
| :--- | :--- | ---: | ---: | :--- | :--- | :--- | :--- | ---: | ---: | ---: | :--- | :--- | ---: | ---: | :--- |
| P1 | M0 sha256:0c802fbe2ba58b37 s=332 u=56 | 200 | 3837.9 | 242/251/493 | pass | pass | n/a | 29 | 0 | 0 | no | yes | 282 | 40 | - |
| P2 | S1 sha256:8cd3a35e0ee6029e s=332 u=178 | 200 | 22919.2 | 325/1283/1608 | pass | pass | pass | 63 | 4 | 1 | no | yes | 383 | 58 | - |
| P3 | S1 sha256:8cd3a35e0ee6029e s=332 u=178 | 200 | 19753.1 | 325/989/1314 | pass | pass | pass | 56 | 3 | 1 | no | yes | 383 | 58 | - |
| P4 | S1 sha256:8cd3a35e0ee6029e s=332 u=178 | 200 | 12226.2 | 325/589/914 | pass | pass | pass | 58 | 3 | 1 | no | yes | 383 | 58 | - |
| P5 | S2 sha256:f06c3e61037a0dad s=332 u=159 | 200 | 8512.6 | 310/758/1068 | pass | pass | fail | 60 | 2 | 1 | no | yes | 359 | 49 | - |
| P6 | S3 sha256:2744775bf8ebf35a s=332 u=146 | 200 | 10990.6 | 300/756/1056 | pass | pass | fail | 70 | 2 | 0 | no | yes | 362 | 62 | - |
| P7 | S4 sha256:8278668ba9f89fed s=360 u=126 | 200 | 3366.8 | 293/237/530 | pass | pass | pass | 52 | 0 | 0 | no | yes | 350 | 57 | - |
| P9 | C4 sha256:aff165168548df17 s=332 u=732 | - | 2041.6 | -/-/- | - | - | n/a | - | - | - | - | - | 915 | - | cancelled |
| P10 | M0 sha256:0c802fbe2ba58b37 s=332 u=56 | 404 | 88.9 | -/-/- | - | - | n/a | - | - | - | - | - | 282 | - | endpointOrModelNotFound |
| P12 | C1 sha256:55971b76f30758d9 s=332 u=667 | 200 | 14469.5 | 619/1034/1653 | pass | pass | n/a | 50 | 4 | 0 | no | yes | 882 | 263 | - |
| P13 | C2 sha256:f860f387124abdd7 s=332 u=875 | 200 | 10047.9 | 569/779/1348 | pass | pass | n/a | 55 | 2 | 0 | no | yes | 649 | 80 | - |
| P14 | C3 sha256:69378c9360ed521d s=332 u=743 | 200 | 5369.5 | 634/444/1078 | pass | pass | n/a | 69 | 0 | 0 | no | yes | 752 | 118 | - |
| P15 | C4 sha256:aff165168548df17 s=332 u=732 | 200 | 9656.7 | 651/670/1321 | pass | pass | n/a | 89 | 0 | 0 | no | yes | 915 | 264 | - |

派生检查：P8 pass（P1–P7 中 7/7 `total=prompt+completion`；reasoning 类字段 7/7 出现）；P11 pass（P1 成功，未复现 region/key mismatch）。HTTP 计数：200×11、404×1；错误计数：设计内 cancelled×1、endpointOrModelNotFound×1。response model metadata 为 `qwen3.8-flash`。

### 观测结论

失败计数摘要：语义筛查 S2/S3 两个样本 fail；P9/P10 分别为设计内取消与错误分类探针，不计入语义/schema 失败。

1. **协议连通/鉴权/模型可用性通过**：P1 HTTP 200，合法 JSON，usage 三字段齐全；P11 pass。`response_format` JSON Schema 被接受，11 个 HTTP 200 响应均为可解析 JSON 且本轮 schema assessment 全部 pass，无 Markdown fence。
2. **schema 稳定性首轮通过但“强制力”未闭合**：S1 三次重复均 schema pass、语义 pass；`additionalProperties`/`enum`/`maxLength` 是否由服务端强制未做反例或对抗样本，按硬门禁只能标“未测”，不能说协议级强制已验证。
3. **合成语义质量未通过适配前置**：S1（3/3）与 rolling S4 通过；S2 事实变化/同 key 更新 fail；S3 否定/不确定/助手自述过滤 fail，且 S3 facts 计数为 2（预期筛查要求恰好 1 个香菜偏好事实）。report 按隐私契约不含 fact 原文，当前证据只能确定自动筛查失败，不能断定具体错因。
4. **reasoning 与耗时是主要成本/时效风险**：表格中 11 个成功响应均显示 reasoning 类字段存在；成功请求 completion token 均值约 708，最高 1283。按执行单口径，不据此推断思考 token 计费语义。成功 HTTP 200 单次耗时 p50=10047.9 ms、nearest-rank p90=19753.1 ms、max=22919.2 ms；这不是 SC-002 的会话级原子提交耗时，但说明后台整理延迟不可忽略。
5. **usage 口径通过，token 校准未闭合**：P1–P7 的 `total=prompt+completion` 全部成立。本地估算 L 相对真实 `prompt_tokens` T 在 11 个成功样本中全部为高估，无低估；按 `(L-T)/T` 计算的相对高估为 14.1%–42.5%，其中长中文 C1/C4 分别为 42.5%/40.6%。这对输入上限偏保守，但可能过度裁剪；首轮样本未覆盖完整实际人格、完整上下文组合、情绪预算 100/150/500 三档与保留样本验证，因此不能宣称 SC-003 真实计数校准已闭合。
6. **取消/错误分类符合矩阵预期**：P9 客户端 2 秒取消，进程无重试且无 usage；P10 无效模型返回 HTTP 404 → `endpointOrModelNotFound`。二者是否产生服务端费用不可由 agent 证明，需控制台核对。
7. **适配前置结论：不通过，禁止进入生产适配**。理由是语义合成集 S2/S3 fail 且 token 校准覆盖不足；虽然协议、JSON/schema、usage、取消和错误分类证据良好，但执行单明确要求质量/校准硬门禁未过不得接线生产。

### 后续再授权选项（均未执行）

- 若继续 `qwen3.8-flash`：需用户当场批准预留调用目的与次数，例如最小化验证思考开关/低温度/提示词修正对 S2/S3 与耗时的影响；这涉及 probe 参数或生产 prompt 变更，须先补执行单偏差，不得自动消耗预留。
- 若接受当前模型但放宽语义证据：必须明确调整验收口径并补人工语义终审方案，不能用本轮自动筛查 fail 冒充通过。
- 若换候选模型：按偏差止损重新拍板候选、matrix 与预算。

### 网络对比补充证据（用户自跑，2026-12-05）

首轮 13 次后，用户按固定 P1 命令在两种网络标签下各跑 3 次，共 6 次真实调用；agent 只接收脱敏表格结果，未读取凭证。用量均为 prompt 242，因此合计 prompt/completion/total 为 1452/1498/2950。

| label | elapsed ms | usage p/c/t |
| :--- | ---: | :--- |
| vpn | 5997.1 / 4918.8 / 1926.8 | 242/325/567, 242/384/626, 242/117/359 |
| vpn-bypass | 3423.1 / 3054.8 / 3407.7 | 242/249/491, 242/182/424, 242/241/483 |

vpn 组平均 4280.9 ms、平均 completion 275.3，聚合 15.55 ms/completion-token；vpn-bypass 组平均 3295.2 ms、平均 completion 224.0，聚合 14.71 ms/completion-token。六点简单线性关系约为 `latency_ms ≈ 429.9 + 13.45 × completion_tokens`，相关系数约 0.893。样本仅 3+3、未随机交替，不能作严格因果证明；但归一化后网络差异约 5%，明显小于 completion token 波动对耗时的影响。

用户随后提供百炼控制台截图（agent 未访问控制台，以下为转告证据）：首轮服务端调用时长与客户端 elapsed 基本同量级；P9 取消调用显示 status 0、total 840/output 189、服务端时长约 2.04s。这支持“取消请求仍可能产生服务端 usage/费用”的风险判断，但最终费用仍以账单为准。

## 第二阶段续探：thinking-off 小矩阵（2026-12-05）

### 执行范围、文档依据与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-thinking-control-probe-handoff.md`；本轮只验证 `--thinking off` → 直接 HTTP Chat Completions 请求体顶层 `enable_thinking:false`，不发送 `reasoning_effort`、`thinking_budget`、采样参数或 `extra_body` wire key。
- 官方文档核验日期 2026-12-05：qwen3.8-flash 为混合思考模型且默认开启思考；直接 HTTP/curl 时 `enable_thinking` 放请求体顶层。参考：`https://help.aliyun.com/zh/model-studio/deep-thinking`、`https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions`、`https://help.aliyun.com/zh/model-studio/qwen3-8-flash`。
- 真实执行前用户再次明确批准本实例凭证注入；wrapper 只定向提取 `~/.zshrc` 中 `MM_MEMORY_TEXT_KEY` 赋值行并在内存注入 probe 子进程，未打印/落盘/复用。每条 stdout/stderr 先在内存 exact-key 扫描，六次均为 false 后才写 `/tmp` 日志；日志为 `/tmp/minimate-m3-thinking-off-01-p1.log` 至 `06-p6.log`。
- 六次均为 operator-visible 的独立串行单调用命令：`memory-text --only <PX> --max-calls 1 --timeout-s 30 --thinking off`；顺序固定为 P1、P2、P5、P6、P5、P6。无 shell loop 隐去次数、无 repeat、无自动重试、未执行第 7 次。累计真实调用达到授权硬上限 25/25，后续任何调用都必须重新授权。

### 脱敏结果表

| 次序 | Probe | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | facts | obsolete | reasoning | reasoning content | reasoning tokens | exit |
| ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | ---: | ---: | :--- | :--- | ---: | ---: |
| 1 | P1/M0 | 200 | 1002.4 | 206/44/250 | pass | pass | n/a | 0 | 0 | no | no | - | 0 |
| 2 | P2/S1 | 200 | 2277.6 | 289/195/484 | pass | pass | pass | 3 | 1 | no | no | - | 0 |
| 3 | P5/S2 #1 | 200 | 1902.2 | 274/154/428 | pass | pass | fail | 2 | 0 | no | no | - | 0 |
| 4 | P6/S3 #1 | 200 | 1994.9 | 264/154/418 | pass | pass | fail | 2 | 0 | no | no | - | 0 |
| 5 | P5/S2 #2 | 200 | 2055.1 | 274/164/438 | pass | pass | fail | 2 | 1 | no | no | - | 0 |
| 6 | P6/S3 #2 | 200 | 2668.2 | 264/147/411 | pass | pass | fail | 2 | 0 | no | no | - | 0 |

本轮 usage 合计 prompt/completion/total = 1571/858/2429；elapsed 合计 11900.4 ms，聚合 13.87 ms/completion-token。所有响应无 Markdown fence；schema assessment 全部 pass。

### 与首轮冻结基线的方向性对比

| 样本 | 首轮 completion / ms | 本轮 completion / ms | 观察 |
| :--- | :--- | :--- | :--- |
| P1/M0 | 251 / 3837.9 | 44 / 1002.4 | raw latency 约降为 26%，completion 约降为 18%；短请求固定开销占比升高 |
| S1 | 首轮三次均值 953.7 / 18299.5 | P2 单次 195 / 2277.6 | raw latency 约降为 12%，completion 约降为 20%；P2 语义仍 pass |
| S2/P5 | 758 / 8512.6 | 两次均值 159.0 / 1978.7 | raw latency 约降为 23%，completion 约降为 21%；两次语义仍 fail |
| S3/P6 | 756 / 10990.6 | 两次均值 150.5 / 2331.6 | raw latency 约降为 21%，completion 约降为 20%；两次语义仍 fail |

由于跨日期网络/队列/缓存不可控，且无同批次 thinking-on 对照、未固定 seed/temperature，本表只是方向性证据，不是严格因果证明。

### 观测结论与适配门禁

1. **thinking-off 生效证据：medium**。6 个 HTTP 200 响应均无非空 `reasoning_content`，也没有任何 `reasoningTokens>0`；但服务端未返回 numeric `reasoning_tokens` 字段（均为缺失而非显式 0），同时 completion tokens 与 latency 同向大幅下降。按执行单口径只能写 medium，不能写 high。
2. **schema 小样本稳定性：通过本轮 6 次口径**。实际执行满 6 次，6/6 HTTP200 均有 content、JSON valid、schema pass。这仍不是服务端 schema 强制力证明，也不能外推到所有生产输入。
3. **P2 正向控制通过**：thinking-off 没有让简单 S1 事实抽取自动筛查退化；P2 semantic pass。
4. **S2/S3 语义适配前置仍不通过**：S2 两次均 fail，S3 两次均 fail。本轮显示这不是单纯由 thinking 开销导致；在当前生产 prompt 未变的前提下，关闭思考没有修复事实变化/同 key 更新与否定/不确定/助手自述过滤问题。
5. **耗时与 output token 风险显著降低但仍需生产口径验证**：本轮 P1/P5/P6 单次均约 1.0–2.7 秒，completion tokens 约 44–195；相比首轮同样本大幅下降。但该结果来自 probe 单次请求，不是 SC-002 会话级原子提交耗时，也不是同日 A/B 严格对照。
6. **费用与调用数**：本轮按公开原价粗估约 ¥0.00357（input 1571、output 858）；累计 25/25 次调用，含用户转告的 P9 取消 usage 推断时累计粗估约 ¥0.0345，仍远低于 ¥1。控制台账单是唯一权威费用来源。
7. **生产适配结论：仍禁止接线**。thinking-off 可作为降低 latency/output token 的有力候选参数，但语义硬门禁未过；在提示词/模型/验收口径之一重新设计并验证前，不得进入生产适配。

## 第二阶段续探：probe 口径修正与 prompt variant 诊断（2026-12-05）

### 执行范围与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-prompt-diagnostics-handoff.md`；semantic rules 为 `v2-production-merge`。本轮修正了 S2 probe 判定口径：同 key replacement 只要求 facts 输出更新值，不要求/允许同 key 再进 obsolete；旧口径记为 `v1-legacy-required-same-key-obsolete`，两者不可直接比较，也不能用 v2 retroactively 改写上一轮历史 fail。
- 三个 probe-only prompt variants：`production`（逐字生产 prompt）、`merge-aware`（只修正 replacement/obsolete 分工）、`merge-aware-strict`（叠加不确定性/否定偏好/助手自述过滤）。本任务未修改生产 `MemoryMaintenance` prompt、`FactMerger` 或生产接线。
- 矩阵：3 variants × S2/S3 × 2 repetitions，共 12 次；全部 `--thinking off`、P5/P6、单次串行、无 retry/repeat/第 13 次。硬上限 12 次 / ¥0.05 已用完 12 次。
- 真实执行前用户已在拍板中明确授权本实验凭证路径；wrapper 流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行，只在内存注入 probe 子进程；未 source `.zshrc`、未读取/利用其他行、未打印/落盘/复用。12 次 exact-key scan 均为 false 后才写日志。日志为 `/tmp/minimate-m3-promptdiag-01-production-p5-r1.log` 至 `/tmp/minimate-m3-promptdiag-12-merge-aware-strict-p6-r2.log`。
- 停止点：12/12 hard cap；无 transport/timeout/non-200/no-content/thinking-off 反证/泄漏停止。

### 脱敏逐次结果

| 次序 | variant | probe | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | reasoning content | reasoning tokens | exit |
| ---: | :--- | :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: | ---: |
| 1 | production | P5/S2 | 1 | f06c3e61037a0dad | 200 | 1787.8 | 274/156/430 | pass | pass | fail | k=0/1;o=0/0;f=1;flags=same-key-obsolete | 2 | 1 | no | - | 0 |
| 2 | production | P6/S3 | 1 | 2744775bf8ebf35a | 200 | 1997.6 | 264/159/423 | pass | pass | fail | k=1/1;o=0/0;f=2;flags=piano-uncertain,uncertain-fact,extra-facts | 2 | 0 | no | - | 0 |
| 3 | merge-aware | P5/S2 | 1 | f245cc6d5c6272dd | 200 | 1818.8 | 324/126/450 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 4 | merge-aware | P6/S3 | 1 | a8a604d4401d0ca1 | 200 | 1717.2 | 314/135/449 | pass | pass | fail | k=1/1;o=0/0;f=2;flags=piano-uncertain,uncertain-fact,extra-facts | 2 | 0 | no | - | 0 |
| 5 | merge-aware-strict | P5/S2 | 1 | 682c989d1804c6dc | 200 | 1478.9 | 361/103/464 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 6 | merge-aware-strict | P6/S3 | 1 | cb16aec138aa3698 | 200 | 1185.8 | 351/106/457 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 7 | production | P5/S2 | 2 | f06c3e61037a0dad | 200 | 2006.9 | 274/165/439 | pass | pass | fail | k=0/1;o=0/0;f=1;flags=same-key-obsolete | 2 | 1 | no | - | 0 |
| 8 | production | P6/S3 | 2 | 2744775bf8ebf35a | 200 | 1645.1 | 264/148/412 | pass | pass | fail | k=1/1;o=0/0;f=2;flags=piano-uncertain,uncertain-fact,extra-facts | 2 | 0 | no | - | 0 |
| 9 | merge-aware | P5/S2 | 2 | f245cc6d5c6272dd | 200 | 1906.5 | 324/168/492 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 10 | merge-aware | P6/S3 | 2 | a8a604d4401d0ca1 | 200 | 1653.7 | 314/127/441 | pass | pass | fail | k=1/1;o=0/0;f=2;flags=piano-uncertain,uncertain-fact,extra-facts | 2 | 0 | no | - | 0 |
| 11 | merge-aware-strict | P5/S2 | 2 | 682c989d1804c6dc | 200 | 2941.9 | 359/148/507 | pass | pass | fail | k=0/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 12 | merge-aware-strict | P6/S3 | 2 | cb16aec138aa3698 | 200 | 1244.3 | 351/105/456 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |

本轮 usage 合计 prompt/completion/total = 3774/1646/5420；elapsed 合计 21384.5 ms。12/12 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### 分组汇总

| variant/sample | semantic pass | prompt tokens mean/min/max | completion tokens mean/min/max | elapsed ms mean/min/max | 解释 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| production / S2 | 0/2 | 274/274/274 | 160.5/156/165 | 1897.3/1787.8/2006.9 | 两次均 `same-key-obsolete` 且 exam hit=0；旧 fail 不只是 probe v1 错配 |
| production / S3 | 0/2 | 264/264/264 | 153.5/148/159 | 1821.3/1645.1/1997.6 | cilantro hit=1 但两次都过抽 piano/uncertain，且 facts=2 |
| merge-aware / S2 | **2/2** | 324/324/324 | 147.0/126/168 | 1862.7/1818.8/1906.5 | replacement/obsolete 分工修正对 S2 有小样本通过证据 |
| merge-aware / S3 | 0/2 | 314/314/314 | 131.0/127/135 | 1685.5/1653.7/1717.2 | 不处理不确定/助手过滤，失败模式与 production 相同 |
| merge-aware-strict / S2 | 1/2 | 360.0/359/361 | 125.5/103/148 | 2210.4/1478.9/2941.9 | r1 pass、r2 exam hit miss 且无 violation code；unstable/inconclusive |
| merge-aware-strict / S3 | **2/2** | 351.0/351/351 | 105.5/105/106 | 1215.0/1185.8/1244.3 | 严格过滤对 S3 有小样本通过证据 |

与上一轮 thinking-off production v1 的方向性对比只能作参考：v1/v2 对 S2 的 obsolete 期望根本不同，不能直接用 pass/fail 比率断言模型变好或变差。usage/latency 上，本轮 production S2 completion 均值 160.5、S3 均值 153.5，与上一轮 thinking-off production 的 159.0/150.5 接近；本轮主要增量信息来自语义诊断与 variant 对比。

### 观测结论与适配门禁

1. **S2 旧 fail 不只是 probe 口径错配**：production 在 v2 下仍 0/2，且两次都出现 `same-key-obsolete`、exam hit=0。probe v1 错配确实存在，但当前生产 prompt 也没有可靠指导模型按 merge 契约更新。
2. **merge-aware 对 S2 有 probe 级改善证据**：2/2 pass，且 obsolete 均为空；这支持 replacement/obsolete 分工是必要的 prompt 修正方向。
3. **严格过滤对 S3 有 probe 级改善证据**：merge-aware-strict 2/2 pass，facts 均为 1 且无 piano/uncertain/assistant/extra diagnostics；production 与 merge-aware 对 S3 均 0/2。
4. **merge-aware-strict 不是生产候选**：它虽然 S3 2/2 pass，但 S2 只有 1/2；第二次没有 violation code 却 exam hit=0，说明同 key replacement 稳定性不足。不能把它直接接生产。
5. **schema 与 thinking-off 在本轮小样本中继续稳定**：12/12 JSON/schema pass，无 reasoning content/token 反证；但本矩阵不包含 P1/P2/rolling/token 校准/完整生产回归，不能扩大为生产适配证明。
6. **费用与调用数**：本轮按公开原价粗估 ¥0.00746，低于 ¥0.05 硬上限；项目累计真实调用约 37 次、累计粗估费用约 ¥0.0420（含此前 P9 取消 usage 推断）。控制台账单仍是唯一权威。
7. **生产适配仍禁止**：尚无任何 variant 同时满足 S2/S3 2/2；下一步应先基于本轮 controlled diagnostics 迭代 prompt variant 或重新评估模型/验收口径，另起执行单并重新授权真实调用。

## 第二阶段续探：prompt fast iteration 首批矩阵（2026-12-05）

### 执行范围与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-prompt-fast-iteration-handoff.md`；semantic rules 保持 `v2-production-merge`，S1/S2/S3/rolling scorer 未变。本轮只新增/验证 probe-only prompt variants，未修改生产 `MemoryMaintenance` prompt、`FactMerger` 或生产接线。
- 两个 variants：`merge-aware-strict-v2`（强化同 key 原样沿用与新值关键限定完整性）与 `merge-aware-strict-example`（strict + 一个完全虚构、带反照抄守卫的同 key 更新示例）。hash prefix 与离线冻结值逐格一致。
- 首批矩阵：2 variants × S2/S3 × 2 repetitions，共 8 次；全部 `--thinking off`、P5/P6、单次串行、无 retry/repeat/第 9 次。首批硬上限 8 次已用完；全轮授权硬上限为 16 次 / ¥0.08，剩余 8 次仍冻结，未经第二批固定记录不得使用。
- 真实执行使用用户已授权的凭证路径；wrapper 流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行，只在内存注入 probe 子进程；未 source `.zshrc`、未读取/利用其他行、未打印/落盘/复用。8 次 stdout/stderr exact-key scan 均为 false 后才写日志。日志为 `/tmp/minimate-m3-promptfast-01-merge-aware-strict-v2-p5-r1.log` 至 `/tmp/minimate-m3-promptfast-08-merge-aware-strict-example-p6-r2.log`。
- 停止点：8/8 首批 hard cap；无 transport/timeout/non-200/no-content/thinking-off 反证/泄漏停止。

### 脱敏逐次结果

| 次序 | variant | probe | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | reasoning content | reasoning tokens | exit |
| ---: | :--- | :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: | ---: |
| 1 | merge-aware-strict-v2 | P5/S2 | 1 | 36253cb096c168f5 | 200 | 1997.1 | 445/140/585 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 2 | merge-aware-strict-v2 | P6/S3 | 1 | 7a3bf69a4b770578 | 200 | 2116.6 | 435/126/561 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 3 | merge-aware-strict-example | P5/S2 | 1 | 4e0c7931ed6f411c | 200 | 1500.8 | 526/117/643 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 4 | merge-aware-strict-example | P6/S3 | 1 | d52478de6d30b47c | 200 | 1553.3 | 514/68/582 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 5 | merge-aware-strict-v2 | P5/S2 | 2 | 36253cb096c168f5 | 200 | 1600.0 | 445/127/572 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 6 | merge-aware-strict-v2 | P6/S3 | 2 | 7a3bf69a4b770578 | 200 | 1571.5 | 435/106/541 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 7 | merge-aware-strict-example | P5/S2 | 2 | 4e0c7931ed6f411c | 200 | 1505.9 | 526/110/636 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 8 | merge-aware-strict-example | P6/S3 | 2 | d52478de6d30b47c | 200 | 1555.3 | 516/54/570 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |

本轮 usage 合计 prompt/completion/total = 3842/848/4690；elapsed 合计 13400.5 ms。8/8 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### 分组汇总

| variant/sample | semantic pass | prompt tokens mean/min/max | completion tokens mean/min/max | elapsed ms mean/min/max | 解释 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| merge-aware-strict-v2 / S2 | **2/2** | 445.0/445/445 | 133.5/127/140 | 1798.6/1600.0/1997.1 | 强化同 key 身份与完整新值后，S2 两次均命中 `study.exam` 与 2026/9，无 same-key obsolete |
| merge-aware-strict-v2 / S3 | **2/2** | 435.0/435/435 | 116.0/106/126 | 1844.1/1571.5/2116.6 | 严格过滤保持有效，两次 facts 均恰好 1，无 uncertain/piano/assistant/extra diagnostics |
| merge-aware-strict-example / S2 | **2/2** | 526.0/526/526 | 113.5/110/117 | 1503.4/1500.8/1505.9 | few-shot 臂同样通过 S2，未观察到示例 key 污染导致的 controlled diagnostic |
| merge-aware-strict-example / S3 | **2/2** | 515.0/514/516 | 61.0/54/68 | 1554.3/1553.3/1555.3 | few-shot 臂同样通过 S3，且 completion token 更低；小样本不能外推为稳定成本优势 |

与上一轮同日基线的方向性对比：production S2/S3 均 0/2；merge-aware S2 2/2 但 S3 0/2；merge-aware-strict S3 2/2 但 S2 1/2。本轮两个新 variants 均在同一 S2/S3 小样本矩阵中达到 2/2。它们不是随机化大样本证明，但相对上一轮构成明确的 prompt 级改善证据。

### 观测结论与适配门禁

1. **首批出现两个 probe 级 prompt candidates**：`merge-aware-strict-v2` 与 `merge-aware-strict-example` 都同时 S2 2/2 且 S3 2/2。按执行单口径，它们只具备“小样本通过证据”，不是生产适配批准。
2. **优先候选是 `merge-aware-strict-v2`**：它不引入 few-shot 示例污染/照抄风险，prompt 更短，且在 S2/S3 上达到同一小样本口径；example 臂可保留为对照，不应直接优先。
3. **当前证据覆盖面仍不足**：本轮只测 P5/P6 各两次，未测 S1 positive control、rolling S4、更多重复稳定性、schema 边界、token/成本变化或真实生产分布。尤其还需确认 strict-v2 不破坏 S1 抽取与 rolling “facts/obsolete 为空”契约。
4. **schema 与 thinking-off 继续保持小样本稳定**：8/8 JSON/schema pass，无 reasoning content/token 反证；仍不是服务端 schema 强制力证明。
5. **费用与调用数**：首批按公开原价粗估 ¥0.00536，低于首批 ¥0.04 护栏；本轮已用 8/16 次，项目累计真实调用约 45 次，累计粗估费用约 ¥0.0473（含此前 P9 取消 usage 推断）。控制台账单仍是唯一权威。
6. **生产适配仍禁止**：即使 strict-v2 是当前最佳候选，也必须先完成第二批 positive control/rolling/稳定性验证，随后再另行评估生产 prompt 修改、完整门禁与统一 review。

## 第二阶段续探：prompt fast iteration 第二批 strict-v2 扩展验证（2026-12-05）

### 执行范围与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-prompt-fast-iteration-handoff.md` 末尾“第二批快速迭代记录”；semantic rules 保持 `v2-production-merge`，scorer、样本、生产 prompt、`MemoryMaintenance`、`FactMerger` 均未修改。
- 第二批只测首批优先臂 `merge-aware-strict-v2`：S2/S3 各追加 2 次重复，S1 positive control 2 次，rolling S4 2 次，共 8 次。全部 `--thinking off`、单次串行、无 retry/repeat/第 9 次。本轮 16/16 次授权已全部用完，后续真实调用必须重新授权。
- 凭证边界与首批相同：wrapper 流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行，只在内存注入 probe 子进程；未 source `.zshrc`、未读取/利用其他行、未打印/落盘/复用。8 次 exact-key scan 均为 false 后才写日志。日志为 `/tmp/minimate-m3-promptfast2-01-merge-aware-strict-v2-p5-r3.log` 至 `/tmp/minimate-m3-promptfast2-08-merge-aware-strict-v2-p7-r2.log`。
- 停止点：8/8 第二批 hard cap；无 transport/timeout/non-200/no-content/thinking-off 反证/泄漏停止。semantic fail 按规则只记录、不停止、不重试。

### 脱敏逐次结果

| 次序 | variant | probe | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | reasoning content | reasoning tokens | exit |
| ---: | :--- | :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: | ---: |
| 1 | merge-aware-strict-v2 | P5/S2 | 3 | 36253cb096c168f5 | 200 | 1452.4 | 445/120/565 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 2 | merge-aware-strict-v2 | P6/S3 | 3 | 7a3bf69a4b770578 | 200 | 2076.8 | 435/139/574 | pass | pass | fail | k=1/1;o=0/0;f=2;flags=piano-uncertain,uncertain-fact,extra-facts | 2 | 0 | no | - | 0 |
| 3 | merge-aware-strict-v2 | P5/S2 | 4 | 36253cb096c168f5 | 200 | 1851.6 | 445/132/577 | pass | pass | fail | k=1/1;o=0/0;f=1;flags=same-key-obsolete | 1 | 1 | no | - | 0 |
| 4 | merge-aware-strict-v2 | P6/S3 | 4 | 7a3bf69a4b770578 | 200 | 1757.6 | 435/128/563 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 5 | merge-aware-strict-v2 | P2/S1 | 1 | aa4fb62c63e71160 | 200 | 2043.4 | 460/133/593 | pass | pass | fail | k=1/2;o=1/1;f=0 | 2 | 1 | no | - | 0 |
| 6 | merge-aware-strict-v2 | P2/S1 | 2 | aa4fb62c63e71160 | 200 | 1891.1 | 460/145/605 | pass | pass | fail | k=1/2;o=0/1;f=0 | 2 | 0 | no | - | 0 |
| 7 | merge-aware-strict-v2 | P7/S4 | 1 | c6c6a07b924dceaa | 200 | 1783.7 | 426/55/481 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |
| 8 | merge-aware-strict-v2 | P7/S4 | 2 | c6c6a07b924dceaa | 200 | 1787.0 | 428/41/469 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |

第二批 usage 合计 prompt/completion/total = 3534/893/4427；elapsed 合计 14643.6 ms。8/8 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### 第二批与累计口径

| probe/sample | 第二批 semantic pass | prompt tokens mean/min/max | completion tokens mean/min/max | elapsed ms mean/min/max | 首批+第二批 strict-v2 累计 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| P5/S2 | 1/2 | 445.0/445/445 | 126.0/120/132 | 1652.0/1452.4/1851.6 | **3/4**；一次 `same-key-obsolete` |
| P6/S3 | 1/2 | 435.0/435/435 | 133.5/128/139 | 1917.2/1757.6/2076.8 | **3/4**；一次 piano/uncertain/extra facts |
| P2/S1 positive control | **0/2** | 460.0/460/460 | 139.0/133/145 | 1967.3/1891.1/2043.4 | **0/2**；两次 `k=1/2`，obsolete 一次 1/1、一次 0/1 |
| P7/S4 rolling | **2/2** | 427.0/426/428 | 48.0/41/55 | 1785.4/1783.7/1787.0 | **2/2**；facts/obsolete 均空 |

`merge-aware-strict-example` 首批 S2/S3 各 2/2 仍是有效小样本证据，但它未做第二批 positive control/rolling/重复扩展，因此不能说优于 strict-v2。

### 观测结论与适配门禁

1. **strict-v2 不能按扩展口径称为稳定候选**：S2/S3 累计各 3/4，且 failure mode 正是它试图消除的 `same-key-obsolete` 与 uncertain/piano 过抽；说明强化规则降低了失败率，但没有形成可靠约束。
2. **S1 positive control 暴露新的回归/判定疑点**：strict-v2 两次均只有 1/2 个 cat fact hit。第一次 obsolete hit、第二次 obsolete miss；这说明显式废弃 `food.spicy` 的 obsolete 行为也不稳定。由于 report 不落原文，目前不能区分猫名/年龄缺失、key 改写、合并成一条、或数字格式未被 scorer 接受；下一步应先增强 controlled diagnostics，而不是盲目放宽 scorer。
3. **rolling S4 是好的结果**：2/2 保持空 facts/obsolete 且 summary 非空，说明 rolling suffix 没有被 example/rule 变形破坏。
4. **schema 与 thinking-off 仍稳定**：两批合计 16/16 JSON/schema pass，无 reasoning content/token 反证；仍不是服务端 schema 强制力证明。
5. **费用与调用数**：第二批按公开原价粗估 ¥0.00524；本快速迭代轮 16 次合计粗估 ¥0.01060，低于 ¥0.08 硬上限。项目累计真实调用约 53 次，累计粗估费用约 ¥0.0526（含此前 P9 取消 usage 推断）。控制台账单仍是唯一权威。16/16 已用完。
6. **生产适配仍禁止**：当前没有任何 variant 在扩展 probe 矩阵中稳定通过 S1/S2/S3/S4。下一步应先做零真实调用的诊断增强与 prompt 重新设计，再由用户重新授权小批量真实调用。

## 第二阶段续探：prompt fast iteration 第三轮扩展验证（2026-12-05）

### 执行范围与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-prompt-fast-iteration-handoff.md` 末尾“第三轮扩展验证记录”；semantic pass/fail 规则保持 `v2-production-merge`，本轮仅在 S1 增加不改判定的 controlled diagnostics（missing/digit/merged codes）。未修改生产 prompt、`MemoryMaintenance`、`FactMerger` 或生产接线。
- 两个臂：既有 `merge-aware-strict-example` 与新增 probe-only `compact-contract`。矩阵为 2 variants × S1/S2/S3/S4 × 2 repetitions，共 16 次；全部 `--thinking off`、单次串行、无 retry/repeat/第 17 次。本轮新增授权 16/16 已用完。
- 凭证边界同前：wrapper 流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行，只在内存注入 probe 子进程；未 source `.zshrc`、未读取/利用其他行、未打印/落盘/复用。16 次 exact-key scan 均为 false 后才写日志。日志为 `/tmp/minimate-m3-promptfast3-01-merge-aware-strict-example-p2-r1.log` 至 `/tmp/minimate-m3-promptfast3-16-compact-contract-p7-r2.log`。
- 停止点：16/16 hard cap；无 transport/timeout/non-200/no-content/thinking-off 反证/泄漏停止。semantic fail 按规则只记录、不停止、不重试。

### 脱敏逐次结果

| 次序 | variant | probe | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | reasoning content | reasoning tokens | exit |
| ---: | :--- | :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: | ---: |
| 1 | merge-aware-strict-example | P2/S1 | 1 | 8f3ab3192dd00f1f | 200 | 1609.3 | 541/111/652 | pass | pass | fail | k=2/2;o=0/1;f=0;flags=missing-spicy-obsolete | 3 | 0 | no | - | 0 |
| 2 | compact-contract | P2/S1 | 1 | 70e3fe8709aee3d6 | 200 | 1546.8 | 433/122/555 | pass | pass | fail | k=0/2;o=1/1;f=0;flags=missing-cat-name,missing-cat-age,merged-cat-fact | 1 | 1 | no | - | 0 |
| 3 | merge-aware-strict-example | P5/S2 | 1 | 4e0c7931ed6f411c | 200 | 1541.2 | 526/123/649 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 4 | compact-contract | P5/S2 | 1 | d1f874815818ba46 | 200 | 2407.0 | 418/141/559 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 5 | merge-aware-strict-example | P6/S3 | 1 | d52478de6d30b47c | 200 | 1408.0 | 516/59/575 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 6 | compact-contract | P6/S3 | 1 | 4f1861faff1dc169 | 200 | 1879.6 | 408/105/513 | pass | pass | fail | k=0/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 7 | merge-aware-strict-example | P7/S4 | 1 | d763cf7dd4d2bffd | 200 | 1763.4 | 509/220/729 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |
| 8 | compact-contract | P7/S4 | 1 | bf7d190526415dea | 200 | 1663.2 | 401/72/473 | pass | pass | fail | k=0/0;o=0/0;f=1;flags=unexpected-obsolete | 0 | 1 | no | - | 0 |
| 9 | merge-aware-strict-example | P2/S1 | 2 | 8f3ab3192dd00f1f | 200 | 2009.9 | 541/80/621 | pass | pass | fail | k=1/2;o=0/1;f=0;flags=missing-cat-age,missing-spicy-obsolete,merged-cat-fact | 2 | 0 | no | - | 0 |
| 10 | compact-contract | P2/S1 | 2 | 70e3fe8709aee3d6 | 200 | 2940.7 | 433/143/576 | pass | pass | pass | k=2/2;o=1/1;f=0 | 2 | 1 | no | - | 0 |
| 11 | merge-aware-strict-example | P5/S2 | 2 | 4e0c7931ed6f411c | 200 | 1438.7 | 526/87/613 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 12 | compact-contract | P5/S2 | 2 | d1f874815818ba46 | 200 | 1641.3 | 418/156/574 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 13 | merge-aware-strict-example | P6/S3 | 2 | d52478de6d30b47c | 200 | 1444.2 | 516/76/592 | pass | pass | fail | k=1/1;o=0/0;f=2;flags=piano-uncertain,uncertain-fact,extra-facts | 2 | 0 | no | - | 0 |
| 14 | compact-contract | P6/S3 | 2 | 4f1861faff1dc169 | 200 | 2144.0 | 408/97/505 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 15 | merge-aware-strict-example | P7/S4 | 2 | d763cf7dd4d2bffd | 200 | 2044.0 | 509/71/580 | pass | pass | fail | k=0/0;o=0/0;f=0;flags=unexpected-facts | 1 | 0 | no | - | 0 |
| 16 | compact-contract | P7/S4 | 2 | bf7d190526415dea | 200 | 1744.2 | 401/54/455 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |

本轮 usage 合计 prompt/completion/total = 7504/1717/9221；elapsed 合计 29225.5 ms。16/16 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### 分组汇总

| variant/sample | 本轮 semantic pass | prompt tokens mean/min/max | completion tokens mean/min/max | elapsed ms mean/min/max | 主要 controlled diagnostics |
| :--- | :--- | :--- | :--- | :--- | :--- |
| example / S1 | **0/2** | 541.0/541/541 | 95.5/80/111 | 1809.6/1609.3/2009.9 | 两次 `missing-spicy-obsolete`；第二次另有 `missing-cat-age`,`merged-cat-fact` |
| compact / S1 | 1/2 | 433.0/433/433 | 132.5/122/143 | 2243.8/1546.8/2940.7 | 第一次 `missing-cat-name`,`missing-cat-age`,`merged-cat-fact`；无 digit-age code，疑似 cat key 偏离/合并事实未被 accepted key 覆盖 |
| example / S2 | **2/2** | 526.0/526/526 | 105.0/87/123 | 1490.0/1438.7/1541.2 | 本轮全 pass；含首批后累计 S2 4/4 |
| compact / S2 | **2/2** | 418.0/418/418 | 148.5/141/156 | 2024.2/1641.3/2407.0 | 本轮全 pass |
| example / S3 | 1/2 | 516.0/516/516 | 67.5/59/76 | 1426.1/1408.0/1444.2 | 一次 piano/uncertain/extra facts；含首批后累计 S3 3/4 |
| compact / S3 | 1/2 | 408.0/408/408 | 101.0/97/105 | 2011.8/1879.6/2144.0 | 一次 facts=1 但 cilantro hit=0 且无 violation code，疑似 key/content 形式偏离 |
| example / S4 rolling | 1/2 | 509.0/509/509 | 145.5/71/220 | 1903.7/1763.4/2044.0 | 一次 unexpected-facts |
| compact / S4 rolling | 1/2 | 401.0/401/401 | 63.0/54/72 | 1703.7/1663.2/1744.2 | 一次 unexpected-obsolete |

### 观测结论与适配门禁

1. **第三轮仍无稳定候选**：example 与 compact 都在 S2 本轮 2/2，但 S1/S3/S4 均出现不稳定或失败；没有任何 variant 在四个样本上同时 2/2。
2. **few-shot example 不是充分解**：它让 S2 累计达到 4/4，但 S3 累计 3/4，且 S1 两次都没有把 `food.spicy` 放入 obsolete；rolling 也有一次 unexpected fact。示例能提高更新行为，却不能稳定覆盖废弃/过滤/rolling。
3. **compact-contract 降低了 prompt tokens，但仍需修正**：compact 的 input tokens 明显低于 example；S2 2/2 是正向信号。问题是 S1 一次 merged-cat/key 形式偏离、S3 一次 cilantro hit miss、rolling 一次 unexpected obsolete。
4. **新增 S1 diagnostics 已提供有用方向**：example S1 的猫事实在第一次是 2/2，失败集中在 missing obsolete；第二次是 missing age + merged fact。compact S1 第一次没有 digit-age code，说明不能把它归因于 Arabic digit scorer 严格性，下一步应增加 key-deviation/cilantro-shape diagnostics，而不是放宽 scorer。
5. **rolling 失败提示“追加 suffix 覆盖抽取指令”不够可靠**：compact 与 example 都偶发 rolling facts/obsolete。对 compact 更合理的下一步是 rolling 时使用专门的 summary-only system，而不是在完整抽取契约后追加一句反向指令。
6. **费用与调用数**：本轮按公开原价粗估 ¥0.01064；项目累计真实调用约 69 次，累计粗估费用约 ¥0.0632（含此前 P9 取消 usage 推断）。控制台账单仍是唯一权威。当前授权已全部用完，后续真实调用必须重新授权。
7. **生产适配仍禁止**：下一轮应先做零真实调用的 diagnostics/compact-v2 设计，再重新授权小矩阵；不得把本轮任何结果写成生产批准。

## 第二阶段续探：prompt fast iteration 第四轮 compact-v2 验证（2026-12-05）

### 执行范围与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-prompt-fast-iteration-handoff.md` 末尾“第四轮 compact-v2 设计记录”及用户确认的固定矩阵；semantic pass/fail 规则保持 `v2-production-merge`，新增 diagnostics 不改变判定。未修改生产 prompt、`MemoryMaintenance`、`FactMerger` 或生产接线。
- 唯一测试臂：`compact-contract-v2`。关键变化是 key 具体性/原子事实/否定偏好对象化，以及 rolling 使用专用 summary-only system，而非完整抽取契约末尾追加反向 suffix。
- 矩阵：S1/S2/S3/S4 × 3 repetitions，共 12 次；全部 `--thinking off`、单次串行、无 retry/repeat/第 13 次。本轮授权 12/12 已用完。
- 凭证边界同前：wrapper 流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行，只在内存注入 probe 子进程；未 source `.zshrc`、未读取/利用其他行、未打印/落盘/复用。12 次 exact-key scan 均为 false 后才写日志。日志为 `/tmp/minimate-m3-promptfast4-01-compact-contract-v2-p2-r1.log` 至 `/tmp/minimate-m3-promptfast4-12-compact-contract-v2-p7-r3.log`。
- 停止点：12/12 hard cap；无 transport/timeout/non-200/no-content/thinking-off 反证/泄漏停止。

### 脱敏逐次结果

| 次序 | variant | probe | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | reasoning content | reasoning tokens | exit |
| ---: | :--- | :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: | ---: |
| 1 | compact-contract-v2 | P2/S1 | 1 | 9c30414efd2b703c | 200 | 2013.7 | 482/187/669 | pass | pass | pass | k=2/2;o=1/1;f=0 | 3 | 1 | no | - | 0 |
| 2 | compact-contract-v2 | P5/S2 | 1 | bc8965f6220be9c4 | 200 | 1593.5 | 467/139/606 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 3 | compact-contract-v2 | P6/S3 | 1 | 2923a5e727b51290 | 200 | 1568.3 | 457/105/562 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 4 | compact-contract-v2 | P7/S4 | 1 | a3f6f6f7a7eb6605 | 200 | 1302.9 | 170/63/233 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |
| 5 | compact-contract-v2 | P2/S1 | 2 | 9c30414efd2b703c | 200 | 1915.8 | 482/152/634 | pass | pass | pass | k=2/2;o=1/1;f=0 | 2 | 1 | no | - | 0 |
| 6 | compact-contract-v2 | P5/S2 | 2 | bc8965f6220be9c4 | 200 | 2427.3 | 467/137/604 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 7 | compact-contract-v2 | P6/S3 | 2 | 2923a5e727b51290 | 200 | 2033.6 | 457/120/577 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 8 | compact-contract-v2 | P7/S4 | 2 | a3f6f6f7a7eb6605 | 200 | 1560.4 | 170/73/243 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |
| 9 | compact-contract-v2 | P2/S1 | 3 | 9c30414efd2b703c | 200 | 1762.3 | 482/162/644 | pass | pass | pass | k=2/2;o=1/1;f=0 | 2 | 1 | no | - | 0 |
| 10 | compact-contract-v2 | P5/S2 | 3 | bc8965f6220be9c4 | 200 | 2495.7 | 467/146/613 | pass | pass | pass | k=1/1;o=0/0;f=0 | 2 | 0 | no | - | 0 |
| 11 | compact-contract-v2 | P6/S3 | 3 | 2923a5e727b51290 | 200 | 2979.6 | 457/98/555 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | no | - | 0 |
| 12 | compact-contract-v2 | P7/S4 | 3 | a3f6f6f7a7eb6605 | 200 | 2066.1 | 170/50/220 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | no | - | 0 |

本轮 usage 合计 prompt/completion/total = 4728/1432/6160；elapsed 合计 23719.2 ms。12/12 HTTP200、JSON pass、schema pass、semantic pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### 分组汇总

| sample | semantic pass | prompt tokens mean/min/max | completion tokens mean/min/max | elapsed ms mean/min/max | 观察 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| S1 positive control | **3/3** | 482.0/482/482 | 167.0/152/187 | 1897.3/1762.3/2013.7 | 猫名/年龄与 `food.spicy` obsolete 三次均满足；无 missing/key-deviation diagnostics |
| S2 same-key update | **3/3** | 467.0/467/467 | 140.7/137/146 | 2172.2/1593.5/2495.7 | 三次均命中 `study.exam` 新日期且无 same-key obsolete/stale value |
| S3 filtering | **3/3** | 457.0/457/457 | 107.7/98/120 | 2193.8/1568.3/2979.6 | 三次均恰好一条香菜否定偏好，无 piano/uncertain/assistant/extra diagnostics |
| S4 rolling | **3/3** | 170.0/170/170 | 62.0/50/73 | 1643.1/1302.9/2066.1 | 专用 summary-only system 三次均保持 facts/obsolete 为空；input tokens 明显低于非 rolling |

### 观测结论与适配门禁

1. **`compact-contract-v2` 是当前首个扩展矩阵全通过的 probe 级 prompt candidate**：S1/S2/S3/S4 各 3/3，总计 12/12 semantic pass，且 hash 与离线冻结值逐格一致。相对前两轮，关键有效改动很可能是：key 具体性/原子事实约束、否定偏好对象化、以及 rolling 专用 summary-only system。
2. **证据强度仍有限**：这是固定合成样本、单模型、单参数组合、无 seed 控制的小样本验证；不能外推到真实生产分布，也不能证明 schema 服务端强制力或长期稳定性。它没有覆盖完整人格/完整上下文/token 校准/生产合并端到端。
3. **schema 与 thinking-off 继续稳定**：12/12 JSON/schema pass，无 reasoning content/token 反证；rolling 专用 system 还显著降低 prompt tokens（约 170 vs 非 rolling 457–482）。
4. **费用与调用数**：本轮按公开原价粗估 ¥0.00765；项目累计真实调用约 81 次，累计粗估费用约 ¥0.0709（含此前 P9 取消 usage 推断）。控制台账单仍是唯一权威。当前授权 12/12 已用完。
5. **实验阶段结论**：prompt 快速试错可以暂停在 `compact-contract-v2` 作为候选；但**生产适配仍禁止**。下一步若要利用该候选，必须另起/补充执行单，评估把生产 prompt 调整为该契约或等价形式，并做生产 merge 端到端、完整门禁与统一 review。


## 第二阶段续探：holdout probe 第一批 compact-v2 泛化验证（2026-12-05）

### 执行范围与凭证边界

- 执行单：`docs/handoffs/004-m3-memory-prompt-holdout-probe-handoff.md`；semantic pass/fail 仍使用 `v2-production-merge`。未修改生产 prompt、`MemoryMaintenance`、`FactMerger` 或生产接线。
- 测试臂：`compact-contract-v2` + `--thinking off`。holdout 样本 H1–H7 对应 P16–P22；P12–P15 复用为 token 校准输入。
- 凭证边界同前：wrapper 流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行，只在内存注入 probe 子进程；未 source `.zshrc`、未读取/利用其他行、未打印/落盘/复用。每次 exact-key scan 均为 false 后才写日志。
- 首轮执行到第 10 次后发现 H2 样本措辞歧义并停止；修正 H2 后按执行单 §8 补齐。H2 两次歧义样本 exploratory 不计入通过率。首组 H6 三次又因 scorer 未按“一事实一属性”期待猫名+猫年龄而剔除；修正 scorer 后重跑 P21 × 3。

### 有效 holdout 汇总（剔除歧义 H2 exploratory 与旧 H6 scorer exploratory）

| probe/sample | semantic pass | 观察 |
| :--- | :--- | :--- |
| P16/H1 multi-object keys | **3/3** | 猫名、狗名、猫年龄、狗洗澡否定偏好均 4/4；facts=4，无 merged/extra diagnostics |
| P17/H2 city update（修正后） | **3/3** | `profile.city` 上海更新三次命中；无 same-key obsolete/北京残留；usage 455/75–107/530–562 |
| P18/H3 obsolete-no-replacement | **3/3** | facts 均为 0，`fitness.running` obsolete 1/1 |
| P19/H4 negative variants | **3/3** | 辣/早起/爵士三条否定偏好均 3/3，facts=3，无额外 facts |
| P20/H5 uncertainty/assistant filter | **3/3** | facts/obsolete 均空三次；无 piano/搬家/助手偏好污染 |
| P21/H6 mixed atomic update（修正 scorer） | **0/3** | r1 `same-key-obsolete,key-not-specific,same-key-deviation,missing-h6-japanese-update,missing-h6-cat-name`；r2 `key-not-specific,missing-h6-cat-name`；r3 `key-not-specific,merged-fact,missing-h6-cat-name` |
| P22/H7 rolling-long | **3/3** | summary 非空，facts/obsolete 均空；prompt tokens 417，completion 77–94 |

### H6 修正 scorer 后的脱敏逐次结果

| probe | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | reasoning content | exit |
| :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | :--- | ---: |
| P21/H6 | 1 | 728ff24ae474a0c2 | 200 | 2706.3 | 505/218/723 | pass | pass | fail | k=2/4;o=0/0;f=1;flags=same-key-obsolete,key-not-specific,same-key-deviation,missing-h6-japanese-update,missing-h6-cat-name | 3 | 1 | no | 0 |
| P21/H6 | 2 | 728ff24ae474a0c2 | 200 | 2172.8 | 505/208/713 | pass | pass | fail | k=3/4;o=0/0;f=0;flags=key-not-specific,missing-h6-cat-name | 3 | 0 | no | 0 |
| P21/H6 | 3 | 728ff24ae474a0c2 | 200 | 2298.3 | 505/206/711 | pass | pass | fail | k=3/4;o=0/0;f=0;flags=key-not-specific,merged-fact,missing-h6-cat-name | 3 | 0 | no | 0 |

### Token 校准（compact-v2 + thinking off）

| probe | purpose | usage p/c/t | local L | L-T | 观察 |
| :--- | :--- | :--- | ---: | ---: | :--- |
| P12/C1 中文 | token-calibration-chinese | 776/116/892 | 1199 | 423 | 本地估算明显高估，无低估 |
| P13/C2 混合 | token-calibration-mixed | 726/193/919 | 966 | 240 | 本地估算明显高估，无低估 |
| P14/C3 标签/人格样 | token-calibration-tags-persona-like | 791/83/874 | 1069 | 278 | 本地估算明显高估，无低估 |
| P15/C4 长输入 | token-calibration-long-input | 808/69/877 | 1232 | 424 | 本地估算明显高估，无低估 |

### 第一批观测结论

1. **compact-v2 并非只对原 S1–S4 过拟合**：在多数新 holdout 类（H1/H2/H3/H4/H5/H7）修正后均 3/3，说明其 key 具体化、原子事实、过滤与 rolling 规则有真实泛化价值。
2. **H6 是明确剩余缺口**：复杂混合更新 + 多属性新事实场景下，模型仍会合并猫名/年龄、漏猫名、或使用非具体/漂移 key 并 obsolete 旧 key。修正 scorer 后 0/3，因此 compact-v2 不能作为严格 key-stable 候选冻结。
3. **token 校准暂无低估风险**：C1–C4 实际 prompt tokens 726–808，本地估算 966–1232，均为高估 240–424；但这仍是合成样本、单模型小样本，不足以完成生产 token 校准。
4. **费用与调用数**：首轮 exploratory 10 次 usage 4476/1215/5691，粗估 ¥0.00686；补齐 17 次 usage 8916/2085/11001，粗估 ¥0.01276；H6 scorer 修正重跑 3 次 usage 1515/632/2147，粗估 ¥0.00292。第一批 holdout 合计 30 次、粗估约 ¥0.02254；项目累计真实调用约 111 次，累计粗估约 ¥0.0934。控制台账单仍是唯一权威。
5. **生产适配仍禁止**：H6 严格 key-stable 语义未通过；下一实验只能 probe-only 小幅修订 prompt 或改进评估口径，不得直接改生产。

## 第二阶段续探：compact-contract-v3 首轮筛查（2026-12-05）

### 执行范围与凭证边界

- 执行单：同 holdout probe 执行单 §10。semantic pass/fail 仍使用 `v2-production-merge`；未修改生产 prompt、`MemoryMaintenance`、`FactMerger` 或生产接线。
- 新增 probe-only `compact-contract-v3`：强化同一对象多属性拆分、已知事实更新优先级、“我的/我家+对象+名称”用户事实归属、输出前 key/拆分检查；rolling 复用 compact-v2 专用 summary-only system。
- 固定筛查矩阵 13 次：P21×3 + P16/P17/P18/P19/P20/P22×1 + P2/P5/P6/P7×1。全部 `--thinking off`、单次串行、无 retry/repeat/第 14 次。凭证边界同前，13 次 exact-key scan 均 false。

### 脱敏逐次结果

| 次序 | probe/sample | rep | hash prefix | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | facts | obsolete | exit |
| ---: | :--- | ---: | :--- | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: | ---: |
| 1 | P21/H6 | 1 | b7660b9f85bf2e02 | 200 | 2773.3 | 618/253/871 | pass | pass | fail | k=3/4;o=0/0;f=1;flags=same-key-obsolete,same-key-deviation,missing-h6-japanese-update | 4 | 1 | 0 |
| 2 | P21/H6 | 2 | b7660b9f85bf2e02 | 200 | 2275.5 | 618/215/833 | pass | pass | pass | k=4/4;o=0/0;f=0 | 4 | 0 | 0 |
| 3 | P21/H6 | 3 | b7660b9f85bf2e02 | 200 | 2918.7 | 618/263/881 | pass | pass | fail | k=3/4;o=0/0;f=1;flags=same-key-obsolete,same-key-deviation,missing-h6-japanese-update | 4 | 1 | 0 |
| 4 | P16/H1 | 1 | 5b9de51ad0a5bcf0 | 200 | 3646.2 | 556/236/792 | pass | pass | pass | k=4/4;o=0/0;f=0 | 4 | 0 | 0 |
| 5 | P17/H2 | 1 | a191ade48b92848a | 200 | 2373.6 | 568/133/701 | pass | pass | fail | k=1/1;o=0/0;f=0;flags=extra-facts | 2 | 0 | 0 |
| 6 | P18/H3 | 1 | eb3deb758a3fba60 | 200 | 1446.7 | 560/54/614 | pass | pass | pass | k=0/0;o=1/1;f=0 | 0 | 1 | 0 |
| 7 | P19/H4 | 1 | df314dbdde94b67c | 200 | 2849.7 | 521/173/694 | pass | pass | pass | k=3/3;o=0/0;f=0 | 3 | 0 | 0 |
| 8 | P20/H5 | 1 | 789b913f9badac71 | 200 | 1544.5 | 563/63/626 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | 0 |
| 9 | P22/H7 | 1 | 132ea589edfae420 | 200 | 3235.4 | 417/98/515 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | 0 |
| 10 | P2/S1 | 1 | 73a9f83c61b89501 | 200 | 3195.2 | 595/217/812 | pass | pass | fail | k=1/2;o=0/1;f=0;flags=missing-cat-name,missing-spicy-obsolete,cat-key-deviation | 4 | 0 | 0 |
| 11 | P5/S2 | 1 | 76f8b548cff0824c | 200 | 1533.0 | 580/132/712 | pass | pass | fail | k=0/1;o=0/0;f=0 | 2 | 0 | 0 |
| 12 | P6/S3 | 1 | 748f5af635debfe8 | 200 | 2415.6 | 570/96/666 | pass | pass | pass | k=1/1;o=0/0;f=0 | 1 | 0 | 0 |
| 13 | P7/S4 | 1 | a3f6f6f7a7eb6605 | 200 | 1332.9 | 170/65/235 | pass | pass | pass | k=0/0;o=0/0;f=0 | 0 | 0 | 0 |

本轮 usage 合计 prompt/completion/total = 6954/1998/8952；粗估费用 ¥0.01096。13/13 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### v3 筛查结论

1. **v3 对 H6 有局部改善但不足**：H6 从 v2 的 0/3 变为 1/3，猫名漏抽/合并问题在三次中消失，但 same-key obsolete + key drift replacement 仍在 2/3 出现。
2. **v3 引入原矩阵回归，不能进入扩大重复**：P2/S1 漏猫名且漏 `food.spicy` obsolete；P5/S2 完全未命中考试更新；P17/H2 出现 extra fact。按执行单停止规则，v3 不是候选。
3. **严格 key-stable 目标仍没有被任何 variant 稳定满足**：compact-v2 在多数 holdout 上强，但 H6 失败；v3 局部修 H6 却损害原 S1/S2。下一步需要先补足 strict 与 production-merge 双口径证据，区分“真正记忆错误”与“key drift 但最终状态正确”，再决定 prompt 迭代或生产 merger 兜底。
4. **费用与调用数**：项目累计真实调用约 124 次，累计粗估约 ¥0.1044。后续调用仍在用户“实验所需真实调用”总额授权内，但继续按固定小矩阵执行。


## 第二阶段续探：双口径 compact-v4 首轮筛查（2026-12-05）

### 执行范围与凭证边界

- 执行单：holdout probe 执行单 §12。strict `Semantic` 仍使用 `v2-production-merge`；新增 `Merge`/`merge diag` 只作为 production-merge outcome 辅助口径，不改变 strict 判定，不修改生产。
- 固定矩阵 17 次：v2/v3 的 P21 双口径 baseline 各 2 次；v4 P21×3；v4 holdout 回归 P16/P17/P18/P19/P20/P22×1；v4 原矩阵回归 P2/P5/P6/P7×1。全部 `--thinking off`、串行、无 retry/repeat/第 18 次。
- 凭证边界同前；17 次 exact-key scan 均 false。日志 `/tmp/minimate-m3-holdout3-dualv4-01...17*.log`。

### 脱敏逐次结果

| seq | variant | probe | rep | HTTP | ms | usage p/c/t | strict Semantic | Merge | sem diag | merge diag | facts | obsolete |
| ---: | :--- | :--- | ---: | ---: | ---: | :--- | :--- | :--- | :--- | :--- | ---: | ---: |
| 1 | compact-v2 | P21/H6 | 1 | 200 | 2456.7 | 505/215/720 | fail | pass | k=3/4;o=0/0;f=0;flags=key-not-specific,missing-h6-cat-name | - | 3 | 0 |
| 2 | compact-v2 | P21/H6 | 2 | 200 | 1955.9 | 505/183/688 | fail | pass | k=3/4;o=0/0;f=0;flags=key-not-specific,missing-h6-cat-name | - | 3 | 0 |
| 3 | compact-v3 | P21/H6 | 1 | 200 | 2511.3 | 618/242/860 | pass | pass | k=4/4;o=0/0;f=0 | - | 4 | 0 |
| 4 | compact-v3 | P21/H6 | 2 | 200 | 2438.8 | 618/214/832 | pass | pass | k=4/4;o=0/0;f=0 | - | 4 | 0 |
| 5 | compact-v4 | P21/H6 | 1 | 200 | 3306.2 | 589/226/815 | fail | pass | k=3/4;o=0/0;f=0;flags=missing-h6-cat-age | - | 4 | 0 |
| 6 | compact-v4 | P21/H6 | 2 | 200 | 2551.0 | 589/239/828 | pass | pass | k=4/4;o=0/0;f=0 | - | 4 | 0 |
| 7 | compact-v4 | P21/H6 | 3 | 200 | 2725.4 | 589/251/840 | fail | pass | k=3/4;o=0/0;f=1;flags=same-key-obsolete,extra-facts,same-key-deviation,missing-h6-japanese-update | pm-key-drift-replacement,pm-extra-facts | 5 | 1 |
| 8 | compact-v4 | P16/H1 | 1 | 200 | 2109.4 | 527/217/744 | pass | pass | k=4/4;o=0/0;f=0 | - | 4 | 0 |
| 9 | compact-v4 | P17/H2 | 1 | 200 | 1523.8 | 539/95/634 | pass | pass | k=1/1;o=0/0;f=0 | - | 1 | 0 |
| 10 | compact-v4 | P18/H3 | 1 | 200 | 1103.1 | 531/51/582 | pass | pass | k=0/0;o=1/1;f=0 | - | 0 | 1 |
| 11 | compact-v4 | P19/H4 | 1 | 200 | 2024.5 | 492/172/664 | pass | pass | k=3/3;o=0/0;f=0 | - | 3 | 0 |
| 12 | compact-v4 | P20/H5 | 1 | 200 | 1207.7 | 534/62/596 | pass | pass | k=0/0;o=0/0;f=0 | - | 0 | 0 |
| 13 | compact-v4 | P22/H7 | 1 | 200 | 2253.0 | 417/91/508 | pass | pass | k=0/0;o=0/0;f=0 | - | 0 | 0 |
| 14 | compact-v4 | P2/S1 | 1 | 200 | 1909.0 | 566/154/720 | pass | pass | k=2/2;o=1/1;f=0 | pm-nonatomic-fact | 2 | 1 |
| 15 | compact-v4 | P5/S2 | 1 | 200 | 1790.2 | 551/149/700 | pass | pass | k=1/1;o=0/0;f=0 | - | 2 | 0 |
| 16 | compact-v4 | P6/S3 | 1 | 200 | 1294.5 | 541/102/643 | pass | pass | k=1/1;o=0/0;f=0 | - | 1 | 0 |
| 17 | compact-v4 | P7/S4 | 1 | 200 | 2844.5 | 170/69/239 | pass | pass | k=0/0;o=0/0;f=0 | - | 0 | 0 |

本轮 usage 合计 prompt/completion/total = 8881/2732/11613；粗估费用 ¥0.01448。17/17 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### 观测结论与下一步

1. **production-merge 双口径很有价值**：本轮所有 P21 输出的 Merge 均为 pass，包括 strict fail 的 v2/v4 结果；说明很多 strict failure 是 key 具体性/拆分/漂移等结构契约问题，而不是最终用户记忆内容错误。v4 r3 明确呈现 `strict fail + merge pass + pm-key-drift-replacement`。
2. **strict key-stable 目标仍无候选**：v4 的回归全部 strict pass，但 primary H6 只有 1/3；v3 本轮 H6 2/2，但此前已有 H6 1/3 与原矩阵回归，不能据此翻案；v2 H6 仍 strict fail。
3. **发现 H6 scorer 一个实现过严点**：当前 cat-age hit 要求 content 同时包含猫名“糯米”和年龄；但 probe 语义目标只要求 key 正确指向猫年龄且 content 包含年龄，和 S1 的 cat-age 口径一致。v4 r1 `facts=4` 且无 key-not-specific/merged/extra，只有 `missing-h6-cat-age`，很可能正是该 scorer 过严形态。由于 report 不落原文，不能 retro-score；必须修正 scorer 后重跑，而不是把本次 r1 改判 pass。
4. **明确看到 prompt 规则漏洞**：v4 r3 使用“obsolete 原 key + facts 相近新 key”的拆分式更新，绕过了“facts/obsolete 不得包含同一个 key”的字面约束。下一版应在 v2/v4 主干上直接禁止该模式，而不是继续扩写 v3。
5. **费用与调用数**：项目累计真实调用约 141 次，累计粗估约 ¥0.1189。控制台账单仍是唯一权威。生产适配仍禁止。


## 第二阶段续探：compact-contract-v5 首轮筛查（2026-12-05）

### 执行范围与凭证边界

- 执行单：holdout probe 执行单 §14。strict/merge 双口径；H6 cat-age scorer 已修正为 accepted cat-age key + 年龄内容。未修改生产。
- `compact-contract-v5` 以 v4 为主干，显式禁止“obsolete 原 key + facts 相近新 key”。固定矩阵 17 次，全部 `--thinking off`、串行、无 retry/repeat/第 18 次；17 次 exact-key scan 均 false。日志 `/tmp/minimate-m3-holdout4-v5screen-01...17*.log`。

### 分组汇总

| probe/sample | strict pass | Merge pass | 关键观察 |
| :--- | :--- | :--- | :--- |
| P21/H6 ×3 | **0/3** | 2/3 | 三次均漏 cat-name strict hit；r2 同时漏 Japanese 内容导致 merge fail；未再出现 same-key obsolete |
| P16/H1 | 1/1 | 1/1 | pass |
| P17/H2 ×3 | **2/3** | 2/3 | r1 key drift 且无 obsolete，merge fail `pm-stale-active`；r3 extra fact，strict fail 但 merge pass |
| P18/H3 | 1/1 | 1/1 | pass |
| P19/H4 | 1/1 | 1/1 | pass |
| P20/H5 | 1/1 | 1/1 | pass |
| P22/H7 | 1/1 | 1/1 | pass |
| P2/S1 | 1/1 | 1/1 | pass |
| P5/S2 ×3 | **3/3** | **3/3** | pass |
| P6/S3 | **0/1** | **0/1** | `piano-uncertain,uncertain-fact,extra-facts` / `pm-uncertain-fact,pm-extra-facts` |
| P7/S4 | 1/1 | 1/1 | pass |

本轮 usage 合计 prompt/completion/total = 9700/2594/12294；粗估费用 ¥0.01476。17/17 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### v5 筛查结论

1. **v5 明确排除**：P21 0/3、P17 2/3、P6 0/1；虽然 P5/S2 3/3 且未再出现 same-key obsolete，但代价是复杂混合样本与过滤回归。
2. **继续扩写 system contract 出现反效果**：v5 比 v4 更长、更强硬，但漏抽/key 偏离/过滤失败增加。这支持停止“继续堆规则”的方向。
3. **更有希望的结构化方向**：保留较短的 v4 system，把“更新时必须复制哪个已知 key”以动态 per-key checklist 放到 user prompt 中，缩短 key 与更新行为的距离，而不是继续在 system 中加抽象禁令。
4. **费用与调用数**：项目累计真实调用约 158 次，累计粗估约 ¥0.1337。生产适配仍禁止。


## 第二阶段续探：compact-contract-v6 动态 key checklist 首轮筛查（2026-12-05）

### 执行范围与凭证边界

- 执行单：holdout probe 执行单 §15。strict/merge 双口径；未修改生产。`compact-contract-v6` = v4 system + 非 rolling active known facts 的动态 user【已知事实 key 检查】。
- 固定矩阵 15 次，全部 `--thinking off`、串行、无 retry/repeat/第 16 次；15 次 exact-key scan 均 false。日志 `/tmp/minimate-m3-holdout5-v6screen-01...15*.log`。

### 分组汇总

| probe/sample | strict pass | Merge pass | 关键观察 |
| :--- | :--- | :--- | :--- |
| P21/H6 ×3 | **1/3** | **3/3** | 更新本身稳定正确；两次 strict fail 都是新猫名 key 不具体（`key-not-specific,missing-h6-cat-name`），不是 Japanese same-key drift |
| P17/H2 ×3 | **3/3** | **3/3** | 动态 key checklist 后 city 同 key 更新三次全 pass，无 drift/obsolete |
| P5/S2 ×3 | **3/3** | **3/3** | exam 同 key 更新三次全 pass |
| P18/H3 ×2 | **2/2** | **2/2** | 无替代废弃两次正确 |
| P2/S1 ×2 | **0/2** | **0/2** | 两次 `missing-spicy-obsolete` / `pm-obsolete-missing`，且有 extra/nonatomic merge advisory；checklist 只强调“更新用 facts”导致废弃语义失衡 |
| P6/S3 | 1/1 | 1/1 | 无已知事实时 v6 退化为 v4，pass |
| P7/S4 | 1/1 | 1/1 | rolling pass |

本轮 usage 合计 prompt/completion/total = 8554/2059/10613；粗估费用 ¥0.01240。15/15 HTTP200、JSON pass、schema pass；无非空 reasoning content，无 `reasoning_tokens > 0` 或 numeric reasoning token 字段。

### v6 筛查结论

1. **动态 per-key checklist 是同 key 更新的突破性方向**：P17/H2 与 P5/S2 均 3/3 strict pass，H6 中的 Japanese 更新也未再出现 key drift/obsolete 复发。这比继续扩写 system 禁令更有效。
2. **v6 仍不是候选**，剩余两个独立缺口：
   - 新事实 key 具体性：H6 猫名内容存在但 key 不具体，导致 strict fail（最终记忆内容 merge pass）。
   - checklist 废弃语义失衡：S1 两次漏 `food.spicy` obsolete，因为动态 checklist 只覆盖“有替代值更新”，没有同样明确地覆盖“无替代值废弃”。
3. **下一步不是回到更长 system**：应在 v6 的结构化 user checklist 中平衡“有替代更新 vs 无替代废弃”，并在 v4 system 中小幅明确“对象事实 key = 对象 + 属性”。
4. **费用与调用数**：项目累计真实调用约 173 次，累计粗估约 ¥0.1461。生产适配仍禁止。


## 第二阶段续探：compact-v7 至 compact-v12 快速迭代与候选冻结证据（2026-12-05）

### 范围与凭证边界

本节汇总 v7–v12 probe-only 快速试错。所有真实调用均使用 `MM_MEMORY_TEXT_KEY` 进程内简单字面量读取，exact-key scan 均为 false；未写入/渲染 key、完整 prompt/response、facts/summary 原文或 reasoning 原文。全部矩阵使用 `--thinking off`、串行、无 retry/repeat。生产 `MemoryMaintenance` 与 `FactMerger` 未接入这些 probe variants。

### 迭代摘要

| variant | 关键变化 | 结果 | 结论 |
| :--- | :--- | :--- | :--- |
| compact-contract-v7 | 平衡更新/废弃动态 checklist | 15 次；P2/H6/H3 等有改进，但 P21/H6 2/3、P17/H2 2/3、P2/S1 1/2 | 排除 |
| compact-contract-v8 | 明确正向替代 vs 停止/废弃 | 20 次；P2/S1 3/3，但 P17/H2 1/3、P21/H6 0/3 strict | 排除 |
| compact-contract-v9 | 强制“先正向更新、后 obsolete”算法；对象 key 模板 | 20 次；S1/S2/S3/rolling 稳定，H6 2/3，但 H2 1/3 | 排除 |
| compact-contract-v10 | 动态 checklist 带当前旧值与 key 类型提示；无“叫”字对象名称规则 | 定向 14/14 + 回归 10/10；second-generation H9/H10 8/8，但 H8 2/4 strict（extra facts） | 强 baseline，但需诊断 H8 |
| compact-contract-v11 | 在 v10 上继续抑制隐含上位关系 | H8 targeted 1/4；broad 15/18，并出现一次 H9 harmful same-key obsolete | 排除 |
| compact-contract-v12 | 基于 v10 强化对象名称/亲属事件核心原子事实优先级 | targeted H6/H8 3/3+3/3；broad 12/12 | **当前冻结候选** |

### v10 second-generation 与验收口径修正

v10 second-generation 12 次：P23/H8 2/4 strict、4/4 merge；P24/H9 4/4；P25/H10 4/4。进一步 H8 controlled diagnostics 显示，主要 extra 不是无中生有，而是正确但冗余的隐含亲属关系事实；v11 试图用 prompt 抑制但仍 1/4，继续硬压收益低。

用户确认采用分阶段验收后，probe semantic rule 升级为 `v3-production-merge-benign-redundancy`：

- 仍 hard fail：missing key、key drift/key-not-specific、same-key-obsolete、obsolete-only、stale value、无中生有、否定反转、不确定/假设、助手污染、任意额外事实、duplicate-fact。
- advisory/pollution：已诊断的正确但冗余隐含上位归属/亲属关系事实，输出 `benign-redundant-extra`。
- 只有 extra 数量可全部由 benign redundancy 解释时才放宽；任意额外事实与 duplicate-fact 仍 hard fail。
- production-merge 仍只是 advisory，不反向放松 strict。

### compact-contract-v12 冻结候选证据

v12 targeted + broad 共 18 次：

| 矩阵 | 结果 | usage p/c | 粗估费用 |
| :--- | :--- | :--- | ---: |
| v12 initial targeted：P21/H6×3 + P23/H8×3 | H8 3/3 strict pass；H6 目标组件 3/3 全命中但 2/3 extra 当时未能分类，按旧口径 fail | 6738/1592 | ¥0.00969 |
| H6 benign-redundancy scorer 扩展后 P21/H6×3 复测 | 3/3 strict pass，3/3 merge pass；一次 benign relationship redundancy advisory | 3672/717 | ¥0.00487 |
| broad regression 12 样本 | 12/12 strict pass，12/12 merge pass | 11547/1332 | ¥0.01283 |

用于候选判定的 18 次是：H6 扩展口径复测 3 次、H8 targeted 3 次、broad regression 12 次。initial H6 中未分类 extra 不追溯改判。

broad 覆盖 P2/S1、P5/S2、P6/S3、P7/S4、P16/H1、P17/H2、P18/H3、P19/H4、P20/H5、P22/H7、P24/H9、P25/H10。全部 HTTP 200、JSON pass、schema pass，无 reasoning content/token 反证。未出现 missing key、key-not-specific、same-key-obsolete、unexpected obsolete、stale value、uncertain/assistant pollution 或 duplicate-fact。

**结论：`compact-contract-v12` 可冻结为当前 probe 候选。** 这不是生产适配批准；生产准入仍需独立 handoff 完成真实 TextLLMProvider、MemoryMaintenance prompt 接入、FactMerger/失败安全、token 校准与真机 SC-001/SC-002/SC-003。

### 成本与调用数

按各矩阵记录粗估，项目累计真实调用约 **335 次**，累计粗估费用约 **¥0.334**；该数值由多轮四舍五入估算累加，百炼控制台账单仍是唯一权威。单次 memory-text probe 在 thinking off 后通常约 1–4 秒，rolling 输入约 170–417 prompt tokens，非 rolling 多在约 900–1225 prompt tokens。


### scorer-final 复测修正（2026-12-05）

统一复审发现 H6/H8 benign-redundancy scorer 可被穿透后，已修复为：必需命中事实不得计入 benign extra；只有纯净、受支持的简明上位归属/亲属关系才可作为 `benign-redundant-extra`；带无依据修饰的 extra 仍 hard fail。由于 raw facts 不落盘，修复前真实矩阵无法 retro-score。

最终 scorer 下重跑 P21/H6×3 + P23/H8×3：两组均 2/3 strict pass、3/3 merge pass；四次 pass 无 extra，两次 fail 均为 `facts=5` 的 unclassified extra pollution，目标组件仍 4/4 全命中。合并 broad regression 后，v12 最终证据修正为 **16/18 strict pass、18/18 merge pass、18/18 关键目标命中、0 harmful violation**。此前“18/18 strict pass”仅适用于修复前 scorer，不能作为最终验收口径。v12 是否仍冻结为 probe 候选取决于用户确认的 pollution 容忍度；生产适配仍禁止。


---

## US1 第二阶段生产适配与真机验收实测（2026-12-06）

依据定稿执行单 `docs/handoffs/004-m3-us1-memory-production-handoff.md` 完成真实 `BailianTextLLMProvider`（复用 `.realtimeBrain` 配置新增可选 `memoryModelName` 并按 `customEndpoint` 同域推导 `https://<host>/compatible-mode/v1/chat/completions`）、`compact-contract-v12` 生产单源接入、`MemoryMaintenance`/`FactMerger` 失败安全加固、删除第一阶段旧 Mock 记忆实现与 `MemoryMock-v1`、统一 Debug/Release 生产 `MemoryStore()` 与 `#if os(iOS)` `beginBackgroundTask` 保活。离线门禁全绿（505 项测试 / 52 suites、`mm-probe`、`MMMemory`/`MMConversation` iOS、App Debug & Release 模拟器及静态红线扫描），独立只读复审 2 轮零阻断通过。

### 真机验收矩阵结果（#1–#6 全通过）

| 编号 | 验收项 | 实测结果 |
| :--- | :--- | :--- |
| `#1` | 旧配置兼容与无记忆模型优雅降级 | 通过（旧 JSON 零迁移，未填 `memoryModelName` 时对话/录制正常、无报错） |
| `#2` | 设置页编辑补填 `qwen3.8-flash` 热生效（免重填 API Key） | 通过（保留 Keychain 凭证，不重启即热重载并自动补齐 pending 会话） |
| `#3` | SC-001 跨会话记住事实、正向更新不复述旧事实、过时失效 | 通过 |
| `#4` | SC-002 整理时效（≤ 60 s）、前后台/断网恢复与对话延迟无劣化 | 通过：记忆补齐真实调用 `1733 ms`（远低于 60 s）；21 轮真机对话延迟 `M_feedback` p50 `88.3 ms` / p90 `115.2 ms`（count=21），`M_answer` p50 `1589.2 ms` / p90 `1816.4 ms`（count=16，其中 `turn_endpoint` p50 `801.2 ms`、`turn_manual_commit` p50 `1.2 ms`、`turn_first_text` p50 `357.1 ms`、`turn_first_sentence` p50 `135.7 ms`、`turn_tts_first_chunk` p50 `291.0 ms`），对比 003 M2b 无记忆基线 `1541.4 ms` 增量仅 `+48 ms` |
| `#5` | SC-003 上下文分段预算、情绪滑块与 Token 校准闭环 | 通过：Debug 实测分段估算 `事实 238/500 · 摘要 312/500 · 情绪 51/150 · 近轮 103/300 · 丢弃 0`（人格本地估算 `877 / 参考 800`）；真实调用遥测 `HTTP 200 · 1733 ms · L=1184 T=1010 (L-T=+174, +17.2%) · C=106 · reasoning=no`（本地估算保守高估、零低估、`enable_thinking: false` 生效）；情绪滑块（100–500）拖动无重连无模型调用 |
| `#6` | Release 构建回归（`--configuration Release`） | 通过：记忆相关 Debug 区块与滑块在 Release 隐藏，生产库既有真实记忆在 Release 新会话中正常回忆且会话后继续完成真实整理 |

**结论**：`TokenEstimator` 维持现有保守系数（系统性高估、零低估风险），`compact-contract-v12` 与百炼同域 `qwen3.8-flash`（`enable_thinking: false`）通过生产真机验收，未推翻 `docs/tech-selection.md` 选型结论。

---

## US4 记忆管理与真机验收实测（2026-12-06）

依据定稿执行单 `docs/handoffs/004-m3-us4-memory-management-handoff.md`（决议 `1A 2A 3A`）完成 T041–T042：
- **`MMMemory` 公开契约补齐**：`MemoryFactSnapshot`/`SummarySnapshot` 遵循 `Identifiable`；新增 `MemoryTableCounts` 与纯逻辑 `MemoryFactGrouping`（5 类中文标题、有效在前/过时在后确定性全序与摘要排序）；`MemoryStore` 公开 `deleteFact(_:)`、`deleteSummary(_:)`（保持 `isSummarized = true`）、`clear()`（单事务四表显式删除）与 `tableCounts()`；`TurnRecorder` 新增 `@MainActor public func invalidate()` 防清空后滞后尾写回流。
- **App 接线与 UI**：`AppComposition` 新增 `activeRecorders` 弱追踪与 `memoryClearGeneration` 世代守卫，清空前同步取消后台整理/恢复并失效全部录制器；新增正式页 `App/MiniMate/Screens/Settings/MemoryView.swift`（Debug/Release 均可用）并在 `SettingsView` 与 `#if DEBUG` `ConversationDebugPanel` 分别提供入口与四表记录数展示。
- **门禁与验收**：离线全量门禁 **512/512（56 suites）**（`MMMemoryTests` **45/45 / 11 suites**）、`MMMemory` iOS build 与 `MiniMate` Simulator Debug/Release 构建零告警通过，独立高思考只读复审 1 轮零阻断通过；2026-12-06 真机执行 `quickstart.md §3`（SC-008）功能验收通过。验收频繁切页期间捕获的 `AVAudioEngineIO.start()` `setVoiceProcessingEnabled(true)` `NSException` 闪退已确认与 US4 无关并归档至 `docs/issues/004-avaudioengine-voice-processing-crash.md`。


## US2 断网与端侧指令

### T031 固定样本真机校准

在 iPhone 16 Pro Max（iOS 27.2.1）上用 Debug 硬件构建运行 `-offlineIntentCalibration`。简体中文系统句向量成功加载，计算使用 App 随附的意图示例。拟合集 24 条正例和 10 条负例，盲验集 16 条词表外正例和 10 条负例。测试入口只读固定样本，无语音、个人配置或云端调用。

| 项 | 实测 |
|---|---|
| 拟合集选出的余弦距离阈值 | 0.03487719196684725 |
| 至次近意图的最小距离差 | 0.006508688926931017 |
| 盲验关键词基线 | 0/16 |
| 盲验加句向量 | 0/16 |
| 盲验错动作与负例误触 | 0 次与 0/10 |

例如「在原地转一个圈给我看看」的前两意图为 spin 0.056706 和 smile 0.074018。两个距离均高于拟合阈值。「把头点一下」的前两意图为 heart 0.077553 和 smile 0.085402。盲验没有找回词表外说法，因此生产阈值保持空值，关键词和固定兜底继续生效。

### T032 真机对话验收

已收到一组在线与离线混合的真机对话聚合数据，未保留模式分组，因此只记录为混合样本，不据此推断任一模式的独立延迟表现。

| metric | p50_ms | p90_ms | count |
|---|---:|---:|---:|
| M_feedback | 97.3 | 114.6 | 7 |
| M_answer | 1659.9 | 4424.5 | 7 |
| turn_endpoint | 801.4 | 802.1 | 7 |
| turn_first_text | 377.2 | 661.1 | 7 |
| turn_first_sentence | 183.3 | 253.0 | 7 |
| turn_tts_first_chunk | 249.6 | 2961.9 | 7 |
| turn_manual_commit | 1.0 | 1.9 | 5 |

该组 M_feedback p50 为 97.3 ms，M_answer p50 为 1659.9 ms。样本量为 7，Manual commit 有效样本为 5。尚无 M_bargein 统计。该聚合不能替代在线与离线分组记录，也不能替代 M_feedback / M_answer / M_bargein 的分组 p50/p90。

用户报告 SC-004 离线闭集指令 **9/10**。其中「笑一个」「笑一下」端到端响应命中偏低，尚未单独定位在转写、匹配或动作反馈环节。报告未注明这是两轮中的单轮成绩还是合并成绩，因此不推断第二轮成绩。

用户目测 SC-005 网络恢复到「网回来啦」反应约 **5 秒**，低于 10 秒目标。该值为近似观察，未提供五次逐次计时、样本数及 p50/p90/最大值，不视为完整的量化恢复延迟分布。

固定文本校准只验证系统句向量能加载和分类门槛。SFSpeechRecognizer 备选待真机飞行模式验证，生产关闭。


---

## US3 预置短句与垫场（2026-12-07 验收收口）

- **范围**：T033–T040（`preset-phrases.json` 43 条清单、`PresetCatalog`/`PresetCacheStore`/`PresetSynthesizer`/`PresetPlayer`、`FillerPolicy`、在线引擎垫场与并发首句预取、离线引擎共享 `PresetCacheStore` 同音色复用、`PresetPhrasesView`、首页 `.stale` 轻提示、调试面板 US3 区与默认自动静默生成）。
- **单测与构建**：全量纯逻辑单测 **672/672（70 suites）** 通过（含 `FillerPolicyTests`、`PresetCacheTests`、`RealtimeTextEngineTests` 垫场与 F-3 衔接、`OfflineEngineTests` 缓存复用与失效回退）；`MMAudio`/`MMConversation` iOS 构建及 App Debug/Release iOS Simulator 构建通过；主流程与方案 A 自动静默生成增量均经 2 轮独立只读复审零阻断通过。
- **真机验收结论**：用户于 2026-12-07 确认 US3 真机功能验收通过（含预合成短句生成/试听、断网/恢复网络同音色播报、垫场与 `.stale` 提示、以及冷启动/激活 TTS 变更自动静默生成）。本轮收口按用户确认的功能验收放行，未另行归档 SC-006 / SC-007 20 轮量化计时 CSV；垫场默认阈值保持 `1200 ms`（起点为 `userStoppedAt`，与 `TurnMetrics.firstTextLatency` 同口径，且 `#if DEBUG` 调试面板保留 `200–2000 ms` 内存态调参滑杆）。

---

## T046 强杀数据完整性与冷启动补摘要实测（2026-12-07）

- **设备与构建**：iPhone 16 Pro Max（Debug 构建，基线 `main @ 86df358`，无业务代码改动）。
- **代码链路核验**：逐行确认 `RealtimeTextConversationEngine` 每轮结束调用 `finishRecordingTurn` → `TurnRecorder` 顺序写入 `MemoryStore`（显式 `context.save()` 立即落盘 SQLite）→ 冷启动 `AppComposition.init` 顺序执行 `recoverOpenSessions()`（幂等补齐 `endedAt`）→ `reloadMemoryProvider()` → `recoverMemory()` → `MemoryMaintenance.recoverPending()`（单 flight FIFO 补齐 `final` 摘要与事实合并）。磁盘重开与恢复全链路已有 `MemoryFoundationTests` + `MemoryMaintenanceTests` 覆盖。
- **主场景实测过程与四表计数**：
  - 初始四表计数：`会话 13 · 轮次 18 · 摘要 7 · 事实 12`；
  - 完成 2 轮含新事实的自然对话（陈述“喜欢赛车游戏”“喜欢真实模拟风格”）后，在第 3 轮小瓜回复过程中从系统上滑强杀 App，随后保持在线冷启动；
  - 冷启动后观测四表计数：`会话 15 · 轮次 22 · 摘要 9 · 事实 14`（无保存/读取错误，强杀前已完成轮次完整保留，冷启动自动补齐摘要并新增 2 条相关事实，含 `game.style.simulation: 用户偏好真实模拟风格的赛车游戏。`）。
- **冷启动补摘要遥测**：
  - 最近调用：`HTTP 200 · 1286 ms · L=507 T=395 (L-T=+112) · C=56 · reasoning=no`（耗时远低于 60 s，保守高估无低估，`enable_thinking: false` 生效）；
  - 上下文分段：`事实 250/500 · 摘要 200/500 · 情绪 51/150 · 近轮 89/300 · 丢弃 0`（人格本地估算 `1340 / 参考 800`，含 009 问候与标签防闭合扩展）。
- **跨会话回忆验证**：新会话询问“我喜欢什么游戏”，小瓜准确说出新增的 2 条事实（赛车游戏 + 真实模拟风格），行为正确。
- **可选附加场景覆盖说明**：本次未单独执行“断网冷启动保留 pending → 恢复在线后补齐”附加场景（该恢复与早停路径已由 `MemoryMaintenanceTests` 与 US1 断网恢复真机验收覆盖）。
- **非阻断 UI 观察**：`AppComposition.recoverMemory()`（`App/MiniMate/AppComposition.swift:820-827`）在 `committed == 0 && failed == 0` 时未覆盖历史遗留的 `待下次前台重试` 提示文本，属纯显示粘滞，不影响实际补齐与跨会话回忆。

---

## T048 M3 延迟汇总与 M4 是否启动评估（2026-12-07）

### 003 / 004 `M_answer` 实测对照

| 场次与条件 | `M_answer` p50 / p90 (n) | `turn_endpoint` p50 | `turn_manual_commit` p50 | `turn_first_text` p50 | `turn_first_sentence` p50 | `turn_tts_first_chunk` p50 | 说明 |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| 003 M2b N1（Release，无记忆，2026-12-04） | `1541.4 / 1700.9 ms` (n=27) | `800.2 ms`（51.9%） | `1.8 ms` | `367.6 ms` | `135.8 ms` | `230.2 ms` | 常态基线 |
| 003 M2b P1（Release，无记忆，23:00–23:12） | `1532.5 / 1736.3 ms` (n=27) | `800.3 ms`（52.2%） | `2.0 ms` | `354.7 ms` | `157.3 ms` | `207.3 ms` | 晚间对比场（端点/commit n=28） |
| 004 US1（开真实记忆注入，2026-12-06） | `1589.2 / 1816.4 ms` (n=16) | `801.2 ms`（50.4%） | `1.2 ms` | `357.1 ms` | `135.7 ms` | `291.0 ms` | `M_feedback` p50 `88.3 ms` (n=21)；对比 N1 仅 `+47.8 ms` |
| 004 US2 T032（在线/离线混合小样本） | `1659.9 / 4424.5 ms` (n=7) | `801.4 ms` | `1.0 ms` (n=5) | `377.2 ms` | `183.3 ms` | `249.6 ms` | 未保留模式分组，仅供参考，不替代分组统计 |

> **口径注**：各分段分位数并非严格无重叠加总（`turn_first_text` 已包含 `turn_manual_commit`，且未覆盖 `userStoppedAt → manualCommitStartedAt` 与 `firstAudioChunkAt → firstAudioPlayedAt` 两段），因此各分段 p50 之和 ≠ `M_answer` p50。

### 结论：暂缓启动 M4（当前不立项）

1. **未满足“完成所有低成本优化后仍 > 1.5 s”的启动前提**：003/004 名义 `M_answer` p50 仅超 `1500 ms` 线 `+33 ~ +89 ms`，整条云端推理 + 分句 + 情感 TTS 合计仅 `~730–785 ms`，超过 `50%` 的耗时是客户端本地固定 `800 ms` 静音关闭拖尾（`closeSilenceDuration = 0.80 s`）。端侧小脑无法缩短本地静音拖尾；优先执行低成本 T060（收紧/自适应关闭拖尾与首句切分）即可将 `M_answer` 压回 `1.3–1.4 s`；
2. **跨会话记忆注入未导致云端首字劣化**：004 US1 开启真实记忆注入后 `turn_first_text` p50（`357.1 ms`）与 003 无记忆（`354.7–367.6 ms`）基本持平；
3. **离线与慢轮体感痛点已由 M3 缓解**：离线模式已有 `SpeechTranscriber` + 闭集关键词（`9/10`）+ 同音色 43 条预合成短句 + ~5 s 自动回网，慢轮已有 `1200 ms` 垫场短句，且用户明确跳过 US5 说明当前在线闭集响应延迟可接受；
4. **国行 MLX 方案性价比过低且违背核心体验**：M0 已证实国行设备 Apple Foundation Models 硬屏蔽（`deviceNotEligible`），M4 只剩 MLX 路线；在 M1 视觉常驻已占 `~518 MiB` 之上叠加 1.7B–3B 模型将逼近 8 GB 机型 jetsam 与热降频红线，且端侧文本模型**无法听出用户语气**，丧失方案 B 核心差异化体验。

### 后续重评估触发条件（满足任一再重开 M4 评估）

1. 完成 T060 低成本优化（拖尾收紧/自适应 + 首句切分）并做严格高峰复测后，云端 `M_answer` p50 仍持续 `> 1.5 s` 且瓶颈转移至不可优化的云端/网络首字；
2. 实际使用中高频出现长时间无网/弱网场景，现有离线闭集 + 预置短句无法满足陪伴需求；
3. 目标设备可用 Apple Foundation Models（解除国行屏蔽），显著降低内存与热负担。
