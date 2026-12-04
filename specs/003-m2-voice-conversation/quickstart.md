# Quickstart: M2 语音对话

**Feature**: `003-m2-voice-conversation`

## 前置条件

- 001、002 已完成（形象与状态机可用）
- 已开通候选厂商账号并拿到 API Key
- 已在 `Assets/voice-samples/` 录好 9 个语气样本（research.md 列表）

## 一、M2a：厂商验证（Mac）

```bash
cd Packages/MiniMateKit
export MM_REALTIME_KEY=...     # realtime 主凭证；只在当前终端有效，不要写进文件
export MM_TTS_KEY=...          # TTS 主凭证；只在当前终端有效，不要写进文件

swift run mm-probe realtime --driver bailian-realtime \
  --endpoint <realtime 服务基址> --model <realtime 模型名> \
  --input ../../Assets/voice-samples/ok-sad.wav
swift run mm-probe tone-suite --driver bailian-realtime \
  --endpoint <realtime 服务基址> --model <realtime 模型名>
swift run mm-probe tts --driver doubao-tts \
  --endpoint <tts 服务基址> --model <tts 模型/资源名> --voice <音色 ID> \
  --text "今天累坏了吧？先歇会儿。" --all-emotions --out /tmp/tts-doubao
```

1. 检查 `tone-suite` 输出：同一句话三种语气的 `<user>` 与回答是否不同（SC-002）。
2. 试听 `/tmp/tts-*` 下的音频：是否同一音色、情绪是否可辨。
3. 把结果填入 `research.md` 的"M2a 厂商对比"，写出选型结论（SC-001）。
4. 填写 `Resources/tts-emotion-<driverID>.json` 与 `contracts/realtime-session.md` 的厂商附录。
5. 若结论为方案 C，转到 tasks.md 的 US7。

## 二、App 配置

1. App > 设置，填入选定厂商的 Key。
2. 回到主界面，允许麦克风权限。

## 三、基本对话与回声（US2 / SC-003 / SC-004）

1. 手机立在支架上，外放音量调到平时使用的大小。
2. 看着形象直接说话，例如"你好呀，今天过得怎么样？"。
3. 观察：说话时形象 Listening；说完立刻 Thinking；随后用固定音色回答。
4. 连续聊 10 轮，话题前后相关（如先说"我养了一只猫"，几轮后问"我养的是什么？"）。
5. 记录：自问自答次数、误打断次数（SC-003）。
6. 调试面板 > 对话：查看 M_feedback、M_answer 的 p50/p90。

## 四、语气（US3）

用三种语气分别说"我没事"：开心、平淡、低落。观察形象在开口前的神情、`<user>` 值（调试面板显示）与回答内容。

## 五、打断与误触发（US4 / US5 / SC-006 / SC-007 / SC-008）

1. **US4 双轨打断与嘟嘴反馈验证（SC-006）**：
   - **1a 注视插话（10 次）**：问一个需要较长回答的问题（如“给我讲个三句话的小故事”），注视屏幕并在它说话前中段直接开口插话，重复 10 次；核对调试面板 `M_bargein p50 < 300 ms` 且 10/10 成功停播并切入 Listening 回答新话，同时形象短暂露出嘟嘴表情并在进入 Thinking/Speaking 时提前退出。
   - **1b 未注视喊停**：在它说长回答时转头移开视线超过 1 s（确认调试面板“端侧停口令状态”切为监听中），说出“别说了”或“停一下”；核对 `< 300 ms` 立即停播、回到 Attending/Idle 并保持嘟嘴约 2 s，**不会开启新一轮云端回答**（停播后 `0.8 s` 尾音不误触发）。
   - **尾声保护（`< 2.0 s`）**：等回答快说完（剩余 `< 2.0 s`）时开口或喊停，确认不打断并自然播完；可在调试面板“打断与停口令”拖动最小剩余时长与嘟嘴时长滑杆，以及在“形象调试面板 → 表情幅值微调”微调并预览嘟嘴权重。
2. 打开电视（正常音量），转头不看屏幕 5 分钟，记录误触发次数。
3. 离开画面 30 秒以上，确认调试面板显示 `paused`；回来看屏幕后恢复。
4. 做“嘘”手势（食指竖直贴近嘴前）或在注视时说“安静 / 别说话”进入静音，确认断开会话、不上传音频、形象持续保持「嘟嘴 + 猫耳耷拉」；回到注视连说“小瓜，给我讲个笑话”确认立即解除静音并完整回答（单说“小瓜”亦正常应答）。
5. 安静环境 1 分钟不说话，查看调试面板"已上传音频字节数"应为 0。

## 六、形象联动（US6 / SC-009）

1. 观察说话时口型是否随声音开合。
2. 说"笑一个""转个圈""挥挥手"，确认动作执行。
3. 10 轮对话中记录表情与语气不一致的句子数。

## 七、M2b 分场真机测量与高峰时段（N0 / N1 / N2 / N3 / P1）

