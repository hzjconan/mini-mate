# MiniMate Release 流程

本文档定义当前阶段的 alpha / beta / stable 发布规则。现阶段 release 只创建 **GitHub tag 与 GitHub Release notes**，作为公开版本里程碑和变更说明机制；**不打包、不签名导出、不上传 IPA，不做 OTA 或 TestFlight**。

## 1. 公开性警示

仓库当前为 public，因此 release tag、release 标题与 notes 都是公开内容。发布前必须确认 notes 只包含用户可见功能与 commit delta，不包含：

- API Key、Cookie、私钥、Keychain 内容或任何疑似 token；
- 本机绝对路径、`.env` 内容、用户隐私或语音样本信息；
- 用户配置的模型厂商、Provider 或模型配置细节；
- 未经验证、只在代码里猜测存在的功能入口。

`python3 scripts/release.py` 会拒绝发布包含私钥头、疑似 token、本机绝对路径或字面 `.env` 的 notes / commit subject；它不会自动遮盖后继续。当前策略偏保守：即使只是提交标题里提到 `.env`，也需要先改写提交或调整 notes，避免公开内容混入环境配置。

## 2. 一次性准备

1. 安装并登录 GitHub CLI：`gh auth login`，账号需要仓库的 `repo` 权限。
2. 本机可使用 `xcodebuild`（Xcode 命令行环境已选择正确开发者目录）。
3. 确认 `git remote get-url origin` 指向 GitHub 仓库。
4. 真实发布只能从 `main` 发起，且本地 `HEAD` 必须已经推送并等于 `origin/main`。

## 3. 版本规则

release 版本唯一事实源是符合以下格式的 git tag：

```text
v<major>.<minor>.<patch>[-alpha.N|-beta.N]
```

不符合该格式的既有 tag 会被忽略。

- 首个 stable 出现前，alpha / beta 的 base 固定为 `0.1.0`：首个 alpha 是 `v0.1.0-alpha.1`，首个 beta 是 `v0.1.0-beta.1`。
- 同一 base/channel 的预发布递增编号，例如 `v0.1.0-alpha.1` 后下一次 alpha 是 `v0.1.0-alpha.2`；首次从 alpha 切到 beta 时从 `beta.1` 重新开始。
- 首个 stable 直接发布 `v1.0.0`，不发布 `v0.1.0` 正式版。
- 首个 stable 之后，如果没有更高 base 的预发布，脚本读取 latest stable 到 `HEAD` 的 conventional commits：
  - 任一 breaking change（`type!:`、`type(scope)!:` 或 `BREAKING CHANGE:`）→ major + 1；
  - 否则任一 `feat` / `feat(scope)` → minor + 1、patch 归 0；
  - 否则 patch + 1。
- 若目标 base 已有预发布，例如 `v1.1.0-beta.2`，选择 stable 时发布 `v1.1.0`。
- 当前不生成安装包，因此脚本不维护也不写入 `CURRENT_PROJECT_VERSION` build 号。

## 4. 日常使用

### 预览（无副作用）

```bash
python3 scripts/release.py alpha --dry-run
```

`--dry-run` 只基于本地 refs 计算计划并打印 candidate tag、previous tag、delta 统计和将执行的命令。它不 fetch、不跑完整质量门禁、不创建 tag/release，也不要求工作树干净，因此可以在实现尚未提交或尚未推送时预览。

### 正式发布

```bash
python3 scripts/release.py <alpha|beta|stable> --notes-file <path>
```

`<path>` 是 UTF-8、非空、不超过 64 KiB 的 Markdown notes。省略 `--notes-file` 时，脚本会根据 conventional commit 标题生成 deterministic fallback notes，并明确标注“这版摘要是根据提交标题自动整理的”。

普通发布会强制执行：

