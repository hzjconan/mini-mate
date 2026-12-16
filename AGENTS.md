# AGENTS.md

## 项目文档

- 项目原则（最高优先级）：`.specify/memory/constitution.md`
- 选型依据：`docs/tech-selection.md`
- 规格 / 计划 / 任务：`specs/`，索引见 `specs/README.md`
- 014 小瓜的百宝箱按[任务清单](specs/014-treasure-box/tasks.md)定位工作，规则见[现行架构决策](specs/014-treasure-box/contracts/capabilities.md#现行架构决策)。历史依据见[实验收口评估](specs/014-treasure-box/experiment-closeout.md)和[证据索引](specs/014-treasure-box/research.md#按问题查证据)。
  - 日常开发、排查和复审时，目录遍历、全文搜索和批量读取差异默认排除 `specs/014-treasure-box/experiments/` 和 `scripts/treasure_replay/`。仅在用户明确要求、续做或复现实验、核对证据或维护相关脚本时，按需读取对应文件或片段。
- 开发流程：spec → plan（含 research、data-model、contracts、quickstart）→ tasks → 实现；每份 plan 须通过 Constitution Check

## 工程结构（计划，见 `specs/001-m0-foundation/plan.md`）

- `App/MiniMate.xcodeproj`：iOS App，组合根
- `Packages/MiniMateKit`：本地 Swift Package，业务模块（`MMCore`、`MMDiagnostics`、`MMSecurity`、`MMPerception`、`MMEmotion`、`MMAvatar`、`MMAudio`、`MMConversation`、`MMMemory`）与 `mm-probe` 命令行工具

## 常用命令

长输出验证默认先看摘要。以下入口在仓外生成独立私有日志，合并保存标准输出和错误。摘要给出路径、耗时、原命令退出码、警告和测试统计。Swift Testing 多批次合计并展示首尾计数原行，完整计数见日志。原命令成功但没有有效测试计数时，`test` 入口仍返回非零。

```bash
# 纯逻辑单元测试（macOS）
bash scripts/agent-check.sh test
bash scripts/agent-check.sh test --filter 'IntentMatcherTests'

# App 模拟器编译验证（无签名，命令行可用）
bash scripts/agent-check.sh build-ios
bash scripts/agent-check.sh build-ios --configuration Release

# 包内模块单独按 iOS 编译（验证 #if os(iOS) 分支）
(
  log=$(mktemp /tmp/minimate-module.XXXXXXXX) || exit 1
  code=0
  (cd Packages/MiniMateKit && xcodebuild -scheme MMDiagnostics \
    -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO) >"$log" 2>&1 || code=$?
  echo "log=$log exit=$code"
  exit "$code"
)

# M2a 驱动验证（Key 只通过环境变量传入，--driver 为注册表中的驱动 ID）
cd Packages/MiniMateKit && swift run mm-probe tone-suite --driver <driver-id>

# release 预览（无副作用，不要求工作树干净）
python3 scripts/release.py alpha --dry-run

# 正式发布 GitHub tag/release（规则与门禁见 docs/release-process.md）
python3 scripts/release.py <alpha|beta|stable> --notes-file <path>
```

其他长输出命令也按上例双流落盘并保留真实退出码，避免直接回传全文或用管道掩盖失败。正常回报约 300 tokens，传路径和摘要。按需核对新增用例是否实际执行、跳过和已知问题（预期失败）的原因及相关警告。异常时将 `log` 设为摘要中的路径，先用 `rg -n -m 10 --max-columns 200 'error:|failed|recorded an issue|warning:' "$log"` 定位，再按行号读取少量上下文，首轮诊断约 1500 tokens。完成复审和追溯后清理本次临时日志。

App 构建与真机安装在 Xcode 中进行（工程为 objectVersion 77 文件系统同步组，`App/MiniMate/` 下新增文件自动纳入 target），步骤见 `specs/001-m0-foundation/quickstart.md`。签名需在 Xcode 的 Signing & Capabilities 中选择开发者团队（当前为付费个人会员）。GitHub release 只创建公开 tag 与 notes，不打包或上传 IPA；发布流程详见 `docs/release-process.md`。

## 约定

- Swift 6 严格并发；测试用 Swift Testing
- 纯逻辑代码先写测试；依赖设备的部分按各 feature 的 `quickstart.md` 真机验收
- 不引入第三方依赖，除非 plan 的 Complexity Tracking 说明理由
- API Key 只存 Keychain（App）或环境变量（`mm-probe`）；不得写入仓库、日志、测试夹具
- **开发 / Debug 隐私红线**：在开发或 debug 期间，模型与工具严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；若确实需要读取，必须每次先向用户说明原因并获得用户明确同意
- 语音样本（`Assets/voice-samples/*.wav`）含个人声音，不提交
- 实测推翻 `docs/tech-selection.md` 中的结论时，同步修订该文档

<!-- fish-996:task-handoff-rules:begin -->
## 任务工作流

- 主会话先用已有信息按本次口令、同 Story 已选模式、项目「任务模式」、自动选择的顺序确定分工。受派节点只执行各自协议。
- 除全部隔离或用户明确「本次跳过等级检查」外，主会话实际等级须匹配本次要求、项目「主会话要求」或默认 High。仅 Codex CLI 未提供本轮实际等级时，先运行一次 `python3 -I -B .agents/skills/task-implement/scripts/codex-effort.py`（其他安装位置用已知 task-implement 路径）。仅采信退出 0 的等级，同轮复用。不符或仍未知立即停报实际值和要求，不做其他查询或派发。
- 自动选择默认「主会话实施」。起步上下文不干净选「全部隔离」，高风险或设计后余量不足升为「隔离实施」。指定主会话实施但上下文不通过时停报。
- `task-handoff` 在 `docs/handoffs/` 起草和修订，用户拍板后定稿。获准开工用 `task-implement` 按表实施，验收前用 `task-review-loop` 派独立只读审查员，最多 5 轮。
- 用户确认验收前不勾任务、不提交或推送、不改台账。确认后先按需更新 `HANDOFF_LEDGER.md` 和 `CODEBASE_MAP.md` 再提交。

| 任务模式 | 设计 | 实施与返工 | 只读复审 |
|---|---|---|---|
| 主会话实施 | 主会话 | 主会话 | 独立 |
| 隔离实施 | 主会话 | 隔离 | 独立 |
| 全部隔离 | 隔离 | 隔离 | 独立 |
<!-- fish-996:task-handoff-rules:end -->
