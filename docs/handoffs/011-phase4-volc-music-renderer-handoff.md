# 011 Phase 4 / 豆包音乐 v5.0 歌声渲染器与文档口径同步执行单

- **状态**：已验收收口（2026-12-11 按 `1A/2A/3A/4A` 完成施工、独立复审修复 `Task.detached` 与 `clock.sleep`，本地全量 `swift test` 与 iOS Simulator `xcodebuild` 均经用户确认通过，已勾选 `tasks.md` T027–T029 并更新台账与代码地图）
- **Git 基线**：`main` @ `91096e9`（011 Phase 1–3 与 R1/R4 探针均已完成并收口提交）
- **拍板决议摘要**：`1A`（同步修订 `spec`/`plan`/`song-rendering` 伴奏、异音色、Complexity Tracking，`SongRenderer` 默认超时放宽至 180 s，SC-006 调整为 `p50 ≤ 75 s` / `p90 ≤ 150 s`） / `2A`（`ProviderRole.songRenderer` + `SongRendererDriver` + `VolcMusicSongRendererDriver` + 设置页最小适配 + 共享 `VolcMusicProtocol`） / `3A`（锁定音色与极简钢琴伴奏，曲风动态融合 `tempo` 与 `styleHint`） / `4A`（本单严格聚焦文档口径同步与 Phase 4 T027–T029）
- **前置依赖核验**：
  - `specs/011-singing/research.md`：R1 已拍板锁定火山豆包音乐大模型 `v5.0`（`volc-music`，`GenSongForTime` 后付费 + `QuerySong` 轮询，5/5 成功，`gen p50 = 53774.2 ms`，范围 `38.9–146.1 s`，用户明确接受异音色与极简原声钢琴轻伴奏）；R4 词曲编创 20/20 合规通过（`p50 = 2712.1 ms`）。
  - `Packages/MiniMateKit/Sources/MMProbeCore/VolcMusicProbe.swift`：已验证 OpenAPI V4 HMAC-SHA256 签名（`Service=imagination`、`Region=cn-beijing`、`Version=2024-08-12`）、`GenSongForTime` 提交与 `QuerySong` 轮询解析。
  - `Packages/MiniMateKit/Sources/MMSecurity/{ProviderRole,ProviderProfile,CredentialStore}.swift`：`ProviderCredentials` 已原生支持 `primarySecret` + `secondarySecret`（Keychain 加密，脱敏后缀）；`SettingsView.swift:39` 与 `ProviderProfileEditorSheet.swift` 按 `ProviderRole.allCases` 动态渲染。
  - `Packages/MiniMateKit/Sources/MMAudio/WAVCodec.swift`：`WAVCodec.loadAudioFile(at:targetSampleRate:)` 与 `WAVCodec.encodeWAV(_:)` 可直接完成任意系统可读音频 → 24 kHz mono Int16 重采样与 WAV 字节编码。

> **红线声明**
> - 继承项目红线：API Key（AccessKey / SecretKey）只存 Keychain（App）或环境变量（`mm-probe`）；不得写入仓库、日志、测试夹具或报告；所有错误信息必须经 `SecretRedactor` 脱敏。
> - 严禁读取 `Assets/voice-samples/` 或擅自读取用户配置的其他模型厂商信息；不引入第三方依赖；`docs/handoffs/` 历史执行单只读。
> - 本单**不修改** `ConversationEngine` / `RealtimeTextConversationEngine` / `OfflineConversationEngine` / `GreetingContextTracker`（Phase 5）、不实现 `SongCoordinator` 与 `AvatarScreen` 接线（Phase 6）、不实现 `SongBookView`（Phase 9）。
> - 设计阶段仅新增本执行单；未经用户明确拍板不开始改代码；未经用户验收不 `git commit`、不 `git push`、不勾选 `tasks.md`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：按 `docs/HANDOFF_LEDGER.md` 与 `specs/011-singing/tasks.md` 顺序，先完成 `volc-music v5.0` 选型引发的规格/计划/契约口径修订，再实施 **Phase 4（`T027`–`T029`）**：
  1. **文档口径同步**：修订 `specs/011-singing/{spec,plan,contracts/song-rendering}.md` 中与 R1 实测冲突的四处口径（伴奏、音色、渲染超时与延迟门槛、Complexity Tracking）。
  2. **生产 `SongRenderer` 与 `FakeSongRenderer`（T027–T028）**：在 `MMConversation/Song/` 落地 `SongRenderer` 协议、`SongRenderError`、`FakeSongRenderer` 与唯一生产实现 `VolcMusicSongRenderer`（OpenAPI V4 签名、提交/轮询/下载、24 kHz mono Int16 转换、WAV SHA-256、时长校验 `[5 s, 60 s]`、超时与协作取消、脱敏错误）；`MMProbeCore` 复用公共签名/协议逻辑消除重复代码。
  3. **Profile / Keychain 注册机制（T029）**：按既有 `ProviderRole` + `ProviderProfile` + `ProviderRegistry` 机制接入火山音乐驱动，凭证（AK/SK）只存 Keychain。
