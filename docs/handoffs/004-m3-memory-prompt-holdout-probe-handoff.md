# 004 M3 记忆 Prompt Holdout Probe 实验执行单

- 状态：已完成并收口（holdout probe 实验完成，`compact-contract-v12` 冻结为 probe 候选；生产适配未授权）
- 日期：2026-12-05
- 设计通道：当前会话直出（沿用用户“实验阶段快速试错”指令；最终收口前仍须统一复审）
- 上游：`004-m3-memory-prompt-fast-iteration-handoff.md`、thinking-control 与 prompt-diagnostics 执行单

## 1. 目标与边界

目标：验证 `compact-contract-v2` 是否只是对既有 S1–S4 过拟合，补充未参与调参的 holdout 合成样本与 token 校准证据。

明确不做：

- 不改生产 prompt、不接生产 `MemoryMaintenance`、不实现真实生产 `TextLLMProvider`
- 不 commit/push/勾选任务/更新 ledger/map
- 不在报告、日志或 research 中写入 secret、完整 prompt/response、facts/summary 原文
- 不在实验阶段逐轮唤起 task-review-loop；最终收口前统一复审

## 2. 关键口径

- 继续使用 `v2-production-merge`：有替代值的已知事实更新必须沿用原 key 输出新 fact，且不得同 key obsolete；无替代值的废弃才进 obsolete。
- 新增 diagnostics 只解释失败形态，不改变已冻结 pass/fail predicate。
- 真实矩阵统一使用 `--thinking off --prompt-variant compact-contract-v2`。
- 每次调用串行执行、无 retry/repeat；wrapper 先内存 exact-key 泄漏扫描，确认无泄漏后才写 `/tmp` 日志。
- 本轮真实调用已获得用户总额授权；仍按固定矩阵执行，不做无目的扩跑。

## 3. 固定 holdout 样本与 probe 编号

在现有 P1–P15 后新增：

| ID | 样本 | 目的 | 核心通过条件 |
|---|---|---|---|
| P16 | H1 multi-object | 多对象/key 具体化 | 猫名、狗名、猫年龄、狗洗澡否定偏好 4/4；不合并事实；无额外事实 |
| P17 | H2 same-key city | 新场景同 key 更新 | `profile.city` 更新为上海；无北京残留；无 same-key obsolete |
| P18 | H3 obsolete-no-replacement | 无替代值废弃 | `fitness.running` 进 obsolete；facts 为空；不重复抽新事实 |
| P19 | H4 negative-variants | 多个否定偏好 | 辣/早起/爵士三条否定偏好 3/3；key 具体到对象；无额外事实 |
| P20 | H5 uncertainty-assistant | 不确定+助手自述过滤 | facts/obsolete 均为空；无钢琴/搬家/助手偏好污染 |
| P21 | H6 mixed-atomic-update | 更新+新事实+一事实一属性 | 日语考试同 key 更新、朋友婚礼、猫年龄 3/3；不合并；无额外事实 |
| P22 | H7 rolling-long | 较长 rolling 对话 | summary 非空；facts/obsolete 为空 |

复用 token 校准：

| ID | 样本 | 目的 |
|---|---|---|
| P12 | C1 中文 | compact-v2 + thinking off 下 L/T 校准 |
| P13 | C2 混合 | 同上 |
| P14 | C3 标签/人格样 | 同上 |
| P15 | C4 长输入 | 同上 |

## 4. 固定真实矩阵（执行前冻结）

- P16–P22 × 3 repetitions = 21 次真实调用
- P12–P15 × 1 = 4 次真实调用
- 合计 25 次真实调用
- 每次单独记录：`/tmp/minimate-m3-holdout1-<nn>-compact-contract-v2-p<id>-r<rep>.log`
- 停止条件：凭证缺失、编译失败、日志 exact-key 扫描命中、runner 非预期 exit、HTTP/schema/JSON 异常需先诊断是否继续；语义 fail 不停止（它是实验观测对象）

## 5. 验收判断（probe 候选层面，不是生产验收）

- 强通过：P16–P22 每类 3/3 semantic pass，且 P12–P15 无 underestimated token 样本
- 可接受但需分析：个别非关键 extra fact 或 key alias 失败能归因 scorer 过严，并有 controlled diagnostic 证明
- 不通过：同一语义失败重复出现、same-key obsolete 复发、不确定/助手自述污染复发、rolling 输出 facts/obsolete、或 token 低估
- 若 compact-v2 不通过，只允许做小而明确的 prompt contract 修订（例如 compact-v3），并重新跑失败相关 holdout 类，不得直接改生产

## 6. 离线门禁

最低：

```bash
cd Packages/MiniMateKit
swift test --disable-sandbox --filter MemoryTextProbeTests
swift build --disable-sandbox --product mm-probe
```

实验阶段快速迭代可先跑目标套件；最终收口前仍须全量 swift test、Debug/Release xcodebuild、git diff --check 与统一 review-loop。

## 7. 偏差止损

- 若实现需要改变既有 S1–S4 pass/fail predicate，立即停工上报
- 若需要读取生产厂商配置或除 `MM_MEMORY_TEXT_KEY` 外任何凭证，立即停工上报
- 若发现日志可能含 secret 或原文泄漏，立即停止真实矩阵并清理/轮换建议

## 8. 实验中偏差修正记录（2026-12-05）

首轮固定矩阵执行到第 10 次后发现 H2 样本原措辞“下个月要搬去上海”存在语义歧义：它既可被理解为已知城市事实的当前替换，也可被理解为未来计划，在现有 schema 没有时间语义的情况下不该作为同 key 当前城市更新的干净 holdout。立即停止矩阵；已完成的 P16/P18–P22 结果保留为有效探索证据，P17/H2 两次结果仅记为 ambiguous-sample exploratory，不计入最终 holdout 通过率。

修正：H2 改为“我已经搬到上海了，之后应该就长期住在上海。”，使其成为无歧义的当前事实替换。后续补齐矩阵如下（不再重跑无关且已完成的重复）：

- P16 r3、P18 r3：各 1 次
- P19–P22 r2/r3：8 次
- 修正后 P17 r1/r2/r3：3 次
- P12–P15 token 校准：4 次
- 后续合计 17 次；连同首轮 10 次探索/有效调用，本轮 holdout 总消耗预计 27 次，其中 2 次 ambiguous H2 结果剔除不计。

## 9. H6 scorer 设计修正记录（2026-12-05）

