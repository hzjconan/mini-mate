# 014 Phase 6 · T035-P 作品派生信息提取执行单

- 用户已批准实验后的 B、C 分工，实施后通过独立复审，随 [T035-P 个人版验收](014-phase6-treasure-gag-position-handoff.md#个人版验收)收口。此单仅覆盖本次迁移。
- 沿用隔离实施。主会话设计，一名实施员写入，独立只读复审。
- Git 基线为 main @ 8bb16c7，实施前工作树 ce14fb1 含既有 34 个修改和 4 个未跟踪文件，全部保留。
- 决议为先保存原作，笑话一次生成主体及梗点，故事只生成主体，脑筋急转弯新增一次只生成梗点，谜语不请求。
- 遵守宪章、AGENTS.md 和[现行架构决策](../../specs/014-treasure-box/contracts/capabilities.md#现行架构决策)。禁读用户配置、真实库及录音，禁调远端模型实测。验收前不勾任务、不提交推送、不改台账和地图。

## 上篇

### 1. 目标与证据

个人版 [T035-P](../../specs/014-treasure-box/tasks.md#个人版日常接梗) 已有可空字段、软冷却、权限过滤和实时指令更新。现行提取在同一批次既还原原作又压缩梗点，鸡蛋例句六次中五次返回空。FzN081BN 的 60 次合成文本对照中，A、B、C 各 16 次，人工可用分别 3、15、16 次。B 的笑话主体命中 12/12，原 K 为 11/12。只说明该开发集表现。未测完整生产合并链路，不据此放行正式 R8。

### 2. 拍板决议

1. 原作提取移除 gag 任务和字段。保留精确原文、来源、权限、猜测确认及全部独立提取守卫。
2. 新笑话用 B，替换既有单件 K 调用。故事继续用原始 K。新脑筋急转弯用 C，获准将这一件的题面与已存谜底发给同一记忆整理模型一次。仅处理现行 K 许可范围的新增作品，不带提示、历史、用户标识、其他作品或转写上下文。
3. 分字段校验、独立接受，不用端侧语义判断，不让派生失败回滚原作。写回梗点成功才刷新其可用上下文。保持主体 K/Q 算法、使用权限、七天软冷却及 50 条随机上限。

## 下篇

### 3. 接线与基线

下列 Swift 源码相对 Packages/MiniMateKit/Sources。MMMemory/MemoryMaintenance.swift:138 把 enableLookup 传入独立整理。App/MiniMate/AppComposition.swift:1111 在日常路径启用。MMMemory/TreasureFinalCollection.swift:388 只遍历事务返回的 created，原主体任务共用截止时间，单次最多 5 秒。MMMemory/MemoryStore+Treasure.swift:361 原先在入库后通知 App，彼时派生结果尚未返回。AppComposition.swift:763 的回调负责同步和通知活动引擎。

### 4. 改动表

| 范围 | 职责 |
| --- | --- |
| MMCore/Treasure/TreasureCapabilities.swift、MMMemory/TreasureIndependent.swift | 移除原作阶段梗字段和传递 |
| MMCore/Treasure/TreasureLookup.swift、TreasureGag.swift，MMMemory/TreasureFinalCollection.swift | 单件路由、结构化请求、结果校验与截止 |
| MMMemory/MemoryStore+Treasure.swift、MemoryStore.swift | 按版本写入有效字段，保留原作及使用记录，通知成功变更 |
| MMCore/MemoryRequestPreview.swift、App/MiniMate 的 AppComposition 和 Screens/Settings/TreasureBoxView | 对齐预览、实时刷新、发送范围与费用说明 |
| MMMemoryTests/TreasureFinalCollectionTests、MMConversationTests/TreasurePlaybackEngineTests、必要的相关测试 | 替身与集成断言 |
| 014 的 spec、plan、data-model、contracts、tasks、research、quickstart | 当前决议、实验结论及真机复核 |

不重做语音、反馈、邀请或通用偏好。无新库表、额外驱动、自动重试、重扫历史或旧作品重讲补写。既有梗点和稳定 ID 保留。

### 5. 行为契约

| 类型 | 仅发送 | 输出 |
| --- | --- | --- |
| 笑话 | 正文 | subject 和可空 gag |
| 故事 | 正文 | 原 kq_subject_v1 |
| 脑筋急转弯 | 单件题面和答案 | 可空 gag |
| 谜语 | 无 | 无 |

沿用原 K 业务资格和同一已授权提供者。仅独立策略、启用派生、本次事务新增、来源有效、未停用且当前许可有效时执行。仅点名作品不得因派生扩大使用权限。冷启动只按既有获准补收规则，绝不读旧收藏补发。发前、收到结果和实际写入时核对许可、截止、会话、库版本、作品 ID、修订、类型、正文和必要的谜底。取消、撤销、停用、删除、过期、改版或条件不明即放弃。

主体沿用单主体规范，梗点沿用 20 字建议、30 字硬上限及结构检查。字段缺失、空或类型错误不连累另一有效字段。结构冲突、重复键或未约定字段不能绕过既有拒绝规则。允许一个事务写入两个通过校验的字段。派生写入不递增库版本或修订，不改时间、来源和权限，存储失败按事务回滚派生变更。入库与撤权的通知不能丢失。只在本机 Debug 既有会话预览中展示请求，禁止向普通诊断或日志输出内容。

### 6. 实施顺序

先对齐个人版规格、宪章检查和契约。先测请求边界、部分成功和失效，再拆分生产请求与写入。最后验证提交后刷新、预览分组、设置说明与端到端替身。

### 7. 验证矩阵

| 场景 | 必须断言 |
| --- | --- |
| 本批含四类，另有重复与停用 | 四类分别最多 1、1、1、0 次，重复与停用不发，原作请求不再产出 gag |
| 笑话主体或梗点单独损坏 | 另一有效字段仍可写回，原作和版本不变，Q 仍只用主体 |
| 脑筋急转弯 | 只发题面、谜底，不带提示或闲聊，绝不建主体，不给挑战等待指令泄底 |
| 过期、撤权、迟到、写失败 | 不回滚已入库原作，不污染后续作品或缓存，失败不重试 |
| 更新与回归 | 新梗成功可用于后续普通闲聊；旧库、故事、谜语、无标及改写路径保持兼容 |

运行 `bash scripts/agent-check.sh test --filter 'TreasureFinalCollectionTests|TreasureGagTests|gagLiveReply|phase5PersonalCloseout'`、全量 `bash scripts/agent-check.sh test`、`bash scripts/agent-check.sh build-ios` 和带 `--configuration Release` 的同一入口、`git diff --check`。另核实工作树指纹和新增测试收集情况。

### 8. 交付及止损

实验结论仅写脱敏计数。个人版真机用新合成作品检查「整理链路」、详情、下一次实时指令和冷却。需要超出单件发送范围、追加请求或放宽权限时停报。台账与地图待用户验收后更新。

## 复审闭环记录

隔离实施经两轮标准档独立只读复审。第一轮发现撤权未及时终止单件派生等待，以及 JSON 字符串内的逗号与右括号可能导致整个对象被误拒。先以阻塞替身及异常字段复现，再把独立接收流绑定至同一取消信号，结构检查只识别字符串外的尾逗号。第二轮通过。

定向 68 项及全量 1,377 项测试通过，无跳过或已知失败。模拟器 Debug 和 Release 均构建成功，仅见已有 AppIntents 和 AvatarScreen 提示。审查员核对实施方日志，未独立重跑。脑筋急转弯在生产请求中以 question、answer 两字段区分实验中拼接的两段内容。合入后的真机和线上模型端到端表现待验。
