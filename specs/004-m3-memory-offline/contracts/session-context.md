# Contract: SessionContextBuilder

**Module**: `MMMemory` | **Feature**: `004-m3-memory-offline`

## 接口

```swift
public struct SessionContextBuilder: Sendable {
    public init(budget: ContextBudget = ContextBudget(), estimator: TokenEstimator = TokenEstimator())
    public func build(personaInstructions: String, facts: [MemoryFactSnapshot],
        summaries: [SummarySnapshot], currentSessionID: UUID?, moodTrend: MoodTrend?,
        recentTurns: [RecordedTurn] = []) throws -> BuiltContext
}
public struct BuiltContext: Sendable, Equatable {
    public let extraInstructions: String?
    public let estimatedTokens: [ContextSection: Int]
    public let droppedFactIDs: [UUID]
}
```

## 组装规则

| 编号 | 规则 |
|---|---|
| C-1 | 完整人格 + 标签协议仅估算；800 为诊断参考，超过800/1000不抛错、不裁剪、不阻断。负预算抛 invalidBudget |
| C-2 | 事实只取 `isObsolete == false`；排序：`lastConfirmedAt` 降序，同时间按类别 `profile > relationship > preference > event > other`；逐条试装，超长跳过继续；整段含标题/分隔符/尾注 ≤500 本地估算单位 |
| C-3 | 摘要：本会话最新 `rolling` 优先，其次其他会话最新两个 `final`（每会话一份）；日期降序/UUID升序；预算跳过不补第三会话 |
| C-4 | 情绪趋势只在 `dominant != nil` 时加入一句 |
| C-5 | 各段为空时省略整段标题 |
| C-6 | 相同输入 MUST 产生完全相同的输出（便于厂商前缀缓存） |

## extraInstructions 模板

```
【关于用户你已经知道的事】
- {fact.content}
- ...

【最近的对话回顾】
{summary.text}
...

【用户最近的状态】
最近几次聊天中，用户的情绪多为{dominant 中文}。开场时自然地关心一下，不要直接点破。

使用这些信息时要自然，像老朋友一样提起；不要一次性复述，不要编造没有的信息。
```

## 会话重建（≥ 20 轮或断线重连）

注入 = 上述完整上下文（C-3 中包含本会话最新 `rolling` 摘要）+ 最近 4 轮原文（以"用户：… / 你：…"格式附在 extraInstructions 末尾，计入摘要预算之外的独立 300 本地估算单位上限）。

## 测试要求

- C-1 至 C-6 每条至少一个用例
- 预算边界：恰好达到、超过 1 字、单条事实本身超过预算（跳过该条，继续下一条）

## 确定性与计费

事实按确认日期降序、profile/relationship/preference/event/other/未知类别优先级、UUID升序。过滤过时/空内容，droppedFactIDs只含预算跳过项。摘要未知kind/空文本过滤；nil当前会话不选rolling。
每段计数含标题和前置双换行，固定尾注及前置双换行计入第一个存在段。recent标题为`【当前会话最近的对话】`，最后四轮从新到旧试装完整块、正序输出。五项计数字典完整，空段为0，空上下文nil。人格由调用方经Persona唯一入口拼装，不在extraInstructions重复。
本地估算不是厂商真实窗口保证；真实token、输出预留、偏差校准是第二阶段接入门禁。
MoodTrend选择最近三次endedAt非nil会话（结束时间/开始时间降序、UUID升序）；空会话占名额；有效标签唯一最大值≥50%才给dominant，50/50无dominant。

## 情绪段本地预算与DEBUG调节

`ContextBudget.mood`默认150。完整六情绪模板均包含标题，首段还计固定尾注，最小100也须完整注入。DEBUG记忆区提供独立于provider类型的100...500/步长10滑块，下一阶段替换Mock后仍保留；组合根只在内存保存当前值，重启复位150。
`ContextBudget.normalizedMoodBudget(_ value: Double) -> Int`先夹紧有限值至100...500，再按10四舍五入（中点远离0）；NaN为150，正无穷为500，负无穷为100。组合根setter仅赋值；场景仅桥接，拖动不触发模型/重连/上传。每次实际组装从组合根读取最新值，下次初始连接、手动重连或20轮重建生效，其他预算不变。当前Debug默认使用独立持久Mock库，无需启动参数；Release仅原库录制、不注入Mock记忆，且无调节入口。滑块不受isMemoryMock保护，只有Mock标记与演示脚本受保护。