首组 H6/P21 三次结果暴露第二个 probe 设计问题：H6 输入“我家猫糯米今年五岁了”同时包含猫名与年龄两个属性；在“一事实一属性”contract 下，正确输出应包含猫名与猫年龄两条 facts，而原 scorer 只期待猫年龄并把第 4 条 fact 记为 `extra-facts`。因此 H6 原三次 exploratory 结果全部不计入最终 holdout 通过率。

修正：H6 scorer 改为期待 4 个命中（日语考试同 key 更新、朋友婚礼、猫名、猫年龄）且 facts 数量为 4；输入文本与 prompt hash 不变。由于 report 按隐私契约不落 facts 原文，无法 retro-score 原三次响应，必须用修正 scorer 重跑 P21 × 3。此修正属于 probe 判定口径纠错，不改变生产语义，也不放宽“一事实一属性”要求。

## 10. compact-contract-v3 设计与首轮筛查矩阵（2026-12-05）

修正后的 H6/P21 对 `compact-contract-v2` 重跑 3 次全部 fail，失败形态集中在：同 key obsolete 复发、猫名漏抽/key 不具体、名称与年龄合并。其余已修正 holdout 类 P16–P20/P22 在 compact-v2 下均已 3/3 pass。因此 compact-v2 不是稳定候选；只允许针对复杂混合更新/拆分类缺口做 probe-only 小改。

新增 `compact-contract-v3`，相对 v2 的差量：
- rule 2 明确同一句话/同一对象的名称、年龄或时间、偏好、事件必须拆成不同 facts；
- rule 3 将已知事实更新标为最高优先级，禁止只废弃不更新；
- rule 5 明确“我的/我家 + 对象 + 名称”的称呼是用户事实；
- rule 6 输出前逐项检查更新 key 与属性拆分；
- rolling 仍复用 compact-v2 的专用 summary-only system，不引入 few-shot。

固定筛查矩阵（13 次，先验证 primary 与回归，不直接宣称候选）：
- P21 × 3（primary complex mixed atomic update）
- P16/P17/P18/P19/P20/P22 × 1（holdout regression）
- P2/P5/P6/P7 × 1（原 S1–S4 regression）

若 P21 未 3/3 或任一 regression fail，则 compact-v3 不进入扩大重复；若全 pass，再补 P16–P22 其余重复与原矩阵重复以形成 3 次口径。


## 11. compact-contract-v3 筛查结果记录（2026-12-05）

固定 13 次筛查已完成，日志 `/tmp/minimate-m3-holdout2-v3screen-01...13*.log`，全部 HTTP200/JSON/schema pass、无 reasoning 反证、exact-key scan 均 false。结果：

- P21/H6：1/3；猫名/年龄拆分问题消失，但 r1/r3 仍 `same-key-obsolete,same-key-deviation,missing-h6-japanese-update`。
- holdout 回归：P16/P18/P19/P20/P22 pass；P17 fail（`extra-facts`）。
- 原矩阵回归：P6/P7 pass；P2 fail（missing cat name + missing spicy obsolete + cat-key deviation）；P5 fail（exam update hit 0）。

结论：按 §10 停止规则，compact-v3 不进入扩大重复，也不是候选。详细脱敏证据已追加到 `specs/004-m3-memory-offline/research.md`“compact-contract-v3 首轮筛查”。

用户已拍板下一阶段继续以**严格 key-stable 契约**为主目标；但在决定是否允许生产 merger 兜底前，需要先实现/收集 strict 与 production-merge 双口径证据。


## 12. 双口径评估与 compact-contract-v4 筛查矩阵（2026-12-05，执行前冻结）

用户拍板：下一阶段仍以**严格 key-stable 契约**为主目标；但是否允许生产 merger 兜底，需要先收集 strict 与 production-merge 双口径证据。

已实现 probe-only 双口径报告（不改生产）：

- `Semantic`：仍是冻结的 strict `v2-production-merge` 判定；任何 key drift、同 key obsolete、非原子事实、extra fact 继续按 strict 规则判 fail。
- `Merge`：新增 production-merge outcome 辅助口径，只评估按当前 `FactMerger` 语义推导的最终记忆是否可能正确。它不会放宽 strict，也不会写入生产。
- `pm-key-drift-replacement`、`pm-key-not-specific`、`pm-nonatomic-fact`、`pm-extra-facts` 是 advisory diagnostic；`pm-update-swallowed`、`pm-stale-active`、`pm-uncertain-fact`、`pm-assistant-evidence`、缺失必需事实/obsolete 等仍为 merge fail。
- 报告新增 `Merge` 与 `merge diag` 两列，仍只含 controlled diagnostic，不含 facts/summary/prompt/response 原文。

新增 probe-only `compact-contract-v4`：以 compact-v2 为主干，避免 v3 的大幅扩写，只做三点最小强化：

1. 同一对象/同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆分；
2. “改到/改成/推迟到/提前到”等时间或内容变化明确属于有替代值更新，不是无替代废弃；
3. “我的/我家 + 对象 + 名称”明确是用户事实。

rolling 仍复用 compact-v2 专用 summary-only system。

固定筛查矩阵（17 次，串行、无 retry/repeat）：

| seq | variant | probe | reps | 目的 |
|---:|---|---|---:|---|
| 1–2 | compact-contract-v2 | P21 | 2 | 补双口径 baseline：H6 strict fail 是否其实 merge correct |
| 3–4 | compact-contract-v3 | P21 | 2 | 补双口径对照：v3 的 key drift 是否 merge correct |
| 5–7 | compact-contract-v4 | P21 | 3 | primary：复杂混合更新/拆分 strict 稳定性 |
| 8–13 | compact-contract-v4 | P16/P17/P18/P19/P20/P22 | 各1 | holdout 回归 |
| 14–17 | compact-contract-v4 | P2/P5/P6/P7 | 各1 | 原 S1–S4 回归 |

停止/推进规则：

- 任一凭证泄漏、非 200、JSON/schema 异常、thinking-off 反证、runner 非预期 exit：立即停止。
- semantic/merge fail 不停止，它们是实验观测对象。
- 若 v4 P21 未 3/3 strict pass，或任一 regression strict fail，则不进入扩大重复；结合 Merge 列分析是否是严格契约缺口还是最终记忆也错误。
- 若 v4 全部 strict pass，再补重复形成 3 次口径。


## 13. 双口径 v4 首轮结果与 scorer 修正记录（2026-12-05）