1. git worktree / GitHub remote / `main` / 工作树干净检查；
2. `git fetch origin --tags` 后要求 `HEAD == origin/main`；
3. `gh auth status` 与 `xcodebuild -version` 可用；
4. candidate tag 在本地、远端和 GitHub Release 中均不存在；
5. 上一 release tag 到 `HEAD` 必须至少有 1 个 commit；
6. 质量门禁：

   ```bash
   python3 -m unittest discover -s scripts/tests -v
   cd Packages/MiniMateKit && swift test
   xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
     -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
   ```

门禁全部通过后，脚本解析 `origin` 的 GitHub `owner/repo`，并调用 `gh release create --repo <owner/repo> --target <HEAD-sha>`，确保 release 明确发布到 `origin` 对应仓库，而不是其他 remote 或 `gh` 自动解析的 base repo；GitHub 会在远端创建轻量 tag 与 release。alpha / beta 使用 `--prerelease --latest=false`；stable 使用 `--latest=true`。脚本不上传任何资产。

## 5. Release notes 结构

最终 notes 采用以下结构：

1. 小瓜口吻开场 1–2 句；
2. `## 新学会的小事`：最多 5 条“能力分组”；每条写清“能做什么 + 入口/怎么触发”；没有则写 `这次主要是把已有体验修稳了一点。`；
3. `## 修好的小地方`：最多 3 条高价值修复；没有则省略整节；
4. `<details><summary>这次和上次的完整变化</summary>`：完整 commit delta，格式为 `- <short-sha> <subject>`。

小瓜口吻要求：普通话、自然口语、真诚温暖、可轻微俏皮但不过度；不用 emoji/颜文字；不自称 AI；称呼用户“你”。事实来源优先级是真实 commit delta 与 `specs/README.md` 中已确认状态，其次才是代码入口；不确定入口时宁可不写入口，也不要编造。人工/agent 起草的摘要按上述规则限制条数；脚本 fallback 无法可靠推断入口，只按 conventional commit 标题分类，每节最多 5 条，并明确标注自动整理。

## 6. 真机部署与合作者现状

release 与真机部署是两条独立路径：

- release：只创建公开 GitHub tag / release；
- 真机部署：仍使用 `scripts/deploy-ios.sh` 或在 Xcode 中本地 build/run。

当前 Xcode project 写死了用户的 `DEVELOPMENT_TEAM` 与 bundle id。合作者若使用自己的 Apple 账号，本地构建时需要自行调整 Xcode Signing（或临时改本地工程设置）；本轮 release 工程化**不提供** team / bundle id 覆盖能力，也不修改 `scripts/deploy-ios.sh`。如未来要支持多名合作者，应单独立项评估 xcconfig、bundle id 前缀与签名 team 覆盖策略。

## 7. 失败恢复

- preflight/domain 失败：退出码 `2`。修正参数、分支、工作树、tag 冲突或无变化问题后重跑。
- 质量门禁失败：退出码 `1`。先修复测试或编译，再重跑；脚本不提供 `--skip-tests`。
- GitHub release 创建失败：退出码 `1`。脚本不会自动删除远端半成品，也不会自动重试。先手工检查 GitHub tag/release 是否已部分创建；如需重跑，必须确保 candidate tag 不冲突，必要时手工清理远端半成品后再执行。
- 发布成功后脚本会执行 `git fetch origin --tags` 同步本地 tags；若该同步失败，release 已创建，只需手工再 fetch。

## 8. 未来安装包分发路径

未来确需分发安装包时，再单独选择 Release Testing / Ad Hoc 或 TestFlight，并重新评估：

- 设备注册与描述文件；
- Apple Distribution 证书与签名资产；
- 单调递增 build 号策略；
- archive/export IPA 与可公开程度；
- App Store Connect API Key 的存放与最小权限；
- 是否仍保持仓库与 release notes 公开。

这些能力不属于当前 release 流程，当前脚本也不会创建、删除或重置任何 Apple 签名资产、App Store Connect API Key 或 App ID。
