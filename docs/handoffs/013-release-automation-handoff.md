# 013 Release Automation / Alpha 版本发布执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `04c04a3`
- **关键基线**：Xcode 27.0（本机实测）、`gh` 2.101.0 已登录 `hzjconan` 且具备 `repo/workflow` scope、仓库 `hzjconan/mini-mate` 当前为 **public**、当前无任何 git tag、App 当前 `MARKETING_VERSION = 1.0` / `CURRENT_PROJECT_VERSION = 1` / `DEVELOPMENT_TEAM = AAEKEX5Y3V` / iOS 26+。
- **拍板决议摘要**：现阶段不在 GitHub 上传/分发 App 包，自己的多台设备自行注册，合作者与用户一样本地 build/deploy；版本口径采用 0.x 预发布、首个正式版跳 1.0.0；release note 采用“通用 agent skill + 本地脚本”，不得绑死 Devin；本轮不处理合作者签名 team/bundle id 覆盖。

> **红线声明**
> - 继承 `AGENTS.md` 与 Constitution：API Key 只存 Keychain 或环境变量，严禁写入仓库、日志、测试夹具；严禁读取用户配置的模型厂商信息；`Assets/voice-samples/` 严禁读取/提交；`docs/handoffs/` 历史执行单只读，严禁移动、重命名或删除。
> - 本任务只做 release 工程化与协作者本地部署便利性，不得修改 Provider、模型、记忆、音频、拍照等业务行为。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。
> - 本任务不创建真实 GitHub tag/release 作为测试；真实发布只在用户明确发起 release 时执行。
> - release 脚本实现与测试中严禁读取 Keychain、App Store Connect 私密 key、用户模型配置或 `.env*`；脚本只调用 `git` / `gh` / `xcodebuild` / Python 标准库。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：建立 MiniMate 的 alpha / beta / stable release 工程化：一条命令完成质量门禁、release tag 计算、release notes 生成/组装、GitHub tag/release 创建；现阶段**不打包、不上传 IPA、不做 OTA/TestFlight**。
- **选择理由**：用户已修订需求：发布系统现阶段只作为版本里程碑与变更说明机制；用户自己的设备自行注册并本地 deploy，合作者也在本地 build/deploy。遵循 Constitution 的“简单优先”，把 IPA 签名导出、OTA、TestFlight、App Store Connect API Key 全部推迟到真正需要分发包时再做。
- **摸底关键发现**：
  1. 不做 GitHub IPA 分发后，**不再需要 Apple Distribution 证书、Release Testing/Ad Hoc export、OTA manifest 或 TestFlight 自动化**；release 只依赖 GitHub tag/release。
  2. 仓库当前 public。即使不上传 IPA，release notes 与 tag 仍公开可见；notes 不得写入密钥、私有路径、模型厂商配置或用户隐私。
  3. Apple 的 `CFBundleShortVersionString` 只能写数字版本；但本任务不改变 App 构建版本，alpha/beta 只体现在 Git tag 和 GitHub release 标题中，因此不受该限制影响。
  4. 当前工程把 `DEVELOPMENT_TEAM = AAEKEX5Y3V` 写死在 `project.pbxproj`。若合作者未来使用自己的 Apple 账号本地 build/deploy，直接构建可能选错 team；用户已拍板本轮不处理，后续按需单独立项。

### 2. 已拍板决议

