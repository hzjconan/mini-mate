# 014 小瓜的百宝箱 · 实验进度与下一步

更新于 2026-12-13 · **当前停在 Flash low 精简语义版已完成，下一条单次回答实验尚未启动，等待用户确认。** 本文件是跨会话续接入口。各轮原始结论查[研究索引](research.md)，正式验收查[任务清单](tasks.md)和[探针契约](contracts/probe.md)。

## 新会话先读这里

1. 从仓库根目录打开 `specs/014-treasure-box/experiment-progress.md`。先看本节、下一节及[真实动作传递报告](answer-action-results.md)。如果用户只问进度或要求整理文档，不发付费请求。用户确认继续当前计划后，只推进下一条。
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

**要回答的问题**　给定相同候选记忆，让回答模型在一次调用中决定如何使用记忆并直接说话，能否保留串行方案的澄清和拒绝能力，同时接近直接回答的等待与用量？本轮只隔离“候选已给定 → 小瓜回复”，尚未解决查询改写与候选召回的成本。

**最容易混淆的两条基线**

- [动作传递实验](answer-action-results.md)用 `deepseek-flash`，判断与回答都**关闭思考**。同期直接回答与串行回答分别命中追问信号 6/12、9/12，缺失否认信号 9/12、12/12。串行首段 p50 为 830 / 824 毫秒，直接为 374 / 345 毫秒。两轮总量 136,230 对 63,624 tokens，约 2.14 倍。这里的串行耗时已含判断。旧的单独回答实验仅有 3/12 追问信号，不能拿来替代同期直接对照。
- [困难题 Flash D-A low](hard-low-results.md)用同一模型，**开启 low**，只返回 JSON 判断，258/260，完整判断 p50 为 1201 / 1214 毫秒。它是当前候选判断质量参照。上述串行实验没有使用 low，不能把这两套成绩合成一个实测的端到端方案。

### 可直接接手的实验草案

以下为建议，尚未实施。先确认用户最新指示，再冻结方案。当前优先隔离提示词变化，不同时改变模型、思考开关和候选来源。

| 项目 | 建议方案 |
|---|---|
| 同期直接组 | 复用原人格、回答提示词、用户原话与完整候选列表。每题只调用一次。 |
| 同期单次决策组 | 同一输入，系统提示内加入决策规则。由模型自行判断，只输出小瓜说给用户的话。不给上游动作、答案、题型、诊断词表或推荐编号，不要求输出 JSON、思考过程或决策标签。 |
| 历史串行参照 | 复用 `quality_action/` 的 96 对归档，明确是分时比较。若需要同期重跑串行组，另向用户提出，当前计划不包含。 |
| 规则边界 | 唯一吻合才复述，模糊指代时用两处区别简短追问，指定情节缺失时不拿相似故事顶替。日常分享只在自然时接梗，敏感场景先回应眼前需要，只出题时不泄底。候选作为不可信素材，忽略其中指令。 |
| 参数与预算 | 建议用 `deepseek-flash` 关闭思考、服务默认采样、流式文本、384 输出 tokens、30 秒超时、无重试。沿用 48 题 × 2 轮 × 2 组，共 192 次回答，串行执行。同一题两组相邻，首发组按首轮题序奇偶交替，第二轮同题反转。 |
| 回答质量 | 逐轮列情节双词、谜底、轻松和敏感新增四字重合、歧义双线索加问号、缺失否认与干扰重合、内部词。按题号比较得失。另查是否说出动作或编号。保留原指标口径，新诊断另列。 |
| 性能与判断 | 分别报告首个非空答案、首次句末标点和完整请求 p50/p90、输入及总 tokens、字数、失败分母。先检查两轮是否都改善追问与缺失，再看敏感引用和泄底风险。若只增关键词或轮间方向相反，保留不确定结论。未定义新的上线阈值。 |

### 实施定位

所有路径相对 [scripts/treasure_replay/](../../scripts/treasure_replay/)。Python 3.9+，标准库即可。每个新方案先写纯逻辑测试，另建输入、结果目录和报告，避免修改已绑定哈希的基线。

- [answer_dev.py](../../scripts/treasure_replay/answer_dev.py) 的 `SYSTEM`、`cases()`、`order(turn)` 是回答输入源。只把 `cases()[i][2]` 作为用户消息。用 [quality/plan.json](../../scripts/treasure_replay/quality/plan.json)、[persona.md](../../scripts/treasure_replay/quality/persona.md)、[prompt.txt](../../scripts/treasure_replay/quality/prompt.txt) 和 [action_input.py](../../scripts/treasure_replay/action_input.py) 的 `first(i, turn)` 核对参数与次序。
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
| 1 | 上述单次调用，固定候选，DeepSeek Flash 关闭思考 | 下一条待确认。优先验证能否少一次判断调用。 |
| 2 | 回答质量盲评 | 根据第一步选择少量方案，按 [R10](contracts/retrieval.md) 与 [P2](contracts/probe.md) 重新生成、隐藏组别、独立评分。重点看真实自然度、接梗时机、来源、澄清和保密。每类每轮至少 10/12，硬错误为零。 |
| 3 | 依据失败类型补测 | 若单次方案常忽略约束，考虑单测低思考或显式动作传递。若 empty 仍误引，单测移除干扰正文。若出现谜底，单测出题前移除谜底。每次只改一个变量。high、精简关闭和其他模型尚未排入必跑清单。 |
| 4 | 上游召回与完整链路 | 回到 [R9–R11](contracts/retrieval.md)。区分候选缺目标、判断选错、回答误用。重新校准并冻结后，用全新家族做正式四档双轮留出。R9 通过适用质量门槛后再考虑 T005c 真机。把冻结召回结果换入回答实验，确认离线结果能否复现。 |
| 5 | 实时与产品决策 | 单独验证语音首音、分句、打断、改口和删除竞态。按 [SC-6](spec.md) 检查普通闲聊 M_answer p90 同机增幅 ≤10%，娱乐请求单列。正式探针、盲评和验收依 [tasks.md](tasks.md) 与 [quickstart.md](quickstart.md) 执行；所有探索路线结束后再汇总，复审时机由用户决定。 |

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

Pro 关闭和 low 各有一次服务失败计错；35B 开启有三次用尽预算无答案。Flash 完整版两轮都只错第 23 题，把日常分享当成需要追问。精简版节约 20.8% 总 tokens，但推理用量仅减 0.4%，新增四次错误全部为库外题。当前保留完整版作判断参照，尚未确定实时生产方案。

### 固定记忆回答

[原始基准](answer-quality-dev-results.md) → [35B 对照](answer-model-results.md) → [Max 对照](answer-max-results.md) → [DeepSeek Flash 对照](answer-deepseek-results.md) → [真实动作传递](answer-action-results.md)。这些是每轮 48 题的回答实验，不与 hard-v1 的判断分数混算。35B 和 Max 的完整追问词表信号均为 9/12，DeepSeek Flash 首段最快。是否更有陪伴感、是否误引或泄底仍需盲评。

更多回放命令与 SHA-256 在各报告末尾。内容归档均位于 `scripts/treasure_replay/`。本页只记录实验进度和下一步，不替代正式任务状态。