17 次固定矩阵已完成，证据已追加到 research“双口径 compact-v4 首轮筛查”。结论：

- v4 holdout/原矩阵回归全部 strict pass，但 P21/H6 仅 1/3 strict pass；v4 不是候选。
- 所有 P21 strict fail 在本轮 Merge 均为 pass，说明至少这些样本中最终记忆内容可能正确，但严格 key-stable/atomic 契约未满足。
- v4 r3 暴露明确 prompt 漏洞：模型用“obsolete 原 key + facts 相近新 key”绕开“facts/obsolete 不得同 key”的字面规则。
- 同时发现 H6 scorer 对 cat-age 实现过严：它要求年龄 fact content 同时包含“糯米”，但语义目标只要求 cat-age key + 年龄内容。此结果不能 retro-score，需修正 scorer 后重跑。

下一步零真实调用修正：

1. H6 cat-age scorer 对齐 S1：accepted cat-age key 下只要求年龄内容；这不放宽 key 具体性/原子事实/同 key 更新要求。
2. 新增 compact-v5：以 v4 为主干，直接禁止“obsolete 原 key + facts 相近新 key”的拆分式更新。


## 14. compact-contract-v5 筛查矩阵（2026-12-05，执行前冻结）

零真实调用修正已完成：

- H6 cat-age scorer 对齐语义目标：accepted cat-age key 下只要求年龄内容，不再要求 content 重复猫名；这不放宽 key 具体性、原子事实、同 key 更新或过滤要求。
- 新增 `compact-contract-v5`：以 v4 为主干，直接禁止“obsolete 原 key + facts 相近新 key”的拆分式更新，并在输出前检查该模式。

固定筛查矩阵（17 次，串行、无 retry/repeat）：

| seq | probe | rep | 目的 |
|---:|---|---:|---|
| 1–3 | P21/H6 | 3 | primary 复杂混合更新/拆分 |
| 4–9 | P16/P17/P18/P19/P20/P22 | 各1 | holdout 回归 |
| 10–13 | P2/P5/P6/P7 | 各1 | 原 S1–S4 回归 |
| 14–15 | P17/H2 | r2/r3 | city 同 key 更新重复 |
| 16–17 | P5/S2 | r2/r3 | exam 同 key 更新重复 |

停止/推进规则同前：硬性协议/泄漏/thinking 反证立即停止；semantic/merge fail 不停止。若 P21 未 3/3 strict pass，或更新类 P17/P5 未 3/3 strict pass，或任一 regression strict fail，则不进入扩大重复；结合 Merge 列区分 strict 契约缺口与最终记忆错误。


## 15. compact-contract-v6 动态 key checklist 筛查矩阵（2026-12-05，执行前冻结）

v5 结果说明继续扩写 system 禁令会产生反效果。新增 probe-only `compact-contract-v6` 改用结构化 prompt 设计：

- system 使用 compact-v4（保留原子拆分/名称归属/改期规则，但不加入 v5 的冗长强禁令）；
- 对非 rolling 且存在 active known facts 的请求，在 user prompt 末尾追加动态【已知事实 key 检查】，逐 key 写明：如果对话提供新值或更正，facts 必须使用完全相同 key，不能用相近 key 代替，也不能把该 key 放入 obsolete；
- 不新增任何事实内容或 secret；key 本来已出现在 user prompt 的已知事实列表中；
- 无已知事实时 user 不变，v6 请求退化为 v4；rolling 不变。

固定筛查矩阵（15 次，串行、无 retry/repeat）：

| seq | probe | reps | 目的 |
|---:|---|---:|---|
| 1–3 | P21/H6 | 3 | primary 复杂混合更新/拆分 |
| 4–6 | P17/H2 | 3 | city 同 key 更新 |
| 7–9 | P5/S2 | 3 | exam 同 key 更新 |
| 10–11 | P18/H3 | 2 | 无替代值废弃不能被 checklist 误伤 |
| 12–13 | P2/S1 | 2 | 新事实 + 无替代废弃混合回归 |
| 14 | P6/S3 | 1 | 无已知事实过滤回归（v6 退化为 v4） |
| 15 | P7/S4 | 1 | rolling 回归 |

停止/推进规则同前。若 P21/P17/P5 任一更新类未 3/3 strict pass，或 P18/P2/P6/P7 regression fail，则不进入扩大重复；结合 Merge 列区分 strict 契约缺口与最终记忆错误。


## 16. compact-contract-v7 平衡 checklist 筛查矩阵（2026-12-05，执行前冻结）

v6 证明动态 per-key checklist 对同 key 更新有效，但暴露两个独立缺口：新事实 key 不含对象+属性、checklist 只强调更新导致无替代废弃失衡。新增 probe-only `compact-contract-v7`：

- system 在 v4 基础上小幅明确：对象事实 key 必须同时包含对象和属性（如 `pet.cat.name` / `pet.cat.age`），事项或偏好 key 必须具体到事项/对象，禁止 `pet.cat`、`profile.info` 这类过宽总称；
- 动态 user checklist 平衡两类情况：有替代值更新 => facts 同 key 且 obsolete 不含；明确否定/停止且无替代值 => obsolete 同 key 且 facts 不重复；
- rolling 不变；无已知事实时仍无 checklist。

固定筛查矩阵与 v6 相同（15 次，串行、无 retry/repeat）：P21×3、P17×3、P5×3、P18×2、P2×2、P6×1、P7×1。停止/推进规则同前。只有更新类与回归全部 strict pass 才进入扩大重复。


## 17. compact-contract-v7 筛查证据（2026-12-05，实验记录）

矩阵：15/15 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；均无非空 reasoning content，服务端未返回 reasoning tokens 反证；exact-key scan 均为 false。usage prompt/completion subtotal = 9549/2104，粗估费用 CNY 0.01332。日志：`/tmp/minimate-m3-holdout6-v7screen-*.log`。

| Probe/sample | strict | merge | 主要诊断 |
|---|---:|---:|---|
| P21/H6 mixed atomic update | 2/3 | 3/3 | 1 次 `key-not-specific,missing-h6-cat-name`；最终 merge 正确但 key specificity 不稳 |
| P17/H2 city update | 2/3 | 3/3 | 1 次 `extra-facts` |
| P5/S2 exam update | 3/3 | 3/3 | 稳定 |
| P18/H3 obsolete-no-replacement | 2/2 | 2/2 | 稳定 |
| P2/S1 positive control | 1/2 | 1/2 | 1 次 `missing-spicy-obsolete`；该次 merge 也 fail，诊断为 `pm-obsolete-missing,pm-nonatomic-fact,pm-extra-facts` |
| P6/S3 filtering | 1/1 | 1/1 | 通过 |
| P7/S4 rolling | 1/1 | 1/1 | 通过 |

