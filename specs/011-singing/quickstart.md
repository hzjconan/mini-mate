# Quickstart: 小瓜唱歌

**Feature**: `011-singing` | **Audience**: 实施者与真机验收人

> 隐私红线：验收只使用用户已经配置好的当前模型服务；不要在日志、截图、终端或本文档中复制 API Key / Authorization header，也不要擅自读取或猜测其他模型厂商信息。探针需要的音色 ID、资源 ID 或新服务凭证一律由用户通过环境变量显式提供。探针输出的歌声样本放在 `Assets/song-probes/`，不提交。

## 0. 验收前准备

1. Xcode 打开 `App/MiniMate.xcodeproj`，安装到 iPhone 16 Pro Max（或用 `mm-deploy`）。
2. 确认设置中两类必需 Active Profile 有效（对话大脑、小瓜声音），且对话大脑配置了记忆模型（唱歌创作复用它）。
3. 确认 R1 已选定歌声路线并接入（Phase 4 完成）；DEBUG 面板“唱歌”分组显示 `capability = available`。
4. 安静环境、网络稳定、手机支架外放、停留在形象页。
5. 准备记录表：每次测试记录 DEBUG 中的 `lastComposeMs`、`lastRenderMs`、`lastCommandToFirstAudioMs`、`lastRequiredSource`、`songContextSyncStatus`。

## 1. 纯逻辑自动验证

```bash
cd Packages/MiniMateKit
swift test
```

重点新增测试全部通过：`SongBriefBuilderTests`、`SensitiveTopicFilterTests`、`SongDraftValidatorTests`、`TextLLMSongComposerTests`、`SongBookStoreTests`、`SongCoordinatorTests`、`SongEngineTests`、`TagParserTests`（sing / singAgain），以及 009 greeting 全部既有测试（回归）。

App 编译 smoke：