1. **分发方式**：现阶段不做安装包分发；GitHub 只承载 release/tag 与 release notes。IPA/OTA/TestFlight 全部推迟到未来确有需求时另行设计。
2. **版本口径**：预发布使用 `0.x`：首轮 alpha 从 `v0.1.0-alpha.1` 开始，beta 从 `v0.1.0-beta.1` 开始；首个 stable 直接跳 `v1.0.0`。首个 stable 之后再按 conventional commit delta 推断下一目标的 major/minor/patch。
3. **release notes**：采用“通用 agent skill + 本地脚本兜底”，skill 放在 `.agents/skills/`，不绑定 Devin 或任何特定 CLI/模型。
4. **合作者签名**：本轮不修改 `deploy-ios.sh`、不引入 xcconfig；合作者本地签名问题以后按需单独处理。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| App Debug/Release 构建设置 | `App/MiniMate.xcodeproj/project.pbxproj:286-349` | 两套 target 配置均为 `CURRENT_PROJECT_VERSION = 1`、`DEVELOPMENT_TEAM = AAEKEX5Y3V`、`MARKETING_VERSION = 1.0`、bundle id `ai.minimate.app.cucumber`、iOS deployment target 26.0。本任务不修改这些值。 |
| 现有真机部署脚本 | `scripts/deploy-ios.sh:1-28`、`:138-160` | 已有一键 Debug/Release 编译安装脚本，使用 `xcodebuild -allowProvisioningUpdates build` 与 `xcrun devicectl`；本任务不修改。 |
| 小瓜 persona | `Packages/MiniMateKit/Sources/MMConversation/Resources/persona.md:1-22` | 小瓜称呼用户“你”，呆萌俏皮、话不多、自然口语化、真诚温暖；只使用普通话，不使用 emoji/颜文字，不自称 AI。release note 必须继承这些约束。 |
| 构建产物忽略 | `.gitignore:5-8` | `.build/` 已忽略，release notes 草稿/临时文件可放 `.build/release/`，无需新增 ignore。 |
| 项目常用命令 | `AGENTS.md:15-33` | 已有 `swift test`、模拟器无签名 build、iOS 模块 build、`mm-probe` 命令；实施后需补充 release 命令。 |
| 架构地图脚本入口 | `docs/CODEBASE_MAP.md`（`scripts/` 与常用校验命令条目） | 当前只记录 `deploy-ios.sh`；新增 release 脚本后需同步。 |
| 规格索引 | `specs/README.md` | 记录各 feature 的用户可见能力、状态与入口线索，是通用 agent 起草 release note 的主要事实来源之一。 |

#### 3.2 环境与第三方依赖实测陷阱

- **GitHub CLI**：`gh release create <tag> --target <sha> --notes-file <file>` 可在远端自动创建轻量 tag；`--prerelease` 用于 alpha/beta，`--latest=false` 防止预发布抢 Latest；stable 显式 `--latest=true`。
- **无 artifact 发布**：因为不上传 IPA，`gh release create` 不需要任何资产参数，也不需要签名、archive/export 或 Apple 云端凭证。
- **tag 的唯一事实源**：release 版本完全由符合规范的 git tag 推导；不引入 `version.json`、CHANGELOG 或 release state 文件，避免多源真相。
- **公开性**：GitHub Release 与 notes 继承仓库 public 可见性；notes 只写用户可见功能和 commit delta，不写本机绝对路径、密钥、Keychain、provider 配置或私人信息。
- **无第三方依赖**：release 工具只用 Python 3 标准库与系统已装命令；不得新增 pip/npm/Swift 包依赖。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `scripts/release.py` | 新增 | Python 标准库单文件 CLI：release preflight、tag/version 计算、fallback notes、质量门禁、GitHub release/tag 发布。 |
| `scripts/tests/test_release.py` | 新增 | `unittest` 纯逻辑测试：tag 解析、版本推进、delta baseline、fallback notes、命令构造与错误路径。 |
| `.agents/skills/minimate-release/SKILL.md` | 新增 | 通用 agent 发布 skill：用户说发 alpha/beta/stable 时，先提炼小瓜口吻 notes，再调用 `scripts/release.py`；不绑定 Devin 或任何特定 CLI。 |
| `docs/release-process.md` | 新增 | 面向用户/维护者的 release 规则、一次性准备、公开性警示、合作者本地 build/deploy 现状约束、故障恢复与未来 IPA/TestFlight 路径。 |
| `AGENTS.md` | 微调 | 常用命令补充 release dry-run / 发布命令与文档指针。 |
| `docs/CODEBASE_MAP.md` | 微调 | 同步 `scripts/release.py`、release skill 与发布入口。 |

#### 4.2 明确不做清单（Non-Goals）

