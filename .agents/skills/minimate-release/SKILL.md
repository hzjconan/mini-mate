---
name: minimate-release
description: 当用户明确要求发布/创建/制作 MiniMate 的 alpha、beta、stable 或正式 release 时使用。起草符合小瓜人设的 release notes，并运行 scripts/release.py；不绑定任何特定编码 agent 或模型。
---

# MiniMate Release

只有当用户明确说要“发 / 发布 / 做” alpha、beta、stable 或正式 release 时，才使用这个 skill。如果用户没有指定 channel，只问一个澄清问题：“这次要发 alpha、beta 还是 stable？” 一旦 channel 明确，不要再额外确认：用户发起 release 本身就代表授权创建 GitHub tag/release。

## 隐私与安全红线

- 严禁读取 Keychain 内容、`.env*` 文件、`Assets/voice-samples/`、用户 Provider 配置、模型厂商配置、Cookie 或私钥。
- 严禁把密钥、本机绝对路径、用户隐私数据或 Provider 配置写进 release notes。
- 严禁绕过脚本手工创建 GitHub tag/release。受支持的发布路径只有 `python3 scripts/release.py`。
- 严禁向 GitHub release 上传 `.ipa`、`.xcarchive`、dSYM、日志、ExportOptions、notes 草稿或任何其他二进制/资产。
- 除非用户主动要求预览，不要用这个 skill 做普通 dry-run；预览可以直接运行 `python3 scripts/release.py alpha --dry-run`。

## 执行流程

1. 阅读以下事实来源：
   - `docs/release-process.md`：release 规则与门禁；
   - `Packages/MiniMateKit/Sources/MMConversation/Resources/persona.md`：小瓜语气；
   - `specs/README.md` 与相关 spec：用户可见能力、状态与入口；
   - 上一 release tag 与其后的 commit delta（`git tag --list`、`git log --format='%h %s' <previous-tag>..HEAD`；首个 release 使用全部历史）。
2. 在 `.build/release-draft-notes.md` 或临时文件中起草 Markdown notes。notes 必须包含：
   - 1–2 句小瓜口吻开场；
   - `## 新学会的小事`：最多 5 条“能力分组”；每条写清“能做什么 + 入口/怎么触发”；如果没有，写 `这次主要是把已有体验修稳了一点。`；
   - 可选的 `## 修好的小地方`：最多 3 条高价值修复；没有就省略整节；
   - 不需要手写完整 commit delta：`scripts/release.py` 会自动追加必需的 `<details><summary>这次和上次的完整变化</summary>` 折叠区。
3. 事实来源优先级：真实 commit delta 加上 `specs/README.md` / spec 文档中已 Done 或 In Progress 的功能说明 > 已验证的代码入口 > 猜测。严禁编造能力或入口；入口不确定时宁可不写，也不要写错。
4. 小瓜人设约束：普通话、自然口语、真诚温暖，可以轻微俏皮但不要夸张；不使用 emoji 或颜文字；不自称 AI；称呼用户为“你”。
5. 使用以下命令发布：

   ```bash
   python3 scripts/release.py <alpha|beta|stable> --notes-file <draft-path>
   ```

6. 成功后汇报 release URL、tag 与 delta 范围。失败时汇报准确失败阶段与下一步安全处理方式；不要绕过脚本手工创建 tag/release。