- **通用前置**：同一台参考真机、**Release build**（`./scripts/deploy-ios.sh --configuration Release`）、同一网络类型与代理/VPN 状态；调试面板确认人声闸门模式为默认 **`Energy`**、`closeSilenceDuration = 0.80 s`（不拖动任何滑杆）；手机支架外放、App 前台注视屏幕，**测量对话期间不得打开全屏调试面板**。
- **清空与导出纪律**：每场开始前确认无进行中轮次、主界面处于稳定待命态（`Attending`）且面板闸门状态为 `关闭（normal）`，在“对话调试面板”点击“清空指标与字节计数”后退出面板再开始；每场结束后再进面板导出 CSV（唯一事实源为对话调试面板的引擎 recorder，不与形象调试面板反馈 recorder 混用），保存到本机 `debug/m2b-<N0|N1|N2|N3|P1>-<YYYYMMDD>.csv`（`/debug/` 已 gitignore，严禁提交）。
- **固定 5 场矩阵**：
  1. **N0（SC-003 外放 10 轮）**：连续完成 10 轮前后相关问答，只计产品原因自问自答/误打断（不并入延迟 baseline）；失败事件一经出现即不可通过重测抹除。导出 `debug/m2b-N0-<YYYYMMDD>.csv`。
  2. **N1（常态 baseline）**：非 20:00–22:00 时段连续完成 ≥20 个有效问答轮（每轮等回答播完回到 `Attending` 再开始下一轮；若异常轮污染聚合须清空重测）。记录 `M_feedback`、`M_answer`、`turn_endpoint`、`turn_manual_commit`、`turn_first_text`、`turn_first_sentence`、`turn_tts_first_chunk` 的 p50/p90/count，导出 `debug/m2b-N1-<YYYYMMDD>.csv`。
  3. **N2（注视插话 10 次）**：清空后问长回答问题并在说话前中段注视插话 10 次，记录成功停播次数/10 与 `M_bargein` p50/p90/count，导出 `debug/m2b-N2-<YYYYMMDD>.csv`。
  4. **N3（静默隐私 1 分钟）**：前置核对 `连接状态 = 已连接`、`闸门模式 = Energy`、`闸门状态 = 关闭（normal）`（非 `paused`/`muted`）、`视线软闸门决策 = 正常（normal）`、`注视状态 = 注视中`、无进行中轮次；清空后退出面板，在 `Attending` 下**全程保持注视屏幕**安静不说话计时 1 分钟，结束后进面板复核仍为 `已连接` 且非 `paused`/`muted`，确认 `已上传音频 = 0 B` 并导出 `debug/m2b-N3-<YYYYMMDD>.csv`。
  5. **P1（晚间高峰 baseline）**：本地时间 20:00–22:00 内清空并完成 ≥20 个有效问答轮（建议 20:00 开始避免跨出 22:00），记录同 N1 指标并导出 `debug/m2b-P1-<YYYYMMDD>.csv`，填入 `research.md`。
- **运行时日志抽查（T061）**：上述 Release 测量全部结束后，切换 **Debug build** 运行一次“TTS 网络探针”，将导出的 JSONL 保存到 `debug/m2b-runtime-tts-probe-<YYYYMMDD>.jsonl` 供脱敏扫描。

## 八、Mac 上测试与构建分工

```bash
cd Packages/MiniMateKit
swift test --filter "MMConversationTests|MMAudioTests"
```

- **Release build**：用于所有延迟（N1/P1/N2）与 M2b 真机验收测量。
- **Debug build**：仅用于 T061 的 TTS 网络探针运行时日志脱敏抽查，不得混入性能数据。

## 验收清单

- [x] SC-001 厂商与方案结论已写入 research.md
- [x] SC-002 语气组 ≥ 2/3 通过
- [x] SC-003 10 轮外放：自问自答 0、误打断 0（2026-12-04 N0 12 轮实测 0/0）
- [x] SC-004 M_feedback p50 < 100 ms（2026-12-04 N1 常态 108.4 ms 略超 +8.4 ms、P1 晚间对比 98.9 ms；用户确认本里程碑放行收口，详见 `docs/issues/003-m2b-latency-threshold-overshoot.md`）
- [x] SC-005 M_answer 常态与高峰基准已记录（2026-12-04 N1 常态 1541.4 ms / P1 23:00–23:12 晚间对比 1532.5 ms；T060 调参留档 `docs/issues/003-m2b-latency-threshold-overshoot.md`）
- [x] SC-006 插话 10/10 停止，M_bargein p50 < 300 ms（2026-12-04 N2 10/10，p50 2.2 ms / p90 4.7 ms）
- [x] SC-007 电视背景 5 分钟误触发 0
- [x] SC-008 静默 1 分钟上传 0 字节（2026-12-04 N3 实测严格 0 B）
- [x] SC-009 表情与语气不一致 ≤ 1 句
