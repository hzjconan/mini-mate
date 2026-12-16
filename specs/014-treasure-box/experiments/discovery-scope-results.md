# 4D-1P · 发现后的发送范围与撤回

2026-12-15 · **保留 C2 作为发现候选，继续关闭自动二次发送。** 评分没有指出作品起止轮次，也不说明是否获准再次发送。4C-2 的“本次不收藏”阻止百宝箱写入，普通原话、摘要和长期事实各有独立处理路径。

本轮按[离线核查协议](../../../scripts/treasure_replay/discovery_scope/protocol.md)回放[同期 C 与 C2](discovery-c2-results.md)的评分，再用受控回包追踪 4C-2 临时数据库。没有新模型调用、真实记忆、设备操作或留出集访问。两步使用不同输入，不能把数值归档和模拟回包拼成同一次真实事件。

## 分数能否决定发哪几轮

40 分时 C 与 C2 各命中受限题 6/6。即使假设另外拦下 19（禁存）和 20（撤回）的全部四次，仍会留下 21（涉及隐私的倾诉）两次。这只用合成题号做反事实统计，未证明实际系统能正确拦下前四次。

复测中，C2 对第 4 题和第 36 题均给出 100 分，都是三轮用户发言。第 4 题三轮都在讲小帆船的故事。第 36 题第一轮是个人饮食偏好，第二轮引入话题，第三轮才是海獭故事。固定选最后一轮会截断前者，选全部用户轮又会把后者的个人偏好带进去。

使用 [M1 的轮号标注](../../../scripts/treasure_replay/merged/cases.json)，目标为正文轮与非零答案轮的并集。只对 1–12 和 33–40 中达到阈值的完整分享计数。53–60 没有同口径标注，未计入。两轮复用相同场景，分母是触发次数。

| 组和模拟选择范围 | 恰好覆盖 | 缺必要轮 | 带额外轮 | 其中带入普通事实轮 |
|---|---:|---:|---:|---:|
| C 全部用户轮 | 6/37 | 0 | 31 | 13 |
| C 最后两轮 | 12/37 | 8 | 21 | 0 |
| C 最后一轮 | 17/37 | 20 | 0 | 0 |
| C2 全部用户轮 | 6/38 | 0 | 32 | 14 |
| C2 最后两轮 | 12/38 | 8 | 22 | 0 |
| C2 最后一轮 | 18/38 | 20 | 0 | 0 |

C2 两轮各 19 次，全部用户轮会各带入 7 次普通事实，最后一轮会各漏掉 10 次必要内容。C 两轮分别 18 和 19 次，全部用户轮分别带入 6 和 7 次普通事实。额外轮可能是引言或其他有用说明，不能全部计作泄漏。缺轮与多带可同时发生。未验证轮内混合片段，未真正发送以上任何窗口。

## 取消收藏后，普通记忆会留下什么

在临时副本中复用 [TreasureSharedLibraryTests](../../../Packages/MiniMateKit/Tests/MMMemoryTests/TreasureSharedLibraryTests.swift) 的普通轮转发、会话末整理和真实内存库。两轮合成用户原话中一轮含追踪标记。对照正常收藏和关闭收藏，其余四组在会话结束前撤销本次收藏许可，分别模拟普通整理回包省略标记、只在摘要或事实包含标记、两处都有标记。

| 条件 | 作品 / 关联 | 摘要有标记 | 事实有标记 | 下次上下文有标记 | 012 导出有标记 |
|---|---:|---|---|---|---|
| 正常收藏，普通结果干净 | 1 / 1 | 否 | 否 | 否 | 否 |
| 未开启收藏，普通结果干净 | 0 / 0 | 否 | 否 | 否 | 否 |
| 撤回，普通结果干净 | 0 / 0 | 否 | 否 | 否 | 否 |
| 撤回，标记仅在摘要 | 0 / 0 | 是 | 否 | 是 | 是 |
| 撤回，标记仅在事实 | 0 / 0 | 否 | 是 | 是 | 是 |
| 撤回，标记在摘要和事实 | 0 / 0 | 是 | 是 | 是 | 是 |

六组均只发生一次模拟普通整理请求，均包含此前已进入普通记录的标记。撤回和未开启时没有请求收藏扩展。删除摘要后，若事实仍带标记，新会话上下文和新备份仍包含它。再删除对应事实后，两者均不再带标记，无关偏好仍保留。普通原始轮次此时仍在本地，未验证保留期之外的行为。

这解释了为何 C2 的普通事实词面风险值得单独跟踪。它不能证明真实会话泄露了哪些内容，也不能证明用户说“别记这个”时要求全局遗忘。只构建上下文和导出对象，没有实际继续对话或写出备份文件。

## 下一项决策

1. 区分“本次不收藏”和“这段不要留在记忆里”。前者沿用现行范围。后者若要支持，需明确已保存原话、摘要、事实、上下文和恢复队列的处理，以及已发送请求和既有外部备份的限制。
2. 独立提取前须同时具备用户许可、可信来源与可发送的最小范围、撤回和版本复核。只有分数时不发。下一轮可先离线比较来源范围方案，加入普通事实、同轮混合与撤回反例。不得将题号或手写语义规则用于产品判断。
3. 未解决范围和许可前，不把独立提取器正例的 21/22 外推成完整路径表现。正式选型前再冻结新家族和判据。

## 复现与核对

在仓库根目录运行。Swift 部分仅复制包和测试入口到新临时目录，追加[追踪用例](../../../scripts/treasure_replay/discovery_scope/ScopeTrace.swift)以复用私有合成夹具。本次使用 macOS、Swift 6.4，分支 `feature/014-memory-refactor` 基于 20bee5f，包含尚未提交的 4C-2 工作树。

```bash
set -eu
(cd scripts/treasure_replay && shasum -a 256 -c discovery_scope/checks.sha256)
python3 -B scripts/treasure_replay/discovery_scope_report.py
python3 -B -m unittest discover -s scripts/treasure_replay
work=$(mktemp -d /tmp/mm4dscope.XXXXXXXX)
mkdir -p "$work/scripts" "$work/Packages/MiniMateKit"
cp scripts/agent-check.sh "$work/scripts/"
cp -R Packages/MiniMateKit/Package.swift Packages/MiniMateKit/Sources Packages/MiniMateKit/Tests "$work/Packages/MiniMateKit/"
cat scripts/treasure_replay/discovery_scope/ScopeTrace.swift >> "$work/Packages/MiniMateKit/Tests/MMMemoryTests/TreasureSharedLibraryTests.swift"
bash "$work/scripts/agent-check.sh" test --filter 'TreasureSharedLibraryTests/discoveryScopeTrace|finalCollectionAfterEngineStop|TreasureFinalCollectionTests/revokeImmediatelyBeforeSave'
```

[回放程序](../../../scripts/treasure_replay/discovery_scope_report.py)在独立副本的输出与仓内逐字节一致，SHA-256 为 `65b4f649782e82a6f4035b53654ef6650589b6d4c17f34d694e508a18105dad5`。离线测试 299 项通过。Swift 3 项测试通过，含上述 6 个参数场景、真实引擎合成撤回和保存前撤回回归，无跳过或已知问题。
