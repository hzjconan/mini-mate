# Contract: 摘要与事实抽取

**Module**: `MMMemory`（`MemoryMaintenance`）、`MMCore`（`TextLLMProvider`），`MMConversation/Text`（实现） | **Feature**: `004-m3-memory-offline`

## TextLLMProvider

```swift
public protocol TextLLMProvider: Sendable {
    /// 非流式；要求模型输出 JSON。
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
}
```

生产实现为 `BailianTextLLMProvider`（位于 `MMConversation/Text`，由 `BailianRealtimeDriver` 通过 `RealtimeTextLLMCapableDriver` 复用 `.realtimeBrain` 的 `customEndpoint` 同域推导 `https://<host>/compatible-mode/v1/chat/completions` 与 Keychain 主密钥，使用 `ProviderProfile.memoryModelName` 指定模型并顶层传 `enable_thinking: false` 与严格 `response_format` JSON Schema）。生产 `MMMemory` 仅依赖 `MMCore`。

## 请求

**system（非 rolling，单源：`MemoryMaintenance.extractionSystemPrompt`，即 `compact-contract-v12`）**

- 严格 JSON 输出，概括不超过 200 字；
- `facts` 原子拆分、三段点分路径 key（如 `pet.cat.name`、`relationship.cousin.wedding`）、按顺序先判具体正向更新（逐字沿用原 key，不得入 `obsolete`）再判无替代废弃（入 `obsolete` 且不在 `facts` 重复抽取否定）；
- 过滤助手自身内容、猜测与未决定事项；附合成格式示例；
- `user` prompt 末尾附加逐条已知事实 per-key checklist。

**system（rolling，单源：`MemoryMaintenance.rollingSystemPrompt`）**

- 仅生成第三人称 `summary`（≤ 200 字），`facts` 与 `obsolete` 必须为空数组；`MemoryMaintenance` 消费侧同时做纵深强清。

**user**

```
【已知事实】
- [key] content
...

【对话记录】
#1 用户（语气：tired）：……
#1 助手：……
#2 用户（语气：calm）：……
...
```

## 响应 schema

```json
{
  "summary": "string",
  "facts": [
    { "category": "relationship", "key": "pet.cat.name", "content": "用户养了一只叫团子的猫" }
  ],
  "obsolete": ["study.exam"]
}
```

## 行为约定

| 编号 | 约定 |
|---|---|
| M-1 | JSON 解析失败：重试 1 次（附"上次输出不是合法 JSON"提示）；仍失败则保留 `isSummarized = false`，下次在线时重试 |
| M-2 | 未知 `category` 归为 `other`；`key` 为空的事实丢弃 |
| M-3 | 触发时机：会话结束、App后台stop结束录制并flush后做final、冷启动/前台补pending；只有未来保持活动的后台会话才做rolling |
| M-4 | 会话内 `rolling` 摘要只更新 `summary`，不抽取事实（避免中途误抽） |
| M-5 | 请求内容只包含该会话的轮次与已知事实，不包含其他会话原文 |
| M-6 | 超时 30 s |

## 事务与调度

summary非空且≤200 Character；三字段缺失/类型错误/超长均视结构失败，仅此类失败立即重试一次。网络/超时/取消不立即重试。每次调用30秒注入Clock deadline，协作取消并等待退出。
单flight FIFO；同会话同kind共享，final替代尚未开始rolling。先flush，再读值快照；请求期间不持有事务。final要求已结束且覆盖全部轮次，过时范围丢弃后重新排队最新快照。同kind+末轮范围幂等，rolling只更新摘要；final摘要/事实合并/isSummarized一次事务，失败全rollback。取消清空队列并唤醒等待者，pending留待下一次恢复。
事实key/content trim，key小写；重复key最后条有效；obsolete优先；同内容保留ID/source/创建时间并确认；变更使旧条过时并插入；历史不复活。

## 生产运行与降级边界

Debug 与 Release 统一使用生产 SwiftData 磁盘库 `MemoryStore()`，已移除第一阶段 Mock 记忆实现与 `MemoryMock-v1`。未配置 `memoryModelName`、驱动不支持或凭证缺失时，`AppComposition` 降级为 `memoryMaintenance = nil`（仅记录对话，不阻断语音交互）；设置页编辑/切换/删除 `.realtimeBrain` 后热重载维护器并自动补齐 pending 会话。`#if os(iOS)` 退后台使用 `beginBackgroundTask` 保活叠加 20 s 限时取消与世代守卫；`#if DEBUG` 在对话调试面板展示分段估算、只读事实/摘要与脱敏调用遥测（`L / T / L-T / C / ms / reasoning`）。

> **保留策略联动（012）**：`commitMemory(kind: "final")` 在置 `isSummarized = true` 后、同一 `write` 事务内执行 `MemoryRetentionPolicy`（`specs/012-memory-retention-portability/contracts/memory-retention.md`），任一步失败整体回滚；冷启动在 `recoverOpenSessions()` 之后独立事务执行一次 `applyRetention()`，失败仅记诊断不阻断启动。
