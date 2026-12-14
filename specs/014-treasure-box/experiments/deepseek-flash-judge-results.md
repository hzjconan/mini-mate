# DeepSeek Flash · 固定候选语义判断

## 设计

修正密钥后只读鉴权成功。此前的 401 没有返回任何判断，不计入本轮。以请求 ID deepseek-flash 调用，沿用 [v3](../../../scripts/treasure_replay/data/v3.txt)、两批合成开发题、seed 14、原索引和改写、得分序、正文、候选编号与评分规则。首题通过后并发上限 3，默认采样，超时 30 秒，无重试。253 道非空池各请求一次，7 道空池自动判空，保留在分母。

按 [DeepSeek 对话接口](https://api-docs.deepseek.com/api/create-chat-completion)使用 thinking.type=disabled 和 response_format.type=json_object。Qwen 基线使用服务端严格 JSON Schema，跨服务结果包含输出约束差异。Flash 本地要求正常 stop、仅有 action 和 ids、动作合法、ids 为字符串 0 或英文逗号分隔的 1 至 5 单位编号，再验证范围、去重和动作数量。原文不落盘，仅保留校验失败标志。无法追溯到哪条规则失败，也不能认定全是 JSON 语法错误。

## 结果

253 次均收到响应，242 次通过校验。11 次未通过均按失败计入原分母，库外题也不给判空分。表中三款模型均用完整 260 题。与 [Max](llm-max-judge-results.md) 单独配对时同步排除 Max 超时的四题，DeepSeek 225/256，Max 238/256。

| 指标 | 每批要求 | old | new | DeepSeek Flash | Qwen3.8 Flash | Qwen4 35B |
|---|---:|---:|---:|---:|---:|---:|
| 点名首位 | 29/30 | 29 | 30 | 59/60 | 60/60 | 60/60 |
| 重述前三 | 24/30 | 24 | 25 | 49/60 | 52/60 | 52/60 |
| 情境前三 | 24/30 | 23 | 27 | 50/60 | 55/60 | 50/60 |
| 库外返回空 | 29/30 | 27 | 26 | 53/60 | 58/60 | 57/60 |
| 歧义澄清 | 9/10 | 9 | 9 | 18/20 | 14/20 | 17/20 |
| 总分 | 分项判定 | 112/130 | 117/130 | 229/260 | 239/260 | 236/260 |

校验失败题为 old 62、18、134、109，new 94、138、127、44、42、4、22。其中 5 道为库外题。另有 12 题候选缺目标，与校验失败重合 1 题（new 22）。在完整题集上相对 Qwen3.8 Flash 改对 7 题、改错 17 题。未出现非歧义追问。

只看通过校验的 242 道实调题，DeepSeek 与 Qwen3.8 Flash 在同一子集均为 226/242。加回自动判空的 7 题（3 对）均为 229/249。该子集按 DeepSeek 输出事后筛选，只用于定位问题，不能替代总分或推断修好格式后一定追平。

两批分别使用 76,664 和 80,420 tokens，合计 157,084，含校验失败请求。客户端完整判断耗时 p50/p90 为 old 563/901、new 519/854 毫秒。合并 253 次为 536/869 毫秒，Qwen3.8 Flash 为 873/1117，Qwen4 35B 为 601/782。每题每模型一次，分时采集，服务负载与采样可能影响结果。未测语音、最终回答或实际费用。

## 结论与实现意义

DeepSeek Flash 较快，两批澄清都达线，但两批库外拒绝均未达线。已有数据无法把差距全部归因于语义判断。暂不切换。后续应区分格式失败、无匹配与歧义，采集时只增加数值错误码，避免将无法使用的判断当成确实没有记忆。

## 离线回放

[计划](../../../scripts/treasure_replay/judge_ds_flash/plan.json)和[清单](../../../scripts/treasure_replay/judge_ds_flash/SHA256SUMS)绑定有序输入、提示词与数值归档。trial 均为 DeepSeek Flash，flash、a3b、max 各自对应一款 Qwen 基线。回放能校验题序、恢复分项和错误题号，无法对未保存的响应重新解析。

```sh
python3 -B -m unittest discover -s scripts/treasure_replay
python3 -B scripts/treasure_replay/deepseek_judge.py
```

独立目录回放标准输出 SHA-256 为 `6d13dfdf80951a160372d2c64f10029906073e8f7b0c2c4e0308d4ae8a958a4f`。
