# 014 小瓜的百宝箱 · 实验进度与下一步

更新于 2026-12-13 · **原创需求已修订，下一条为新意图路由验证，尚未冻结或启动。多模型协作暂缓。** 本文件是跨会话续接入口。各轮原始结论查[研究索引](research.md)，正式验收查[任务清单](tasks.md)和[探针契约](contracts/probe.md)。

## 新会话先读这里

1. 从仓库根目录打开 `specs/014-treasure-box/experiment-progress.md`。先看本节、下一节、[规格 US6](spec.md)、[探针 P6](contracts/probe.md)、[统一对话路由与按需选模](conversation-routing.md)及[新题验证](route-bg-results.md)。如果用户只问进度或要求整理文档，不发付费请求。用户确认继续当前计划后，只推进下一条。
2. 目标是让小瓜能自然地想起用户讲过的故事、笑话和谜语，能区分两个相似版本，认不出时坦诚说明，用户难过时不抢话，出谜语时不泄底。普通语音聊天要避免长时间等待。完整需求见[规格](spec.md)。
3. **每次只做一条路线**，记录设计、结果、失败样例、复现方式、产品意义与限制，更新本文件和 [research.md](research.md)，汇报后等用户确认。用户指定本轮探索不走 task-handoff，独立 task-review-loop 等用户主动触发。此约定仅限探索期。未授权前不勾任务、不提交、不推送、不切换产品模型。全部路线完成后再做最终汇总。
4. 历史多模型归档见 `c72e826`，本批实验接续 `14fdcaa`。先用下列命令核对工作树和回放基线。如果缺少报告或归档，用 `git log -1 -- specs/014-treasure-box/experiment-progress.md` 检查当前分支是否包含进度文档及对应实验文件。

```sh
git status --short -- specs/014-treasure-box scripts/treasure_replay
git log -1 --oneline
python3 -B -m unittest discover -s scripts/treasure_replay
python3 -B scripts/treasure_replay/route_bg_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bds_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bq_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bd_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bt_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bc_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_ba_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bs_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bf_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_bp_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_b_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_a3_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_a2_report.py | shasum -a 256
python3 -B scripts/treasure_replay/route_a_report.py | shasum -a 256
python3 -B scripts/treasure_replay/gate_report.py | shasum -a 256
python3 -B scripts/treasure_replay/answer_single_report.py | shasum -a 256
python3 -B scripts/treasure_replay/action_report.py | shasum -a 256
python3 -B scripts/treasure_replay/hard_low_report.py | shasum -a 256
python3 -B scripts/treasure_replay/hard_short_report.py | shasum -a 256
```

本批归档验证为 141 项测试通过。上面十九项输出哈希依次以 `38c2299a`、 `8acb2f02`、 `41edda88`、 `f77a1680`、 `603eac30`、 `bf2d8735`、 `4247e1cf`、 `699f0d7f`、 `ef657d37`、 `4018a4e2`、 `279fbe16`、 `0e421179`、 `92bee568`、 `7665ca92`、 `7d7ef94e`、 `1add1bc1`、 `9505541f`、`c03912c6`、`16df3a67` 开头，完整值见对应报告末尾。命令均为离线回放，不会产生模型请求。

## 下一条建议 · 区分任务与素材依赖

**等待用户确认。** 用户明确要求现场创作时，小瓜应直接创作。共同记忆自然融入是加分项。用户点名素材时先核对，明确排除时不使用。实现侧仍要覆盖播放前去重、授权撤回与虚构隔离。阅读 [C5](contracts/conversation.md)、[S1](contracts/storage.md) 和 [Q9](quickstart.md)。

[上一轮](route-bg-results.md)以工具调用为准，指定回忆 96/96，直答 112 次无误调，笑话与故事点播 75/96。含“编”的 24 次里有 14 次直接生成，按新需求可能合理，作品未评。不得修改旧判分、哈希或将已揭晓题作为新留出。

1. 下一条仅按 P6 设计路由实验。保留 [Qwen3.8 Flash 双示范](../../scripts/treasure_replay/route_bg_input.py)作历史对照。按用户目的区分普通点播、原创、复述、改编，独立标注素材必需、可选、不使用。加入用户主动分享、求助、排除历史、引用和撤销。控制同题材的措辞差异，不按单字标注。
2. 先冻结可接受路径、参数、失败策略、分母、预算与隔离规则。直接原创、普通点播漏调和缺素材澄清分别统计。若模型只输出正文，未取得作品证据时只判路径。历史双工具定义能否支持新语义尚待验证。
3. 路由结果单独汇报。C-A、C-B、C-C 依次另行确认。真实检索、独立盲评、去重、成本与真机在完整链路中复核。当前没有执行上述新实验。

## 早期实验口径补充

- [独立串行分流](gate-results.md)与 R-A 为不同批次。原生工具通道是否值得采用需同口径实测。R-C 不自动启动。
- [单次回答](answer-single-results.md)已按[计划](answer-single-plan.md)完成。困难歧义两轮各 1→10/10，库外否认 12→26、15→21/30。非歧义双线索问句 2→11、3→8/60。原集歧义两轮各 4→3/6。细化规则只保留为明确回忆的候选，暂不全量用于闲聊。原始回答未留存，不能确认实际拒绝、误引或自然度。
- 复现见 [answer_single.py](../../scripts/treasure_replay/answer_single.py)、[回放](../../scripts/treasure_replay/answer_single_report.py)及[数值归档](../../scripts/treasure_replay/quality_single/archive.sha256)。本轮网络操作超时 30 秒，D39 首轮直接组完整耗时 46.4 秒，后续需区分单次网络操作与整条请求的时限。