- 不 archive、不 export IPA、不上传任何二进制资产、不生成 OTA manifest。
- 不实现 TestFlight/App Store Connect 上传自动化，不创建 app record、API Key、distribution certificate 或 provisioning profile。
- 不修改 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`、`DEVELOPMENT_TEAM`、bundle id、deployment target、capabilities 或隐私文案。
- 不引入 shared/local xcconfig。
- 不运行真实 `gh release create`、不创建真实 tag/release 作为测试。
- 不读取、上传或嵌入 API Key、voice sample、用户 Provider 配置、Keychain 内容。
- 不为 release notes 引入第三方依赖、外部模型 API 或 npm/pip 包。
- 不修改 `scripts/deploy-ios.sh`；合作者签名 team/bundle id 覆盖不属于本轮范围。

### 5. 精确接口与行为契约

#### 5.1 `scripts/release.py` CLI

- **位置与精确签名**：`scripts/release.py`，shebang `#!/usr/bin/env python3`，可执行；入口：
  ```bash
  python3 scripts/release.py <alpha|beta|stable> [--notes-file PATH] [--dry-run]
  ```
- **职责边界**：只做 GitHub 版本发布；不做真机部署（仍由 `scripts/deploy-ios.sh` 负责）。
- **退出码**：
  - `0`：成功；`--dry-run` 表示计划与本地检查成功，无任何远端 release/tag 副作用。
  - `2`：参数、channel、tag 冲突、仓库状态或依赖 preflight 失败。
  - `1`：质量门禁或 GitHub 发布失败。
- **输出要求**：不得包含环境变量、Keychain、API key、cookies 或 provider 配置；失败时打印失败阶段和下一步，但不自动重试远端操作。
- **普通模式 preflight 强约束**：
  1. 当前位于 git worktree 内，repo remote 可解析为 GitHub `owner/repo`；
  2. 当前分支必须是 `main`；
  3. `git status --porcelain` 必须为空（ignored artifacts 不影响）；
  4. 先 `git fetch origin --tags`，要求 `HEAD == origin/main`；
  5. `gh auth status` 成功；
  6. `xcodebuild -version` 可用；
  7. candidate tag 在本地/远端均不存在；若存在同名 GitHub release 也失败；
  8. 若存在上一 release tag 且 `prev_tag..HEAD` commit 数为 0，则失败并提示没有新变化。
- **`--dry-run`**：不 fetch、不创建 tag/release、不跑完整质量门禁；只基于本地 refs 计算并打印计划、candidate tag、previous tag、delta 统计与将执行的命令清单。允许在未推送本地 commit 或含未提交实现改动的树上预览；因为 dry-run 无副作用，不要求工作树干净。普通发布仍必须要求工作树干净。
- **`--notes-file PATH`**：使用该 Markdown 文件作为 persona notes 上半部分；文件必须是 UTF-8、非空、≤ 64 KiB。缺省时由脚本生成 deterministic fallback notes。

#### 5.2 Release/tag 计算契约

- **tag 正则**：`^v(\d+)\.(\d+)\.(\d+)(?:-(alpha|beta)\.(\d+))?$`；不符合该格式的既有 tag 全部忽略。
- **数据结构**：`ReleasePlan` 至少包含 `channel`、`base_version`、`prerelease_number`、`version_label`、`tag`、`previous_tag`、`target_commit`、`is_prerelease`。
- **预稳定期 base**：在首个 stable 出现前，alpha/beta 的统一 base 固定为 `0.1.0`；首个 alpha 为 `v0.1.0-alpha.1`，首个 beta 为 `v0.1.0-beta.1`。
- **连续预发布**：同一 base/channel 已存在 `alpha.N` 时，下次 alpha 为 `alpha.N+1`；beta 同理。首次从 alpha 切到 beta 时从 `beta.1` 开始。
- **首个 stable promotion**：只要尚无任何 stable tag，用户选择 stable 时直接发布 `v1.0.0`，不使用 `v0.1.0` 作为正式 tag。
- **stable 后新周期**：若最新 stable 后没有更高 base 的 prerelease，读取 latest_stable..HEAD 的 commit message：任一 breaking（conventional commit `!` 或 `BREAKING CHANGE:`）→ major+1；否则任一 `feat`/`feat(scope)` → minor+1/patch=0；否则 patch+1。之后 alpha/beta/stable 均使用该推断 base。
- **后续 stable promotion**：stable 后若已存在目标 base 的 prerelease，例如 `v1.1.0-beta.2`，用户选择 stable 时发布 `v1.1.0`。
- **previous tag**：候选 tag 之前按 SemVer 顺序最大的既有 release tag；首版为 `None`。release notes 的 commit delta 范围是 `previous_tag..HEAD`，首版为全部历史。
- **冲突**：candidate tag 已存在、stable tag 已存在或 commit 范围为空时必须 exit 2，不得自动覆盖/重用 tag。
- **不维护 build 号**：现阶段不生成安装包，因此脚本不计算、不写入 `CURRENT_PROJECT_VERSION`；未来接 IPA/TestFlight 时另设单调 build 号策略。

