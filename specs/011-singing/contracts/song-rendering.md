# Contract: 歌声生成（SongRenderer）与 R1 路线探针

**Feature**: `011-singing` | **Module**: `MMConversation/Song`、`MMProbeCore`

## R1 路线探针（`mm-probe sing`）

```bash
cd Packages/MiniMateKit
swift run mm-probe sing --route <a|b|c|e> --lyrics-set default --out ../../Assets/song-probes/
```

| ID | 规则 |
|---|---|
| PR-1 | 固定歌词集 `default`：5 首（加油、哄睡、安慰、生日、日常）各 4–6 句，原创、随探针源码单源维护；同一歌词集在所有路线上复用，保证可比。 |
| PR-2 | 每路线每首输出 `route-<x>-<n>.wav`（24 kHz mono Int16）与一行耗时记录；输出目录 `Assets/song-probes/` MUST 加入 `.gitignore`，不提交。 |
| PR-3 | Key / Endpoint 只从环境变量读取（沿用 `mm-probe` 既有约定），不得写入输出文件、日志或报告。 |
| PR-4 | 路线 a / c 使用当前 Doubao Seed-TTS 3.0 驱动与用户当前 `voiceID`（由用户通过环境变量提供）；路线 b 需要的音色 / 资源 ID 由用户显式提供；路线 e 需要用户自行开通并显式提供凭证。探针不得自行读取 App 中用户配置的其他厂商信息。 |
| PR-5 | 盲听：用户在不知路线的情况下为每个样本打 3 项 1–5 分（在唱 / 像小瓜 / 歌词可懂），结果记入 `research.md` R1；按 SC-007 选路线。 |

### 路线定义

| 路线 | 生成方式 | 音色 | 依赖 |
|---|---|---|---|
| a `tts-instruction-sing` | 现有 Seed-TTS 3.0 双向流式，`voice_settings.instructions` 设为唱歌指令（如“请用轻快童谣的唱法把这段歌词唱出来，有明显旋律起伏和拖音”），整首歌词一次合成 | 当前 voiceID | 无新增 |
| b `doubao-sing-mode` | Doubao 2.0 `emotion: sing` + `sing_mode: auto`（必要时 manual + `MelodySketch` 转简谱） | 支持唱歌模式的 2.0 音色（可能不是小瓜） | 同厂商新资源 ID |
| c `local-pitch-sing` | 逐句 TTS 合成取字级 `marks` → 按 `MelodySketch` 对每字 `AVAudioUnitTimePitch` 变调 + 变速对齐时值 → 拼接 + 句间短停顿 | 当前 voiceID | 仅系统框架 |
| e `external-music` | 外部音乐生成服务按歌词出干声 / 清唱（对照组） | 服务方歌手 | 新云服务 |

## SongRenderer 行为（选定路线后的生产实现）

| ID | 规则 |
|---|---|
| RD-1 | 生产代码只存在 R1 选定的一个 `SongRenderer` 实现 + 测试 fake；未选中的路线不进入 App target。 |
| RD-2 | 输出统一为 `SongAudio`：24 kHz mono Int16（非该格式时经 `PCMConverter` / `WAVCodec.loadAudioFile` 转换），`sha256` 对最终写盘 WAV 字节计算。 |
| RD-3 | 时长校验：`duration < 5 s` 或 `> 60 s` 抛 `.durationOutOfRange`；空音频抛 `.emptyAudio`。 |
| RD-4 | timeout = 30 s（FR-012）；`cancelAll()` 后不得再产出结果，在途网络请求协作取消。 |
| RD-5 | 歌声使用 `voiceID` 参数指定音色（路线 b / e 除外，需 research 拍板记录）；不得按情绪切换音色（沿用 TTS-1 精神）。 |
| RD-6 | 只输出清唱人声；不得混入伴奏、采样或外部音频素材。 |
| RD-7 | 云端路线的 URL、Key、鉴权与协议细节收敛在 Renderer / Driver 内部；错误信息经 `SecretRedactor` 脱敏。 |
| RD-8 | 路线 a 若与对话 TTS 共用长连接，MUST NOT 与在线回答句子交错（Seed-TTS 双向流式不支持交错多请求）；实现应使用独立连接或在 TTS FIFO 中串行，且不得把会话级 `instructions` 泄漏到后续普通句子。 |
| RD-9 | 路线 c 的变调渲染为纯离线计算，不依赖网络以外的设备能力；`MelodySketcher` 为确定性纯逻辑并有单测。 |

## 测试要求

- `FakeSongRenderer`：成功、空音频、超长、超时、取消后无结果。
- 选定路线的格式转换、哈希、时长校验单测；路线 a 的“instructions 不泄漏到普通句子”回归测试（若适用）。
- 若实现 `MelodySketcher`：确定性（同 seed 同输出）、每个汉字一个音符、音高在设定音域内、句尾落主音。