- **选择理由**：Phase 4 完成后，即可在 macOS `swift test` 与真机/探针下稳定产出合规 `SongAudio`，且与 Phase 5（引擎演唱伪轮与上下文 tracker 泛化）完全解耦。

### 2. 待用户拍板的决策清单

1. **规格 / 契约修订口径（伴奏、音色、超时与延迟）**
   - R1 实测 `volc-music v5.0` 的 `gen p50 = 53.8 s`（峰值 `146.1 s`），含极简原声钢琴轻伴奏、内置歌手池异音色；原契约 RD-4 超时 `30 s` 与 FR-015“清唱无伴奏”若不修订，5/5 样本均会直接超时失败。
   - **1A（推荐）**：
     - `spec.md` / `plan.md` / `contracts/song-rendering.md` 同步记录 R1 拍板：允许极简原声钢琴轻伴奏（FR-015 / RD-6）；记录异音色与固定 `voiceID` 标识 `"volc-music-v5-default"`（FR-014 / RD-5）。
     - `SongRenderer` 默认渲染超时预算放宽至 **`180 s`**（覆盖公共池排队峰值 `146.1 s` + 下载转换，且随时支持 `cancelAll()` / Task 协作取消）；`SC-006` 同步调整为适配 `volc-music v5.0` 的观察与门槛口径（目标 `p50 ≤ 75 s`、`p90 ≤ 150 s`，并在 Phase 6 协调器设计中补足长等待交互）。
     - 在 `plan.md` 的 **Complexity Tracking** 补齐“新增火山豆包音乐大模型 `v5.0` 云服务驱动”理由与 Keychain/Profile 方案。
   - **1B**：渲染超时收紧为 **`120 s`**（主动放弃极端长尾排队），其余同 1A。

2. **凭证与 `ProviderRegistry` 接入方式（T029）**
   - 火山 OpenAPI V4 需要 AccessKey（AK）+ SecretKey（SK）双凭证。
   - **2A（推荐）**：完全沿用现有 `ProviderRole` / `ProviderProfile` / `CredentialStore`（Keychain）/ `ProviderRegistry` 体系：
     - `MMSecurity/ProviderRole.swift` 新增 `case songRenderer = "song_renderer"`（展示名“歌声生成（小瓜唱歌）”）。
     - `ProviderRegistry` 新增 `SongRendererDriver` 协议及 `register(_ driver: any SongRendererDriver)` / `makeSongRenderer(profile:credentials:context:)`；在 `ProviderRegistry.makeDefault()` 注册唯一生产驱动 `VolcMusicSongRendererDriver`（`id = "volc-music-v5"`，`primarySecret` = AccessKey，`secondarySecret` = SecretKey，缺失任一密钥时抛错）。
     - `SettingsView.swift` / `ProviderProfileEditorSheet.swift` 做最小适配（新增角色按钮标题与 AK/SK 输入提示，不改对话大脑与 TTS 行为）。
   - **2B**：本单先不在 `MMSecurity` 新增 `ProviderRole.songRenderer` 也不动 `App/` 设置页，仅在 `MMConversation/Song/` 完成 `VolcMusicSongRenderer` 与 `FakeSongRenderer`，将 `ProviderRole` + 设置页接线延后到 Phase 6 `AppComposition` 一起做。*差量：Phase 4 范围更小，但 T029 会延迟到 Phase 6 才能闭环。*