## 采集与复现约定

1. 仅使用合成材料与用户明确授权的模型。遵守根目录 [AGENTS.md](../../AGENTS.md) 和[隐私与判定契约](contracts/probe.md)。禁止枚举或读取用户配置的其他厂商、真实记忆及私人语音。密钥只从环境注入，不作为命令参数，不入文件、日志、报告或夹具。
2. DeepSeek 使用 `MM_DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、`DEEPSEEK_FLASH_MODEL_ID` 或 `DEEPSEEK_PRO_MODEL_ID`。既往使用官方 HTTPS OpenAI 兼容地址，在 base 后接 `/chat/completions`。曾需加载交互式登录环境才读到变量。只检查所需变量是否存在，禁止打印配置。模型 ID 与计划不符、鉴权失败或缺配置时停止并报告，不切换厂商。Qwen3.8 Flash 只用 `MM_MEMORY_TEXT_KEY`。按当前获准模型读取所需变量。
3. 此前的真实网络采集驱动在临时目录，未随离线回放入库，不依赖 `/tmp` 文件继续实验。调用前先冻结完整提示、模型 ID、参数、种子、题序与有序输入 SHA-256、变量边界、判分、失败策略和请求预算。先检查首题，计入总数。遵守当前运行环境的网络审批。
4. 落盘仅保留允许的合成输入、数值动作与编号、词表信号、耗时、用量和错误码。每次请求先标记题号与组别，逐题记录完成状态。中断时检查已发出的请求，禁止静默重试。无有效结果保留原分母，缺失用量、耗时不补造，单列异常。回答基准要求流不完整时停止，续跑仅覆盖确认尚未发出的题。
5. 新建冻结清单和结果清单，再从独立目录执行回放与单测，报告标准输出 SHA-256。完整回答只在获准的人工盲评中临时显示。离线归档可重算分数，无法恢复原话或证明情感分寸。每次收尾更新本页顶部、已完成记录、下一步与研究索引，注明是否已获准启动。

## 后续路线与决策点

下表为候选顺序，每一行均独立汇报。用户有新指示时以最新指示为准。

| 顺序 | 目标 | 何时推进 |
|---|---|---|
| 1 | [单次决策回答](answer-single-plan.md)，固定候选，Flash 关闭思考 | [已完成](answer-single-results.md)，未做人工盲评。 |
| 2 | 意图分流与无关闲聊负例 | [已完成](gate-results.md)，不建议全量串行等待。 |
| R-A | 回答流内分流 | [已完成](route-a-results.md)，不采用当前协议。 |
| R-A2 | Qwen3.8 Flash | [已完成](route-a2-results.md)，不采用当前协议。 |
| R-A3 | Qwen4 35B A3B | [已完成](route-a3-results.md)，不采用当前协议。 |
| R-B | 原生工具调用 | [已完成](route-b-results.md)，不采用当前配置。 |
| R-B 提示词对照 | 工具选择与角色表达顺序 | [已完成](route-bp-results.md)，未见稳定改善。 |
| R-B 少样本对照 | 工具调用示例与反例 | [已完成](route-bf-results.md)，有改善但仍有风险。 |
| R-B 示例素材替换 | 示例影响与调用稳定性 | [已完成](route-bs-results.md)，存在素材影响迹象。 |
| R-B 直答示例消融 | 只保留工具示范 | [已完成](route-ba-results.md)，精简版暂作候选。 |
| R-B 误调用边界 | 区分提及和实际请求 | [已完成](route-bc-results.md)，两组均有合规误调用。 |
| R-B 娱乐示范类型 | 检验故事与笑话的调用差异 | [已完成](route-bt-results.md)，故事有改善但仍漏调。 |
| R-B 双类型示范 | 同时示范故事与笑话 | [已完成](route-bd-results.md)，联合通过数未提高。 |
| R-B 固定方案模型对照 | Qwen3.8 Flash | [已完成](route-bq-results.md)，双示范暂作候选。 |
| R-B 固定方案模型对照 | DeepSeek Flash | [已完成](route-bds-results.md)，不更换候选。 |
| R-B 路由新题验证 | 固定 Qwen3.8 Flash 双示范 | [新题已完成](route-bg-results.md)，保留候选。 |
| 创作路由 | 验证任务与素材依赖 | 下一条待确认，按 P6 冻结新题与判定。 |
| C-A | 给定正确素材的原创 | 独立评价自然融入、新鲜感与来源。 |
| C-B | 多候选选材 | 包含无合适素材和应放弃引用的情境。 |
| C-C | 虚构与事实隔离 | 复核后续追问、撤回与存储污染。 |
| R-C | 按任务选模 | 按用户要求暂缓多模型探索。 |
| R-D | 非阻塞联想 | 验证直答优先、迟到放弃和打断取消。 |
| R-E | 完整链路 | 同期对照最佳单模型，结合下列独立盲评与真机验收。 |
| 正式 R10 | 独立新题与回答质量盲评 | 按 [R10](contracts/retrieval.md) 和 [P2](contracts/probe.md) 用未揭晓家族重新生成，隐藏组别、独立评分。区分找到关联内容和适合说出口，先定义分享场景的可接受追问。每类每轮至少 10/12，硬错误为零。 |
| 正式 R9–R11 | 上游召回、完整链路和真机 | 回到 [R9–R11](contracts/retrieval.md)，重新校准冻结，正式四档双轮留出。区分目标未入池、判断错误和回答误用。R9 通过适用质量门槛后再考虑 T005c 真机。替换为冻结召回结果，复核表达、语音首音、分句、打断、改口和删除竞态。 |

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
