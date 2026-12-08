# Data Model: 小瓜唱歌

**Feature**: `011-singing`

除特别标注 App 的类型外，均为 `Sendable` 值类型或纯逻辑组件，放在 `MMCore` / `MMConversation`，可在 macOS 上用 Swift Testing 测试（宪章 V）。`MMConversation` 不依赖 `MMMemory`：记忆、情绪趋势等输入由 App 组合根转换为本文件定义的值类型后注入。

## 指令（MMCore）

```swift
public enum AssistantCommand: String, CaseIterable, Codable, Sendable {
    case photo
    case photoReady
    case photoCancel
    case sing        // 011：用户明确要求现在唱歌
    case singAgain   // 011：用户要求再唱最近那首
}
```

`<cmd:singAgain>` 共 16 个字符，满足 003 T-2 的 24 字符上限。

## 能力（MMConversation）

```swift
public enum SongCapabilityUnavailableReason: String, Sendable, Equatable {
    case offline
    case textLLMUnavailable      // 004 记忆模型未配置 / 驱动不支持 / 凭证缺失
    case rendererUnavailable     // R1 选定路线的 Provider 不可用
}

public enum SongCapability: Sendable, Equatable {
    case available
    case unavailable(SongCapabilityUnavailableReason)
}
```

## 触发（MMConversation）

```swift
public enum SongRequestKind: String, Sendable, Equatable { case newSong, replay }

public struct SongRequest: Sendable, Equatable {
    public var kind: SongRequestKind
    public var sourceTurnID: UUID
    public var requestTranscript: String?   // 本轮最终用户转写；缺失时 nil
    public var userEmotion: UserEmotion?    // 本轮 <user:…>
    public var receivedAt: Date
}
```

## 创作输入（MMConversation）

### SongThemeSource / SongMoodDirection

```swift
public enum SongThemeSource: String, Codable, Sendable, Equatable, CaseIterable {
    case explicit      // 用户明确要求
    case mood          // 本轮情绪（对症）
    case memory        // 记忆 / 会话推测
    case ambient       // 日期、节日、时段、小瓜生日
    case preference    // 偏好随机兜底
}

public struct SongMoodDirection: Sendable, Equatable {
    public var userEmotion: UserEmotion
    public var direction: String            // 写给模型的中文方向描述
    public var tempoHint: SongTempo
    public var songEmotion: EmotionTag      // 演唱时小瓜的表情
    public static let table: [UserEmotion: SongMoodDirection]
}

public enum SongTempo: String, Codable, Sendable, Equatable { case slow, medium, lively }
```

映射表见 contracts/song-composition.md SC-M。

### 简报素材

```swift
/// App 从 004 记忆转换而来；不含原始会话音频。
public struct SongMemoryItem: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var category: String       // profile / preference / relationship / event / other
    public var key: String
    public var content: String
    public var lastConfirmedAt: Date
}

public struct SongRecentTurn: Sendable, Equatable {
    public var userText: String
    public var assistantText: String
}

public struct SongAmbientSignal: Sendable, Equatable {
    public var key: String            // 如 "holiday.spring-festival" / "time.late-night" / "xiaogua.birthday"
    public var description: String
}

public struct SongRecentTheme: Sendable, Equatable {
    public var themeKey: String
    public var performedAt: Date
}

public struct SongCompositionContext: Sendable, Equatable {
    public var request: SongRequest
    public var recentTurns: [SongRecentTurn]        // 当前会话最近 ≤ 4 轮
    public var memoryItems: [SongMemoryItem]        // 未过滤；由 builder 过滤
    public var memorySummaries: [String]            // 最近 ≤ 2 条摘要
    public var dominantMood: UserEmotion?           // 004 MoodTrend
    public var recentThemes: [SongRecentTheme]      // 来自歌本
    public var now: Date
    public var timeZone: TimeZone
}
```

### SensitiveTopicFilter