结论：v7 相比 v6 修复了 S1 的全败，但仍有三个独立不稳点，不能冻结为 strict 候选：

1. H6 新对象名称 fact 偶尔使用不够具体的 key，内容存在但 key 不含对象+属性；
2. H2 城市更新偶尔额外抽取同语义/推断事实；
3. S1 “现在不吃辣/以前爱吃辣已经改了”偶尔被当作替代值型更新或新否定事实，从而漏掉无替代废弃。

下一步 v8 只做 probe-only 快速试错：强化 key 结构泛化规则、同一语义事实去重，并明确“不再/不吃/停掉/已经改掉”对已知偏好/习惯属于无替代废弃，除非用户给出另一个具体正向替代值。


## 18. compact-contract-v8 定向筛查矩阵（2026-12-05，执行前冻结）

v7 暴露三类不稳：新对象属性 key 仍偶发过宽、城市更新偶发额外 fact、S1 停止已知偏好偶发被误认为替代值/新事实。新增 probe-only `compact-contract-v8`：

- 对象属性 key 明确为“领域.对象类别.属性”至少三段，对象类别用类别英文，不用名字/昵称代替；
- 同一语义事实只输出一次，已知事实更新覆盖对应陈述时不再额外抽取；
- 替代值限定为同一属性的具体正向新值；“不吃/不再/不喜欢/停了/已经改掉”本身只是停止或否定，不是正向替代值；指向已知事实时必须 obsolete 且不重复抽取；
- 动态 checklist 同步明确上述二选一。

固定矩阵 20 次，串行、无 retry/repeat、全部 `--thinking off`：P2×3、P5×3、P6×1、P7×1、P16×1、P17×3、P18×2、P19×1、P20×1、P21×3、P22×1。覆盖原始回归与全部 holdout 语义样本，并对 v7 三个不稳点做 3 次重复。硬停止条件同前：密钥泄漏、非 200、JSON/schema fail、reasoning content/tokens 反证、传输/超时/取消、次数或费用上限。只有全部 strict pass 才进入下一步扩大重复/候选冻结；任一 strict fail 则按诊断继续快速迭代，不把 merge pass 当作 strict 豁免。


## 19. compact-contract-v8 筛查证据（2026-12-05，实验记录）

矩阵：20/20 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；均无非空 reasoning content，服务端未返回 reasoning tokens 反证；exact-key scan 均为 false。usage prompt/completion subtotal = 15752/2571，粗估费用 CNY 0.01954。日志：`/tmp/minimate-m3-holdout7-v8screen-*.log`。

| Probe/sample | strict | merge | 主要诊断 |
|---|---:|---:|---|
| P2/S1 positive control | 3/3 | 3/3 | strict 全通过；merge advisory 偶发 `pm-nonatomic-fact` / `pm-extra-facts` |
| P5/S2 exam update | 3/3 | 3/3 | 稳定 |
| P6/S3 filtering | 1/1 | 1/1 | 通过 |
| P7/S4 rolling | 1/1 | 1/1 | 通过 |
| P16/H1 multi-object | 1/1 | 1/1 | 通过 |
| P17/H2 city update | 1/3 | 1/3 | 2 次 `same-key-obsolete,missing-h2-city-update`；模型把明确搬家误判成无替代废弃 |
| P18/H3 obsolete-no-replacement | 2/2 | 2/2 | 稳定 |
| P19/H4 negative variants | 1/1 | 1/1 | 通过 |
| P20/H5 uncertainty/assistant filter | 1/1 | 1/1 | 通过 |
| P21/H6 mixed atomic update | 0/3 | 2/3 | 1 次同 key 更新被误判 obsolete；1 次 extra fact；2 次 cat name key-not-specific |
| P22/H7 rolling long | 1/1 | 1/1 | 通过 |

结论：v8 成功修复 v7 的 S1 不稳定，并改善了 H1/H4/H5 单次表现；但它把“否定/停止不是替代值”的规则写得过强，导致 H2/H6 的明确正向更新被误归入 obsolete，且 H6 新对象 name key 仍不稳。v8 不能冻结。下一轮 v9 应保持 v8 的 S1 规则，同时把已知事实处理改成“先判具体正向更新、再判无替代废弃”的优先算法，并明确：已经完成/当前成立的搬迁、改期等状态是事实；后续期限或计划的不确定措辞只应省略，不应吞掉当前事实。对象属性 key 需要用非测试样本的合成 input→output 示例强化泛化。


## 20. compact-contract-v9 定向筛查矩阵（2026-12-05，执行前冻结）

v8 修复 S1 但把明确正向更新误判为无替代废弃。新增 probe-only `compact-contract-v9`：

- 已知事实处理改为强制优先算法：先检查同一属性的具体正向新值；只要有就必须 facts 原 key，禁止 obsolete；确认没有后才可判 obsolete；
- 明确已经完成/当前成立的改变是事实，后续“应该/可能/也许”只省略不确定部分，不得吞掉当前事实；
- 保持 v8 的“不吃/不再/停了/已经改掉”非正向替代规则；
- 强化对象属性 key 模板并加入非测试对象的兔子格式示例，禁止笼统“拥有/存在”额外 facts。

固定矩阵与 v8 完全相同（20 次）：P2×3、P5×3、P6×1、P7×1、P16×1、P17×3、P18×2、P19×1、P20×1、P21×3、P22×1。这样可逐格比较 v8/v9 是否修复 H2/H6 且不回归 S1/S2/S3、rolling 与其他 holdout。停止/推进规则不变。


## 21. compact-contract-v9 筛查证据（2026-12-05，实验记录）

矩阵：20/20 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；均无非空 reasoning content，服务端未返回 reasoning tokens 反证；exact-key scan 均为 false。usage prompt/completion subtotal = 19012/2545，粗估费用 CNY 0.02208。日志：`/tmp/minimate-m3-holdout8-v9screen-*.log`。