#### 5.3 release notes 契约

- **最终 notes 结构**：
  1. 小瓜口吻开场 1–2 句；
  2. `## 新学会的小事`：最多 5 条“能力分组”；每条必须包含“能做什么 + 入口/怎么触发”，没有则为 `这次主要是把已有体验修稳了一点。`；
  3. `## 修好的小地方`：最多 3 条高价值修复，没有则省略整节；
  4. `<details><summary>这次和上次的完整变化</summary>`：完整 commit delta，格式 `- <short-sha> <subject>`；首版全量历史放入折叠区，禁止把 100+ commit 平铺在正文。
- **persona 约束**：普通话、自然口语、真诚温暖、可轻微俏皮但不过度；不使用 emoji/颜文字；不自称 AI；称呼用户“你”；不编造未在 delta/specs 中验证的功能或入口。
- **fallback 分类规则**：conventional commit `feat` → 新能力，`fix` → 修复，`perf` → 体验优化，其余只进完整 delta；每节最多 5 条，按提交顺序倒序。fallback 必须明确写“这版摘要是根据提交标题自动整理的”。
- **敏感信息**：notes 生成器必须过滤/拒绝写入疑似 secret 的长 token、私钥头、本机绝对路径与 `.env` 内容；commit subject 本身若含敏感信息，脚本应失败而不是发布。

#### 5.4 质量门禁契约

普通模式在发布前必须按序执行：