```swift
public struct SensitiveTopicFilter: Sendable, Equatable {
    public init(rules: SensitiveTopicRules = .default)
    public func isSensitive(_ item: SongMemoryItem) -> Bool
    public func isSensitive(text: String) -> Bool
}
```

规则表与正 / 负例见 contracts/song-composition.md SF。

### SongBrief / SongBriefBuilder

```swift
public struct SongThemeCandidate: Sendable, Equatable {
    public var source: SongThemeSource
    public var summary: String              // 写给模型的候选描述
    public var memoryItemIDs: [UUID]        // 可引用的记忆
}

public struct SongBrief: Sendable, Equatable {
    public var requiredSource: SongThemeSource      // 最高可用来源，模型必须采用
    public var candidates: [SongThemeCandidate]     // 按优先级排序，首个即 requiredSource
    public var moodDirection: SongMoodDirection?
    public var detailPool: [String]                 // 可织入细节（已过敏感过滤）
    public var allowedMemoryIDs: Set<UUID>
    public var excludedThemeKeys: Set<String>       // FR-008
    public var forbiddenFragments: [String]         // 请求中出现的现有歌名 / 歌词片段（FR-010）
    public var ambient: [SongAmbientSignal]
    public var promptVersion: String                // 如 "song-compose-v1"
}

public struct SongBriefBuilder: Sendable {
    public init(filter: SensitiveTopicFilter = .init(),
                holidays: SongHolidayCalendar = .default,
                preferencePool: [String] = SongBriefBuilder.defaultPreferencePool)
    public func build(_ context: SongCompositionContext) -> SongBrief
}
```

## 创作输出（MMConversation）

```swift
public struct SongDraft: Codable, Sendable, Equatable {
    public var title: String                // ≤ 12 字
    public var lyrics: [String]             // 4–8 句，每句 ≤ 14 个汉字
    public var songEmotion: EmotionTag
    public var tempo: SongTempo
    public var styleHint: String            // ≤ 20 字，如“轻快童谣”
    public var introLine: String            // 唱前一句，≤ 40 字
    public var reasonLine: String           // 第一人称作曲缘由，≤ 60 字
    public var themeSource: SongThemeSource
    public var themeKey: String             // 小写点分，如 "event.badminton-match"
    public var usedMemoryIDs: [UUID]
}

public enum SongDraftViolation: String, Sendable, Equatable {
    case lineCount, lineLength, titleLength, introLength, reasonLength
    case nonChinese, emojiOrKaomoji, tagLike, stageDirection
    case unknownMemoryID, wrongThemeSource, excludedTheme, forbiddenFragment
    case sensitiveContent, emptyField
}

public struct SongDraftValidator: Sendable {
    public func validate(_ draft: SongDraft, against brief: SongBrief) -> [SongDraftViolation]
}

public protocol SongComposer: Sendable {
    func compose(_ brief: SongBrief, context: SongCompositionContext, timeout: Duration) async throws -> SongDraft
}

public enum SongCompositionError: Error, Sendable, Equatable {
    case unavailable, timedOut, invalidResponse, validationFailed([SongDraftViolation]), cancelled
}
```

生产实现 `TextLLMSongComposer`（依赖 `TextLLMProvider`）；测试用 `FakeSongComposer`。

## 旋律草图（MMConversation，条件）

仅当 R1 选定 V-B manual 或 V-C 时实现；V-A / V-B auto 不需要。

```swift
public struct MelodyNote: Sendable, Equatable {
    public var syllable: String     // 单个汉字
    public var midiPitch: Int       // 例如 60–76
    public var beats: Double        // 时值（拍）
}

public struct MelodySketch: Sendable, Equatable {
    public var bpm: Int
    public var notes: [MelodyNote]
}

public struct MelodySketcher: Sendable {
    /// 确定性：相同歌词 + seed 产出相同旋律；五声音阶，句尾落主音。
    public func sketch(lyrics: [String], tempo: SongTempo, seed: UInt64) -> MelodySketch
}
```

