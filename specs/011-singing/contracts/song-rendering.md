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
| RD-4 | 默认 timeout = 180 s（FR-012，适配 R1 `volc-music v5.0` 公共池排队峰值 `146.1 s`）；`cancelAll()` 或任务取消后不得再产出结果，在途轮询与下载请求协作取消并抛 `.cancelled`。 |
| RD-5 | R1 已拍板 `volc-music-v5`（内置歌手池不支持固定 `voiceID`）；`SongAudio.voiceID` / 溯源在入参为空时统一规范化为 `"volc-music-v5-default"`；Prompt 锁定基线音色描述与极简原声钢琴伴奏，仅曲风融合 `draft.tempo` 与 `draft.styleHint`。 |
| RD-6 | 按 2026-12-11 R1 拍板，允许 `volc-music v5.0` 随人声一体生成的极简原声钢琴轻伴奏；不得混入翻唱采样或第三方成品音频素材。 |
| RD-7 | 云端路线的 URL、AK/SK、OpenAPI V4 签名与轮询细节收敛在 `VolcMusicProtocol` / `VolcMusicSongRenderer` / `VolcMusicSongRendererDriver` 内部；所有错误信息经 `SecretRedactor` 脱敏（显式传入 AK/SK）。 |
| RD-8 | （不适用，R1 未选路线 a。） |
| RD-9 | （不适用，R1 未选路线 c。） |

## 测试要求

- `FakeSongRenderer`：成功、空音频、超长、超时、取消后无结果。
- `VolcMusicProtocol` / `VolcMusicSongRenderer`：OpenAPI V4 签名与请求/响应解析、Prompt 拼装、格式转换（44.1 kHz / 48 kHz 立体声 WAV → 24 kHz mono Int16）、SHA-256 与 `WAVCodec.encodeWAV` 字节一致性、时长 `[5 s, 60 s]` 边界与空音频、超时、取消与 `cancelAll()` 后无结果、错误脱敏（不含 AK/SK）、`ProviderRegistry.makeSongRenderer` 凭证校验。