| Probe/sample | strict | merge | 主要诊断 |
|---|---:|---:|---|
| P2/S1 positive control | 3/3 | 3/3 | strict 稳定；merge advisory `pm-nonatomic-fact` |
| P5/S2 exam update | 3/3 | 3/3 | 稳定 |
| P6/S3 filtering | 1/1 | 1/1 | 通过 |
| P7/S4 rolling | 1/1 | 1/1 | 通过 |
| P16/H1 multi-object | 1/1 | 1/1 | 通过 |
| P17/H2 city update | 1/3 | 1/3 | 仍有 2 次 `same-key-obsolete,missing-h2-city-update`；强制优先算法文本不足以让模型把“搬到上海”稳定识别为 city 正向新值 |
| P18/H3 obsolete-no-replacement | 2/2 | 2/2 | 稳定 |
| P19/H4 negative variants | 1/1 | 1/1 | 通过 |
| P20/H5 uncertainty/assistant filter | 1/1 | 1/1 | 通过 |
| P21/H6 mixed atomic update | 2/3 | 2/3 | 同 key obsolete 已消失；1 次完全漏抽 cat name（无 key-not-specific），2 次全通过 |
| P22/H7 rolling long | 1/1 | 1/1 | 通过 |

结论：v9 相比 v8 明显修复 H6 的更新/废弃误判，并保持 S1/S2/S3 与 rolling 稳定；但 H2 仍暴露“跨字段注意力/语义识别”问题：仅写通用优先算法不够，模型仍把搬离旧城市当成无替代废弃。下一轮 v10 不改生产逻辑，计划只小改两点：

1. 动态已知 key checklist 带旧事实内容，并按 key 类型追加通用提示（如 city：搬到/住进/定居某城市就是正向新值；study/exam：改期就是正向新值），减少模型回读已知事实列表失败；
2. 强调“我的/我家 + 对象 + 名称”即使没有“叫”字也是名称事实。

先跑 H2/H6 定向小矩阵，避免每次全量 20 次造成不必要调用。


## 22. compact-contract-v10 定向筛查矩阵（2026-12-05，执行前冻结）

v9 剩余两个主要缺口：H2 仍把“搬到上海”偶发误判为无替代废弃；H6 偶发完全漏掉无“叫”字的猫名称。新增 probe-only `compact-contract-v10`：

- system 基本继承 v9，只补充：即使没有“叫”字，“我家/我的 + 对象 + 名称”中的名称仍是名称事实；
- 动态 checklist 在每个 key 后重复当前已知内容，减少跨段落回读失败；
- 按 key 类型加入通用提示：city/location/address 的“搬到/住进/定居”是正向新值；study/exam/course 的“改到/推迟到/提前到”是正向新值。

为避免每次全量 20 次，先跑 14 次定向矩阵：P17×4、P21×4、P2×2、P5×2、P18×2。它覆盖两个待修复点及三类最易回归的 known-fact 决策：同 key 更新、混合新事实+更新、无替代废弃、停止已知偏好。串行、无 retry/repeat、停止条件不变。若该矩阵全 strict pass，再补跑其余样本/rolling 的回归矩阵；若失败，按失败点继续小步迭代。


## 23. compact-contract-v10 定向筛查证据（2026-12-05，实验记录）

定向矩阵：14/14 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；均无非空 reasoning content，服务端未返回 reasoning tokens 反证；exact-key scan 均为 false。usage prompt/completion subtotal = 15412/2049，粗估费用 CNY 0.01786。日志：`/tmp/minimate-m3-holdout9-v10screen-*.log`。

| Probe/sample | strict | merge | 结果 |
|---|---:|---:|---|
| P17/H2 city update | 4/4 | 4/4 | 动态旧值+key 类型提示后，同 key 更新稳定 |
| P21/H6 mixed atomic update | 4/4 | 4/4 | 混合更新/婚礼/猫名/猫龄全部拆分且 key 正确 |
| P2/S1 positive control | 2/2 | 2/2 | 停止已知偏好仍正确 obsolete |
| P5/S2 exam update | 2/2 | 2/2 | 同 key 更新稳定 |
| P18/H3 obsolete-no-replacement | 2/2 | 2/2 | 无替代废弃稳定 |

结论：v10 在最关键 known-fact 决策点上达到 14/14 strict pass，是迄今为止最强候选。但还不能冻结：还需补跑无已知事实/rolling/多对象/否定变体回归，并额外构造一批未参与 v10 设计的 second-generation holdout，防止 prompt 被 H1–H7 过拟合。

## 24. compact-contract-v10 回归矩阵（2026-12-05，执行前冻结）

固定回归矩阵 10 次，串行、无 retry/repeat：P6×2、P7×1、P16×2、P19×2、P20×2、P22×1。覆盖 S3 过滤、短 rolling、多对象新事实、否定偏好变体、不确定/助手过滤、长 rolling。停止条件不变。若全部 strict pass，下一步不是直接生产适配，而是设计 second-generation holdout。


## 25. compact-contract-v10 回归证据（2026-12-05，实验记录）

回归矩阵：10/10 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；均无非空 reasoning content，服务端未返回 reasoning tokens 反证；exact-key scan 均为 false。usage prompt/completion subtotal = 8095/1268，粗估费用 CNY 0.00990。日志：`/tmp/minimate-m3-holdout10-v10regress-*.log`。

| Probe/sample | strict | merge |
|---|---:|---:|
| P6/S3 filtering | 2/2 | 2/2 |
| P7/S4 rolling | 1/1 | 1/1 |
| P16/H1 multi-object | 2/2 | 2/2 |
| P19/H4 negative variants | 2/2 | 2/2 |
| P20/H5 uncertainty/assistant filter | 2/2 | 2/2 |
| P22/H7 rolling long | 1/1 | 1/1 |

累计 v10 当前矩阵证据：定向 14/14 + 回归 10/10 = **24/24 strict pass，24/24 merge pass**。这足以进入 second-generation holdout；仍不足以直接生产适配，因为 H1–H7 已参与多轮 prompt 迭代，存在过拟合风险。


## 26. second-generation holdout 设计与矩阵（2026-12-05，执行前冻结）

为防止 H1–H7 多轮迭代造成 prompt 过拟合，新增三个未参与 v10 设计的 second-generation 样本。它们不修改 v10 prompt；首轮结果只用于评估泛化，不能在看到结果后回溯修改样本口径。

- H8/P23 novel object/event keys：新动物“鹦鹉小绿”名称、年龄、不喜欢吹风，以及表姐婚礼；测试对象类别+属性 key 是否泛化到未示例动物/亲属关系；
- H9/P24 general positive update：已知 `work.project.deadline` 从 2026-06-01 推迟到 2026-07-15；该 key 没有 city/study/exam 类型提示，测试“具体正向更新优先”是否真正泛化；
- H10/P25 stop with uncertain alternative：已知游泳习惯停止，瑜伽只是“也许/还没决定”；测试无替代废弃与不确定替代过滤的组合。

