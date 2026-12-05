# Contract: 摘要与事实抽取

**Module**: `MMMemory`（`MemoryMaintenance`）、`MMCore`（`TextLLMProvider`），`MMConversation/Text`（实现） | **Feature**: `004-m3-memory-offline`

## TextLLMProvider

```swift
public protocol TextLLMProvider: Sendable {
    /// 非流式；要求模型输出 JSON。
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
}
```

第一阶段仅成功Mock，真实厂商适配及凭证/窗口/计数验证由第二份执行单处理。生产MMMemory仅依赖MMCore。

## 请求

**system**

```
你是对话记忆整理助手。根据给出的对话记录与已知事实，输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取关于用户本人的、之后可能有用的事实；每条一句话；为每条给出 category 与 key。
   category 只能是 profile / preference / relationship / event / other。
   key 用小写英文点分路径表示主题，如 pet.cat.name、study.exam。
3. obsolete：列出已知事实中，被这段对话明确否定或已经过时的 key。
4. 不要抽取关于助手自己的内容；不要猜测。
```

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

## Mock与隔离

Debug构建默认使用唯一持久Mock库 `Application Support/MemoryMock-v1/memory.store`，不读取启用参数，一条recorder链路，无双写/迁移。默认Mock仅对`【对话记录】`后的前180 Character加`[MOCK] `，返回空facts/obsolete；不伪造语义事实。演示脚本仅隔离库可用、严格逐字匹配固定请求；不证明真实质量。Release保留原库/原有录制，无Mock维护和演示脚本。Debug情绪预算滑块独立于provider类型，下一阶段替换Mock后保留。