## 歌声（MMConversation）

```swift
public struct SongAudio: Sendable, Equatable {
    public var chunk: AudioChunk            // 24 kHz mono Int16（播放格式）
    public var duration: TimeInterval
    public var routeID: String              // 如 "tts-instruction-sing"（R1 选定后固定）
    public var voiceID: String
    public var sha256: String               // 对写盘 WAV 字节计算
}

public protocol SongRenderer: Sendable {
    var routeID: String { get }
    func render(_ draft: SongDraft, voiceID: String, timeout: Duration) async throws -> SongAudio
    func cancelAll() async
}

public enum SongRenderError: Error, Sendable, Equatable {
    case unavailable, timedOut, emptyAudio, durationOutOfRange(TimeInterval), cancelled, transport(String)
}
```

生产实现只有 R1 选定的一个；测试用 `FakeSongRenderer`。

## 演唱（MMConversation）

```swift
public enum SongPerformanceOrigin: String, Sendable, Equatable { case newSong, replay, debugPreview }

public struct SongPerformanceRequest: Sendable, Equatable {
    public var songID: UUID
    public var origin: SongPerformanceOrigin
    public var introLine: String?           // replay 时 nil
    public var introEmotion: EmotionTag
    public var songEmotion: EmotionTag
    public var openingAction: ActionTag?
    public var closingAction: ActionTag?
    public var audio: AudioChunk
    public var contextNote: SongContextNote
}

public enum SongRejectionReason: Sendable, Equatable {
    case notConnected, engineBusy, mutedOrPaused, offlineTransport, unsupported, emptyAudio
}

public enum SongPlaybackResult: Sendable, Equatable {
    case started(songID: UUID)
    case rejected(SongRejectionReason)
}

public enum SongPerformanceOutcome: Sendable, Equatable {
    case completed
    case interrupted(BargeInReason?)       // nil = 非用户打断退场（静音 / 后台 / 断线）
}
```

### ConversationEngine 增补

```swift
public protocol ConversationEngine: Sendable {
    // 既有成员不变 …

    /// 011：唯一演唱入口。`.started` 只在歌声第一个非空音频块成功入队后返回。
    func performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult
    /// 011：等待指定歌曲演唱结束（完成或被打断）；未在演唱时立即返回 nil。
    func waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome?
    /// 011：创作等待期思考姿态（`AvatarCue(emotion: .neutral, action: .thinking, hold: true)` / `assistantCueEnded`）。
    func setSongComposing(_ composing: Bool)
    /// 011：播放固定说明脚本（失败 / 不可用 / 歌本为空）。
    func performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult
}
```

协议扩展默认：`performSong` / `performSongNotice` 返回 `.rejected(.unsupported)`，`waitForSongEnd` 返回 nil，`setSongComposing` 空操作；`OfflineConversationEngine` 转发，离线 transport 时返回 `.rejected(.offlineTransport)`。

### SongNotice

```swift
public enum SongNotice: String, Sendable, Equatable, CaseIterable {
    case compositionFailed   // “哎呀，这首歌我还没写好，下次一定唱给你听。”
    case unavailable         // “我现在还唱不了歌呢，我们先聊聊天好不好？”
    case songBookEmpty       // “我还没给你唱过歌呢，要不要我现在写一首？”
}
```

文案单源维护（contracts/song-performance.md SN），情绪 `playful` / `gentle`，不新增动作。

### SongContextNote

```swift
public struct SongContextNote: Sendable, Equatable {
    public var songID: UUID
    public var title: String
    public var lyricsPlainText: String
    public var reasonLine: String
    public var origin: SongPerformanceOrigin
}
```

`instructionsSuffix()` 模板见 contracts/song-performance.md CX-S。复用 009 `GreetingContextTracker` 的生命周期，泛化为 `ScriptedContextTracker`，同一时刻只持有 greeting 或 song note 之一（plan §5）。