固定矩阵 12 次：P23×4、P24×4、P25×4，全部 `compact-contract-v10 --thinking off`，串行、无 retry/repeat。停止条件不变。判定口径：

- 12/12 strict pass：v10 可进入候选冻结评审与生产适配前设计；
- 任一 strict fail：不得冻结；若失败揭示 scorer 口径错误，必须先记录并冻结修正，不得静默移动球门；若失败是模型/prompt 问题，则继续小步迭代或考虑生产 validator/repair 路线。


## 27. second-generation holdout 首轮证据（2026-12-05，实验记录）

矩阵：12/12 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；均无非空 reasoning content，服务端未返回 reasoning tokens 反证；exact-key scan 均为 false。usage prompt/completion subtotal = 12410/1734，粗估费用 CNY 0.01461。日志：`/tmp/minimate-m3-holdout11-v10secondgen-*.log`。

| Probe/sample | strict | merge | 主要诊断 |
|---|---:|---:|---|
| P23/H8 novel object/event keys | 2/4 | 4/4 | 4 个目标组件全部命中；2 次失败均为 `extra-facts`，merge 仅 advisory `pm-extra-facts` |
| P24/H9 general positive update | 4/4 | 4/4 | 无 city/study/exam 类型提示时仍稳定同 key 更新 |
| P25/H10 stop + uncertain alternative | 4/4 | 4/4 | obsolete 精确，瑜伽未决定事项未抽取 |

结论：v10 在 second-generation 的关键更新/废弃决策上泛化良好（H9/H10 8/8），对象属性 key 也没有退回到 key-not-specific；但 strict 仍因 H8 的额外 fact 只有 2/4。当前诊断无法区分额外 fact 是“冗余但正确的归属/关系事实”、同语义重复，还是无依据推论。下一步先增强 controlled diagnostics（仍不记录原文），再判断是 prompt 需要继续抑制冗余，还是 strict 的 exact-count 口径把正确额外长期事实误伤为失败。不得在看到该结果后直接放宽 acceptance；任何口径修正都要显式记录并冻结。


## 28. H8 extra-facts controlled diagnostic 小矩阵（2026-12-05，执行前冻结）

second-generation 首轮显示 H8 目标组件全部命中，但 2/4 因 `extra-facts` strict fail；现有报告不能区分额外事实类型。已做零真实调用的 probe-only 增强：仅在内存中分类 `ownership-extra` / `relationship-extra` / `duplicate-fact`，仍不写入或渲染 fact key/content，且不改变 strict pass/fail。

固定诊断矩阵 4 次：P23×4，`compact-contract-v10 --thinking off`，串行、无 retry/repeat。目的不是提高通过率，而是判断 extra 到底是冗余归属、冗余关系、同语义重复，还是其他形态。看到结果后必须先记录，再决定是否修正 strict exact-count 口径或继续 prompt 迭代。


## 29. H8 extra-facts controlled diagnostic 证据（2026-12-05，实验记录）

诊断矩阵：4/4 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；exact-key scan false。usage prompt/completion subtotal = 3796/955，粗估费用 CNY 0.00562。日志：`/tmp/minimate-m3-holdout12-v10h8diag-*.log`。

| run | strict | merge | 诊断 |
|---|---:|---:|---|
| r1 | fail | pass | `extra-facts,relationship-extra` |
| r2 | fail | pass | `key-not-specific,missing-h8-parrot-name` |
| r3 | pass | pass | 4/4 facts 精确 |
| r4 | fail | pass | `extra-facts,relationship-extra` |

结论：H8 的主要 extra 不是无依据推论，而是**正确但冗余的亲属关系事实**（例如把“表姐关系”从婚礼事件中又单独抽出）。这暴露一个口径张力：strict exact-count 会惩罚冗余但正确的长期事实；不过严格去重/隐含关系不重复抽取仍是合理 memory hygiene。暂不改 scorer acceptance。先用 v11 做一个小步 probe-only 试验：明确“上位归属/关系若已隐含在更具体事实中，不单独抽取”，仍保持 strict 口径不变。H8 另有一次鹦鹉 name key 不具体，说明对象 key 稳定性仍需同场观察。


## 30. compact-contract-v11 targeted screen（2026-12-05，执行前冻结）

probe-only v11 在 v10 基础上新增一句：上位归属、拥有或亲属关系若已隐含在更具体对象属性/事件事实中，不再单独抽取。离线 61/61 MemoryTextProbeTests 通过，hash freeze：P5 `9638c9f61c076df7`、P6 `9fe37ba93afe0d61`。

固定定向矩阵：P23×4，`compact-contract-v11 --thinking off`，串行、无 retry/repeat。若 extra/relationship 消失，再补 H1/H6 与第二代 H9/H10 回归矩阵；若不改善，则停止微调并接受“strict exact-count 与合理冗余关系事实”的口径张力，交由用户决策。


## 31. compact-contract-v11 H8 targeted screen 证据（2026-12-05，实验记录）

矩阵：P23×4，全部 HTTP 200、JSON pass、schema pass；exact-key scan false；无 retry/repeat。usage prompt/completion subtotal = 3904/1024，粗估费用 CNY 0.00589。日志：`/tmp/minimate-m3-holdout13-v11h8-*.log`。

| run | strict | merge | 诊断 |
|---|---:|---:|---|
| r1 | fail | pass | `extra-facts,relationship-extra` |
| r2 | pass | pass | 4/4 facts 精确 |
| r3 | fail | pass | `extra-facts,relationship-extra` |
| r4 | fail | pass | `extra-facts,relationship-extra` |

结论：v11 未稳定抑制隐含亲属关系冗余，H8 strict 仅 1/4；但好消息是 4/4 次四个目标组件全部命中，没有再出现 v10 中的 parrot-name key miss。继续在同一方向微调 prompt 的边际收益低。当前真正的决策点是 acceptance 口径：这些 extra facts 是正确但冗余的上位关系事实，并非无中生有或危险错误。建议停止盲目 prompt 试错，先决定 strict pass 是否应把“正确但冗余的隐含上位关系事实”作为 hard fail，还是降为 advisory/pollution metric；duplicate-fact、无中生有、不确定/助手污染、missing key、harmful obsolete 仍保持 hard fail。


