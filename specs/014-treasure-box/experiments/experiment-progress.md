# 014 小瓜的百宝箱 · 实验进度与下一步

## 2026-12-15 · 4D-1P 范围与撤回核查

[离线报告](discovery-scope-results.md)复用上轮 C 与 C2 的评分和冻结标注。C2 两轮各 19 次可比命中，全选用户轮各带入 7 次普通事实，末轮各漏 10 次必要内容。临时库验证了取消收藏和普通记忆的独立路径。无新增模型调用。暂不启用二次发送。下一步待确认普通记忆保护范围，见[4D 接手入口](../research.md#4d-实验结论与下一步)。

## 2026-12-15 · 4D-1C2 精简提示对照完成

[实验报告](discovery-c2-results.md) · [阈值对照](discovery-c2.html)。同期原 C 首轮与复测完整分享命中 26、27，精简 C2 为 27、27，每轮 28 题。共 240 次真实整理请求。两组普通对话均 0/40 误触，受限均 6/6 触发。C2 复测的禁存和撤回关键词命中普通事实，暂不替换。后续优先核对记忆保护和发送权限，等确认后再开展新实验。未使用独立留出，未实际提取或写库。

## 2026-12-15 · 4D-1BC 单字段发现对照完成

[实验报告](discovery-bc-results.md) · [离线阈值对照](discovery-bc.html)。B、C 两轮共 240 次真实整理请求，复用历史布尔组。40 分时 B 每轮完整命中 24、23，C 为 27、28，普通对话两组均零误触。C 的受限样本 6/6 命中，不能授权二次发送。保留 C 作为新题验证候选，未启动独立留出或更改产品。下一步待确认，需另核对外发范围及撤回后普通记忆的处理。

## 2026-12-15 · 4D-1S 拆分提取开发对照

[完整报告](split4d-results.md) · 主对照中，合并提取两轮精确命中 5/11、3/11，先发现再提取为 1/11、0/11。22 次应收场景只有 1 次进入第二步。单独给提取器合成正例时，两轮分别严格命中 11/11、10/11。合计 87 次请求，无重试。当前不选用该发现方案，不启用自动二次发送。下一步建议核验发现与安全证据的分工，待确认。未启动独立留出。

## 2026-12-15 · 4D-1 已完成开发集对照

[整轮、原文、标点分片及派生描述](phase4d-results.md)共登记 128 次合成文本请求，127 份可评分。首轮各组内容精确命中 2、4、5、3 题，复测 1、3、4、4 题，每组每轮 11 道应收题。最好的分片方案两轮均误收助手给出答案的反例。当前不选型，不启动独立留出。下一步建议缩小范围，单测作品边界、纠正与摘要泄底，待确认。当前实施以[现行契约](../contracts/capabilities.md#现行架构决策)和[任务清单](../tasks.md)为准。

## 2026-12-14 · 历史收口

更新于 2026-12-14 · **[首版实验收口评估](../experiment-closeout.md)已完成。个人首版必须有自动收藏和随机重温。[SDD 个人版草案](../plan.md)已更新。[T005d 离线执行单](../../../docs/handoffs/014-t005d-treasure-policy-probe-handoff.md)已按 1B 离线验收。T013 未放行。异步复核暂缓。W3 暂缓。维持模型默认 0.6/20，暂停调参。去重小样本筛查完成，按约定停止。尚未更改产品温度，实际语音待测。端侧模型与多模型协作暂缓。** 本文件是跨会话续接入口。各轮原始结论查[研究索引](research-history.md)，正式验收查[任务清单](../tasks.md)和[探针契约](../contracts/probe.md)。

## 收口时的决策

[个人自用首版决策](../experiment-closeout.md)已确认自动收藏和随机重温，不以用户主动说“记住”或“别记”为前提。允许偶尔漏收、误分相近类型和重复，明确限制及删除仍要生效。[能力契约](../contracts/capabilities.md)定义四个可替换判断点，S1.1 保留写入前隔离，M3 不能单独承担此职责。T005d 已完成离线验证，后续以 R1、R2 验证实际抽样入口与普通记忆兼容性。正式验收未放行，未启动生产开发。未来公开发布前按宪章完成后端代理并重新核验历史素材。

## 阶段总结与后续计划

**产品重心回到让小瓜记住用户的分享，在合适的时候讲回来。** 已分别测过检索、判断、回答和实时调用，尚未把一条分享从听完、收藏到跨会话重温完整跑通。以下为探索阶段的实现建议，正式要求仍见 [spec.md](../spec.md) 与 [探针契约](../contracts/probe.md)。

| 已有证据 | 实现取舍 |
|---|---|
| [本地检索](retrieval-results.md)和[语义判断](llm-retrieval-results.md)各有局限。[实时候选判断](rt2-results.md)库内正确 193/200，指定版本缺失时正确判空仅 28/60 | 本地负责存储、权限过滤和粗选。按需做语义判断，缺证据时坦诚说明，避免把近似版本当成用户原话。保留可替换的模型接口。 |
| [实时工具](rt1-results.md)明确回忆 24 次中 16 次独立合规，普通点播 24 次均直答。[创作分流](creation-route-results.md)仍有禁用历史时提出查找的情况 | 普通闲聊不增加必经的串行判断。讲、编、来一个都允许直接生成。明确依赖旧素材再找，端侧在执行前落实禁用和撤权，不能只靠提示词。 |
| [复述](rt3-results.md)正确素材下 18/18 命中关键情节，但自然度和来源表达尚未盲评 | 用户分享与小瓜创作分开记录。倾听先于整理，谜底单独保管，无可靠证据不声称记得。仅在歧义影响用户目标时澄清。 |
| [温度回归](temperature-regression-results.md)整体偏好打平，升温后标签问题增多。[笑点摘要](cue-results.md)新鲜且好笑均为 2/10 | 保持默认 0.6/20，暂停调参、摘要去重与生成重抽。已收藏条目优先避开最近两条 ID，点名重听例外。现场生成允许偶发重复。 |

### 依次验证，每轮汇报后再继续

1. **[W1 分享提取](share-results.md)已完成。** 48 次合成文本请求。两轮各 11/12 条完整分享严格匹配，12/12 条反例正确放弃。问答式笑话被归成脑筋急转弯，包袱仍保留。未写入产品。
   - [W1-B / W1-C](share-bc-results.md)各 48 次。35B 更快但两次混入助手，实时模型两次忽略明确拒绝。保留 Qwen3.8 Flash。问答式笑话完整保留来源和包袱时可容忍相邻类型偏差，原始严格分不变。
2. **[W2 当下倾听与提取](listen-results.md)已完成文本诊断。** 112 次响应，工具组联合命中 8/12、2/12。保留独立后台整理。真实倾听体验、抢答和角色表达仍需盲评及语音验证。
   - **[M1 合并整理](merged-results.md)已完成。** 160 次合成请求。目标事实均正确，单独分享容错命中 9/12、10/12，混合故事均为 0/8。两组均命中禁存作品摘要词。未改产品。
   - **[M2 独立与合并对照](m2-results.md)已完成。** 64 次合成请求。混合对话独立提取严格命中 13/16，合并 1/16。独立提取两次误标原创。保留独立提取候选。
   - **[M3 条件触发](m3-results.md)已完成。** 240 次请求，完整分享 56/56，日常误触 1/40，受限场景触发 3/6。未执行提取。遵循[后台演进约定](conversation-routing.md#后台记忆处理的演进约定)，二次请求前的安全限制仍待验证。
   - **[M4 隐私评分](m4-results.md)已完成。** 288 次合成请求。固定阈值下证据先行组在留出题中安全放行 14/16、受限误放 2/32，均来自同一敏感虚构题。严格阈值保留不足，尚未满足自动收藏条件。复用管理入口，异步复核暂缓。已完成首版范围评估，不自动继续实验。
3. **W3 跨会话重温，暂缓。** 在隔离库串联提取、找回和回答。覆盖相似版本缺失、明确重听、用户纠正、拒绝、删除和撤权。记录各步损失，盲评复述是否自然、来源是否准确。
4. **W4 真机与长期体验。** 对照普通闲聊同机首音和工具调用开销，验证真实语音、打断、网络失败与多日重复。按结果修订规格、契约和任务，再决定生产接入。多模型接力、端侧小模型与个性化原创另行排期。

本节优先于下方历史路线中的下一步建议。以上均未替代正式验收，尤其是去重宽容度、普通点播是否必须走工具以及需要澄清的条件，落地前需统一口径。

## 新会话先读这里

1. 本页仅供实验续接和复现。先按实验编号定位本页相关章节，只打开目标报告及必要的上游证据。实施或复审请返回[任务清单](../tasks.md)和[收口评估](../experiment-closeout.md)。仅询问进度或整理文档时不发付费请求。
2. 目标是让小瓜能自然地想起用户讲过的故事、笑话和谜语，能区分两个相似版本，认不出时坦诚说明，用户难过时不抢话，出谜语时不泄底。普通语音聊天要避免长时间等待。完整需求见[规格](../spec.md)。
3. **每次只做一条路线**，记录设计、结果、失败样例、复现方式、产品意义与限制，将逐轮数据和结果写入本目录，更新本文件和[实验记录索引](research-history.md)。只把影响设计或验收的结论同步到 [research.md](../research.md)，汇报后等用户确认。用户指定本轮探索不走 task-handoff，独立 task-review-loop 等用户主动触发。此约定仅限探索期。未授权前不勾任务、不提交、不推送、不切换产品模型。全部路线完成后再做最终汇总。
4. 上一阶段实时实验与去重归档见 `df1dbf0`，历史多模型归档见 `c72e826`，原创需求和 R-B 各轮归档见 `d0ae081`。先用下列命令核对工作树和回放基线。如果缺少报告或归档，用 `git log -1 -- specs/014-treasure-box/experiments/experiment-progress.md` 检查当前分支是否包含进度文档及对应实验文件。

```sh
git status --short -- specs/014-treasure-box scripts/treasure_replay
git log -1 --oneline
python3 -B -m unittest discover -s scripts/treasure_replay
python3 -B scripts/treasure_replay/m4_report.py | shasum -a 256
python3 -B scripts/treasure_replay/m3_report.py | shasum -a 256
python3 -B scripts/treasure_replay/m2_report.py | shasum -a 256
python3 -B scripts/treasure_replay/merged_report.py | shasum -a 256
python3 -B scripts/treasure_replay/listen_report.py | shasum -a 256
python3 -B scripts/treasure_replay/share_bc_report.py | shasum -a 256
python3 -B scripts/treasure_replay/share_report.py | shasum -a 256
python3 -B scripts/treasure_replay/cue_report.py | shasum -a 256
python3 -B scripts/treasure_replay/regression_report.py | shasum -a 256
python3 -B scripts/treasure_replay/sampling_cross_report.py | shasum -a 256
python3 -B scripts/treasure_replay/topk_b_report.py | shasum -a 256
python3 -B scripts/treasure_replay/temp_a_report.py | shasum -a 256
python3 -B scripts/treasure_replay/freshness_sb_report.py | shasum -a 256
python3 -B scripts/treasure_replay/rt5_report.py | shasum -a 256
python3 -B scripts/treasure_replay/rt4_report.py | shasum -a 256
python3 -B scripts/treasure_replay/rt3_report.py | shasum -a 256
python3 -B scripts/treasure_replay/rt2_report.py | shasum -a 256
python3 -B scripts/treasure_replay/rt1_report.py | shasum -a 256
python3 -B scripts/treasure_replay/rt0_report.py | shasum -a 256
python3 -B scripts/treasure_replay/freshness_rt_report.py | shasum -a 256
python3 -B scripts/treasure_replay/freshness_report.py | shasum -a 256
python3 -B scripts/treasure_replay/creation_route_report.py | shasum -a 256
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

本批归档验证为 251 项测试通过。上面四十一项输出哈希依次以 `2ef66a66`、 `5dda746e`、 `df159a8e`、 `fec885c3`、 `4f5dcb43`、`396f4a50`、 `44978d65`、 `5a5351e5`、 `0252ee59`、 `5287cbc1`、 `8fd030e8`、 `db1f83cc`、 `143180eb`、 `4445fb7c`、 `8fda93c3`、 `a8d350bd`、 `a2b85cab`、 `b6505092`、 `6c42d037`、 `dae6c637`、 `ddecefa5`、 `bdae4d43`、 `38c2299a`、 `8acb2f02`、 `41edda88`、 `f77a1680`、 `603eac30`、 `bf2d8735`、 `4247e1cf`、 `699f0d7f`、 `ef657d37`、 `4018a4e2`、 `279fbe16`、 `0e421179`、 `92bee568`、 `7665ca92`、 `7d7ef94e`、 `1add1bc1`、 `9505541f`、`c03912c6`、`16df3a67` 开头，完整值见对应报告末尾。命令均为离线回放，不会产生模型请求。

## 去重探索收尾

用户决定暂缓动态切温及其他调参。去重只做少量探索，效果不足时接受偶发重复。以下为探索建议，未改变正式验收标准。

[默认组离线复算](../../../scripts/treasure_replay/repeat_concentration.py)复用采样交叉实验的 40 条独立开场及人工包袱编号。全样本最高频包袱占 20/40。两轮各有 7、8 次相邻重复，其中 5、6 次来自该包袱。两轮各有 12 个三条重复窗口，其中各 8 个来自该包袱。按轮切开，不跨轮。运行 `python3 -B scripts/treasure_replay/repeat_concentration.py` 可复核。事后选取最高频组，未保存内容原文，不能据此指定某个笑话加入黑名单，也不能推断干预效果。

[笑点摘要对照](cue-results.md)已完成 10 对共 20 次生成和单人盲评。摘要组撞梗从 4 降为 1，完整且好笑从 6 降为 3。新鲜又好笑均为 2 条。按预设条件停止，不扩样。后续顺序见文首。

生成内容尽量避免紧邻重复，允许偶发撞梗，不引入额外摘要调用或生成后重抽。已入库内容可按最近两条记录 ID 轻量避让，用户点名重听优先。该策略不保证不同记录没有相同笑点。

## 同 Top-k 温度回归 · 已完成

[回归报告](temperature-regression-results.md)中整体偏好 11 比 11，18 对相当。0.9 标签问题从 9 增至 14 /144，明确回忆从 9 降至 7 /12。唱歌漏一次同意后创作指令，未调用作词模块。0.6 的拍照暂停也存在未知指令。

同会话动态切温已按用户意见暂缓。

## 温度与 Top-k 交叉实验

[全因子实验](sampling-cross-results.md)已收齐 240 次响应。已完成全量单人盲评。每十条不同且四项合格的包袱，默认 0.6/20 为 3 个，0.9/20 为 4.25 个，0.9/100 为 4.5 个。没有一段达到目标，暂不改变默认配置。

同 Top-k 20 回归已完成，见上。0.9/100 有 9/40 条标签问题，保留备选。

## Top-k T-B · 已完成盲评

[Top-k 实验](topk-b-results.md)共 180 次。每组 10 条均获好评，不同且好笑的包袱为 3、5、10 个。全量词面相似对分别为 179、150、133 /870，100 复测完全相同对仍多于 20。保留原始人格，无历史、不设置温度和 top_p。尚未更改产品。交叉实验中 0.6/100 未复现小样本优势。T-C 单测 top_p 另行确认。先确认预算和人工盲评安排，按用户要求一次一条，不自动开始。

## 温度 T-A · 已完成盲评

[180 次采集](temperature-a-results.md)的回显温度全部正确。按每轮内部配对，0.6、0.9、1.2 的相似对分别为 146、40、13 /870。除逐句检查外，标签问题分别有 3、7、10 /60。1.2 只作笑话候选，不能据此更改全局温度。保留原 0.6。每组 10 条，独立包袱 6、7、9，好笑 8、7、6，去重后四项均好的包袱 4、4、5。注意采样温度 T-A 和此前 DeepSeek 思考等级 T-A 为不同实验。

- Top-k 已单独对照。后续另测普通聊天、情绪支持、标签及记忆调用，验证全局调整风险。另可单独探索温度与短提示组合。每次只做一项，等待用户确认。复用[冻结输入](../../../scripts/treasure_replay/temp_a_input.py)，不打印工作空间或密钥。
- 1.2 没有提供历史信息。即使确认对笑话有益，也需考虑同一实时会话在发起请求前无法可靠识别娱乐意图的限制。先验证再决定是否需要动态切换。

## 暂缓 · 条件式短提示

**等用户确认。** [S-B](freshness-sb-results.md)同期 120 次独立开场，两轮内部相似对 152→56/870，连续三条窗口首轮 9→3、复测 11→12，字数中位 33→47。语义未评。当前指令含“这次请讲一个笑话”，不能直接常驻。
- 建议只测适合常驻人格的条件式避重指令，强调用户要求笑话时简短、有新意。与 S-B 候选比较开场新鲜度、字数、时延。普通聊天、倾诉与拒绝用原人格作无干扰对照。先冻结样本、时序、人工判分安排与预算。沿用实时模型文本输入、工作空间环境变量，不注入历史或调用工具。
- [RT-5](rt5-results.md)首尾片段未稳定改善，不自动启动 S-C 或其他实验。原文不落盘，人工未评不得用文字相似度替代包袱判定。
- 实时会话使用 MM_BAILIAN_REALTIME_BASE_URL、MM_REALTIME_MODEL_ID 和 MM_MEMORY_TEXT_KEY，不读取其他配置。

- “讲、编、来一个”通常都是娱乐请求。直接生成和点播工具都可满足，最终验证看内容。严格遵守明确换新、指定回忆、原创、禁用、撤回和来源限制。普通对话不例行询问授权，先自主选择或自然试探，必要时才问清楚。
- 旧的“单测排除历史与撤权”不再排在下一条。明确排除、误执行、打断和撤权仍为所有涉及记忆的方案必测反例。[P6 路由初测](creation-route-results.md)中 2/16 次排除请求仍提出查找，未执行。按原协议保留结果，不能据此放行。C-A/B/C、端侧验证和独立复审均未启动。

## 早期实验口径补充

- [独立串行分流](gate-results.md)与 R-A 为不同批次。原生工具通道是否值得采用需同口径实测。R-C 不自动启动。
- [单次回答](answer-single-results.md)已按[计划](answer-single-plan.md)完成。困难歧义两轮各 1→10/10，库外否认 12→26、15→21/30。非歧义双线索问句 2→11、3→8/60。原集歧义两轮各 4→3/6。细化规则只保留为明确回忆的候选，暂不全量用于闲聊。原始回答未留存，不能确认实际拒绝、误引或自然度。
- 复现见 [answer_single.py](../../../scripts/treasure_replay/answer_single.py)、[回放](../../../scripts/treasure_replay/answer_single_report.py)及[数值归档](../../../scripts/treasure_replay/quality_single/archive.sha256)。本轮网络操作超时 30 秒，D39 首轮直接组完整耗时 46.4 秒，后续需区分单次网络操作与整条请求的时限。

## 采集与复现约定

1. 仅使用合成材料与用户明确授权的模型。遵守根目录 [AGENTS.md](../../../AGENTS.md) 和[隐私与判定契约](../contracts/probe.md)。禁止枚举或读取用户配置的其他厂商、真实记忆及私人语音。密钥只从环境注入，不作为命令参数，不入文件、日志、报告或夹具。
2. DeepSeek 使用 `MM_DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、`DEEPSEEK_FLASH_MODEL_ID` 或 `DEEPSEEK_PRO_MODEL_ID`。既往使用官方 HTTPS OpenAI 兼容地址，在 base 后接 `/chat/completions`。曾需加载交互式登录环境才读到变量。只检查所需变量是否存在，禁止打印配置。模型 ID 与计划不符、鉴权失败或缺配置时停止并报告，不切换厂商。Qwen3.8 Flash 只用 `MM_MEMORY_TEXT_KEY`。按当前获准模型读取所需变量。
3. 此前的真实网络采集驱动在临时目录，未随离线回放入库，不依赖 `/tmp` 文件继续实验。调用前先冻结完整提示、模型 ID、参数、种子、题序与有序输入 SHA-256、变量边界、判分、失败策略和请求预算。先检查首题，计入总数。遵守当前运行环境的网络审批。
4. 落盘仅保留允许的合成输入、数值动作与编号、词表信号、耗时、用量和错误码。每次请求先标记题号与组别，逐题记录完成状态。中断时检查已发出的请求，禁止静默重试。无有效结果保留原分母，缺失用量、耗时不补造，单列异常。回答基准要求流不完整时停止，续跑仅覆盖确认尚未发出的题。
5. 新建冻结清单和结果清单，再从独立目录执行回放与单测，报告标准输出 SHA-256。完整回答只在获准的人工盲评中临时显示。离线归档可重算分数，无法恢复原话或证明情感分寸。每次收尾更新本页顶部、已完成记录、下一步与研究索引，注明是否已获准启动。

## 历史路线与备选项

下表保留历轮证据与备选项，当前顺序以文首计划为准。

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
| 创作路由 | 验证任务与素材依赖 | [已完成首轮](creation-route-results.md)，改版不放行。 |
| S-A | 连续笑话基线 | [文本替代](freshness-sa-results.md)与[实时模型文本输入](freshness-rt-results.md)已测，实际语音与人工判分待测。 |
| RT-0 | 实时原生工具调用与回填 | [已验证协议](rt0-results.md)，未放行产品。 |
| RT-1 | 自然分流与普通直答开销 | [已完成](rt1-results.md)，调用稳定性与混合响应仍有风险。 |
| RT-2 | 固定候选判断 | [已完成](rt2-results.md)，相似干扰仍有风险。 |
| RT-3 | 记忆表达 | [自动诊断已完成](rt3-results.md)，盲评待做。 |
| RT-4 / S-A 开场复核 | 跨会话第一条 | [已复现](rt4-results.md)，语义待评。 |
| RT-5 | 近期内容注入 | [已完成](rt5-results.md)，首尾片段未带来稳定收益。 |
| S-B | 仅增加避重指令 | [已完成](freshness-sb-results.md)，跨会话词面重复减少。 |
| 温度 T-A | 独立新会话比较 0.6、0.9、1.2 | [自动与盲评完成](temperature-a-results.md)，未调整产品。 |
| Top-k T-B | 原始人格，20、50、100 | [自动与盲评完成](topk-b-results.md)，100 待复测。 |
| Temperature × Top-k | 六组交叉 | [全量盲评完成](sampling-cross-results.md)。 |
| 两条笑点摘要 | 10 对 | [未满足质量条件，停止](cue-results.md)。 |
| 温度回归 | 固定 Top-k 20 | [采集与盲评完成](temperature-regression-results.md)，保留默认。 |
| Top-p T-C | 0.9、0.95、1.0 | 暂缓。 |
| 条件式短提示 | 验证能否纳入常驻人格 | 暂缓。 |
| S-C | 增加前三条摘要 | 已由两条摘要筛查收尾，不再启动。 |
| S-D | 少量合规共同记忆 | 检查重温是否自然、是否干扰或越界。 |
| S-E | 仅保留查找工具 | 同期比较双工具，验证直接生成和去重覆盖。 |
| 排除历史与撤权 | 区分提议、拦截与执行 | 随涉及记忆的实验加入必测反例。 |
| 端侧模型 | 整理、候选判断，再到分流与去重 | 未来具备条件时评估，非当前开发项。 |
| C-A | 给定正确素材的原创 | 独立评价自然融入、新鲜感与来源。 |
| C-B | 多候选选材 | 包含无合适素材和应放弃引用的情境。 |
| C-C | 虚构与事实隔离 | 复核后续追问、撤回与存储污染。 |
| R-C | 按任务选模 | 按用户要求暂缓多模型探索。 |
| R-D | 非阻塞联想 | 验证直答优先、迟到放弃和打断取消。 |
| R-E | 完整链路 | 同期对照最佳单模型，结合下列独立盲评与真机验收。 |
| 正式 R10 | 独立新题与回答质量盲评 | 按 [R10](../contracts/retrieval.md) 和 [P2](../contracts/probe.md) 用未揭晓家族重新生成，隐藏组别、独立评分。区分找到关联内容和适合说出口，先定义分享场景的可接受追问。每类每轮至少 10/12，硬错误为零。 |
| 正式 R9–R11 | 上游召回、完整链路和真机 | 回到 [R9–R11](../contracts/retrieval.md)，重新校准冻结，正式四档双轮留出。区分目标未入池、判断错误和回答误用。R9 通过适用质量门槛后再考虑 T005c 真机。替换为冻结召回结果，复核表达、语音首音、分句、打断、改口和删除竞态。 |

[SC-6](../spec.md) 要求普通闲聊 M_answer p90 相对同机基线增幅 ≤10%，娱乐请求单列。分流实验需计入判断是否检索本身的时间，最终以同机同网络对照验证。正式验收依 [tasks.md](../tasks.md) 与 [quickstart.md](../quickstart.md) 执行。全部路线结束后再汇总，复审时机由用户决定。

## 已完成的关键证据

### 候选生成与判断

探索中的路径是写入时生成多字段索引，查询时 LLM 改写，端侧检索经许可的候选，再由模型判断是否推荐、澄清或判空，最后决定怎样说。端侧负责检索、权限过滤、确定性校验和映射，尽量避免手写语义意图规则。[检索设计](retrieval-design.md)和[路线 B+C](llm-combined-retrieval-results.md)说明这些环节的边界。单次回答实验仅尝试合并最后两个职责。

- [初版检索](retrieval-results.md)与[回放规程](llm-combined-v3-replay.md)记录早期结论与计分问题。旧冻结失效。正式 R9 仍需 50、200、1000、5000 条嵌套库，每档 150 问、两轮，包含停用或过期以及不宜引用题。现有开发脚本不能直接判定正式验收通过。
- [修订开发题](llm-position-dev-results.md)中 old、new 是两批题，均各 130 问。[Max 对照](llm-max-judge-results.md)记录 12 题正确目标未入池。可查[候选模型对照](llm-model-judge-results.md)、Qwen [P-A](llm-prompt-pa-results.md)、[P-B](llm-prompt-pb-results.md)、[P-C](llm-prompt-pc-results.md)。Qwen 保留 v3。
- [DeepSeek Flash v3](deepseek-flash-judge-results.md)、[Pro v3](deepseek-pro-judge-results.md)和[Flash 失败复测](deepseek-flash-diagnostic-results.md)揭示输出校验问题。Flash [D-A](deepseek-da-results.md) 增加严格输出说明与格式示例，506 次均通过格式校验。[D-B](deepseek-db-results.md)、[D-C](deepseek-dc-results.md) 未带来全面改善。后续固定[完整版 D-A](../../../scripts/treasure_replay/judge_da/prompt.txt)。
- [同池新题](unseen-judge-results.md)与[T-A](thinking-a-results.md)暴露简单题接近满分的问题。T-A 同期关闭 259/260、low 260/260。以下 [hard-v1](../../../scripts/treasure_replay/hard_judge/cases.txt) 为更困难的另一批题，固定每题五条候选。两套题都已揭晓，调参后不得作为独立留出。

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