3. **`VolcMusicSongRenderer` Prompt 拼装策略**
   - R1 实测定型基线 Prompt 为：`音色：小女孩，可爱，中国戏腔，治愈的；曲风：轻柔慢唱；伴奏：极简原声钢琴伴奏`（`Duration = 30`，`ModelVersion = "v5.0"`，`Lang = "Chinese"`，`VodFormat = "wav"`，`SkipCopyCheck = false`）。
   - **3A（推荐）**：锁定经 R1 验证的音色与伴奏片段（`音色：小女孩，可爱，中国戏腔，治愈的` + `伴奏：极简原声钢琴伴奏`），将「曲风」动态融合 `SongDraft.tempo` 与 `SongDraft.styleHint`（如 `曲风：轻快活泼，轻快童谣`；`styleHint` 为空时回退 `轻柔慢唱`），既保留音色/伴奏稳定性，又让不同情绪（欢快/安慰/哄睡）体现曲风差异。
   - **3B**：所有歌曲完全使用 R1 固定 Prompt 字符串，忽略 `draft.tempo` 与 `draft.styleHint`。

4. **本单范围边界**
   - **4A（推荐）**：本单严格聚焦 **文档口径同步 + Phase 4（T027–T029）**，完成后即过全量 `swift test`、iOS Simulator `xcodebuild` 与独立复审，验收后再开 Phase 5（引擎演唱入口与 `ScriptedContextTracker`）。
   - **4B**：将 Phase 4（T027–T029）与 Phase 5（T030–T039）合并到同一执行单一次推进。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `VolcMusicSigner` / `VolcMusicProbe` | `Packages/MiniMateKit/Sources/MMProbeCore/VolcMusicProbe.swift:26-267` | 已验证 OpenAPI V4 签名、`formatLyrics`、`GenSongForTime` / `QuerySong` 编解码；下沉至 `MMConversation/Song/VolcMusicProtocol.swift` 供生产与探针共享 |
