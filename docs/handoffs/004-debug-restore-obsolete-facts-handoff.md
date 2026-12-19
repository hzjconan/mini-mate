# 004 · Debug 一键恢复过时的长期事实

- 用户已授权实施。main @ 114c97f，工作树干净。涉及持久化，自动升级为隔离实施，独立只读复审。
- 用户要求调试面板一键恢复普通记忆的过时记录，并在 docs/issues 记录偶发问题，等复现后再调查根因。只在用户点按时操作，不读真实库、录音、用户厂商配置或凭据，不联网、不记录正文。验收前不勾任务、不改台账、不提交推送。

## 1–3 目标、决策和依据

在 Debug「对话调试面板 → 运行状态 → 对话保存」提供一次点击的批量恢复，明确提醒恢复后事实可用于后续对话及导出。普通整理的[合并规则](../../specs/004-m3-memory-offline/contracts/memory-extraction.md)保持不变。本操作仅恢复仍在库里的普通长期事实，不恢复已删除数据，不触碰摘要、轮次和百宝箱。

[归档契约 AV-4](../../specs/012-memory-retention-portability/contracts/memory-archive.md)拒绝规范化 key 重复。无冲突的过时记录全部恢复。按 FactMerger 的 key 规范化方式分组，已有有效值则保留；其余每组恢复最近确认的一条，再按创建时间较新和 UUID 字典序较小打破平局。显示恢复数和因同 key 跳过数。

## 4–6 实施边界和步骤

- 先在 Packages/MiniMateKit/Tests/MMMemoryTests/MemoryManagementTests.swift 的 MemoryManagementStoreTests 添加 Debug 测试，再在 Sources/MMMemory/MemoryStore.swift 复用 write 事务与回滚。以点击时新取的记录为准，仅改 isObsolete，保留 ID、来源、内容和时间。新增入口全程用 DEBUG 编译隔离。
- App/MiniMate/AppComposition.swift 在写入成功且有变更时递增 memoryRevision。Screens/Debug/ConversationDebugPanel.swift 的 savedTurnsRows 复用 savedMemoryRevision 刷新明细。按钮整行易点，标明同 key 规则，无数据或不可用时禁用或隐藏，失败可见且不报成功。保留整理预览证据，不主动刷新在线会话。
- 新建 docs/issues/008-memory-facts-obsolete.md 并更新 README 索引。区分真机现象、合成验证与待证假设，记录复现时如何在后台清除前取脱敏证据和临时恢复。无原始响应，勿归因于 D 版或模型。沿用 004/012 现行约束，Debug 手动操作由本单和问题单记录。

## 7–9 验证、门禁和止损

- 不同 key 的过时记录全部恢复，原有效记录及其他数据不变。多版本、规范化冲突和时间相同的记录择一，导出无新增重复。重复操作或空库无写入，注入保存失败全部回滚。
- 运行 `bash scripts/agent-check.sh test --filter MemoryManagementStoreTests`、全量 `bash scripts/agent-check.sh test`、`bash scripts/agent-check.sh build-ios` 和附加 `--configuration Release` 的构建，核对 `git diff --check`。禁止改自动合并、模型提示词或持久化格式。

## 复审闭环记录

隔离实施（Medium），独立只读复审（High）标准档两轮。首轮发现问题单取证步骤误将按类别统计放在调试明细，已改为设置页「记忆」，第二轮通过。两项新增用例先复现空实现失败，完成后定向 5 项、全量 1,382 项通过，Debug 和 Release 模拟器构建成功。复审已核对日志。未操作真机数据，待用户试用。原始异常见[问题 008](../issues/008-memory-facts-obsolete.md)。
