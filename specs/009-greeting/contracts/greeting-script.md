# Contract: 固定脚本、随机问题与主动触发匹配

**Feature**: `009-greeting` | **Modules**: `MMConversation`（脚本 / 触发策略）、`MMAudio`（匹配器）

## 单源脚本

| ID | 规则 |
|---|---|
| GS-1 | `GreetingQuestion.defaultBank` 至少包含 4 个问题；初版精确集合以 data-model.md 表为准。 |
| GS-2 | `GreetingScript.lines.count == 3`；第 1、2 句逐字固定，第 3 句为本次选中的问题文本。 |
| GS-3 | 第 1 句 emotion 为 `happy`，且 `actions == [.init(action: .wave, charOffset: 0)]`；第 2 句为 `gentle`；第 3 句为 `playful`；其余 action 均为空。 |
| GS-4 | 每句非空、不含 emoji / 颜文字 / `<` 标签；`plainText` 与各句拼接一致，供上下文同步、诊断和 DEBUG 预览使用。 |
| GS-5 | 初版 `catalogVersion == 1`；修改任一固定句子、问题文本或问题 ID 时必须递增 `catalogVersion`；测试断言当前版本。 |

## GreetingPlanner

| ID | Given | When | Then |
|---|---|---|---|
| GP-1 | bank 有 N ≥ 2、无 lastQuestionID | `makeScript(lastQuestionID: nil, selectionIndex: i)`，其中 `0 <= i < N` | 选中 `bank[i]`，script 第 3 句为对应文本 |
| GP-2 | bank 有 N ≥ 2、lastQuestionID 有效且候选排除后剩 M 个 | `makeScript(lastQuestionID: last, selectionIndex: i)`，`0 <= i < M` | 在排除 last 的候选中按原顺序选第 i 个，绝不等于 last |
| GP-3 | bank 只有 1 个问题、lastQuestionID 就是它 | `makeScript` | 允许重复该唯一问题，不崩溃 |
| GP-4 | 注入合法 selectionIndex 序列 | 连续生成 | 输出 deterministic，可直接断言 questionID 序列 |
| GP-5 | 不注入 selectionIndex | 生成任意脚本 | 结果仍来自 bank，且 bank > 1 时同样不得等于当前 lastQuestionID；不要求测试随机分布 |
| GP-6 | bank 为空 / 存在空文本 / 重复 id | 初始化或生成时 | 失败为编程错误（测试用 precondition / fatal error 语义），不得静默输出坏脚本 |
| GP-7 | 跨启动恢复“上一次实际播放”的 lastQuestionID | 第一次生成后把该 questionID 作为第二次输入 | 两次 questionID 不同（bank > 1 时） |

## SelfIntroCommandMatcher

匹配输入是端侧识别在 gate close 时的**最新可用转写**；匹配器本身不感知 partial / final 状态。先 `normalize`，再规则判断。

`normalize`：去掉所有空白；统一常见中英文标点；去掉句末语气词（呀 / 啊 / 吧 / 呢 / 嘛 / 哈）及结尾问号 / 感叹号；剥离开头“小瓜”“小瓜，”等称呼。

### 正向例（必须 true）

| ID | 输入或端侧近似输出 |
|---|---|
| SI-P1 | 介绍一下你自己 |
| SI-P2 | 自我介绍一下 |
| SI-P3 | 小瓜，介绍一下你自己 |
| SI-P4 | 介绍一下你自己吧 |
| SI-P5 | 你是谁 |
| SI-P6 | 你到底是谁呀 |
| SI-P7 | 你是做什么的 |
| SI-P8 | 你是干什么的 |
| SI-P9 | 你能做什么 |
| SI-P10 | 你能干什么呀 |

允许等价规则覆盖“介绍下你自己 / 给我介绍一下你自己 / 你自我介绍一下”等自然变体。

### 负向例（必须 false）

| ID | 输入 | 理由 |
|---|---|---|
| SI-N1 | 介绍一下这个功能 | 对象不是小瓜自己 |
| SI-N2 | 介绍一下今天的新闻 | 对象不是小瓜自己 |
| SI-N3 | 别介绍你自己 | 否定 |
| SI-N4 | 不用介绍你自己 | 否定 |
| SI-N5 | 我不想听你介绍 | 否定 / 拒绝 |
| SI-N6 | 你刚才介绍了什么 | 元讨论，不是请求 |
| SI-N7 | 你介绍了你自己吗 | 询问事实，不是请求 |
| SI-N8 | 我介绍一下我自己 | 用户介绍自己 |
| SI-N9 | 你给我介绍个对象 | “对象”语义歧义且不是自我介绍 |
| SI-N10 | 你好小瓜 | 称呼但无请求 |

### 匹配规则

| ID | 规则 |
|---|---|
| SI-1 | 仅当规范化后的整句表达“让小瓜介绍自己 / 询问小瓜身份或用途”时返回 true；长句中夹带其他明确任务（如“顺便讲个笑话”）不命中。 |
| SI-2 | 上表正向例必须全部 true。 |
| SI-3 | 上表负向例必须全部 false。 |
| SI-4 | 空串、纯标点、只叫“小瓜”均 false。 |
| SI-5 | 不确定时 false；宁可走普通在线对话，也不可误拦截。 |
| SI-6 | matcher 不访问网络、不依赖当前模型配置、不记录转写内容。 |

## GreetingAutoTriggerPolicy

`evaluate` 优先级从上到下，首个命中的条件决定输出；任何 `nil` 状态在输入构造阶段先解析为保守值（未连接 / 不在前台 / 忙碌）。

| 顺序 | 条件 | Evaluation |
|---|---|---|
| AT-1 | `hasConsumedFirstGreeting == true` | `shouldFire=false, shouldRemainPending=false, reason=.alreadyConsumed` |
| AT-2 | `isOfflineTransport == true` | `shouldFire=false, shouldRemainPending=true, reason=.offline` |
| AT-3 | `connectionState != .connected` | `shouldFire=false, shouldRemainPending=true, reason=.notConnected` |
| AT-4 | `!isAvatarScreenVisible || !isAppActive` | `shouldFire=false, shouldRemainPending=true, reason=.notForeground` |
| AT-5 | `isMuted || isCapturePaused` | `shouldFire=false, shouldRemainPending=true, reason=.mutedOrPaused` |
| AT-6 | `!isEngineIdle` | `shouldFire=false, shouldRemainPending=true, reason=.engineBusy` |
| AT-7 | 以上都不满足 | `shouldFire=true, shouldRemainPending=false, reason=.ready` |

首次自动触发失败后，`shouldRemainPending` 语义由调用方用于“本轮前台会话继续等待下一次空闲机会”；如果直到退出都没成功，不额外持久化失败状态，下次连接重新评估。