| `SongAudio` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongTypes.swift:229-249` | 已定义 `chunk` / `duration` / `routeID` / `voiceID` / `sha256` |
| `HTTPDataTransport` | `Packages/MiniMateKit/Sources/MMConversation/Transport/HTTPDataTransport.swift` | 统一 HTTP 请求抽象，测试可注入 stub transport 零实网跑完全部协议与取消用例 |
| `WAVCodec` | `Packages/MiniMateKit/Sources/MMAudio/WAVCodec.swift:39-227` | `loadAudioFile(at:targetSampleRate: 24_000)` 兼容任意系统可读 WAV/MP3 重采样为 24 kHz mono Int16；`encodeWAV(_:)` 生成最终写盘 WAV 字节供 SHA-256 计算 |
| `SecretRedactor` | `Packages/MiniMateKit/Sources/MMConversation/Transport/SecretRedactor.swift` | 对所有 `SongRenderError.transport(String)` 及网络错误脱敏（传入 AK / SK 作为额外 secrets） |
| `ProviderRole` / `ProviderProfile` | `Packages/MiniMateKit/Sources/MMSecurity/{ProviderRole,ProviderProfile}.swift` | 若选 2A，新增 `case songRenderer = "song_renderer"`；确认所有 `switch role` 分支无遗漏 |
| `ProviderRegistry` / `BuiltInMockDrivers` | `Packages/MiniMateKit/Sources/MMConversation/Registry/{ProviderDriverDescriptor,ProviderRegistry,BuiltInMockDrivers}.swift` | 若选 2A，新增 `SongRendererDriver`、注册表 `register`/`makeSongRenderer` 并在 `makeDefault()` 注册 `VolcMusicSongRendererDriver` |
| `SettingsView` / `ProviderProfileEditorSheet` | `App/MiniMate/Screens/{SettingsView,ProviderProfileEditorSheet}.swift` | 若选 2A，仅补齐 `.songRenderer` 的添加按钮标题与 AK/SK 占位提示 |

- **环境陷阱**：
  - 引用时钟协议必须写 `any MMCore.Clock`（避开 Swift 6.4 `Swift.Clock` 歧义）。
  - 沙盒内运行 `swift test` 需带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
  - 下载音频到临时文件并用 `WAVCodec.loadAudioFile` 解码时，必须 `defer` 清理临时文件，防止中断/失败泄漏临时录音。
  - `SongRenderer.cancelAll()` 与单次 `Task.isCancelled` 必须协同取消在途轮询与下载任务，取消后严格抛 `SongRenderError.cancelled`，不得再产出 `SongAudio`（RD-4）。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表（以推荐组合 1A / 2A / 3A / 4A 为准；若改选 B 项按对应差量裁剪）

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `specs/011-singing/spec.md` | 修改 | 同步 R1 拍板：FR-012 超时、FR-014 异音色、FR-015 极简钢琴轻伴奏、SC-006 延迟门槛与 Assumptions |
| `specs/011-singing/plan.md` | 修改 | 同步 Complexity Tracking（火山豆包音乐大模型 `v5.0` 新云服务驱动理由、Keychain/Profile 方案）与性能/延迟说明 |
| `specs/011-singing/contracts/song-rendering.md` | 修改 | 同步 RD-4（180 s 超时）、RD-5（`volc-music-v5-default` 标识）、RD-6（极简钢琴轻伴奏）与测试要求 |
| `Packages/MiniMateKit/Sources/MMSecurity/ProviderRole.swift` | 修改 | T029（按 2A）：新增 `case songRenderer = "song_renderer"` 及 `displayTitle` / `purposeDescription` |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongRenderer.swift` | 新增 | T028：`SongRenderer` 协议、`SongRenderError`、`FakeSongRenderer`（支持成功、空音频、超长、超时、取消后无结果） |
| `Packages/MiniMateKit/Sources/MMConversation/Song/VolcMusicProtocol.swift` | 新增 | T028：从 `MMProbeCore` 下沉 OpenAPI V4 HMAC-SHA256 签名、`formatLyrics`、`GenSongForTime`/`QuerySong` 请求构造与响应解析、`buildPrompt(for:)` |
| `Packages/MiniMateKit/Sources/MMConversation/Song/VolcMusicSongRenderer.swift` | 新增 | T028：`VolcMusicSongRenderer`（提交 → 2 s 轮询 → 下载 → `WAVCodec.loadAudioFile(targetSampleRate: 24_000)` → 时长 `[5, 60]` 校验 → `WAVCodec.encodeWAV` SHA-256 → `cancelAll()` 协作取消 → `SecretRedactor` 脱敏）+ `VolcMusicSongRendererDriver` |
| `Packages/MiniMateKit/Sources/MMConversation/Registry/{ProviderDriverDescriptor,ProviderRegistry,BuiltInMockDrivers}.swift` | 修改 | T029（按 2A）：新增 `SongRendererDriver` 协议、`ProviderRegistry.register`/`makeSongRenderer`（校验 `primarySecret` + `secondarySecret` 非空）并在 `makeDefault()` 注册 `VolcMusicSongRendererDriver` |
| `Packages/MiniMateKit/Sources/MMProbeCore/VolcMusicProbe.swift` | 修改 | 复用 `MMConversation` 的 `VolcMusicProtocol` 公共签名与解析逻辑（保持 `mm-probe sing --route volc-music` 行为与 CLI 参数零变更） |
| `App/MiniMate/Screens/{SettingsView,ProviderProfileEditorSheet}.swift` | 修改 | T029（按 2A）：适配 `.songRenderer` 添加按钮标题、AK/SK 输入占位与校验提示 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongRendererTests.swift` | 新增 | T027（测试先行）：`FakeSongRenderer` 全契约、`VolcMusicProtocol` 签名与请求/响应解析、`VolcMusicSongRenderer` 格式转换（44.1k/48k stereo → 24k mono Int16）、SHA-256 与写盘 WAV 一致性、时长 `[5, 60]` 边界、空音频、超时、取消与 `cancelAll()` 后无结果、错误脱敏（不含 AK/SK）、`ProviderRegistry.makeSongRenderer` 凭证校验 |
| `Packages/MiniMateKit/Tests/MMSecurityTests/`（既有测试） | 修改 | 按 2A 补充 `ProviderRole.songRenderer` 的 Codable / `CaseIterable` 回归 |

#### 4.2 明确不做清单（Non-Goals）
- 不修改 `ConversationEngine`、`RealtimeTextConversationEngine`、`OfflineConversationEngine`、`GreetingContextTracker`（Phase 5）。
- 不实现 `SongCoordinator`、`AppComposition` 唱歌接线、`AvatarScreen` 转发、`ConversationDebugPanel` 唱歌分组（Phase 6）。
- 不实现 `SongBookView`（Phase 9）；不修改 `MMMemory`、`MMAudio`、`MMPerception`、`MMEmotion`、`MMAvatar`、`MMPhoto`、`Package.swift`。
- 不修改 `docs/HANDOFF_LEDGER.md`、`docs/CODEBASE_MAP.md`、`specs/011-singing/tasks.md` 勾选状态（待用户验收后再收口）。

### 5. 精确接口与行为契约

1. **`SongRenderer` 与 `SongRenderError`（`MMConversation/Song/SongRenderer.swift`）**：
   ```swift
   public protocol SongRenderer: Sendable {
       var routeID: String { get }
       func render(_ draft: SongDraft, voiceID: String, timeout: Duration) async throws -> SongAudio
       func cancelAll() async
   }

   public enum SongRenderError: Error, Sendable, Equatable {
       case unavailable
       case timedOut
       case emptyAudio
       case durationOutOfRange(TimeInterval)
       case cancelled
       case transport(String)
   }
   ```
   - `VolcMusicSongRenderer.routeID = "volc-music-v5"`；`voiceID` 传空时规范化为 `"volc-music-v5-default"`（RD-5）。
   - 时长校验（RD-3）：转换后 24 kHz mono Int16 样本数为 0 抛 `.emptyAudio`；`duration = Double(chunk.samples.count) / Double(chunk.sampleRate)`，若 `< 5.0` 或 `> 60.0` 抛 `.durationOutOfRange(duration)`。
   - 哈希校验（RD-2）：`wavData = try WAVCodec.encodeWAV(chunk)`，`sha256 = SHA256.hash(data: wavData)` 小写十六进制，保证与 `FileSongBookStore` 写盘字节严格一致。
   - 取消与超时（RD-4）：`VolcMusicSongRenderer` 维护当前活跃 render 任务集（`actor` 或锁保护）；`cancelAll()` 取消所有在途 `Task`，内部每次提交/轮询/sleep/下载前后检查 `Task.isCancelled` 与总 deadline，超时抛 `.timedOut`，取消抛 `.cancelled`。
   - 脱敏（RD-7）：所有网络错误、服务端错误消息均经 `SecretRedactor.redact(..., secrets: [accessKey, secretKey])` 后包装进 `.transport(sanitized)`。

2. **原子化施工顺序（测试先行）**：
   - Step 1：同步修订 `specs/011-singing/{spec,plan,contracts/song-rendering}.md`。
   - Step 2：先写 `SongRendererTests.swift`（覆盖 `FakeSongRenderer`、`VolcMusicProtocol`、`VolcMusicSongRenderer` 全部契约与边界、脱敏、取消、`ProviderRegistry` 构造校验）与 `MMSecurityTests` 增量。
   - Step 3：实现 `SongRenderer.swift`、`VolcMusicProtocol.swift`、`VolcMusicSongRenderer.swift`；让 `MMProbeCore/VolcMusicProbe.swift` 复用公共协议层。
   - Step 4（按 2A）：扩展 `ProviderRole`、`ProviderDriverDescriptor`、`ProviderRegistry`、`BuiltInMockDrivers` 与 `App` 设置页最小适配。
   - Step 5：执行全量门禁与独立复审（`task-review-loop`）。

### 6. 验收门禁命令清单

```bash
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit
swift test --filter SongRenderer
swift test --filter SingProbe
swift test --filter ProviderRegistry
swift test --filter MMSecurityTests
swift test

cd /Users/hzjconan/workspace/mini-mate
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
git diff --check
```