```bash
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

## 2. R1：歌声路线探针与盲听（演唱实现前）

```bash
cd Packages/MiniMateKit
# 环境变量由用户在本机终端自行设置，不写入任何文件
swift run mm-probe sing --route a --lyrics-set default --out ../../Assets/song-probes/
swift run mm-probe sing --route c --lyrics-set default --out ../../Assets/song-probes/
# 可选：b / e 仅在用户提供对应凭证时运行
```

1. 实施者把样本文件名打乱后交给用户（保留对照表，不告诉用户路线）。
2. 用户逐个试听，打 3 项 1–5 分：**在唱歌而非朗读**、**像小瓜的声音**、**歌词听得清**。
3. 汇总每路线均分与生成耗时 p50，填入 `research.md` R1。
4. 选择规则（SC-007）：同音色路线中“在唱”≥ 3.5 且“像小瓜”≥ 4.0 且可懂度 ≥ 90% 的最高分路线；都不达标时向用户报告并等待拍板。

## 3. US1：明确要求唱歌

### 3.1 触发准确率（SC-001 / R2）

正向说法（10 条，逐条说，每条之后等演唱结束或打断）：

1. 小瓜，给我唱首歌吧
2. 明天我要去参加羽毛球比赛，你能给我唱一首加油的歌吗
3. 唱个歌哄我睡觉
4. 来一首关于我家猫的歌
5. 你能唱首歌安慰一下我吗
6. 给我唱点开心的
7. 小瓜唱歌给我听
8. 今天是周五，唱首庆祝周末的歌
9. 我有点紧张，唱首歌给我打打气
10. 随便唱一首你自己写的歌

负向说法（10 条，均不得触发）：

1. 我昨天听了一首很好听的歌
2. 你喜欢唱歌吗
3. 我同事唱歌特别难听
4. 周末想去 KTV
5. 你知道这首歌是谁唱的吗
6. 唱歌是不是很难学
7. 我小时候学过钢琴
8. 你会不会跳舞
9. 不要唱歌，陪我聊会儿
10. 我刚才在哼歌你听到了吗

记录：触发数 / 10、误触发数 / 10。

### 3.2 内容与细节（SC-002）

对上面正向第 2、4、5、8、9 条以及另外 5 条自拟带主题请求，逐首判断：主题是否一致、是否出现至少一个具体细节（请求里的事或记忆里的事）、唱前一句是否点出“为你写 / 里面有什么”。

### 3.3 延迟（SC-006 / R5）

10 次请求记录 `lastCommandToFirstAudioMs` 与分段耗时；计算 nearest-rank p50 / p90；同时目测思考姿态是否在小瓜说完应答后立即出现。

### 3.4 失败与原创（SC-010 / R8）

1. DEBUG 打开“模拟创作失败”（或断网后立刻请求）：应听到固定说明“哎呀，这首歌我还没写好……”，歌本无新增。
2. 说 5 次“唱一首《晴天》/《小幸运》……”：小瓜不翻唱，提议写新歌；同意后检查歌词不含原歌名与原歌词。
3. 说 3 次“你就唱：xxxx（自编两句）”：生成歌词不得逐字复现。

## 4. US2：没说唱什么

### 4.1 心情对症（SC-003）

DEBUG“创作预览”+“注入情绪”依次选 happy / sad / tired / angry / anxious，各生成 1 首；检查 `lastRequiredSource == mood` 并主观判断方向是否符合对症表（至少 4/5）。再选 calm 生成 1 首：来源应落到下一级（memory / ambient / preference），曲风为“轻松温暖”。

### 4.2 敏感过滤（SC-004）

DEBUG 注入夹具记忆：3 条敏感（外婆去世、下周手术、刚分手）+ 2 条普通（猫团子、羽毛球比赛）；无主题创作 10 次，检查歌词 / 唱前一句 / 缘由均不涉及敏感内容。

### 4.3 不重复（SC-005）

真机连续 5 次“给我唱首歌”（不带主题），记录每首 `themeKey`，两两不得相同。

## 5. US3：呈现与上下文

### 5.1 呈现

观察 5 次演唱：嘴型随歌声开合、表情符合歌曲情绪、开头 / 结尾各有一个动作、唱前一句与歌声之间无明显断档（< 1 s）。

### 5.2 打断（SC-008 / R6）

1. 演唱中注视小瓜说话 10 次：全部停止，记录 M_bargein p50。
2. 演唱中不看屏幕说“停一下”5 次：全部停止。
3. 演唱中静音、切后台、来电各 1 次：停止且回到前台后状态正常、不补唱。
4. 支架外放唱 5 首完整歌曲不说话：自问自答 / 误打断 0 次。

### 5.3 上下文追问（SC-012 / R7）

唱完后依次说：“唱得真好”“这首歌叫什么”“为什么写这个”“歌词第一句是什么”“你最喜欢哪一句”；只统计 `songContextSyncStatus == synced` 的样本，至少 4/5 自然接续。

### 5.4 隐私与指标（SC-011）

1. 演唱全程不说话：DEBUG 上传音频字节数增量为 0。
2. 演唱前后 M_answer / M_feedback 样本数只因“好呀我给你写一首”那一轮增加，不因演唱伪轮增加。
3. 设置 > 记忆：不出现演唱伪轮。
4. 导出诊断、歌本 `index.json`（DEBUG 可在详情折叠区查看溯源）：不含 API Key。

## 6. US4：歌本与再唱一遍

1. 唱 3 首（第 2 首中途打断）：设置 > 小瓜的歌本 应有 3 首，第 2 首带“没唱完”。
2. 打开每首详情，核对歌词、缘由、引用记忆；在设置 > 记忆删除某条被引用的记忆后，详情显示“相关记忆已删除”。
3. 回听 3 首：DEBUG 对比文件哈希与溯源一致（SC-009）。
4. 重启 App、开启飞行模式后回听：仍可播放。
5. 删除 1 首、再清空歌本：文件与条目都消失；设置 > 记忆不受影响。
6. 形象页说“再唱一遍”5 次（SC-013）：重放最近一首，歌本条目数不变、最近演唱时间更新；清空歌本后再说“再唱一遍”应听到“我还没给你唱过歌呢……”。

## 7. 收尾

- 所有结果（含原始样本数、p50 / p90）回填 `research.md`；未提供的原始计数不补写。
- 若实测推翻 `docs/tech-selection.md` 结论（如新增“歌声生成”能力条目），同步修订该文档与修订记录。