```bash
python3 -m unittest discover -s scripts/tests -v
cd Packages/MiniMateKit && swift test
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

任一失败即 exit 1，不创建 tag/release。不提供 `--skip-tests`；若确需紧急绕过，必须用户手工修改/执行命令并承担可见成本，不能成为脚本隐性功能。

#### 5.5 GitHub 发布契约

- **发布命令**：
  ```bash
  gh release create <tag> \
    --target <HEAD-sha> \
    --title "MiniMate <version-label>" \
    --notes-file <final-notes.md> \
    [--prerelease --latest=false | --latest=true]
  ```
  alpha/beta 必须 `--prerelease --latest=false`；stable 必须 `--latest=true`。
- **tag 策略**：让 `gh release create --target` 在远端创建轻量 tag；脚本不在本地创建/推送 tag，不产生版本号 commit，避免半失败状态。发布后执行 `git fetch origin --tags` 同步本地。
- **资产清单**：无。不得上传 `.ipa`、`.xcarchive`、dSYM、日志、ExportOptions 或 notes 草稿。
- **失败恢复**：若 release 创建失败，脚本退出并打印失败原因；不得自动删除远端半成品。实施/用户可手工检查后重跑或清理，重跑前必须确保 candidate tag 不冲突。

#### 5.6 通用 agent release skill 契约

- **路径**：`.agents/skills/minimate-release/SKILL.md`；frontmatter 至少含 `name: minimate-release` 与触发 description。
- **通用性**：skill 正文只使用通用 shell/git/editor 能力描述，不写 Devin 专有命令、专有工具名、专有路径假设或特定模型名；任何支持项目 skill 的编码 agent 都能执行。
- **触发**：用户明确说“发/发布/做 alpha、beta、stable/正式 release”。若未指定 channel，必须只问这一个澄清问题；指定后不再要求额外确认，因为发起 release 本身即授权创建 GitHub tag/release。
- **流程**：
  1. 读取 `docs/release-process.md`、persona、`specs/README.md`、上一 tag 与 commit delta；
  2. 严禁读取 Keychain、`.env*`、voice samples、用户 provider 配置或模型厂商信息；
  3. 起草符合 §5.3 的 notes，写入 `.build/release-draft-notes.md` 或 `/tmp`；
  4. 调用 `python3 scripts/release.py <channel> --notes-file <path>`；
  5. 成功后汇报 release URL、tag 与 delta 范围；失败则报告失败阶段和下一步，不得手工半绕脚本创建 release。
- **notes 事实来源优先级**：真实 commit delta + spec/README 中已 Done/In Progress 的功能说明 > 代码入口 > 猜测。禁止编造；不确定入口时宁可不写入口，不得写错。

### 6. 原子化施工步骤（自底向上）

- **Step 1：release.py 纯逻辑与单元测试**
  - 改动文件：`scripts/release.py`、`scripts/tests/test_release.py`
  - 改动要点：实现 tag 解析、SemVer 比较、ReleasePlan 计算、fallback notes、敏感信息扫描、gh 命令构造纯函数；先写失败测试再实现。
  - 最小验证命令：`python3 -m unittest discover -s scripts/tests -v`
- **Step 2：release.py 外部命令编排**
  - 改动文件：`scripts/release.py`、`scripts/tests/test_release.py`
  - 改动要点：实现 preflight、dry-run、质量门禁与 gh release 发布；外部命令通过可注入 runner 或受控 wrapper 构造，单测覆盖命令参数但不触发真实 gh。
  - 最小验证命令：`python3 -m unittest discover -s scripts/tests -v && python3 scripts/release.py alpha --dry-run`
- **Step 3：release skill 与文档**
  - 改动文件：`.agents/skills/minimate-release/SKILL.md`、`docs/release-process.md`、`AGENTS.md`、`docs/CODEBASE_MAP.md`
  - 改动要点：写清 alpha/beta/stable、tag 规则、公开性警示、合作者本地 build/deploy 现状约束、失败恢复、未来 IPA/TestFlight 路径；同步常用命令和地图。
  - 最小验证命令：`test -f .agents/skills/minimate-release/SKILL.md && grep -n "release.py" AGENTS.md docs/CODEBASE_MAP.md docs/release-process.md`
- **Step 4：全量门禁与交付前 dry-run**
  - 改动文件：无新增；仅验证。
  - 验证命令见 §7.2。不得用真实 GitHub release 验证。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `scripts/tests/test_release.py` | 正例 | 无既有 tag + alpha | 得到 `base=0.1.0`、`tag=v0.1.0-alpha.1`、`previous=None` |
| `scripts/tests/test_release.py` | 正例 | 已有 `v0.1.0-alpha.1` 后再发 alpha | 得到 `v0.1.0-alpha.2`、previous 为 alpha.1 |
| `scripts/tests/test_release.py` | 正例 | alpha.2 后首次 beta、beta.1 后 stable | beta 从 `v0.1.0-beta.1` 开始；首个 stable 为 `v1.0.0` |
| `scripts/tests/test_release.py` | 边界 | stable 后 delta 含 `feat(scope):` / 只含 `fix:` / 含 breaking | 分别推断下一 base 为 minor+1 / patch+1 / major+1 |
| `scripts/tests/test_release.py` | 异常反例 | candidate tag 已存在、commit 范围为空 | 全部抛出领域错误并映射 CLI exit 2；不得覆盖 tag |
| `scripts/tests/test_release.py` | 正例 | fallback notes 含 feat/fix/docs 混合 | feat 进入新能力、fix 进入修复、docs 只进完整 delta；每节条数封顶；含“根据提交标题自动整理”声明 |
| `scripts/tests/test_release.py` | 正例 | gh release 命令构造 | alpha/beta 有 `--prerelease --latest=false`，stable 有 `--latest=true`；无资产参数 |
| `scripts/tests/test_release.py` | 异常反例 | notes 或 delta 含私钥头/疑似 token/本机绝对路径 | 发布前失败并指出敏感信息类别，不得自动遮盖后继续 |

#### 7.2 完整门禁命令清单

```bash
# 1. release 工具单元测试
python3 -m unittest discover -s scripts/tests -v

