---
name: task-implement
description: >-
  Orchestrate token-efficient task implementation by routing between direct
  main-session execution (default when the main session is clean) and an
  isolated single-node implementer worker (for polluted discussion-heavy
  sessions, required model downgrade, large changes, or explicit user request)
  that stays parked to handle task-review-loop fixes.
  Works with finalized task-handoff documents or standalone tasks. Use this
  skill whenever starting implementation after handoff freeze, implementing a
  non-trivial task in a discussion-heavy session, or executing external-review
  rework before review.
---

# Task Implementation Orchestration（隔离单节点实现编排）

收到定稿执行单开工、在长讨论/审稿上下文中实施中等以上改动或执行外部评审返工时，按本规范执行。核心目标：**主会话干净时默认直出以规避隔离节点冷启动反亏；仅在主会话已脏、需降档或改动规模大时派发 1 个干净的隔离 `implementer` 照单施工并休眠承接复审返工，消除主会话讨论历史在施工与返工中的 $O(N^2)$ 上下文复利消耗。** 独立实施员的唯一权威协议单源维护于 [references/implementer-protocol.md](./references/implementer-protocol.md)。

## 第 0 步：项目上下文发现（零配置可用，有约定优先继承）

开工前先只读核对目标仓库根目录的项目规范文件（`AGENTS.md` / `CLAUDE.md` / `GEMINI.md`），提取并继承：
- **项目红线**：禁读/禁改路径、只读基线保护、禁跑副作用命令；
- **验收门禁命令**：约定的测试、lint、类型检查、构建或只读校验命令（未约定时按技术栈探测）；
- **收口策略**：默认在用户明确确认验收前严禁 `git commit`、`git push`、勾选任务追踪项或提前改写 `HANDOFF_LEDGER.md`；
- **可选上下文地图**：`CODEBASE_MAP.md` 只认第 0 步识别到的项目规范文件显式声明路径与默认 `docs/CODEBASE_MAP.md`（**严禁自动探测读取老仓库的 `ARCHITECTURE.md`**）；以及可选 `HANDOFF_LEDGER.md`（无则跳过）；
- **首选实施模型（纯可选）**：未指定时默认**同系列 `Medium` 封顶（不升档）**。

## 第 1 步：开工前守卫与主会话直出阈值

1. **定稿守卫**：若存在目标执行单，必查顶部状态为 `已拍板定稿（待实施）`（或用户已明确口头同意开工）；若仍为 `待用户审阅拍板` 且未获同意，**立即停步请用户确认定稿**，严禁偷跑写代码。
2. **记录起始基线**：开工前只读记录当前 `BASE_HEAD`（如 `git rev-parse --verify HEAD 2>/dev/null || echo UNBORN`），无初始提交的新仓记为 `UNBORN`，用于收件核验未擅自 commit。
3. **主会话直出阈值（用户显式指定直出或隔离时优先服从用户）**：
   - **默认「主会话直出」**（隔离节点需完整重读项目规范、协议、执行单与源码，冷启动成本通常高于干净主会话直接施工）。**是否存在定稿执行单不作为隔离理由**；经 `task-handoff` 由独立 `designer` 起草、主会话仅承载汇报与拍板的会话视为上下文干净。
   - **仅当满足以下任一条件**时，进入第 2 步派发隔离单节点 `implementer`：
     1. **主会话上下文已脏**：已经历多轮设计讨论、粘贴过大段外部审稿原文、单会话直出起草过执行单，或积累了前序无关任务；
     2. **需降档/换模**：主会话处于需降档的 `High`/`XHigh`，或用户/项目规范为实施另行指定了模型；
     3. **改动规模大**：执行单改动表 > 8 个文件或预计净改动 > 400 行（施工与返工输出将显著膨胀主会话）；
     4. **用户显式要求隔离实现**。

## 第 2 步：派发单节点 `implementer`（3 级优先级 + 同系列防漂移）

严禁引入多节点并行写代码；按以下 3 级优先级执行：

1. **首选 · 精确模型单节点工具（如 Antigravity 的 `swarm`）**：
   - **同系列防漂移选型**：`用户本次指定 > 项目规范指定 > 默认同系列 Medium 封顶（不升档）`：
     - 主会话为 `High`/`XHigh` 时自动降档至同系列 `*-medium`（若该系列无 `medium` 则保持继承）；
     - 主会话已是 `Medium`/`Low` 时直接继承当前模型（不传 `model`，避免反向升档）；
     - 严禁凭猜测跨系列选型；需显式指定 `model` 时须先 `swarm(action="models")` 核实精确模型名；无法确认当前系列时先不传 `model` 拉起并 `status` 核实，若为 `High`/`XHigh` 再在空闲时切同系列 `*-medium`。
   - **节点参数与并发互斥**：仅拉起 **1 个**节点，**必须使用 `workspace="inherit"`**（严禁 `share`/`branch`，防 `kill` 删工作区与缺失未跟踪依赖），命名 `implementer`（外部评审返工若需隔离命名 `implementer-v2`）。`@implementer` 运行期间主会话严禁修改仓库文件，且**严禁与 `@reviewer` 并发运行**。
