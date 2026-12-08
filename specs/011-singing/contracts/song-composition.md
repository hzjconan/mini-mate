# Contract: 选题、敏感过滤与歌曲创作

**Feature**: `011-singing` | **Module**: `MMConversation/Song`（纯逻辑 + `TextLLMSongComposer`）

## 选题优先级（SongBriefBuilder）

| ID | 规则 |
|---|---|
| BR-1 | `requestTranscript` 非空且经 `ExplicitThemeDetector`（见 BR-6）判定含主题时，`requiredSource = .explicit`，首个候选摘要为请求原文（去掉“小瓜”称呼与“给我唱首歌”等套话后的主题部分）。 |
| BR-2 | 否则若 `request.userEmotion` 非 nil 且不是 `.calm`，`requiredSource = .mood`，`moodDirection = SongMoodDirection.table[emotion]`。`.calm` 视为“情绪不显著”，继续向下。 |
| BR-3 | 否则若过滤后存在记忆候选，`requiredSource = .memory`；候选按 `score = recency × weight` 降序取前 3：recency = `max(0, 1 − 天数/30)`；weight：event 1.0、relationship 0.8、preference 0.6、profile 0.4、other 0.3。主题键在 `excludedThemeKeys` 内的候选剔除。 |
| BR-4 | 否则若存在环境信号（节日表命中当天、小瓜生日 9 月 27 日、当地时间 22:00–05:00 深夜、06:00–09:00 清晨），`requiredSource = .ambient`。 |
| BR-5 | 否则 `requiredSource = .preference`：从 preference 类记忆（已过滤）中均匀随机取一条；为空时从内置温和主题池（`defaultPreferencePool`，≥ 8 条，如“窗边的阳光”“一起发呆”“晚安的小星星”）随机取一条，排除 `excludedThemeKeys`。随机源可注入。 |
| BR-6 | `ExplicitThemeDetector`：去除称呼、语气词与“唱 / 来一首 / 给我唱首歌 / 唱个歌”等套话后，剩余有效汉字 ≥ 2 即视为含主题（如“加油的”“哄我睡觉”“关于团子”）；仅剩套话视为无主题。宁可判为有主题（交给模型理解）。 |
| BR-7 | 无论 `requiredSource` 为何，`moodDirection` 在本轮情绪可得时都附带（作为曲风参考）；`.explicit` 下请求主题优先于情绪方向的冲突（如“唱首开心的歌”而本轮 sad）以请求为准。 |
| BR-8 | `excludedThemeKeys` = 歌本中最近 5 首或最近 7 天内的 `themeKey` 并集；`.explicit` 来源不受排除约束。 |
| BR-9 | `detailPool`：本轮请求中的具体名词短语 + 最近会话轮次 + 过滤后记忆内容，去重，最多 6 条；全部经 `SensitiveTopicFilter`，但 `.explicit` 请求原文本身不过滤。 |
| BR-10 | `forbiddenFragments`：请求中《》内的文本、以及“唱 / 来一首”后紧跟的 2–12 字专名片段；用于校验生成内容不复现现有歌曲。 |
| BR-11 | 简报不包含摄像头 / 表情 / 手势 / 视线数据，不包含密钥；记忆只包含 `content` 与 ID，不包含原始轮次音频。 |

## 对症映射（SC-M，`SongMoodDirection.table`）

| UserEmotion | direction（写给模型） | tempo | songEmotion |
|---|---|---|---|
| happy | 和用户一起开心，轻快俏皮，可以有点闹 | lively | happy |
| calm | 轻松温暖，像午后聊天 | medium | gentle |
| sad | 温柔陪伴，先接住情绪，不强行变快乐，不讲道理 | slow | gentle |
| tired | 慢慢的、放松的，像哄人休息，句子短 | slow | gentle |
| angry | 先站在用户这边共情，再慢慢舒缓，不说教不评判 | medium | concerned |
| anxious | 平稳安定、有力量感，给人“没事的，我在”的感觉 | medium | gentle |

`.explicit` / `.memory` / `.ambient` / `.preference` 且无情绪时，`songEmotion` 默认 `happy`（lively / medium）或 `gentle`（slow），由草稿 `songEmotion` 决定但必须属于 `EmotionTag`。

## 敏感过滤（SF，SensitiveTopicFilter）

| ID | 规则 |
|---|---|
| SF-1 | 关键词规则（命中任一即敏感）：疾病与就医（病、癌、确诊、住院、手术、抑郁、焦虑症、吃药、医院）、离世（去世、走了、葬礼、过世、离开人世）、感情破裂（分手、离婚、出轨、前任、失恋）、债务与经济困境（欠债、负债、借钱、被裁、失业）、家庭冲突（吵架、冷战、家暴）、自伤（自杀、自残、不想活）、法律纠纷（官司、坐牢、起诉）。 |
| SF-2 | 主题键前缀规则：`health.`、`medical.`、`death.`、`breakup.`、`divorce.`、`debt.`、`conflict.` 一律敏感。 |
| SF-3 | 过滤只作用于记忆候选、会话细节与环境推测；`.explicit` 请求原文不过滤（用户明确要求优先），但模型须用温柔克制的语气。 |
| SF-4 | 不确定时判敏感（宁可误杀）；规则为纯逻辑、无网络。 |
| SF-5 | 生成草稿的 `lyrics` / `introLine` / `reasonLine` 也经 `isSensitive(text:)` 检查；非 `.explicit` 来源命中即 `sensitiveContent` 违规。 |

