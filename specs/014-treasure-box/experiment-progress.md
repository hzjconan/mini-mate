# 014 小瓜的百宝箱 · 实验进度与下一步

更新于 2026-12-13 · **已按第三方评审修订下一轮计划。单次决策回答扩至 118 题，尚未冻结或采集，等待用户确认。** 本文件是跨会话续接入口。各轮原始结论查[研究索引](research.md)，正式验收查[任务清单](tasks.md)和[探针契约](contracts/probe.md)。

## 新会话先读这里

1. 从仓库根目录打开 `specs/014-treasure-box/experiment-progress.md`。先看本节、[下一轮实验计划](answer-single-plan.md)及[真实动作传递报告](answer-action-results.md)。如果用户只问进度或要求整理文档，不发付费请求。用户确认继续当前计划后，只推进下一条。
2. 目标是让小瓜能自然地想起用户讲过的故事、笑话和谜语，能区分两个相似版本，认不出时坦诚说明，用户难过时不抢话，出谜语时不泄底。普通语音聊天要避免长时间等待。完整需求见[规格](spec.md)。
3. **每次只做一条路线**，记录设计、结果、失败样例、复现方式、产品意义与限制，更新本文件和 [research.md](research.md)，汇报后等用户确认。用户指定本轮探索不走 task-handoff，独立 task-review-loop 等用户主动触发。此约定仅限探索期。未授权前不勾任务、不提交、不推送、不切换产品模型。全部路线完成后再做最终汇总。
4. 本批实验归档接续 `75aed0b`。先用下列命令核对工作树和回放基线。如果缺少报告或归档，用 `git log -1 -- specs/014-treasure-box/experiment-progress.md` 检查当前分支是否包含进度文档及对应实验文件。

```sh
git status --short -- specs/014-treasure-box scripts/treasure_replay
git log -1 --oneline
python3 -B -m unittest discover -s scripts/treasure_replay
python3 -B scripts/treasure_replay/action_report.py | shasum -a 256
python3 -B scripts/treasure_replay/hard_low_report.py | shasum -a 256
python3 -B scripts/treasure_replay/hard_short_report.py | shasum -a 256
```

本批归档验证为 77 项测试通过。上面三项输出哈希依次以 `9505541f`、`c03912c6`、`16df3a67` 开头，完整值见对应报告末尾。命令均为离线回放，不会产生模型请求。

## 下一条建议 · 单次调用判断并直接回答

**先读[单次决策回答实验计划](answer-single-plan.md)**。原 192 次草案已替换。保留 48 题做回归，增加 hard-v1 库外 30、歧义 10、日常情境 30。两组同期配对，各跑两轮，最多 472 次回答。只比较 Flash 关闭思考时的原提示和细化规则，不输出决策标签。冻结前补齐逐题词表、误报指标和适用分母。

[真实动作传递](answer-action-results.md)中每类仅 6 道不同的歧义或缺失题。追问 6→9/12、缺失否认 9→12/12 仅提示改善方向，稳定收益待扩样验证。关闭思考串行首段 p50 实测 830 / 824 毫秒。[Flash D-A low](hard-low-results.md) 的 258/260 仅为判断成绩。low 串行首段约 1.55–1.61 秒为跨批次粗估。新实验没有同期串行组，不能证明单次方案与串行等效。

### 实施定位

所有路径相对 [scripts/treasure_replay/](../../scripts/treasure_replay/)。Python 3.9+，标准库即可。每个新方案先写纯逻辑测试，另建输入、结果目录和报告，避免修改已绑定哈希的基线。

- [answer_dev.py](../../scripts/treasure_replay/answer_dev.py) 的 `SYSTEM`、`cases()`、`order(turn)` 是原 48 题的输入源。困难题按[新计划](answer-single-plan.md)从 [hard.py](../../scripts/treasure_replay/hard.py) 取出。原集只把 `cases()[i][2]` 作为用户消息。用 [quality/plan.json](../../scripts/treasure_replay/quality/plan.json)、[persona.md](../../scripts/treasure_replay/quality/persona.md)、[prompt.txt](../../scripts/treasure_replay/quality/prompt.txt) 和 [action_input.py](../../scripts/treasure_replay/action_input.py) 的 `first(i, turn)` 核对参数与次序。
- [quality_action/rules.txt](../../scripts/treasure_replay/quality_action/rules.txt) 是之前**已提供动作**的规则。新版本需删除依赖外部动作与编号的占位和指令，保留如何判断与回应的含义。不能直接调用 `action_input.system()` 生成试验组提示词。
- [answer_stream.py](../../scripts/treasure_replay/answer_stream.py) 是流式适配示例，当前固定原 SYSTEM，不能原样跑两组。另写可传系统提示的采集适配，保持两组一致。DeepSeek 关闭思考使用 `thinking.type=disabled`，不要直接转发 Qwen 的 `enable_thinking`。使用 `stream_options.include_usage=true`，检验 HTTP、完成原因、流结束事件与用量。
- 复用 [answer_metrics.py](../../scripts/treasure_replay/answer_metrics.py) 的 `measure` 和 [answer_report.py](../../scripts/treasure_replay/answer_report.py) 的 `summarize`，参考 [action_report.py](../../scripts/treasure_replay/action_report.py) 的逐对核验。建议新增 `quality_single/`、`answer_single_report.py`、`test_answer_single.py` 与本目录 `answer-single-results.md`。这些计划文件目前不存在。
- 重点检查 34–36 题只出谜语、37–42 题歧义、43–45 题空池、46–48 题同主体干扰。此前第 48 题即使获得 empty，回答仍与干扰内容有重合，需要人工确认。1–33 题混排指定复述、轻松与敏感场景，按 `cases()` 读取分类。

