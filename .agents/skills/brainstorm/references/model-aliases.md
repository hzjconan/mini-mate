# 模型与等级别名

只维护「自然语言 → 来源 / 家族 / 等级」的关键词，具体 ID 一律从来源的实时模型列表解析（原生节点按宿主工具，CLI 见[适配表](./cli-adapters.md)）。

## 来源

| 用户说法 | 来源 |
|---|---|
| 原生、子代理、subagent、swarm、本地节点 | 宿主原生节点 |
| codex、Codex CLI | `codex exec`（未指明模型时用其默认模型） |
| agy、antigravity、反重力 | `agy` |

只说模型家族不说来源时，优先原生节点能提供的来源，其次可提供该家族的 CLI。同一家族多个来源都能提供时选原生。

## 家族

| 用户说法 | 家族 | 常见可用来源 |
|---|---|---|
| claude、anthropic、克劳德 | Claude（细分 opus / sonnet / haiku） | Claude Code 原生、agy |
| opus、sonnet、haiku | 对应 Claude 子系列 | 同上 |
| gemini、google、谷歌、双子座 | Gemini（agy 细分 neon / carbon / hydrogen 等） | agy |
| gpt、openai、chatgpt | GPT（codex 细分 astra / sol / terra / luna 等） | Codex 原生、codex |

规则：

1. 同家族多个版本时默认选版本号最新的；无法比较版本时作为歧义给选项。
2. 子系列只匹配一个模型时直接采用；匹配多个（如「gemini」同时命中多条子系列）给 ≤4 个选项并标推荐。
3. 列表中找不到时说明「本机不可用」，从可用列表给替代选项。
4. 分配语句有两种：按数量（「opus、codex、gemini 各一个」「两个 claude 一个 gemini」）由主会话把模型分配到各视角，尽量让差异最大的模型对应立场差异最大的视角；按视角（「怀疑者用 codex」「让 gemini 当用户代言人」）直接绑定。未指明的席位按原生优先补齐。席位代号 A/B/C 由主会话在确认阵容时分配，用户只在确认阵容后按代号修改。

## 等级

| 用户说法 | 等级 |
|---|---|
| 低、快、省、low | low |
| 中、普通、medium | medium |
| 高、深度、认真、high（默认） | high |
| 很高、超高、xhigh | xhigh |
| 最高、拉满、max | 该来源支持的最高推理档（max > xhigh > high），不含会改变运行方式的档位 |

等级可跟在模型后（「opus 高」），也可整体指定（「全员 xhigh」）。全员始终同一等级；用户若给不同席位不同等级，在确认阵容时说明只能统一并请其选一个。
