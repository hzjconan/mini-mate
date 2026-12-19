# 外部 CLI 适配表

仅在用户口令要求或原生节点不足时使用。一 CLI 一节，新增 CLI 按同样字段补一节。所有调用在目标仓库根目录执行，临时文件放仓库外的 `mktemp -d "${TMPDIR:-/tmp}/brainstorm.XXXXXX"`，结束时删除。多席并行时各自后台运行，用宿主的命令超时或 `timeout`（若可用）兜底。

## 通用规则

1. **探测**：`command -v <cli>` 与 `<cli> --version`，不搜索路径、不安装、不登录。
2. **只读**：每次调用（含续聊）都带下表的只读参数，并按「回执核验」确认。核验失败的结果作废，该来源本场停用并在报告中说明。
3. **提示词**：brief、协议和汇总写入临时文件再传入，避免命令行转义问题。
4. **失败**：非零退出、鉴权错误、限流或超时，按入口的失败规则重试、补位或停止。鉴权错误给出登录命令，不代为登录。

## codex（Codex CLI，0.177.4 实测）

| 项 | 用法 |
|---|---|
| 模型列表 | `codex debug models`，输出 JSON 数组。取 `visibility == "list"` 的 `slug`、`display_name`、`supported_reasoning_levels[].effort` |
| 首轮 | `codex exec -C <仓库根> -s read-only -m <slug> -c model_reasoning_effort=<lvl> -o <tmp>/A.out - < <tmp>/A.prompt 2> <tmp>/A.err` |
| 续聊 | `codex exec resume -c sandbox_mode=read-only -m <slug> -c model_reasoning_effort=<lvl> -o <tmp>/A.out <session-id> - < <tmp>/A.prompt 2> <tmp>/A.err`（`resume` 无 `-s`，必须用 `-c sandbox_mode=read-only`） |
| 结果 | `-o` 文件为最终回答 |
| 回执核验 | stderr 头部必须含 `sandbox: read-only`。同时从中读取 `model:`、`reasoning effort:`、`session id:` 作为实际模型、实际等级和续聊 ID |
| 等级 | 只用 `low` / `medium` / `high` / `xhigh` / `max`。`ultra`、`persistent` 会改变运行方式，不作为「最高」使用 |

注意：提示词作为位置参数传入时必须加 `< /dev/null`，否则会等待 stdin。非交互模式会自动拒绝写入审批，不需要也不允许加 `--dangerously-*` 或 `approval_policy="never"`。

## agy（Antigravity CLI，1.6.0 实测）

| 项 | 用法 |
|---|---|
| 模型列表 | `agy models`，每行 `<id>\t<显示名>`，等级编码在 ID 后缀（如 `gemini-4-neon-high`、`claude-opus-5-5-medium`） |
| 首轮 | `agy --mode plan --model <id> --output-format json --print-timeout 600s -p "$(cat <tmp>/A.prompt)"` |
| 续聊 | 首轮参数加 `--conversation <conversation_id>` |
| 结果 | stdout JSON 的 `response`。`status` 须为 `SUCCESS` |
| 回执核验 | 命令行必须含 `--mode plan`。JSON 中 `denied_actions` 非空只说明写入或 Bash 被拦截，属正常，不作废。保存 `conversation_id` 供续聊 |
| 等级 | 选后缀与目标等级一致的模型 ID。该型号无对应后缀时，用不带后缀的 ID 加 `--effort <lvl>`，仍无法满足按等级不匹配处理 |

注意：`-p` 必须放在所有其他参数之后（或写成 `-p='...'`），否则会把下一个参数当成提示词并报错退出。JSON 不回显模型，实际模型记为所传 `--model`，标注「按参数」。plan 模式会在 `~/.gemini/antigravity-cli/brain/<conversation_id>/` 写计划文件，位于仓库外，不影响 Git 基线。