## 歌本（MMConversation）

```swift
public struct SongMemoryReference: Codable, Sendable, Equatable {
    public var memoryID: UUID
    public var contentSnapshot: String
}

public struct SongProvenance: Codable, Sendable, Equatable {
    public var promptVersion: String
    public var composerModel: String        // 文本模型名（来自既有 Profile 字段），不含端点 / 密钥
    public var rendererRouteID: String
    public var voiceID: String
    public var audioSHA256: String
    public var generatedAt: Date
}

public struct SongRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var lyrics: [String]
    public var introLine: String
    public var reasonLine: String
    public var themeSource: SongThemeSource
    public var themeKey: String
    public var songEmotion: EmotionTag
    public var memoryReferences: [SongMemoryReference]
    public var createdAt: Date
    public var firstPerformedAt: Date
    public var lastPerformedAt: Date
    public var completedOnce: Bool
    public var duration: TimeInterval
    public var audioFileName: String        // 相对 SongBook/audio/
    public var provenance: SongProvenance
    public var schemaVersion: Int           // 初版 1
}

public protocol SongBookStore: Sendable {
    func list() throws -> [SongRecord]                     // 按 lastPerformedAt 倒序
    func audioURL(for id: UUID) throws -> URL
    /// 写入录音 + 条目（原子）；同 ID 已存在时报错。
    func insert(_ record: SongRecord, audio: AudioChunk) throws
    func markPerformed(_ id: UUID, at date: Date, completed: Bool) throws
    func mostRecent() throws -> SongRecord?
    func delete(_ id: UUID) throws
    func deleteAll() throws
    func totalBytes() throws -> Int64
}
```

实现：`FileSongBookStore(root: URL)`（生产 root = `Application Support/SongBook`，测试注入临时目录）与 `InMemorySongBookStore`。行为契约见 contracts/song-book.md。

## 协调（MMConversation）

```swift
public enum SongCoordinatorPhase: String, Sendable, Equatable {
    case idle, composing, rendering, performing
}

public actor SongCoordinator {
    public init(engine: any ConversationEngine,
                composer: any SongComposer,
                renderer: any SongRenderer,
                store: any SongBookStore,
                contextSource: @escaping @Sendable (SongRequest) async -> SongCompositionContext,
                capability: @escaping @Sendable () async -> SongCapability,
                voiceID: @escaping @Sendable () async -> String,
                provenanceModel: @escaping @Sendable () async -> String,
                clock: any MMCore.Clock)
    /// App 把对话事件流中的相关事件转发进来（userSpeechStarted / userTranscript / userEmotion / assistantCommand / connectionStateChanged …）。
    public func handle(_ event: ConversationEvent)
    public func cancel(reason: SongCancelReason)
    public var phase: SongCoordinatorPhase { get }
    public var diagnostics: SongDiagnostics { get }
}

public enum SongCancelReason: String, Sendable, Equatable {
    case userSpoke, muted, leftAvatarScreen, disconnected, offline, stopped
}
```

## DEBUG 诊断

```swift
public struct SongDiagnostics: Sendable, Equatable {
    public var capability: SongCapability
    public var phase: SongCoordinatorPhase
    public var lastRequestKind: SongRequestKind?
    public var transcriptMissing: Bool
    public var lastRequiredSource: SongThemeSource?
    public var lastDraftTitle: String?
    public var lastViolations: [SongDraftViolation]
    public var lastComposeMs: Double?
    public var lastRenderMs: Double?
    public var lastCommandToFirstAudioMs: Double?
    public var lastCancelReason: SongCancelReason?
    public var lastSaveError: String?          // 脱敏
    public var songContextSyncStatus: GreetingContextSyncStatus   // 复用 009 枚举
}
```

只用于调试，不作为长期记忆或云端延迟指标输入；不含密钥与用户原始语音。