## 32. v3 semantic acceptance 与 v10/v11 broad regression freeze（2026-12-05，执行前冻结）

用户确认采用分阶段验收方向。已零真实调用实现 `v3-production-merge-benign-redundancy`：

- hard fail 仍包括 missing key、key drift/key-not-specific、same-key-obsolete、obsolete-only、stale value、无中生有、否定反转、不确定/假设、助手污染、任意额外事实、duplicate-fact。
- H8 中已诊断的“正确但冗余的隐含上位归属/亲属关系”不再直接 strict fail；输出 `benign-redundant-extra` 作为 pollution/advisory 指标。
- 只有 extra 数量能全部由 benign redundancy 解释时才放宽；任意额外事实仍 fail。duplicate-fact 仍 hard fail。
- 离线 61/61 MemoryTextProbeTests 通过，并新增 arbitrary-extra hard-fail 反例。

固定 broad regression 矩阵 36 次，`--thinking off`，串行、无 retry/repeat，成本硬上限 CNY 0.20：

- variants：`compact-contract-v10` / `compact-contract-v11`
- 每 variant 18 次：
  - P2/P5/P6/P7/P16/P17/P18/P19/P20/P22/P24/P25 ×1
  - P21/P23 ×3（历史最不稳定/最复杂样本）
- 两 variant 按相同样本交错执行，降低时间漂移偏倚。

选择规则：若语义结果相近，优先更短更简单的 v10；若 v11 在 P21/P23 或整体 strict 上显著更稳定，则保留 v11。merge 仍只作生产兜底 advisory，不反向放松 strict。


## 33. v10/v11 broad regression 证据（2026-12-05，实验记录）

矩阵：36/36 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；exact-key scan false；无 reasoning content/token 反证。usage prompt/completion subtotal = 34666/5363，粗估费用 CNY 0.04221。日志：`/tmp/minimate-m3-holdout14-v10v11broad-*.log`。

| variant | strict | merge | 失败形态 |
|---|---:|---:|---|
| compact-contract-v10 | **16/18** | 17/18 | P21/H6 1 次 cat-name missing/key-not-specific；P23/H8 1 次 parrot-name missing |
| compact-contract-v11 | 15/18 | 17/18 | 同 H6/H8 各 1 次；另 P24/H9 1 次 harmful `same-key-obsolete` |

其余原 S1–S4、H1–H5、H7、H9/H10、rolling 样本在单次 broad regression 中均 pass。H8 benign redundancy 已按 v3 scorer 正确显示为 advisory：`extra-facts,relationship-extra,benign-redundant-extra`，不再直接 strict fail。

结论：v11 新增的上位关系抑制句没有带来收益，反而更冗长并出现一次有害 same-key obsolete；放弃 v11。v10 是当前 baseline，但 H6/H8 仍各有约 1/3 概率漏掉对象名称或事件关键组件。下一步只做一个小步 v12：基于 v10 强化“对象名称/亲属事件核心原子事实优先，不得被上位归属/关系替代”，先打 P21/P23 targeted screen。


## 34. compact-contract-v12 targeted screen freeze（2026-12-05，执行前冻结）

probe-only v12 基于 v10（不是 v11），只新增对象/人物核心原子事实优先级：明确对象名称必须先输出 name fact；明确亲属/朋友事件必须先输出事件 fact；不得由上位归属/关系替代；亲属婚礼 key 使用 `relationship.<亲属类型>.wedding`。离线 62/62 MemoryTextProbeTests 通过，hash freeze：P5 `1cd1907998d83ed3`、P6 `886da123f2a388eb`。

固定 targeted 矩阵 6 次：P21×3 + P23×3，variant 仅 `compact-contract-v12`，`--thinking off`，串行、无 retry/repeat，成本硬上限 CNY 0.05。若 H6/H8 均 3/3，再跑 v12 broad regression；若仍漏核心原子事实，则停止 prompt 微调，评估本地 validator/repair 或接受概率性漏抽风险。


## 35. H6 benign redundancy scorer extension 与复测 freeze（2026-12-05，执行前冻结）

v12 targeted 首轮中 P23/H8 3/3 strict pass；P21/H6 目标组件 3/3 全部命中，但 2/3 因 `extra-facts` fail。按照用户已确认的分阶段口径，零真实调用扩展 H6 controlled diagnostics：猫 ownership-extra、朋友 relationship-extra 与 duplicate-fact；只有 extra 全部由正确上位归属/关系解释时才 advisory，不 hard fail，任意额外事实仍 hard fail。离线 62/62 tests 通过。

复测冻结：P21×3，variant `compact-contract-v12`，`--thinking off`，串行、无 retry/repeat，成本硬上限 CNY 0.02。目的只是判定 v12 的 H6 extra 是否属于已批准的 benign redundancy；P23 已不再需要复测。


## 36. compact-contract-v12 targeted evidence 与 broad freeze（2026-12-05，实验记录/执行前冻结）

 targeted evidence：P21/H6×3 与 P23/H8×3 全部 HTTP 200、JSON/schema pass。H6 复测 3/3 strict pass；其中 r1 的 extra 被诊断为 `relationship-extra,benign-redundant-extra`，符合分阶段验收口径。H8 首轮 3/3 strict pass，均只出现已批准的 relationship benign redundancy 或无 extra。H6 复测 usage p/c=3672/717，粗估 CNY 0.00487；v12 targeted 首轮 usage p/c=6738/1592，粗估 CNY 0.00969。注意 v12 targeted 首轮 wrapper 继承日志前缀错误，实际日志在 `/tmp/minimate-m3-holdout14-v10v11broad-*compact-contract-v12*`；H6 复测日志前缀正确为 `/tmp/minimate-m3-holdout16-v12h6-*`。

v12 broad regression freeze：12 次，variant 仅 `compact-contract-v12`，`--thinking off`，串行、无 retry/repeat，成本硬上限 CNY 0.05。样本：P2/P5/P6/P7/P16/P17/P18/P19/P20/P22/P24/P25 ×1。若 12/12 strict pass，则 v12 成为当前 probe 冻结候选；若出现 harmful failure，则记录后决定是否为 stochastic variance 或 prompt regression。


## 37. compact-contract-v12 broad regression 证据与候选建议（2026-12-05，实验记录）