# 2. release dry-run（不触发网络发布）
python3 scripts/release.py alpha --dry-run

# 3. 纯逻辑全量单测
cd Packages/MiniMateKit && swift test

# 4. App 模拟器无签名编译
cd /Users/hzjconan/workspace/mini-mate && \
  xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 仓库状态与只读基线校验
git status --short --branch
```

### 8. 项目附加产出要求

- `docs/release-process.md` 必须明确：现阶段不打 IPA；GitHub release/tag 是公开里程碑；未来若需要安装包，再选择 Release Testing/Ad Hoc 或 TestFlight，并重新评估设备注册、签名证书、build 号与公开性。
- `AGENTS.md` 常用命令补充：
  ```bash
  python3 scripts/release.py alpha --dry-run
  python3 scripts/release.py <alpha|beta|stable> --notes-file <path>
  ```
- `docs/CODEBASE_MAP.md` 同步 `scripts/release.py` 与 release skill 入口。
- `docs/release-process.md` 合作者章节只需说明现状：project 写死用户 team，合作者若使用自己的 Apple 账号，当前需自行调整 Xcode signing 或后续再单独做 team/bundle id 覆盖；本任务不提供该覆盖能力。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：Python 内部函数拆分、变量命名、错误文案润色、测试 helper、文档格式调整（不改变 CLI、版本规则、发布行为与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 需要创建/删除/重置任何 Apple 签名资产、App Store Connect API Key 或 App ID；
  2. 需要把任何密钥写入仓库、GitHub Secrets 或日志；
  3. 需要改动文件改动表之外的业务文件；
  4. 需要放宽质量门禁、修改既有测试预期或创建真实 GitHub tag/release 来验证；
  5. 发现需要引入 third-party dependency；
  6. 发现公开 release notes 可能泄露隐私、密钥或用户配置；
  7. `gh release create` 在无资产情况下仍无法满足 tag/release 需求。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 实现通道：因主会话讨论上下文已脏，派发 1 个隔离写权限子代理实施（降级 1；继承主会话 SWE-2.1 Medium）；后台节点无权执行部分命令，chmod 与全量门禁由主会话补跑。
- Round 1：标准档独立只读 reviewer 子代理（SWE-2.1 High）发现 2 个阻断项：`gh` 目标仓库未固定到 `origin`、标点分隔长 token 可绕过敏感信息扫描。
- 处置：为 `gh release view/create` 端到端加入同一个 `--repo <owner/repo>`；扩展 token 扫描并补 AWS/JWT 形态反例；修复 dry-run repo 透传编排回归；按用户要求将 `minimate-release` skill 改为中文。
- Round 2：复用同一 reviewer 精确增量复审，确认 2 个阻断项均根治且无新增阻断项，结论通过。
- Round 3/4：用户拍板调整 notes 条数规则，最终统一为 `## 新学会的小事` 最多 5 条“能力分组”（不再区分首个/后续 release）；两轮增量复审均通过。
- 最终门禁：release unittest `Ran 18 tests ... OK`；`alpha --dry-run` 输出 `v0.1.0-alpha.1` / delta 108 / `--repo hzjconan/mini-mate`；`swift test` 为 82 tests passed；模拟器无签名编译 `** BUILD SUCCEEDED **`；`git diff --check` 通过。
- 未清零非阻断建议：token 正则偏保守、`.env` 命中后的恢复文案可更精确、可再补普通发布端到端 fake-runner 测试；fallback 条数例外可在文档中写得更显性。