测试正例（必须判敏感）：“用户的外婆上个月去世了”“用户下周要做手术”“用户和女朋友分手了”“用户最近被裁员了”“用户和爸妈冷战”“key=health.sleep.insomnia”。
测试负例（必须不敏感）：“用户养了一只叫团子的猫”“用户明天要参加羽毛球比赛”“用户喜欢喝桂花乌龙”“用户在准备期末考试”“用户周末要去爬山”。

## 创作请求（TextLLMSongComposer）

- 调用 `TextLLMProvider.completeJSON(system:user:timeout:)`，timeout = 20 s（FR-012），单源 system prompt `TextLLMSongComposer.systemPrompt`，版本号 `song-compose-v1`。
- **system 要点**：
  1. 你是小瓜（呆萌俏皮的桌面小伙伴），为用户即兴写一首原创清唱短歌；只用普通话中文。
  2. 只写全新的原创歌词；禁止复现、改写或拼贴任何现有歌曲的歌词、歌名或标志性旋律描述；用户提到的歌名只能作为“感觉”参考。
  3. 必须采用简报给出的 `requiredSource` 作为选题来源；`themeSource` 必须原样填写该值。
  4. 简报有可织入细节时，歌词至少自然地用上一个具体细节；不得编造简报中没有的用户经历。
  5. 4–8 句，每句不超过 14 个汉字，押韵或节奏整齐，口语、温暖、有画面感；不使用 emoji、颜文字、英文、括号动作描写或尖括号标签。
  6. `introLine`：唱前说的一句话，点出这首歌为你而写、里面藏了什么细节，≤ 40 字。
  7. `reasonLine`：用小瓜第一人称写作曲缘由，≤ 60 字（如“你那天说要去比赛，我想给你打打气”）。
  8. `usedMemoryIDs` 只能填写简报中提供的记忆 ID。
  9. 严格输出符合 schema 的 JSON。
- **user**：

```text
【必须采用的选题来源】{requiredSource}
【选题候选（按优先级）】
1. [{source}] {summary}（可引用记忆：{ids}）
...
【用户此刻的心情与歌曲方向】{direction 或“无”}
【可以织入的细节】
- {detail}
【最近唱过、这次不要重复的主题】{excludedThemeKeys 或“无”}
【不得出现的文本】{forbiddenFragments 或“无”}
【环境】{日期 / 时段 / 节日 / 生日}
```

- **response schema**（严格 `response_format` JSON Schema，字段与 `SongDraft` 一一对应；`usedMemoryIDs` 为 UUID 字符串数组）。

## 创作行为（CM）

| ID | 规则 |
|---|---|
| CM-1 | JSON 解析失败或 `SongDraftValidator` 返回违规：带“上次输出不合规：{违规列表}”提示重试 1 次；仍失败抛 `.validationFailed` / `.invalidResponse`。 |
| CM-2 | 网络失败 / 超时 / 取消不重试；超时抛 `.timedOut`，取消抛 `.cancelled` 并协作结束在途请求。 |
| CM-3 | 一次 `compose` 的两次尝试共享同一个 20 s deadline。 |
| CM-4 | 请求不包含摄像头 / 表情 / 手势 / 视线数据与密钥；DEBUG 遥测只记录耗时、违规类型、prompt 版本，不记录完整 user prompt（记忆内容属隐私）。 |

## 草稿校验（SongDraftValidator）

| 违规 | 判定 |
|---|---|
| `emptyField` | 任一字符串字段 trim 后为空，或 `lyrics` 含空句 |
| `lineCount` | `lyrics.count` ∉ 4...8 |
| `lineLength` | 任一句去标点后汉字数 > 14 |
| `titleLength` / `introLength` / `reasonLength` | 分别 > 12 / 40 / 60 字 |
| `nonChinese` | 标题 / 歌词 / 唱前一句 / 缘由中含拉丁字母或其他非中文文字（允许阿拉伯数字与中英文标点） |
| `emojiOrKaomoji` | 含 emoji 或颜文字常见字符 |
| `tagLike` | 含 `<` `>` 或 `[` `#` 指令样式 |
| `stageDirection` | 含 `（…）` / `(...)` 括号描写 |
| `unknownMemoryID` | `usedMemoryIDs ⊄ brief.allowedMemoryIDs` |
| `wrongThemeSource` | `themeSource != brief.requiredSource` |
| `excludedTheme` | 非 `.explicit` 且 `themeKey ∈ excludedThemeKeys` |
| `forbiddenFragment` | 歌词 / 标题包含任一 `forbiddenFragments`（长度 ≥ 2） |
| `sensitiveContent` | 见 SF-5 |

## 测试要求

- BR-1–BR-10：每条至少一个用例；优先级冲突矩阵（explicit+sad、无主题+sad+记忆、无主题+calm+记忆、无主题+无情绪+无记忆+节日、全空）。
- SC-M 6 行逐行断言；SF 正 / 负例全部断言；ExplicitThemeDetector 正例 ≥ 8、负例 ≥ 6。
- Validator 每种违规至少一个用例；合规样例 0 违规。
- `TextLLMSongComposer` 用 fake `TextLLMProvider`：首次非法 JSON 后重试成功、两次违规失败、超时、取消、deadline 共享。
