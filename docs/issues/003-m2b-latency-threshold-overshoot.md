# Issue 003：M2b 实测 `M_answer` 与常态 `M_feedback` 略超预期阈值

- **状态**：已归档待优化（003 里程碑用户确认放行收口，留待后续专项优化 / M4 评估）
- **严重程度**：低（轻微越线，真机体验流畅可接受）
- **首次发现**：2026-12-04（iPhone 16 Pro Max / iOS 27.2.1 / Release build / Wi-Fi 无代理无 VPN）
- **关联任务**：`specs/003-m2-voice-conversation` / T059–T062、SC-004、SC-005 / [003-m2-phase10-polish-handoff.md](../handoffs/003-m2-phase10-polish-handoff.md)
- **相关源码锚点**：
  - `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:21-25`（默认 `closeSilenceDuration = 0.80`）
  - `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:57-66,147-157`（首句逗号切分下限默认 6 字、最大 40 字）
  - `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:10-65`
  - `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:1033-1040,2027-2058,2149-2170`

## 1. 现象描述与现场线索

2026-12-04 在参考真机（iPhone 16 Pro Max / iOS 27.2.1，Release build 基于 `main @ 9f48b83` + 最小埋点修正，家庭 Wi-Fi，无代理/无 VPN，默认闸门 `Energy`、`closeSilenceDuration = 0.80 s`）完成 M2b 全矩阵 5 场实测，两项延迟指标略微超出原定阈值：

1. **`M_answer p50` 略超 `1500 ms` 线（触发 T060）**：
   - N1 常态 baseline（n=27）：`p50 = 1541.4 ms` / `p90 = 1700.9 ms`（超线 `+41.4 ms`）
   - P1 晚间对比场（23:00–23:12，非严格 20:00–22:00 高峰窗，含 1 次插话，有效回答 n=27）：`p50 = 1532.5 ms` / `p90 = 1736.3 ms`（超线 `+32.5 ms`）
2. **`M_feedback p50` 常态略超 `100 ms` 线（SC-004）**：
   - N1 常态 baseline（n=27）：`p50 = 108.4 ms` / `p90 = 133.7 ms`（超线 `+8.4 ms`）
   - P1 晚间对比场（n=28）：`p50 = 98.9 ms` / `p90 = 130.5 ms`（达标）
   - N0 外放验证场（n=12，不并入 baseline）：`p50 = 115.3 ms` / `p90 = 150.4 ms`

> 其余验收项均达标：N0 SC-003 自问自答 `0` / 误打断 `0`；N2 SC-006 `10/10` 成功停播且 `M_bargein` `2.2 / 4.7 ms`；N3 SC-008 静默 1 分钟上传严格 `0 B`；T061 静态及运行时探针（`debug/m2b-runtime-tts-probe-20261204.csv`，4,730 B）脱敏扫描 `candidate_hits=0`。

## 2. 原始 CSV 测量留档（原位于 `debug/`，已随本地清理归档至此）

### 2.1 N0（SC-003 外放连续 12 轮，原 `debug/m2b-N0-202601204-1.csv`）

```csv
metric,p50_ms,p90_ms,count
M_feedback,115.3,150.4,12
M_answer,1522.6,1669.2,12
turn_endpoint,800.2,800.6,12
turn_manual_commit,1.5,2.4,12
turn_first_text,339.7,373.0,12
turn_first_sentence,134.8,162.4,12
turn_tts_first_chunk,229.9,338.4,12
```

### 2.2 N1（常态 baseline 27 轮，22:29–22:35，原 `debug/m2b-N1-202601204-1.csv`）

```csv
metric,p50_ms,p90_ms,count
M_feedback,108.4,133.7,27
M_answer,1541.4,1700.9,27
turn_endpoint,800.2,801.5,27
turn_manual_commit,1.8,2.7,27
turn_first_text,367.6,419.9,27
turn_first_sentence,135.8,215.4,27
turn_tts_first_chunk,230.2,306.8,27
```

### 2.3 N2（注视插话 10 次，10/10 成功停播，原 `debug/m2b-N2-202601204-1.csv`）

```csv
metric,p50_ms,p90_ms,count
M_feedback,105.9,123.9,24
M_answer,1559.8,1716.1,24
turn_endpoint,800.2,800.4,24
turn_manual_commit,1.5,2.9,24
turn_first_text,324.8,405.8,24
turn_first_sentence,114.8,159.0,24
turn_tts_first_chunk,231.8,415.8,24
M_bargein,2.2,4.7,10
```

### 2.4 N3（静默隐私 1 分钟，前后已连接 + Energy + 关闭 normal，上传 `0 B`，原 `debug/m2b-N3-202601204-1.csv`）

```csv
metric,p50_ms,p90_ms,count
```

### 2.5 P1（晚间对比场 23:00–23:12，含 1 次插话，有效回答 27 轮，原 `debug/m2b-P1-202601204-1.csv`）

```csv
metric,p50_ms,p90_ms,count
M_feedback,98.9,130.5,28
M_answer,1532.5,1736.3,27
turn_endpoint,800.3,800.7,28
turn_manual_commit,2.0,5.0,28
turn_first_text,354.7,410.8,27
turn_first_sentence,157.3,207.1,27
turn_tts_first_chunk,207.3,363.5,27
M_bargein,3.4,3.4,1
```

## 3. 瓶颈拆解与后续优化方向

1. **`M_answer`（~1533–1541 ms）**：
   - **首要瓶颈**：固定 `800 ms` 本地静音关闭拖尾（`turn_endpoint ≈ 800.2–800.3 ms`，占总耗时 `>50%`）。若后续专项实验将 `closeSilenceDuration` 按环境噪声自适应或微调至 `0.60–0.70 s`（需配套回归不截断慢语速停顿），即可直接回落至 `1.3–1.4 s`。
   - **次要可控项**：首句攒句 `135.8–157.3 ms`，可评估缩短首句切分下限（当前默认逗号 6 字 / 上限 40 字），但需防止短句语义割裂与 TTS 韵律变碎。
   - **已排除项**：`turn_manual_commit` 仅 `1.8–2.0 ms`，不是瓶颈；云端首字 `354.7–367.6 ms` 与 TTS 首包 `207.3–230.2 ms` 均已处于直连理想区间。
2. **`M_feedback`（~98.9–108.4 ms）**：
   - 本地端点 `userSpeechEnded` 发出后经跨 Actor 事件流到 `AvatarScreen` 状态机应用 + 下一帧渲染生效，当前在 `100 ms` 线上下波动（`±10 ms`）。后续可排查 `AvatarScreen` 事件派发到 `recordThinkingShown` 之间的主线程/帧同步等待，看是否能压缩 1–2 帧。
3. **严格高峰补测**：
   - 本次 P1 测于 `23:00–23:12`，未落入严格 `20:00–22:00` 晚间高峰窗；后续做 T060 优化 A/B 对比时，顺带补测一场严格 `20:00–22:00` 基线。

## 4. 后续处置记录

- **2026-12-04**：用户确认本两项轻微越线不影响 M2 里程碑收口，归档留痕至本文档，待后续按需单独开优化任务。