2. **降级 1 · 独立写权限子代理（无精确模型单节点工具时，如 Claude Code / Codex / Cursor）**：
   - 派发 1 个隔离上下文写权限子代理严格执行 `references/implementer-protocol.md`；不传跨系列粗粒度别名，按工具继承或用户指定模型；任务完成自动退出。
3. **降级 2 · 主会话直出（满足直出阈值或无隔离写权限子代理）**：
   - 由主会话直接按定稿执行单（或任务需求）与偏差止损规则完成代码、测试与全量门禁，并在最终汇报中注明通道与原因。

**发给实施员的 `brief` 必须明文包含以下 4 项（实施员严禁读取本 `SKILL.md`）**：
1. 同目录 `references/implementer-protocol.md` 的实际文件路径，要求严格按该协议执行；
2. 目标定稿执行单路径（无执行单时提供明确任务需求、允许修改文件范围、验收门禁命令及外部评审原文）；
3. 从项目规范继承的全部项目红线、已发现的 `CODEBASE_MAP.md` 路径（若有），以及零提前收口与零破坏性 Git 红线；
4. 汇报规则：仅向 `@coordinator` 回报（完成发 `[done]`、触发偏差止损发 `[blocked]`），严禁直连 `@reviewer` 或私自派生子节点。

## 第 3 步：收件核验、偏差止损处置与衔接 `task-review-loop`

1. **收到 `[blocked]`**：保持 `@implementer` 休眠（不立即 `kill`），核对现场 `git status`，立即向用户汇报触发条款、冲突证据与建议方案；获用户放行后将裁决传回 `@implementer` 续做，若取消或退回改设计则先 `kill` `@implementer`。
2. **收到 `[done]`（3 项必查）**：
   - ① `HEAD` 仍等于 `BASE_HEAD`（无擅自 commit/push/切分支）；
   - ② `git -c core.quotePath=false status --porcelain -uall` 与 `git diff --stat` 在改动范围内、无越界文件、未改 `HANDOFF_LEDGER.md`、未提前勾选任务追踪项、无残留临时文件；
   - ③ 回传的全量门禁实测基于最终代码且无遗漏。
   - 若核验发现违规或遗漏，直接唤醒 `@implementer` 原地修正并重检。
3. **衔接 `task-review-loop`**：
   - **已启用 `task-review-loop`**：**暂不 `kill` `@implementer`**（`waiting` 零消耗），由主会话计算 `T_CUR` 并按 `task-review-loop` 派发隔离 `@reviewer`（严格串行互斥）；复审出现阻断项时，主会话仅向 `@implementer` 发送精简返工指令（共享留言板直接引用审查员消息 `#<seq>` 与处置要点，避免重复粘贴全文），待 `@implementer` 修复并重跑全量门禁报回 `@coordinator` 且通过收件核验后，再由主会话重算 `T_CUR` 唤醒 `@reviewer`；
   - **无续聊 CLI 返工分流**：≤ 2 处局部小修且主会话干净时由主会话直修；≥ 3 处修复或主会话已脏时新派发一次性隔离 `implementer`（如 `implementer-fix-r1`）；
   - **未安装 `task-review-loop`（或用户明确跳过复审）**：收件核验通过后**立刻 `kill` `@implementer`**，执行汇报前终检并直接向用户汇报。

## 第 4 步：统一回收与汇报口径

1. **强制回收**：无论因复审闭环结束（一致通过 / 僵局交裁 / 达 5 轮上限）、跳过复审还是任务取消，结束时**必须立刻 `kill` `@implementer`**（若存在休眠中的 `@reviewer` 一并回收），杜绝泄漏空置节点。
2. **最终汇报披露**：由 `task-review-loop` 第 5 步或本 skill 单独汇报时，必须明文标注：**实现通道**（隔离单节点 `implementer` / 独立子代理 / 主会话直出及触发原因）、**精确模型名与思考等级**、**实际改动清单**与**最终全量门禁实测证据**（标注尚未 commit）。
