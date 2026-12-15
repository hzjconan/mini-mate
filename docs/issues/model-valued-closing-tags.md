# 控制标签被朗读：带取值的闭合标签与流式截断

- 状态：两种已知输入均有解析器回归测试，截断场景待真机复验。
- 记录日期：2026-12-06
- 影响范围：在线对话回复的情绪 / 动作标签解析与 TTS 朗读
- 严重级别：中（不阻断主流程，但会破坏陪伴感和沉浸感）

## 2026-12-15 截断标签

用户说“嗯。”后，调试面板的模型原文停在 `<user:calm><emo:g`，助手文字为 `<emo:g`。仅凭这张截图无法判断截断发生在生成还是传输阶段。

本地回放确认，旧版 `TagParser.finish()` 将未闭合缓存作为正文输出，分句器把其中的字母识别为可播内容。即使没有其他正文，TTS 也会收到一次 `<emo:g` 请求。较早的闭合标签容错依赖完整的 `>`，无法处理这种输入。

按 [T-7](../../specs/003-m2-voice-conversation/contracts/tag-protocol.md) 处理已中断的控制标签。引擎回归验证了只有残片时零合成请求、零音频入队、助手净文本和对话记录均为空，用户情绪仍为 calm。下一轮若收到 `<emo:g` 和 `entle>我在。<cmd:photo` 两段，只以 gentle 播出“我在。”，不触发拍照。

真机观察时，普通对话的“模型原文”和标签警告仍可显示残片。“助手文字”和实际语音应只包含正文。没有正文时本轮安静结束，下一轮仍可正常对话。

## 2026-12-06 闭合标签

真机多轮普通对话中，模型有时会把控制标签当成 XML 风格成对标签输出，例如：

```text
<user:calm><emo:gently>嗯，知道啦。</emo:gently>
```

也观察到类似形式：

```text
</emo:neutral>
</act:nod>
```

当这类**带取值的闭合标签** `</kind:value>` 出现在正文末尾时，它可能被当作普通文本进入 TTS，于是小瓜把 `/emo neutral`、`/act nod` 之类内容读出来。

## 当前判断

优先按**模型输出不符合标签协议**处理，而不是默认修改解析器语义。

当前协议要求模型在句子前输出 `<emo:情绪>` / `<act:动作>` 等控制标记；协议并未定义 XML 风格闭合标签，更没有定义“闭合标签应等价于开始标签”。因此：

- `</kind:value>` 不应被解释成新的情绪或动作指令；
- 如果把 `</act:nod>` 去掉 `/` 后当成 `<act:nod>` 使用，可能误触发或重复触发动作；
- 如果把 `</emo:happy>` 去掉 `/` 后当成 `<emo:happy>` 使用，它通常出现在当前句结束之后，无法修正当前句，反而可能污染下一句话的情绪。

## 已回退的临时解析器改动

2026-12-06 曾临时修改 `TagParser`：

- 将 `</kind:value>` 识别为畸形闭合标签；
- 静默剥离并记录 warning；
- 增加真机复现回归测试。

该临时改动当时按产品决策回退。回退期间的行为如下。

- 无取值的 `</kind>` 仍会按既有容错逻辑剥离；
- 带取值的 `</kind:value>` 不再被专门剥离，若模型完整输出它，仍可能进入 TTS 并被朗读。

因此本 issue 保持 open，不代表问题已修复。

## 后续可选处理方向

1. **优先尝试 prompt 约束**：在标签协议说明中明确“标签不是 XML 标签，不要输出任何 `</...>` 闭合标签”。
2. **观察非法枚举别名**：真机样本中出现过 `<emo:gently>`；若高频出现，可单独评估是否将 `gently` 兼容映射到 `gentle`。这应与闭合标签问题分开决策。
3. **若 prompt 约束无效，再评估解析层容错**：是否产品化地静默剥离 `</kind:value>`，需要明确这是健壮性兜底，而不是把它当作有效语义标签。
4. **补充真机统计**：记录出现频率、触发问题类型、是否集中在某类回答或长回复，避免仅凭少量样本决定协议演进。

## 修复进展（2026-12-06）

按“Prompt 治本降频 + 解析器静默剥离兜底”双轨方案落地：

- **Prompt 与协议文档**：在 `Persona.tagProtocolInstructions` 与 `specs/003-m2-voice-conversation/contracts/tag-protocol.md` 第 4 条明确“标签是单向控制标记，不是 XML 标签，严禁输出任何 `</...>` 闭合标签”，并附 1 行正向格式示例；
- **解析器兜底**：在 `TagParser.parseTagShape` 中将 `</kind:value>`（含冒号两侧 ASCII 空白与空值）与既有 `</kind>` 容错 3 对齐，仅静默剥离并记录 `.unknownTagType("/\(closingKind)")` warning，不触发任何情绪/动作/指令语义；
- **非法枚举别名**：保持不做解析器别名映射，继续沿用 T-3 丢弃与 warning 观测；
- **本地验证**：已补齐整段/单字符流式回归测试与零误伤断言（`swift test` 621/621 通过、iOS Simulator 构建通过）；待真机多轮对话观察 `TagParser.warnings` 中 `</kind:value>` 频次下降后关闭本 issue。

## 复现与验收建议

后续处理完成后，至少验证：

1. 连续多轮普通在线对话中，调试面板“模型原文”若出现 `</kind:value>`，小瓜不得把标签文本读出；
2. `<emo:happy>…</emo:happy>` / `<act:nod>…</act:nod>` 不应导致重复动作或错误情绪；
3. 普通文本中的数学符号、比较表达式和非协议尖括号内容仍不得误伤；
4. 若采用 prompt 方案，需要真机累计样本确认闭合标签出现频率显著下降；若采用解析器方案，需要完整/逐字流式解析测试一致通过。

## 相关文件

- `Packages/MiniMateKit/Sources/MMConversation/TagParser.swift`
- `Packages/MiniMateKit/Tests/MMConversationTests/TagParserTests.swift`
- `Packages/MiniMateKit/Sources/MMConversation/Persona.swift`
- `specs/003-m2-voice-conversation/contracts/tag-protocol.md`