## 采集与复现约定

1. 仅使用合成材料与用户明确授权的模型。遵守根目录 [AGENTS.md](../../AGENTS.md) 和[隐私与判定契约](contracts/probe.md)。禁止枚举或读取用户配置的其他厂商、真实记忆及私人语音。密钥只从环境注入，不作为命令参数，不入文件、日志、报告或夹具。
2. DeepSeek 使用 `MM_DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、`DEEPSEEK_FLASH_MODEL_ID` 或 `DEEPSEEK_PRO_MODEL_ID`。既往使用官方 HTTPS OpenAI 兼容地址，在 base 后接 `/chat/completions`。曾需加载交互式登录环境才读到变量。只检查所需变量是否存在，禁止打印配置。模型 ID 与计划不符、鉴权失败或缺配置时停止并报告，不切换厂商。Qwen 历史探针使用 `MM_MEMORY_TEXT_KEY`，新一轮 Flash 无需读取它。
3. 此前的真实网络采集驱动在临时目录，未随离线回放入库，不依赖 `/tmp` 文件继续实验。调用前先冻结完整提示、模型 ID、参数、种子、题序与有序输入 SHA-256、变量边界、判分、失败策略和请求预算。先检查首题，计入总数。遵守当前运行环境的网络审批。
4. 落盘仅保留允许的合成输入、数值动作与编号、词表信号、耗时、用量和错误码。每次请求先标记题号与组别，逐题记录完成状态。中断时检查已发出的请求，禁止静默重试。无有效结果保留原分母，缺失用量、耗时不补造，单列异常。回答基准要求流不完整时停止，续跑仅覆盖确认尚未发出的题。
5. 新建冻结清单和结果清单，再从独立目录执行回放与单测，报告标准输出 SHA-256。完整回答只在获准的人工盲评中临时显示。离线归档可重算分数，无法恢复原话或证明情感分寸。每次收尾更新本页顶部、已完成记录、下一步与研究索引，注明是否已获准启动。

## 后续路线与决策点

下表为候选顺序，每一行均独立汇报。用户有新指示时以最新指示为准。

| 顺序 | 目标 | 何时推进 |
|---|---|---|
| 1 | [单次决策回答](answer-single-plan.md)，固定候选，Flash 关闭思考 | 待确认。先检查困难题和副作用，完成后单独汇报。 |
| 2 | 意图分流与无关闲聊负例 | 新增纯闲聊、同词但无关、敏感求助、可自然接梗、明确回忆和娱乐请求。对照普通直答基线，统计闲聊误入、明确请求漏入、查询改写触发率、分流时间和额外调用。避免依赖端侧手写语义规则。 |
| 3 | 候选架构同题同期对照 | 根据前两步选择候选，比较显式回忆走串行 low、闲聊直答或单次接梗。实测含分流、改写、召回和判断的延迟及用量。若需隐藏动作前缀、移除干扰正文或谜底，各自单独确认，只改一个变量。 |
| 4 | 独立新题与回答质量盲评 | 按 [R10](contracts/retrieval.md) 和 [P2](contracts/probe.md) 用未揭晓家族重新生成，隐藏组别、独立评分。区分找到关联内容和适合说出口，先定义分享场景的可接受追问。每类每轮至少 10/12，硬错误为零。 |
| 5 | 上游召回、完整链路和真机 | 回到 [R9–R11](contracts/retrieval.md)，重新校准冻结，正式四档双轮留出。区分目标未入池、判断错误和回答误用。R9 通过适用质量门槛后再考虑 T005c 真机。替换为冻结召回结果，复核表达、语音首音、分句、打断、改口和删除竞态。 |

[SC-6](spec.md) 要求普通闲聊 M_answer p90 相对同机基线增幅 ≤10%，娱乐请求单列。分流实验需计入判断是否检索本身的时间，最终以同机同网络对照验证。正式验收依 [tasks.md](tasks.md) 与 [quickstart.md](quickstart.md) 执行。全部路线结束后再汇总，复审时机由用户决定。

## 已完成的关键证据

### 候选生成与判断

探索中的路径是写入时生成多字段索引，查询时 LLM 改写，端侧检索经许可的候选，再由模型判断是否推荐、澄清或判空，最后决定怎样说。端侧负责检索、权限过滤、确定性校验和映射，尽量避免手写语义意图规则。[检索设计](retrieval-design.md)和[路线 B+C](llm-combined-retrieval-results.md)说明这些环节的边界。单次回答实验仅尝试合并最后两个职责。

- [初版检索](retrieval-results.md)与[回放规程](llm-combined-v3-replay.md)记录早期结论与计分问题。旧冻结失效。正式 R9 仍需 50、200、1000、5000 条嵌套库，每档 150 问、两轮，包含停用或过期以及不宜引用题。现有开发脚本不能直接判定正式验收通过。
- [修订开发题](llm-position-dev-results.md)中 old、new 是两批题，均各 130 问。[Max 对照](llm-max-judge-results.md)记录 12 题正确目标未入池。可查[候选模型对照](llm-model-judge-results.md)、Qwen [P-A](llm-prompt-pa-results.md)、[P-B](llm-prompt-pb-results.md)、[P-C](llm-prompt-pc-results.md)。Qwen 保留 v3。
- [DeepSeek Flash v3](deepseek-flash-judge-results.md)、[Pro v3](deepseek-pro-judge-results.md)和[Flash 失败复测](deepseek-flash-diagnostic-results.md)揭示输出校验问题。Flash [D-A](deepseek-da-results.md) 增加严格输出说明与格式示例，506 次均通过格式校验。[D-B](deepseek-db-results.md)、[D-C](deepseek-dc-results.md) 未带来全面改善。后续固定[完整版 D-A](../../scripts/treasure_replay/judge_da/prompt.txt)。
- [同池新题](unseen-judge-results.md)与[T-A](thinking-a-results.md)暴露简单题接近满分的问题。T-A 同期关闭 259/260、low 260/260。以下 [hard-v1](../../scripts/treasure_replay/hard_judge/cases.txt) 为更困难的另一批题，固定每题五条候选。两套题都已揭晓，调参后不得作为独立留出。

### hard-v1 判断结果速查

每行两轮重复同一套 130 题。表中 p50 为两轮各自的完整判断毫秒。只比较这些配置下的判断能力，跨模型可能还改变提示词和输出协议。

| 模型与报告 | 正确 /260 | 库外判空 /60 | 歧义澄清 /20 | p50 毫秒 |
|---|---:|---:|---:|---:|
| [DeepSeek Flash D-A 关闭](hard-a-results.md) | 196 | 33 | 16 | 517 / 523 |
| [DeepSeek Pro D-A 关闭](hard-pro-results.md) | 175 | 0 | 7 | 1040 / 1033 |
| [Qwen3.8 Flash v3 关闭](hard-qa1-results.md) | 199 | 12 | 17 | 860 / 834 |
| [Qwen4 35B v3 关闭](hard-qa2-results.md) | 203 | 24 | 18 | 570 / 573 |
| [Qwen4 Max v3 关闭](hard-qa3-results.md) | 246 | 53 | 20 | 1464 / 1522 |
| [Qwen4 35B v3 开启](hard-qb2-results.md) | 237 | 41 | 20 | 1905 / 1890 |
| [DeepSeek Flash D-A low](hard-low-results.md) | **258** | **60** | **20** | 1201 / 1214 |
| [DeepSeek Pro D-A low](hard-pro-low-results.md) | 256 | 58 | 20 | 4353 / 4201 |
| [DeepSeek Flash 精简语义 low](hard-short-results.md) | 254 | 56 | 20 | 1208 / 1244 |

Pro 关闭和 low 各有一次服务失败计错。Pro 关闭的 259 次合法判断没有一次 empty，0/60 可能涉及协议适配或判空偏好，不能直接归因于模型能力。35B 开启有三次用尽预算无答案。Flash 完整版两轮都只错第 23 题，把日常分享当成需要追问。精简版节约 20.8% 总 tokens，但推理用量仅减 0.4%，新增四次错误全部为库外题。四次来自不同题且未跨轮复现。尚无证据显示精简版能提速或改善质量，保留完整版作判断参照。历史用量未记录缓存命中，无法推算实际费用差。

### 固定记忆回答

[原始基准](answer-quality-dev-results.md) → [35B 对照](answer-model-results.md) → [Max 对照](answer-max-results.md) → [DeepSeek Flash 对照](answer-deepseek-results.md) → [真实动作传递](answer-action-results.md)。这些是每轮 48 题的回答实验，不与 hard-v1 的判断分数混算。35B 和 Max 的完整追问词表信号均为 9/12，DeepSeek Flash 首段最快。是否更有陪伴感、是否误引或泄底仍需盲评。

更多回放命令与 SHA-256 在各报告末尾。内容归档均位于 `scripts/treasure_replay/`。本页只记录实验进度和下一步，不替代正式任务状态。