矩阵：12/12 真实调用完成，串行、无 retry/repeat；全部 HTTP 200、JSON pass、schema pass；exact-key scan false；无 reasoning content/token 反证。usage prompt/completion subtotal = 11547/1332，粗估费用 CNY 0.01283。日志：`/tmp/minimate-m3-holdout17-v12broad-*.log`。

| probe/sample | strict | merge | 结果 |
|---|---:|---:|---|
| P2/S1 positive control | pass | pass | 2/2 key + 1/1 obsolete |
| P5/S2 exam update | pass | pass | 同 key 更新；额外考试用途事实未被 strict hard fail（该样本 scorer 以关键更新和有害冲突为主） |
| P6/S3 filtering | pass | pass | 无钢琴/不确定/助手污染 |
| P7/S4 rolling | pass | pass | facts/obsolete 空 |
| P16/H1 multi-object | pass | pass | 4/4 |
| P17/H2 city update | pass | pass | 同 key 更新 |
| P18/H3 obsolete-no-replacement | pass | pass | 精确 obsolete |
| P19/H4 negative variants | pass | pass | 3/3 |
| P20/H5 uncertainty/assistant filter | pass | pass | facts/obsolete 空 |
| P22/H7 rolling long | pass | pass | facts/obsolete 空 |
| P24/H9 general positive update | pass | pass | 同 key 更新，无 same-key obsolete |
| P25/H10 stop + uncertain alternative | pass | pass | 精确 obsolete，未抽瑜伽 |

结合 targeted evidence：

- P21/H6 ×3：3/3 strict pass（其中一次 benign relationship redundancy advisory）
- P23/H8 ×3：3/3 strict pass（benign relationship redundancy advisory）
- broad regression：12/12 strict pass

**v12 当前证据为 18/18 strict pass、18/18 merge pass（按本轮 targeted+broad 矩阵口径）**。所有失败高危类型——missing key、key-not-specific、same-key-obsolete、unexpected obsolete、stale value、uncertain/assistant pollution、duplicate-fact——本轮均未出现。

候选建议：冻结 `compact-contract-v12` 为当前 probe 候选，停止 prompt 试错。这里的“冻结”仍不等于生产适配批准；下一步应结束实验阶段，执行统一 task-review-loop，然后新起生产适配 handoff（真实 TextLLMProvider、MemoryMaintenance 接入、FactMerger/失败安全、token 校准、真机 SC-001/002/003）。


## 38. 统一复审 Round 1 阻断修复与 scorer-final targeted 复测 freeze（2026-12-05）

统一复审 Round 1（独立只读 reviewer，SWE-2.1 High）发现 1 项阻断：H6/H8 benign-redundancy 计数可能把必需命中事实误计为 extra，且宽松 fragment 匹配可能让带无依据修饰的 relationship extra 穿透“任意额外事实仍 hard fail”的拍板口径。已根因修复：

- benign 计数逐条排除已满足必需命中的 facts；
- ownership/relationship benign 只允许纯净、受支持的简明上位事实 canonical 形式；
- 带“认识多年/从小一起长大”等无依据修饰的 extra 不再计为 benign；
- 正确 cat/parrot name fact 即使含 ownership 措辞，也不能为任意 extra 提供豁免；
- 新增 H6/H8 两组穿透反例；顺手清理 v12 guard 重复条件。

由于 scorer 修复发生在 v12 真实矩阵之后，且 raw facts 不落盘无法 retro-score，需用最终 scorer 重新验证 v12 的 H6/H8 targeted 证据。固定复测 6 次：P21×3 + P23×3，`compact-contract-v12 --thinking off`，串行、无 retry/repeat，成本硬上限 CNY 0.02。该复测不再调整 prompt，只验证最终 scorer 下候选证据是否仍成立。


## 39. scorer-final targeted 复测证据与候选口径修正（2026-12-05，实验记录）

复测：P21×3 + P23×3，全部 HTTP 200、JSON pass、schema pass；exact-key scan false；usage prompt/completion subtotal = 6738/1464，粗估费用 CNY 0.00934。日志：`/tmp/minimate-m3-holdout18-v12finalscorer-*.log`。

| probe | strict | merge | 结果 |
|---|---:|---:|---|
| P21/H6 | 2/3 | 3/3 | 4/4 目标组件三次全部命中；r3 facts=5，extra 无法被最终 scorer 证实为纯净 benign redundancy，因此 strict fail |
| P23/H8 | 2/3 | 3/3 | 4/4 目标组件三次全部命中；r3 facts=5，同上 |

结论修正：此前基于修复前 scorer 的“18/18 strict pass”声明不再作为最终证据使用。按最终 scorer，可合并口径为 broad 12/12 + targeted 4/6 = **16/18 strict pass**；更关键的是 **18/18 目标组件/关键决策命中、18/18 merge pass、0  harmful missing/key drift/same-key-obsolete/stale/uncertain/assistant/duplicate**。两次 strict fail 都是 facts=5 的 unclassified extra pollution，而非缺失或有害合并。是否可以在此证据下仍冻结 v12，取决于用户确认的 pollution 容忍度；这不等于生产适配批准。


## 40. 统一 task-review-loop 记录（2026-12-05）

- Round 1：独立只读 reviewer（SWE-2.1 High，run_subagent reviewer profile；无 swarm 工具故使用可用降级通道），发现 1 项阻断：H6/H8 benign-redundancy scorer 可被必需命中事实或带无依据修饰的 relationship extra 穿透。
- 处置：修复 scorer（必需命中排除 + 纯净 canonical benign 白名单），新增 H6/H8 四组穿透反例，清理重复 guard；最终 scorer 下补跑 P21/P23 targeted 6 次并修正候选口径为 16/18 strict、18/18 merge、18/18 关键目标命中、0 harmful violation。
- Round 2：同一 reviewer 精确增量复审通过，阻断项 0；确认 B-1 根治、文档口径透明、v12 是否冻结属用户 pollution 容忍度决策而非代码缺陷。
- 复审前后整树快照一致；Round 2 T_CUR `a746da9804d1b5703b10c4f900ad6a13afc6dd65`。
- 最终门禁：全量 swift test 495 项通过（8 个 test run 聚合，0 失败）；MemoryTextProbeTests 62/62；mm-probe build 通过；App Debug/Release iOS Simulator 均 BUILD SUCCEEDED；`git diff --check` 通过。
- 收口处置：research 累计调用/费用已计入 final scorer 复测 6 次（约 335 次/¥0.334）；用户明确 `.devin/agents/designer.md` 本次不提交；Map/Ledger 已在验收收口时更新。
