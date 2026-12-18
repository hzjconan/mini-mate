# 014 Phase 5F-1 / 5F-2 · 小瓜出题与在线判题

- 状态：5F-1 和 5F-2 个人版已验收。挑战内角色互换留给 5F-3。以下为初版实施记录，后续决议见[个人版验收](#个人版验收)。
- 分工：沿用用户指定的主会话实施、返工和独立只读复审。基线 main @ 4514e76，工作树干净。
- 红线：不访问用户配置、密钥、日常库、录音或真实模型。仅合成输入和替身。不得提前揭底、伪造输赢、用端侧词表理解意图，未经用户验收不提交、推送、改台账或勾任务。

## 1–3. 目标与依据

按 T032、FR-09 和 C3，支持从本机谜语和脑筋急转弯库存出题。主动挑战与普通点播分流，答题轮不再进入普通记忆或独立收藏。5E 的普通列表仍只报谜题数。R7 尚未完成，按宪章 III 限个人双构建可关闭试用，待真机验证。

## 4–6. 接线与步骤

- MMCore 的 AssistantCommand、TreasureTypes 及挑战协议，MMMemory 的 TreasureSettingsStore、MemoryMaintenance、MemoryStore+Treasure 和挑战服务。新增默认关闭的在线判题授权，需总开关、在线收藏及同一服务就绪。每次猜测只发送题面、谜底和用户当轮有效终稿，严格三态判定，失败不猜、不重试。禁止进入整理预览。保存最近一次已确认结果，不保存猜测。
- MMConversation 的 TreasureInstructions、TreasurePlaybackDependencies、挑战逻辑、RealtimeTextConversationEngine 和 SongCoordinator。复用标签和同轮终稿配对、权限及受控播放。保留连接内当前作品 ID、修订、提示和答题进度。首音登记，完整播完题面后进入等猜。支持提示一次、再猜、重听题面、换题、认输、主动揭晓、退出。只在完整揭晓且结果明确后登记。5B 空闲切批不退出；打断、关停、删除、重连等失效，不用旧回包。
- AppComposition 和 TreasureBoxView 负责日常装配、说明费用及发送范围、结果展示。只允许裁判获得标准答案，实时挑战指令不带答案和普通摘要。保护主动撤回和已有控制流程。
- 先同步 014 规格、计划、证据、数据模型、契约、任务和真机步骤。先写合成测试复现缺口，再实现并检查实际调用。

## 7–9. 验收与止损

MMCoreTests、MMMemoryTests、MMConversationTests 覆盖命令、权限、底层请求、同义与不确定、题面与提示防泄底、无提示、重听、换题、退出、15 秒空闲、迟到、静音及未完成播放不得记分。运行 bash scripts/agent-check.sh 的 test --filter 'Treasure|AssistantCommand'、test、build-ios、build-ios --configuration Release，检查 git diff --check 和构建产物。需要其他外发或持久化范围先报告。真实模型效果和 T033 另验。

## 实施核对

- 普通出题沿用 C2，从自动重温、已过 14 天冷却且不在最近两次同类播放内的题目中选择。明确说「用我教过的谜语考考我」可使用新收藏和仅点名时讲的题目。换题沿用来源范围，不重复本轮题目。题面和提示按忽略标点及空白的直接包含检查拦截泄底，无法保证语义上没有暗示。
- 在线判题默认关闭。开关与结果在百宝箱页面及作品详情，开关关闭使在途授权过期，再开也不能恢复旧判定。更改在线收藏和总开关仍走 5B 的撤权路径。真实模型标签和同义判定效果待验。
- 用 bash scripts/agent-check.sh test --filter phase5f 先复现缺口（退出 1），补齐后通过。加测时发现同轮冲突终稿会等待不存在的播放结束，phase5fChallenge 的 conflictingFinals 分支超时（退出 1），改为在标签前也能取消等猜轮并验证普通聊天恢复（退出 0）。普通脑筋急转弯正例使用 15 天前入库的题目，另有新入库不命中的反例。首轮覆盖 28 个对话场景、9 个裁判与存储场景、授权偏好和三态解码。

## 第一轮复审返工

- phase5fChallenge 增至 35 个场景。沿用 bash scripts/agent-check.sh test --filter phase5f，修复前退出 1。conflictReveal、conflictLoss、conflictGuess 复现同段或跨段冲突仍揭底、记录输赢或外发，restore 和 suspend 复现退出恢复抛错和取消监听后仍处于等猜指令。修复后保留相同断言，退出 0。
- 挑战指令等实时响应结束再执行，冲突关闭本轮。取消监听路径结束等猜，普通指令更新失败重试一次，再失败则重建连接。测试接入 TreasureRecordingGate 和 markTurnIsolated，用两轮普通聊天验证中间的挑战没有转发给普通记录和收藏，并用 setMuted(true) 实际中断在途判题。

## 复审结论

主会话实施，独立隔离只读子代理标准档两轮复审，均为 High，具体模型标识未核实。首轮冲突指令、退出恢复、隔离及静音证据三项阻断按上节处理，第二轮通过。前后快照一致。双方最终串行执行 bash scripts/agent-check.sh 的定向测试 345 项、全量 1354 项，全部通过，跳过和已知问题均为 0。Debug 和 Release 模拟器编译均通过，分别有 1 和 21 条既有警告，涉及 AppIntents 和 AvatarScreen。两种产物均包含挑战标记、判题协议和开关，普通点播试用仅在 Debug 可见。

恢复指令一次失败后重试成功已测，连续两次失败后的重连仅核对代码。未进行真机和真实模型验证。暂不勾任务、更新台账或提交。

### 接线与后续事项

- 入口为 TreasureBoxView 和 AppComposition，实时指令及语音状态见 TreasureInstructions、TreasureChallenge 和 RealtimeTextConversationEngine。
- 判题只经 MemoryMaintenance.judgeTreasure，结果通过 MemoryStore.finishTreasureQuiz 复核授权后写入。空闲换批保留当前题，真实断线结束。
- 5F-3 角色互换、正式 R7 及 T033 后续处理。可补连续两次指令恢复失败的重连用例。

## 个人版验收

2026-12-18 用户确认本轮可以收口，按个人版验收 5F-1 和 5F-2。用户反馈后的调整已经独立复审，未另起执行单。以现行[能力契约](../../specs/014-treasure-box/contracts/capabilities.md#现行架构决策)为准。

- 两种构建在百宝箱、在线收藏和服务可用时启用判题，已移除独立开关。提示优先用用户给出的单条安全线索，缺失时给字数提示。揭晓兼容旧答案中的引导语。
- 用户给小瓜出题时，普通整理可核验多轮重猜后的唯一答案和紧接着的明确确认。用户亲口揭晓的谜底直接按用户原话提取，独立请求不附加助手正文。此处处理收藏，挑战内换角色另做。
- Debug 前台自动记录整理请求和响应，按批次 ID 导航，形象页可打开最新一批。退后台清空。
- 最终快照定向 352 项、全量 1359 项通过，Debug 和 Release 模拟器编译通过，独立复审复跑通过。用户反馈不推定每个真机用例的次数，未另做线上识别率实测。正式 R7、T033 仍待验证。
