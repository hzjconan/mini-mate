import Foundation
import simd
import MMCore
import MMPerception

/// 基于规则的情绪与注意力状态机（US2 注意力追踪 + US3 语义表情反应 + US4 手势反应 + US5 对话状态与形象提示）。
public actor RuleBasedEmotionStateMachine: EmotionStateMachine {
    public static let maxHeadAngleRadians: Float = 25 * .pi / 180
    public static let lipSyncJawOpenScale: Float = 0.80
    public static let lipSyncMouthFunnelScale: Float = 0.35
    public static let thinkingHeadPitchRadians: Float = -4 * .pi / 180
    public static let thinkingHeadYawRadians: Float = 2 * .pi / 180
    public static let thinkingHeadRollRadians: Float = 9 * .pi / 180
    public static let thinkingEyeTarget = SIMD2<Float>(0.15, 0.45)
    private static let shyPitchOffsetRadians: Float = 8 * .pi / 180

    private struct StoredCue: Sendable, Equatable {
        let cue: AvatarCue
        var actionPlayed: Bool
    }

    private struct CooldownBoost: Sendable, Equatable {
        let emotion: EmotionTag
        let startedAt: TimeInterval
        let duration: TimeInterval
    }

    private struct SpeakingOverlay: Sendable, Equatable {
        let emotion: EmotionTag
        let startedAt: TimeInterval
        let duration: TimeInterval
    }

    private struct FadingLayer: Sendable, Equatable {
        let weights: [String: Float]
        let startedAt: TimeInterval
        let fadeOutDuration: TimeInterval
    }

    private struct PoutOverlay: Sendable, Equatable {
        let startedAt: TimeInterval
        let duration: TimeInterval
    }

    private static let poutConflictingMouthKeys: [String] = [
        "mouthSmileLeft",
        "mouthSmileRight",
        "mouthFrownLeft",
        "mouthFrownRight",
        "jawOpen",
        "mouthFunnel",
    ]

    private var rules: ReactionRules
    private var presets: [EmotionTag: ExpressionPreset]
    private var internalPresets: [InternalExpressionKind: InternalExpressionPreset]
    private var poutDuration: TimeInterval
    private let clock: any MMCore.Clock
    private let random: @Sendable () -> Double
    private var idleLayer: IdleMotionLayer

    private var currentState: AvatarState
    private var wasFaceTracked: Bool = false
    private var pendingNoticeOnAttend: Bool = false
    private var lookingStartedAt: TimeInterval?
    private var latestFacePosition: SIMD3<Float>?
    private var distanceHistory: [(time: TimeInterval, distance: Float)] = []
    private var approachCooldownUntil: TimeInterval?
    private var nextLookAroundAt: TimeInterval?
    private var pendingAction: ActionCommand?
    private var lastEvaluatedTime: TimeInterval?

    // US3 表情反应与过渡状态
    private var previousActiveExpression: UserExpression?
    private var activeReactionKey: ReactionKey?
    private var cooldownBoost: CooldownBoost?
    private var speakingOverlay: SpeakingOverlay?
    private var poutOverlay: PoutOverlay?
    private var fadingLayers: [FadingLayer] = []

    // US5 对话状态、形象提示与口型层状态
    private var storedCue: StoredCue?
    private var activeAudioLevel: Float?
    private var pendingActionIsAssistant: Bool = false
    private var hasActiveFaceSession: Bool = false

    // 011 唱歌自然律动与等待谱曲动态思考状态
    private var isSingingActive: Bool = false
    private var singingStartedAt: TimeInterval?
    private var nextComposingCueActionAt: TimeInterval?
    private var composingCueActionStep: Int = 0

    private static let composingInitialClipDuration: TimeInterval = 2.4
    private static let composingPonderRampDuration: TimeInterval = 0.8
    private static let composingPonderPeriod: TimeInterval = 7.2
    private static let composingActionFirstDelay: TimeInterval = 9.0
    private static let composingActionInterval: TimeInterval = 9.5
    private static let singingRampInDuration: TimeInterval = 0.6
    private static let maxBodyAngleRadians: Float = 8 * .pi / 180

    // US5（T051）持续静音姿态状态（嘟嘴 + 猫耳耷拉）
    private var isMutedPostureActive: Bool = false
    private var muteTransitionStart: TimeInterval?
    private var muteTransitionFromFactor: Float = 0
    private static let muteBlendInDuration: TimeInterval = 0.25
    private static let muteBlendOutDuration: TimeInterval = 0.30

    /// 当前是否处于静音持续姿态。
    public var isMuted: Bool { isMutedPostureActive }

    // Idle 期间缓慢随机游走状态
    private var wanderStartYaw: Float = 0
    private var wanderStartPitch: Float = 0
    private var wanderStartEye: SIMD2<Float> = .zero
    private var wanderTargetYaw: Float = 0
    private var wanderTargetPitch: Float = 0
    private var wanderTargetEye: SIMD2<Float> = .zero
    private var wanderStartedAt: TimeInterval?
    private var nextWanderAt: TimeInterval?
    private let wanderTransitionDuration: TimeInterval = 0.8

    public init(
        rules: ReactionRules = .defaults,
        presets: [EmotionTag: ExpressionPreset] = ExpressionPreset.bundledDefaults,
        clock: any MMCore.Clock = SystemClock(),
        random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
        idleConfig: IdleMotionLayer.Config = .init(),
        internalPresets: [InternalExpressionKind: InternalExpressionPreset] = InternalExpressionPreset.defaults,
        poutDuration: TimeInterval = 2.0
    ) {
        self.rules = rules
        self.presets = presets
        self.internalPresets = internalPresets
        self.poutDuration = poutDuration.isFinite ? min(max(poutDuration, 0.0), 6.0) : 2.0
        self.clock = clock
        self.random = random
        self.idleLayer = IdleMotionLayer(config: idleConfig, clock: clock, random: random)
        self.currentState = AvatarState(
            kind: .idle,
            enteredAt: clock.now.timeIntervalSinceReferenceDate
        )
    }

    public var state: AvatarState {
        currentState
    }

    /// 当前是否正处于被打断内部嘟嘴反馈期。
    public var isPouting: Bool {
        poutOverlay != nil
    }

    public func handle(_ features: PerceptionFeatures) async {
        // 不变式 S-1：严禁读取 features.rawBlendShapes
        let now = features.timestamp
        guard now.isFinite else { return }

        // 先推进定时队列与过期清理（无脸帧先判定离屏超时回 Idle，避免人脸已丢失 >= 3 s 仍触发过期排程）
        checkReactingExpiration(at: now)
        if !features.isFaceTracked {
            _ = checkFaceLostToIdle(at: now)
        }
        processScheduledReactions(at: now)
        pruneTransientLayers(at: now)

        // 1. 人脸重现时先锁存离开时长 > idleAfterFaceLost，避免被 lastFaceSeenAt 覆写
        if features.isFaceTracked && !wasFaceTracked {
            if let lastSeen = currentState.lastFaceSeenAt,
               now - lastSeen > rules.idleAfterFaceLost {
                pendingNoticeOnAttend = true
            }
        }
        wasFaceTracked = features.isFaceTracked

        if features.isFaceTracked {
            hasActiveFaceSession = true
            currentState = AvatarState(
                kind: currentState.kind,
                enteredAt: currentState.enteredAt,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: now,
                heldCue: storedCue?.cue
            )
            if let pos = features.facePosition,
               pos.x.isFinite, pos.y.isFinite, pos.z.isFinite {
                latestFacePosition = pos
            }
        }

        // 2. 注意力与动作状态转移
        switch currentState.kind {
        case .idle:
            if features.isFaceTracked && features.isLookingAtScreen {
                if lookingStartedAt == nil {
                    lookingStartedAt = now
                }
                if let started = lookingStartedAt,
                   now - started + 1e-9 >= rules.attendingEnter {
                    enterAttending(at: now)
                }
            } else {
                lookingStartedAt = nil
            }

        case .attending:
            if checkFaceLostToIdle(at: now) {
                break
            }
            if features.isFaceTracked, let pos = features.facePosition,
               pos.x.isFinite, pos.y.isFinite, pos.z.isFinite {
                evaluateRapidApproach(distance: abs(pos.z), at: now)
            }

        case .reacting:
            // Reacting 到期已在入口检查；期间继续追踪人脸位置即可
            break

        case .listening, .thinking, .speaking:
            // 对话态由 handle(_: ConversationEvent) 驱动转换；此处继续追踪人脸位置与感知触发
            break
        }

        // 2.5 手势即时反应（contracts/emotion-state-machine.md 第 34 行：延迟 <= 300 ms，状态机内 0 ms 立即进入）
        if let gesture = features.gesture {
            handleGestureTrigger(gesture, at: now)
        }

        // 3. 语义表情边沿触发（仅读取 features.signals.activeExpression）
        let newExpr = features.isFaceTracked ? features.signals.activeExpression : nil
        if newExpr != previousActiveExpression {
            previousActiveExpression = newExpr
            if let expr = newExpr {
                handleExpressionTrigger(expr, at: now)
            }
        }
    }

    public func handle(_ event: ConversationEvent) async {
        let now = currentEventTime()
        checkReactingExpiration(at: now)
        pruneTransientLayers(at: now)

        switch event {
        case .userSpeechStarted:
            clearPendingThinkingActionIfNeeded()
            snapshotCurrentReactingIfNeeded(at: now)
            snapshotCurrentSpeakingIfNeeded(at: now)
            activeReactionKey = nil
            cooldownBoost = nil
            speakingOverlay = nil
            poutOverlay = nil
            activeAudioLevel = nil
            currentState = AvatarState(
                kind: .listening,
                enteredAt: now,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: [],
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )

        case .userSpeechEnded:
            let canTransition: Bool
            switch currentState.kind {
            case .listening:
                canTransition = true
            case .reacting(let r) where !r.isCue && Self.underlyingStateKind(of: r.returnTo) == .listening:
                canTransition = true
            default:
                canTransition = false
            }
            guard canTransition else { return }
            snapshotCurrentReactingIfNeeded(at: now)
            activeReactionKey = nil
            poutOverlay = nil
            activeAudioLevel = nil
            currentState = AvatarState(
                kind: .thinking,
                enteredAt: now,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )
            setPerceptionAction(.thinking)

        case .userEmotion(let userEmotion):
            guard !isCueActive, Self.underlyingStateKind(of: currentState.kind) == .thinking else {
                return
            }
            currentState = AvatarState(
                kind: currentState.kind,
                enteredAt: currentState.enteredAt,
                baseEmotion: Self.baseEmotion(for: userEmotion),
                cooldowns: currentState.cooldowns,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )

        case .assistantSpeechStarted:
            let canStart: Bool
            switch currentState.kind {
            case .thinking, .listening, .idle, .attending:
                canStart = true
            case .reacting(let r):
                if case .speaking = Self.underlyingStateKind(of: r.returnTo) {
                    canStart = false
                } else {
                    canStart = true
                }
            case .speaking:
                canStart = false
            }
            guard canStart else { return }
            clearPendingThinkingActionIfNeeded()
            snapshotCurrentReactingIfNeeded(at: now)
            activeReactionKey = nil
            cooldownBoost = nil
            speakingOverlay = nil
            poutOverlay = nil
            currentState = AvatarState(
                kind: .speaking(currentState.baseEmotion),
                enteredAt: now,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: [],
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )

        case .assistantEmotion(let emotion):
            guard case .speaking(let currentEmotion) = currentState.kind else { return }
            guard currentEmotion != emotion else { return }
            snapshotCurrentSpeakingIfNeeded(at: now)
            currentState = AvatarState(
                kind: .speaking(emotion),
                enteredAt: now,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )

        case .assistantSpeechEnded:
            guard case .speaking = currentState.kind else { return }
            clearPendingThinkingActionIfNeeded()
            snapshotCurrentSpeakingIfNeeded(at: now)
            speakingOverlay = nil
            activeAudioLevel = nil
            restoreHeldCueOrReturnToBase(at: now)

        case .assistantAction(let action):
            setAssistantAction(action)

        case .assistantAudioLevel(let rawLevel):
            guard rawLevel.isFinite else { return }
            let clamped = min(max(rawLevel, 0), 1)
            switch currentState.kind {
            case .speaking:
                activeAudioLevel = clamped
            case .reacting(let reaction) where reaction.isCue:
                activeAudioLevel = clamped > 0 ? clamped : nil
            default:
                activeAudioLevel = nil
            }

        case .assistantCue(let cue):
            if !isCueActive && Self.isConversationState(Self.underlyingStateKind(of: currentState.kind)) {
                storedCue = StoredCue(cue: cue, actionPlayed: false)
                currentState = AvatarState(
                    kind: currentState.kind,
                    enteredAt: currentState.enteredAt,
                    baseEmotion: currentState.baseEmotion,
                    cooldowns: currentState.cooldowns,
                    scheduled: currentState.scheduled,
                    lastFaceSeenAt: currentState.lastFaceSeenAt,
                    heldCue: cue
                )
            } else {
                snapshotCurrentReactingIfNeeded(at: now)
                activeReactionKey = nil
                cooldownBoost = nil
                poutOverlay = nil
                let returnTo = Self.underlyingStateKind(of: currentState.kind)
                let reaction = Reaction(
                    expression: cue.emotion,
                    action: cue.action,
                    duration: rules.reactionDuration,
                    returnTo: returnTo,
                    isCue: true,
                    holdsUntilEnded: cue.hold
                )
                if cue.hold {
                    storedCue = StoredCue(cue: cue, actionPlayed: true)
                } else {
                    storedCue = nil
                }
                currentState = AvatarState(
                    kind: .reacting(reaction),
                    enteredAt: now,
                    baseEmotion: currentState.baseEmotion,
                    cooldowns: currentState.cooldowns,
                    scheduled: [],
                    lastFaceSeenAt: currentState.lastFaceSeenAt,
                    heldCue: storedCue?.cue
                )
                if let action = cue.action {
                    setAssistantAction(action)
                }
            }

        case .assistantCueEnded:
            storedCue = nil
            if case .reacting(let r) = currentState.kind, r.isCue {
                snapshotCurrentReactingIfNeeded(at: now)
                activeAudioLevel = nil
                activeReactionKey = nil
                if hasFacePresent(at: now) {
                    enterAttendingFromConversationOrCue(at: now)
                } else {
                    enterIdleQuietly(at: now)
                }
            } else {
                currentState = AvatarState(
                    kind: currentState.kind,
                    enteredAt: currentState.enteredAt,
                    baseEmotion: currentState.baseEmotion,
                    cooldowns: currentState.cooldowns,
                    scheduled: currentState.scheduled,
                    lastFaceSeenAt: currentState.lastFaceSeenAt,
                    heldCue: nil
                )
            }

        case .assistantReplyDiscarded:
            let canExit: Bool
            switch currentState.kind {
            case .listening, .thinking:
                canExit = true
            case .reacting(let r) where !r.isCue:
                let base = Self.underlyingStateKind(of: r.returnTo)
                canExit = (base == .listening || base == .thinking)
            default:
                canExit = false
            }
            guard canExit else { break }
            clearPendingThinkingActionIfNeeded()
            snapshotCurrentReactingIfNeeded(at: now)
            activeReactionKey = nil
            speakingOverlay = nil
            activeAudioLevel = nil
            restoreHeldCueOrReturnToBase(at: now, clearPoutOnCue: true)

        case .assistantSpeechInterrupted(let reason):
            if reason == .stopPhrase {
                let isListeningOrListeningReaction: Bool
                switch currentState.kind {
                case .listening:
                    isListeningOrListeningReaction = true
                case .reacting(let r) where !r.isCue && Self.underlyingStateKind(of: r.returnTo) == .listening:
                    isListeningOrListeningReaction = true
                default:
                    isListeningOrListeningReaction = false
                }
                if isListeningOrListeningReaction {
                    // 1a 打断后纯停口令拦截：从 Listening 平滑回到 Attending/Idle，保留既有 pout 不破坏也不重播
                    clearPendingThinkingActionIfNeeded()
                    snapshotCurrentReactingIfNeeded(at: now)
                    activeReactionKey = nil
                    speakingOverlay = nil
                    activeAudioLevel = nil
                    restoreHeldCueOrReturnToBase(at: now, clearPoutOnCue: true)
                    break
                }
            }
            guard poutDuration > 0, !isCueActive else { break }
            switch currentState.kind {
            case .thinking, .speaking:
                break
            default:
                poutOverlay = PoutOverlay(startedAt: now, duration: poutDuration)
                if !currentState.scheduled.isEmpty {
                    currentState = AvatarState(
                        kind: currentState.kind,
                        enteredAt: currentState.enteredAt,
                        baseEmotion: currentState.baseEmotion,
                        cooldowns: currentState.cooldowns,
                        scheduled: [],
                        lastFaceSeenAt: currentState.lastFaceSeenAt,
                        heldCue: storedCue?.cue
                    )
                }
            }

        case .gateStateChanged(let gateState):
            switch gateState {
            case .muted:
                setMutedPosture(true, at: now)
                cooldownBoost = nil
                speakingOverlay = nil
                poutOverlay = nil
                activeAudioLevel = nil
                activeReactionKey = nil
                if !currentState.scheduled.isEmpty {
                    currentState = AvatarState(
                        kind: currentState.kind,
                        enteredAt: currentState.enteredAt,
                        baseEmotion: currentState.baseEmotion,
                        cooldowns: currentState.cooldowns,
                        scheduled: [],
                        lastFaceSeenAt: currentState.lastFaceSeenAt,
                        heldCue: storedCue?.cue
                    )
                }
                if !isCueActive {
                    let shouldReturnToBase: Bool = switch currentState.kind {
                    case .listening, .thinking, .speaking: true
                    case .reacting(let reaction): !reaction.isCue
                    case .idle, .attending: false
                    }
                    if shouldReturnToBase {
                        if hasFacePresent(at: now) {
                            enterAttendingFromConversationOrCue(at: now)
                        } else {
                            enterIdleQuietly(at: now)
                        }
                    }
                    pendingAction = .stop
                    pendingActionIsAssistant = false
                }

            case .paused:
                setMutedPosture(false, at: now)
                if !isCueActive {
                    cooldownBoost = nil
                    speakingOverlay = nil
                    poutOverlay = nil
                    activeAudioLevel = nil
                    activeReactionKey = nil
                    fadingLayers.removeAll()
                    if currentState.kind != .idle {
                        enterIdleQuietly(at: now)
                    }
                }

            case .closed, .open:
                setMutedPosture(false, at: now)
            }

        case .assistantCommand, .assistantText, .userTranscript, .connectionStateChanged:
            break
        }
    }

    /// 标记当前是否处于 011 唱歌演唱阶段；仅在 `.speaking` 期间启用上身微律动、身动眼稳头部微点拍与眉眼呼应。
    public func setSingingActive(_ active: Bool) {
        guard isSingingActive != active else { return }
        isSingingActive = active
        singingStartedAt = active ? currentEventTime() : nil
    }

    /// 运行时热更新被打断嘟嘴持续时长（有限值夹紧 0.0...6.0；设为 0 立即清除当前嘟嘴）。
    public func updatePoutDuration(_ seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        let clamped = min(max(seconds, 0.0), 6.0)
        poutDuration = clamped
        if clamped <= 0 {
            poutOverlay = nil
        }
    }

    /// 运行时热更新内部表情预设（如 `pout` 权重微调），越界或非有限权重夹紧至 [0, 1]。
    public func updateInternalPreset(_ preset: InternalExpressionPreset) {
        var sanitizedWeights: [String: Float] = [:]
        sanitizedWeights.reserveCapacity(preset.weights.count)
        for (key, value) in preset.weights {
            let safe = value.isFinite ? Self.clamp(value, 0, 1) : 0
            sanitizedWeights[key] = safe
        }
        internalPresets[preset.kind] = InternalExpressionPreset(
            kind: preset.kind,
            weights: sanitizedWeights,
            blendIn: preset.blendIn,
            blendOut: preset.blendOut
        )
    }

    /// 运行时热更新单个情绪预设，供调试面板真机调参后立即在真实反应中生效。
    public func updatePreset(_ preset: ExpressionPreset) {
        presets[preset.emotion] = preset
    }

    /// 运行时热更新同类反应冷却时间（夹紧至 3...8 s），供调试面板真机调参并立即生效。
    public func updateCooldown(_ seconds: TimeInterval, at time: TimeInterval? = nil) {
        guard seconds.isFinite else { return }
        let clamped = min(max(seconds, 3.0), 8.0)
        rules.cooldown = clamped

        let candidateNow = time ?? lastEvaluatedTime ?? clock.now.timeIntervalSinceReferenceDate
        let now = candidateNow.isFinite ? candidateNow : clock.now.timeIntervalSinceReferenceDate
        let maxUntil = now + clamped
        if let approachUntil = approachCooldownUntil, approachUntil > maxUntil {
            approachCooldownUntil = maxUntil
        }
        var adjusted = currentState.cooldowns
        var changed = false
        for (key, until) in adjusted where until > maxUntil {
            adjusted[key] = maxUntil
            changed = true
        }
        if changed {
            currentState = AvatarState(
                kind: currentState.kind,
                enteredAt: currentState.enteredAt,
                baseEmotion: currentState.baseEmotion,
                cooldowns: adjusted,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )
        }
    }

    /// 仅限单元测试设置特定状态（如在 US5 完成前测试 `.speaking` 的 S-5 保护）。
    internal func _setStateKindForTesting(_ kind: AvatarStateKind, at time: TimeInterval) {
        currentState = AvatarState(
            kind: kind,
            enteredAt: time,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: currentState.scheduled,
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
    }

    public func resetToIdle(at time: TimeInterval? = nil) async {
        let now = time ?? clock.now.timeIntervalSinceReferenceDate
        storedCue = nil
        activeAudioLevel = nil
        pendingActionIsAssistant = false
        hasActiveFaceSession = false
        isSingingActive = false
        singingStartedAt = nil
        nextComposingCueActionAt = nil
        composingCueActionStep = 0
        currentState = AvatarState(
            kind: .idle,
            enteredAt: now,
            baseEmotion: .neutral,
            cooldowns: currentState.cooldowns,
            scheduled: [],
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: nil
        )
        wasFaceTracked = false
        pendingNoticeOnAttend = false
        lookingStartedAt = nil
        latestFacePosition = nil
        distanceHistory.removeAll()
        nextLookAroundAt = nil
        pendingAction = nil
        previousActiveExpression = nil
        activeReactionKey = nil
        cooldownBoost = nil
        speakingOverlay = nil
        poutOverlay = nil
        fadingLayers.removeAll()
        isMutedPostureActive = false
        muteTransitionStart = nil
        muteTransitionFromFactor = 0
    }

    public func pose(at time: TimeInterval) async -> AvatarPose {
        let evalTime: TimeInterval
        if let last = lastEvaluatedTime, time < last {
            evalTime = last
        } else {
            evalTime = time
        }
        lastEvaluatedTime = evalTime

        // 检查到期、人脸丢失超时回 Idle、再处理计划反应（避免人脸已丢失 >= 3 s 后仍触发过期排程）
        checkReactingExpiration(at: evalTime)
        _ = checkFaceLostToIdle(at: evalTime)
        processScheduledReactions(at: evalTime)
        pruneTransientLayers(at: evalTime)

        // Idle 低频张望调度（静音期间 2A 暂抑 lookAround，保猫耳耷拉稳定）
        if case .idle = currentState.kind, !isMutedPostureActive {
            if nextLookAroundAt == nil {
                nextLookAroundAt = evalTime + Self.lerp(8.0, 14.0, unitRandom())
            } else if let due = nextLookAroundAt, evalTime >= due {
                setPerceptionAction(.lookAround)
                nextLookAroundAt = evalTime + Self.lerp(8.0, 14.0, unitRandom())
            }
        }

        // Step 1：底色层（baseEmotion 0.3，冷却期柔和增强 2A）
        var weights: [String: Float] = [:]
        var boostFactor: Float = 0
        if let boost = cooldownBoost {
            let preset = presets[boost.emotion]
            let blendIn = preset.map { Self.durationSeconds($0.blendIn) } ?? 0.2
            let blendOut = preset.map { Self.durationSeconds($0.blendOut) } ?? 0.3
            boostFactor = Self.envelope(
                elapsed: evalTime - boost.startedAt,
                duration: boost.duration,
                blendIn: blendIn,
                blendOut: blendOut
            )
        }

        if currentState.baseEmotion != .neutral,
           let basePreset = presets[currentState.baseEmotion] {
            let baseStrength: Float = 0.3 + 0.15 * boostFactor
            for (name, value) in basePreset.weights {
                guard name != "jawOpen" else { continue }
                weights[name] = value * baseStrength
            }
        } else if let boost = cooldownBoost,
                  boostFactor > 0,
                  let boostPreset = presets[boost.emotion] {
            let strength: Float = 0.25 * boostFactor
            for (name, value) in boostPreset.weights {
                guard name != "jawOpen" else { continue }
                weights[name] = max(weights[name] ?? 0, value * strength)
            }
        }

        // Step 2 + Step 3：状态层 + 过渡插值（含 .shy 轻微低头因子）
        var shyFactor: Float = 0

        switch currentState.kind {
        case .reacting(let reaction):
            if isThinkingCueActive {
                if currentState.baseEmotion == .neutral {
                    if let gentlePreset = presets[.gentle] {
                        for (name, value) in gentlePreset.weights {
                            weights[name] = max(weights[name] ?? 0, value * 0.35)
                        }
                    }
                } else if let basePreset = presets[currentState.baseEmotion] {
                    for (name, value) in basePreset.weights {
                        weights[name] = max(weights[name] ?? 0, value * 0.65)
                    }
                    if currentState.baseEmotion == .shy {
                        shyFactor = max(shyFactor, 0.65)
                    }
                }
            } else if let reactPreset = presets[reaction.expression] {
                let factor = Self.reactionFactor(
                    for: reaction,
                    elapsed: evalTime - currentState.enteredAt,
                    preset: reactPreset
                )
                if factor > 0 {
                    for (name, value) in reactPreset.weights {
                        weights[name] = max(weights[name] ?? 0, value * factor)
                    }
                    if reaction.expression == .shy {
                        shyFactor = max(shyFactor, factor)
                    }
                }
            }

        case .speaking(let emotion):
            if let speakPreset = presets[emotion] {
                let factor = Self.speakingFactor(
                    elapsed: evalTime - currentState.enteredAt,
                    preset: speakPreset
                )
                if factor > 0 {
                    for (name, value) in speakPreset.weights {
                        weights[name] = max(weights[name] ?? 0, value * factor)
                    }
                    if emotion == .shy {
                        shyFactor = max(shyFactor, factor)
                    }
                }
            }
            if let overlay = speakingOverlay,
               let overlayPreset = presets[overlay.emotion] {
                let factor = Self.envelope(
                    elapsed: evalTime - overlay.startedAt,
                    duration: overlay.duration,
                    blendIn: Self.durationSeconds(overlayPreset.blendIn),
                    blendOut: Self.durationSeconds(overlayPreset.blendOut)
                )
                if factor > 0 {
                    let strength: Float = 0.25 * factor
                    for (name, value) in overlayPreset.weights {
                        weights[name] = max(weights[name] ?? 0, value * strength)
                    }
                }
            }

        case .thinking:
            if currentState.baseEmotion == .neutral {
                if let gentlePreset = presets[.gentle] {
                    for (name, value) in gentlePreset.weights {
                        weights[name] = max(weights[name] ?? 0, value * 0.35)
                    }
                }
            } else if let basePreset = presets[currentState.baseEmotion] {
                for (name, value) in basePreset.weights {
                    weights[name] = max(weights[name] ?? 0, value * 0.65)
                }
                if currentState.baseEmotion == .shy {
                    shyFactor = max(shyFactor, 0.65)
                }
            }

        case .idle, .attending, .listening:
            break
        }

        // 被打断旧反应的平滑淡出层
        for layer in fadingLayers {
            guard layer.fadeOutDuration > 0 else { continue }
            let elapsed = evalTime - layer.startedAt
            let remaining = Float(Self.clamp(1.0 - elapsed / layer.fadeOutDuration, 0, 1))
            if remaining > 0 {
                for (name, value) in layer.weights {
                    weights[name] = max(weights[name] ?? 0, value * remaining)
                }
            }
        }

        // Step 3.5：被打断临时嘟嘴 + 静音持续嘟嘴叠加层（衰减冲突嘴部键防 006 open_mouth_disc 拉宽变形）
        let mutedFactor = muteFactor(at: evalTime)
        var transientPout: Float = 0
        if let pout = poutOverlay,
           let poutPreset = internalPresets[.pout] {
            transientPout = Self.envelope(
                elapsed: evalTime - pout.startedAt,
                duration: pout.duration,
                blendIn: Self.durationSeconds(poutPreset.blendIn),
                blendOut: Self.durationSeconds(poutPreset.blendOut)
            )
        }
        let combinedPout = max(transientPout, mutedFactor)
        if combinedPout > 0, let poutPreset = internalPresets[.pout] {
            let attenuation = max(0, 1 - combinedPout)
            for key in Self.poutConflictingMouthKeys {
                if let existing = weights[key] {
                    weights[key] = existing * attenuation
                }
            }
            for (name, value) in poutPreset.weights {
                let clampedValue = value.isFinite ? Self.clamp(value, 0, 1) : 0
                weights[name] = max(weights[name] ?? 0, clampedValue * combinedPout)
            }
        }

        // Step 4：口型层（仅 Speaking / assistantCue 生效；严格覆盖 jawOpen / mouthFunnel 并移除 mouthClose）
        let allowsLipSync: Bool
        if case .speaking = currentState.kind {
            allowsLipSync = true
        } else {
            allowsLipSync = isCueActive
        }
        if allowsLipSync, let level = activeAudioLevel {
            weights["jawOpen"] = level * Self.lipSyncJawOpenScale
            weights["mouthFunnel"] = level * Self.lipSyncMouthFunnelScale
            weights.removeValue(forKey: "mouthClose")
        }

        // .thinking 或持久思考提示（如等待谱曲）静息 ω 嘴形强约束：清零全部 28 个嘴/颌/舌形态键，保留上半脸共情与视线
        let isComposingPonderActive = isThinkingCueActive && activeAudioLevel == nil
        let isHoldingThinkingPosture: Bool = {
            if case .thinking = currentState.kind { return true }
            return isComposingPonderActive
        }()
        if isHoldingThinkingPosture {
            weights = weights.filter { !Self.isMouthOrJawBlendShape($0.key) }
        }

        // 长时间等待谱曲时周期性触发轻量动作（点头捕捉灵感 / 轻托下巴），避免长时间僵直
        if isComposingPonderActive && !isMutedPostureActive {
            if nextComposingCueActionAt == nil {
                nextComposingCueActionAt = currentState.enteredAt + Self.composingActionFirstDelay
            } else if let due = nextComposingCueActionAt, evalTime + 1e-9 >= due {
                let actionTag: ActionTag = (composingCueActionStep % 2 == 0) ? .nod : .thinking
                composingCueActionStep += 1
                setPerceptionAction(actionTag)
                nextComposingCueActionAt = evalTime + Self.composingActionInterval
            }
        } else {
            nextComposingCueActionAt = nil
            composingCueActionStep = 0
        }

        // Step 5：待机层（呼吸 + 眨眼）
        let idleMotion = idleLayer.update(at: evalTime)
        weights["eyeBlinkLeft"] = max(weights["eyeBlinkLeft"] ?? 0, idleMotion.eyeBlink)
        weights["eyeBlinkRight"] = max(weights["eyeBlinkRight"] ?? 0, idleMotion.eyeBlink)

        // Step 6：视线、头部朝向与上身律动
        var gazePitch: Float
        var gazeYaw: Float
        var gazeRoll: Float = 0
        var eyeTarget: SIMD2<Float>
        var bodyRotation = SIMD3<Float>.zero

        if isComposingPonderActive {
            let ponder = evaluateComposingPonder(at: evalTime)
            gazePitch = ponder.headPitch
            gazeYaw = ponder.headYaw
            gazeRoll = ponder.headRoll
            eyeTarget = ponder.eye
            bodyRotation = ponder.body
        } else if isHoldingThinkingPosture {
            gazePitch = Self.thinkingHeadPitchRadians
            gazeYaw = Self.thinkingHeadYawRadians
            gazeRoll = Self.thinkingHeadRollRadians
            eyeTarget = Self.thinkingEyeTarget
        } else {
            let isEngaged: Bool = switch currentState.kind {
            case .attending, .listening, .speaking, .reacting: true
            case .idle, .thinking: false
            }

            if isEngaged, let pos = latestFacePosition {
                let tracked = evaluateFaceTrackingGaze(for: pos, at: evalTime)
                gazeYaw = tracked.yaw
                gazePitch = tracked.pitch
                eyeTarget = tracked.eye
            } else {
                let wander = evaluateIdleWander(at: evalTime)
                gazePitch = wander.pitch
                gazeYaw = wander.yaw
                eyeTarget = wander.eye
            }
        }

        // 011 唱歌自然微动作：上身轻晃 + 身动眼稳头部反向补偿与微点拍 + 高能量眉眼微呼应
        if isSingingActive, case .speaking(let singingEmotion) = currentState.kind {
            let groove = evaluateSingingGroove(emotion: singingEmotion, at: evalTime)
            bodyRotation = groove.body
            gazePitch += groove.headPitchOffset
            gazeYaw += groove.headYawOffset
            gazeRoll += groove.headRollOffset
            if groove.cheekSquintBoost > 0 {
                weights["cheekSquintLeft"] = max(weights["cheekSquintLeft"] ?? 0, groove.cheekSquintBoost)
                weights["cheekSquintRight"] = max(weights["cheekSquintRight"] ?? 0, groove.cheekSquintBoost)
            }
            if groove.browInnerUpBoost > 0 {
                weights["browInnerUp"] = max(weights["browInnerUp"] ?? 0, groove.browInnerUpBoost)
            }
        }

        // .shy 轻微低头（+8° * factor，最终经 ±25° 限幅）
        if shyFactor > 0 {
            gazePitch += Self.shyPitchOffsetRadians * shyFactor
        }

        let maxAngle = Self.maxHeadAngleRadians
        let headRotation = SIMD3<Float>(
            Self.clamp(gazePitch + idleMotion.headRotation.x, -maxAngle, maxAngle),
            Self.clamp(gazeYaw + idleMotion.headRotation.y, -maxAngle, maxAngle),
            Self.clamp(gazeRoll + idleMotion.headRotation.z, -maxAngle, maxAngle)
        )
        let maxBodyAngle = Self.maxBodyAngleRadians
        bodyRotation = SIMD3<Float>(
            Self.clamp(bodyRotation.x, -maxBodyAngle, maxBodyAngle),
            Self.clamp(bodyRotation.y, -maxBodyAngle, maxBodyAngle),
            Self.clamp(bodyRotation.z, -maxBodyAngle, maxBodyAngle)
        )

        // 映射 eyeTarget 到 8 个 eyeLook* 形态键（缩放系数 0.85）
        let eyeScale: Float = 0.85
        let rightLook = max(eyeTarget.x, 0) * eyeScale
        let leftLook = max(-eyeTarget.x, 0) * eyeScale
        let upLook = max(eyeTarget.y, 0) * eyeScale
        let downLook = max(-eyeTarget.y, 0) * eyeScale

        if rightLook > 0 {
            weights["eyeLookOutLeft"] = max(weights["eyeLookOutLeft"] ?? 0, rightLook)
            weights["eyeLookInRight"] = max(weights["eyeLookInRight"] ?? 0, rightLook)
        }
        if leftLook > 0 {
            weights["eyeLookInLeft"] = max(weights["eyeLookInLeft"] ?? 0, leftLook)
            weights["eyeLookOutRight"] = max(weights["eyeLookOutRight"] ?? 0, leftLook)
        }
        if upLook > 0 {
            weights["eyeLookUpLeft"] = max(weights["eyeLookUpLeft"] ?? 0, upLook)
            weights["eyeLookUpRight"] = max(weights["eyeLookUpRight"] ?? 0, upLook)
        }
        if downLook > 0 {
            weights["eyeLookDownLeft"] = max(weights["eyeLookDownLeft"] ?? 0, downLook)
            weights["eyeLookDownRight"] = max(weights["eyeLookDownRight"] ?? 0, downLook)
        }

        // 不变式 S-6：所有权重夹紧至 [0, 1]
        for (key, value) in weights {
            weights[key] = Self.clamp(value.isFinite ? value : 0, 0, 1)
        }

        // 边沿消费动作指令
        let cmd = pendingAction
        pendingAction = nil
        pendingActionIsAssistant = false

        return AvatarPose(
            expressionWeights: weights,
            headRotation: headRotation,
            eyeTarget: eyeTarget,
            action: cmd,
            earDroop: Self.clamp(mutedFactor, 0, 1),
            bodyRotation: bodyRotation
        )
    }

    private func setMutedPosture(_ active: Bool, at now: TimeInterval) {
        guard isMutedPostureActive != active else { return }
        muteTransitionFromFactor = muteFactor(at: now)
        isMutedPostureActive = active
        muteTransitionStart = now
    }

    private func muteFactor(at evalTime: TimeInterval) -> Float {
        guard let start = muteTransitionStart else {
            return isMutedPostureActive ? 1.0 : 0.0
        }
        let target: Float = isMutedPostureActive ? 1.0 : 0.0
        let duration = isMutedPostureActive ? Self.muteBlendInDuration : Self.muteBlendOutDuration
        guard duration > 0 else { return target }
        let elapsed = max(0, evalTime - start)
        let t = Float(Self.clamp(elapsed / duration, 0, 1))
        return Self.clamp(muteTransitionFromFactor + (target - muteTransitionFromFactor) * t, 0, 1)
    }

    // MARK: - Envelope helper (internal for direct testing)

    static func envelope(
        elapsed: TimeInterval,
        duration: TimeInterval,
        blendIn: TimeInterval,
        blendOut: TimeInterval
    ) -> Float {
        guard duration > 0, elapsed >= 0, elapsed < duration else {
            return 0
        }
        var effIn = max(blendIn, 0)
        var effOut = max(blendOut, 0)
        if effIn + effOut > duration {
            let scale = duration / (effIn + effOut)
            effIn *= scale
            effOut *= scale
        }
        if effIn > 0, elapsed < effIn {
            return Float(Self.clamp(elapsed / effIn, 0, 1))
        }
        if effOut > 0, elapsed > duration - effOut {
            return Float(Self.clamp((duration - elapsed) / effOut, 0, 1))
        }
        return 1.0
    }

    // MARK: - Private helpers

    private func handleExpressionTrigger(_ expr: UserExpression, at now: TimeInterval) {
        if isCueActive || isMutedPostureActive { return }
        let (key, emotion) = Self.reactionMapping(for: expr)

        // S-5：Speaking 期间不被打断，仅在非冷却时叠加轻量微表情（<= 0.3）
        if case .speaking = currentState.kind {
            let inCooldown = currentState.cooldowns[key].map { now < $0 } ?? false
            if !inCooldown {
                speakingOverlay = SpeakingOverlay(
                    emotion: emotion,
                    startedAt: now,
                    duration: Self.durationSeconds(rules.reactionDuration)
                )
                var cooldowns = currentState.cooldowns
                cooldowns[key] = now + rules.cooldown
                currentState = AvatarState(
                    kind: currentState.kind,
                    enteredAt: currentState.enteredAt,
                    baseEmotion: currentState.baseEmotion,
                    cooldowns: cooldowns,
                    scheduled: currentState.scheduled,
                    lastFaceSeenAt: currentState.lastFaceSeenAt,
                    heldCue: storedCue?.cue
                )
            }
            return
        }

        // S-2 + 决策 2A：冷却期内绝不进入 .reacting、不入队，仅激活柔和底色增强
        if let until = currentState.cooldowns[key], now < until {
            cooldownBoost = CooldownBoost(
                emotion: emotion,
                startedAt: now,
                duration: Self.durationSeconds(rules.reactionDuration)
            )
            return
        }

        // 去重：队列中已有同 key 或当前正在执行同 key 反应，不重复排程
        if currentState.scheduled.contains(where: { $0.key == key }) {
            return
        }
        if case .reacting = currentState.kind, activeReactionKey == key {
            return
        }

        // S-3：300–800 ms 均匀随机延迟排程
        let delay = Self.lerp(rules.reactionDelay.lowerBound, rules.reactionDelay.upperBound, unitRandom())
        let returnTo = Self.underlyingStateKind(of: currentState.kind)
        let reaction = Reaction(
            expression: emotion,
            action: nil,
            duration: rules.reactionDuration,
            returnTo: returnTo
        )
        let scheduledItem = ScheduledReaction(
            key: key,
            reaction: reaction,
            triggerAt: now + delay
        )

        var updatedScheduled = currentState.scheduled
        updatedScheduled.append(scheduledItem)
        updatedScheduled.sort { $0.triggerAt < $1.triggerAt }

        currentState = AvatarState(
            kind: currentState.kind,
            enteredAt: currentState.enteredAt,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: updatedScheduled,
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
    }

    private func processScheduledReactions(at evalTime: TimeInterval) {
        guard !currentState.scheduled.isEmpty else { return }

        var due: [ScheduledReaction] = []
        var remaining: [ScheduledReaction] = []
        for item in currentState.scheduled {
            if evalTime + 1e-9 >= item.triggerAt {
                due.append(item)
            } else {
                remaining.append(item)
            }
        }
        guard !due.isEmpty else { return }

        currentState = AvatarState(
            kind: currentState.kind,
            enteredAt: currentState.enteredAt,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: remaining,
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )

        for item in due {
            // 二次兜底 EM-3 / S-7：提示期间跳过
            if isCueActive {
                continue
            }
            // 二次兜底 S-2：冷却中跳过
            if let until = currentState.cooldowns[item.key], evalTime < until {
                continue
            }
            // 二次兜底 S-5：Speaking 期间跳过
            if case .speaking = currentState.kind {
                continue
            }
            // 若当前正在播带动作的反应（如 leanBack），纯表情计划反应不得打断动作
            if case .reacting(let active) = currentState.kind,
               active.action != nil,
               item.reaction.action == nil {
                continue
            }

            // 若打断了另一个 .reacting，将其当前快照推入 fadingLayers 平滑淡出
            snapshotCurrentReactingIfNeeded(at: evalTime)
            poutOverlay = nil

            let returnTo = Self.underlyingStateKind(of: currentState.kind)
            let reaction = Reaction(
                expression: item.reaction.expression,
                action: item.reaction.action,
                duration: item.reaction.duration,
                returnTo: returnTo
            )
            var cooldowns = currentState.cooldowns
            cooldowns[item.key] = evalTime + rules.cooldown

            currentState = AvatarState(
                kind: .reacting(reaction),
                enteredAt: evalTime,
                baseEmotion: currentState.baseEmotion,
                cooldowns: cooldowns,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )
            activeReactionKey = item.key
            if let action = reaction.action {
                setPerceptionAction(action)
            }
        }
    }

    private func pruneTransientLayers(at evalTime: TimeInterval) {
        if let boost = cooldownBoost, evalTime - boost.startedAt + 1e-9 >= boost.duration {
            cooldownBoost = nil
        }
        if let overlay = speakingOverlay, evalTime - overlay.startedAt + 1e-9 >= overlay.duration {
            speakingOverlay = nil
        }
        if let pout = poutOverlay, evalTime - pout.startedAt + 1e-9 >= pout.duration {
            poutOverlay = nil
        }
        if !fadingLayers.isEmpty {
            fadingLayers.removeAll { evalTime - $0.startedAt + 1e-9 >= $0.fadeOutDuration }
        }
    }

    private func enterAttending(at now: TimeInterval) {
        currentState = AvatarState(
            kind: .attending,
            enteredAt: now,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: currentState.scheduled,
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
        lookingStartedAt = nil
        nextLookAroundAt = nil
        distanceHistory.removeAll()
        if let pos = latestFacePosition {
            distanceHistory.append((now, abs(pos.z)))
        }
        if pendingNoticeOnAttend {
            pendingNoticeOnAttend = false
            if !isMutedPostureActive {
                setPerceptionAction(.notice)
            }
        }
    }

    private func restoreHeldCueOrReturnToBase(at now: TimeInterval, clearPoutOnCue: Bool = false) {
        if var held = storedCue {
            if clearPoutOnCue {
                poutOverlay = nil
            }
            let returnTo: AvatarStateKind = hasFacePresent(at: now) ? .attending : .idle
            let reaction = Reaction(
                expression: held.cue.emotion,
                action: held.cue.action,
                duration: rules.reactionDuration,
                returnTo: returnTo,
                isCue: true,
                holdsUntilEnded: held.cue.hold
            )
            if !held.actionPlayed, let action = held.cue.action {
                setAssistantAction(action)
            }
            held.actionPlayed = true
            storedCue = held.cue.hold ? held : nil
            activeReactionKey = nil
            currentState = AvatarState(
                kind: .reacting(reaction),
                enteredAt: now,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: [],
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )
        } else if hasFacePresent(at: now) {
            enterAttendingFromConversationOrCue(at: now)
        } else {
            enterIdleQuietly(at: now)
        }
    }

    private func enterAttendingFromConversationOrCue(at now: TimeInterval) {
        currentState = AvatarState(
            kind: .attending,
            enteredAt: now,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: [],
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
        lookingStartedAt = nil
        nextLookAroundAt = nil
        pendingNoticeOnAttend = false
        distanceHistory.removeAll()
        if let pos = latestFacePosition {
            distanceHistory.append((now, abs(pos.z)))
        }
    }

    private func enterIdleQuietly(at now: TimeInterval) {
        hasActiveFaceSession = false
        currentState = AvatarState(
            kind: .idle,
            enteredAt: now,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: [],
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
        latestFacePosition = nil
        distanceHistory.removeAll()
        lookingStartedAt = nil
        nextLookAroundAt = nil
    }

    @discardableResult
    private func checkFaceLostToIdle(at now: TimeInterval) -> Bool {
        guard case .attending = currentState.kind,
              let lastSeen = currentState.lastFaceSeenAt,
              now - lastSeen + 1e-9 >= rules.idleAfterFaceLost
        else {
            return false
        }
        transitionToIdleWithLookAround(at: now)
        return true
    }

    private func transitionToIdleWithLookAround(at now: TimeInterval) {
        hasActiveFaceSession = false
        currentState = AvatarState(
            kind: .idle,
            enteredAt: now,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: [],
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
        wasFaceTracked = false
        latestFacePosition = nil
        distanceHistory.removeAll()
        lookingStartedAt = nil
        previousActiveExpression = nil
        activeReactionKey = nil
        cooldownBoost = nil
        speakingOverlay = nil
        poutOverlay = nil
        activeAudioLevel = nil
        fadingLayers.removeAll()
        if !isMutedPostureActive {
            setPerceptionAction(.lookAround)
            nextLookAroundAt = now + Self.lerp(8.0, 14.0, unitRandom())
        } else {
            nextLookAroundAt = nil
        }
    }

    private func evaluateRapidApproach(distance: Float, at now: TimeInterval) {
        if isMutedPostureActive { return }
        distanceHistory.removeAll { now - $0.time > rules.approachWindow }
        distanceHistory.append((now, distance))

        if let cooldownUntil = approachCooldownUntil, now < cooldownUntil {
            return
        }
        guard distance <= rules.approachMaxDistance,
              let maxDist = distanceHistory.map(\.distance).max(),
              maxDist - distance > rules.approachDistance
        else {
            return
        }

        let reaction = Reaction(
            expression: .surprised,
            action: .leanBack,
            duration: rules.reactionDuration,
            returnTo: .attending
        )
        currentState = AvatarState(
            kind: .reacting(reaction),
            enteredAt: now,
            baseEmotion: currentState.baseEmotion,
            cooldowns: currentState.cooldowns,
            scheduled: currentState.scheduled,
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
        activeReactionKey = nil
        setPerceptionAction(.leanBack)
        distanceHistory.removeAll()
        approachCooldownUntil = now + rules.cooldown
    }

    private func checkReactingExpiration(at now: TimeInterval) {
        guard case .reacting(let reaction) = currentState.kind else { return }
        guard !reaction.holdsUntilEnded else { return }
        let durationSec = Self.durationSeconds(reaction.duration)
        guard now - currentState.enteredAt + 1e-9 >= durationSec else { return }

        activeReactionKey = nil
        if reaction.isCue {
            activeAudioLevel = nil
        }
        if case .attending = reaction.returnTo,
           let lastSeen = currentState.lastFaceSeenAt,
           now - lastSeen + 1e-9 >= rules.idleAfterFaceLost {
            transitionToIdleWithLookAround(at: now)
        } else {
            if case .idle = reaction.returnTo {
                hasActiveFaceSession = false
            }
            currentState = AvatarState(
                kind: reaction.returnTo,
                enteredAt: now,
                baseEmotion: currentState.baseEmotion,
                cooldowns: currentState.cooldowns,
                scheduled: currentState.scheduled,
                lastFaceSeenAt: currentState.lastFaceSeenAt,
                heldCue: storedCue?.cue
            )
        }
    }

    private func evaluateFaceTrackingGaze(
        for pos: SIMD3<Float>,
        at evalTime: TimeInterval
    ) -> (pitch: Float, yaw: Float, eye: SIMD2<Float>) {
        let dist = max(abs(pos.z), 0.15)
        let rawYaw = atan2(pos.x, dist)
        let rawPitch = -atan2(pos.y, dist)
        let maxAngle = Self.maxHeadAngleRadians
        let maxUpPitch: Float = 6 * .pi / 180
        let maxDownPitch: Float = 12 * .pi / 180
        let eyeRefAngle: Float = 10 * .pi / 180

        // 人脸暂时丢失（尚未满 3s 回 Idle）时，0.5s~1.5s 内平滑回中，避免切 Idle 触发 lookAround 时头角突跳闪烁
        let lostFade: Float
        if !wasFaceTracked, let lastSeen = currentState.lastFaceSeenAt {
            let lostDuration = evalTime - lastSeen
            let progress = Self.clamp((lostDuration - 0.5) / 1.0, 0.0, 1.0)
            lostFade = Float(1.0 - progress * progress * (3.0 - 2.0 * progress))
        } else {
            lostFade = 1.0
        }

        let yaw = Self.clamp(rawYaw * 3.2, -maxAngle, maxAngle) * lostFade
        let pitch = Self.clamp(rawPitch * 0.8, -maxUpPitch, maxDownPitch) * lostFade
        let eye = SIMD2<Float>(
            Self.clamp(rawYaw / eyeRefAngle, -1, 1) * lostFade,
            Self.clamp(atan2(pos.y, dist) / eyeRefAngle, -1, 1) * lostFade
        )
        return (pitch: pitch, yaw: yaw, eye: eye)
    }

    /// 011 等待谱曲动态思考循环：首段 2.4s 播手托下巴动作，随后平滑切入自然构思循环（微晃、换边歪头、偶回看用户），避免抬头僵直。
    private func evaluateComposingPonder(
        at evalTime: TimeInterval
    ) -> (headPitch: Float, headYaw: Float, headRoll: Float, eye: SIMD2<Float>, body: SIMD3<Float>) {
        let elapsed = max(0, evalTime - currentState.enteredAt)
        if elapsed < Self.composingInitialClipDuration {
            return (
                headPitch: Self.thinkingHeadPitchRadians,
                headYaw: Self.thinkingHeadYawRadians,
                headRoll: Self.thinkingHeadRollRadians,
                eye: Self.thinkingEyeTarget,
                body: .zero
            )
        }

        let ponderElapsed = elapsed - Self.composingInitialClipDuration
        let rawRamp = Float(Self.clamp(ponderElapsed / Self.composingPonderRampDuration, 0, 1))
        let ramp = rawRamp * rawRamp * (3 - 2 * rawRamp)

        let deg: Float = .pi / 180
        let omega = Float(2.0 * .pi / Self.composingPonderPeriod)
        let t = Float(ponderElapsed)

        // 自然平视略微低回的思考节律，不再长时间卡在上扬角度
        let dynamicPitch = (-0.5 + 2.2 * sin(t * omega)) * deg
        let dynamicYaw = (5.2 * sin(t * omega + 0.6)) * deg
        let dynamicRoll = (6.2 * cos(t * omega)) * deg
        let dynamicEye = SIMD2<Float>(
            0.28 * sin(t * omega + 0.9),
            0.12 + 0.16 * cos(t * omega * 1.33)
        )

        var headPitch = Self.thinkingHeadPitchRadians + (dynamicPitch - Self.thinkingHeadPitchRadians) * ramp
        var headYaw = Self.thinkingHeadYawRadians + (dynamicYaw - Self.thinkingHeadYawRadians) * ramp
        var headRoll = Self.thinkingHeadRollRadians + (dynamicRoll - Self.thinkingHeadRollRadians) * ramp
        var eye = Self.thinkingEyeTarget + (dynamicEye - Self.thinkingEyeTarget) * ramp

        // 每个周期尾段（0.72...0.92）温和回看用户一眼，再回到构思状态
        let cyclePhase = (ponderElapsed / Self.composingPonderPeriod).truncatingRemainder(dividingBy: 1.0)
        if cyclePhase >= 0.72 && cyclePhase <= 0.92, let pos = latestFacePosition {
            let u = Float((cyclePhase - 0.72) / 0.20)
            let glance = sin(u * .pi) * 0.65 * ramp
            let tracked = evaluateFaceTrackingGaze(for: pos, at: evalTime)
            headPitch = headPitch + (tracked.pitch - headPitch) * glance
            headYaw = headYaw + (tracked.yaw - headYaw) * glance
            headRoll *= (1 - 0.55 * glance)
            eye = eye + (tracked.eye - eye) * glance
        }

        let body = SIMD3<Float>(
            (0.6 * sin(t * omega * 1.33)) * deg,
            (1.4 * sin(t * omega + 0.4)) * deg,
            (1.8 * cos(t * omega)) * deg
        ) * ramp

        return (headPitch: headPitch, headYaw: headYaw, headRoll: headRoll, eye: eye, body: body)
    }

    /// 011 唱歌期自然律动：上身随曲风节奏轻晃，头部反向补偿保持“身动眼稳”并叠加微点拍，高音能量帧轻抬眉眼。
    private func evaluateSingingGroove(
        emotion: EmotionTag,
        at evalTime: TimeInterval
    ) -> (
        body: SIMD3<Float>,
        headPitchOffset: Float,
        headYawOffset: Float,
        headRollOffset: Float,
        cheekSquintBoost: Float,
        browInnerUpBoost: Float
    ) {
        let anchor = singingStartedAt ?? currentState.enteredAt
        let elapsed = max(0, evalTime - anchor)
        let rawRamp = Float(Self.clamp(elapsed / Self.singingRampInDuration, 0, 1))
        let ramp = rawRamp * rawRamp * (3 - 2 * rawRamp)

        let deg: Float = .pi / 180
        let swayFreq: Float
        let maxRoll: Float
        let maxYaw: Float
        let maxPitch: Float
        let beatNodAmp: Float
        switch emotion {
        case .happy, .playful, .surprised:
            swayFreq = 0.55
            maxRoll = 4.2 * deg
            maxYaw = 3.2 * deg
            maxPitch = 1.6 * deg
            beatNodAmp = 2.4 * deg
        case .gentle, .concerned, .sad:
            swayFreq = 0.36
            maxRoll = 3.0 * deg
            maxYaw = 2.2 * deg
            maxPitch = 1.2 * deg
            beatNodAmp = 1.6 * deg
        case .neutral, .shy:
            swayFreq = 0.44
            maxRoll = 3.5 * deg
            maxYaw = 2.6 * deg
            maxPitch = 1.4 * deg
            beatNodAmp = 1.9 * deg
        }

        let vocalLevel = Self.clamp(activeAudioLevel ?? 0, 0, 1)
        let energyScale = (0.55 + 0.45 * vocalLevel) * ramp
        let phase = Float(elapsed) * 2.0 * .pi * swayFreq

        let bodyRoll = sin(phase) * maxRoll * energyScale
        let bodyYaw = sin(phase - 0.35) * maxYaw * energyScale
        let bodyPitch = (0.5 - 0.5 * cos(phase * 2.0)) * maxPitch * energyScale
        let body = SIMD3<Float>(bodyPitch, bodyYaw, bodyRoll)

        // 身动眼稳：头部对上身转动做部分反向补偿，同时叠加 2 倍频轻点拍与滞后小歪头
        let beatNod = sin(phase * 2.0 - 0.25) * beatNodAmp * energyScale
        let headPitchOffset = -bodyPitch * 0.45 + beatNod
        let headYawOffset = -bodyYaw * 0.65
        let headRollOffset = -bodyRoll * 0.40 + sin(phase - 0.45) * (1.8 * deg * energyScale)

        // 高音量唱段增加轻微笑肌与眉峰呼应，不触碰任何嘴部形态键
        let vocalBoost = Self.clamp((vocalLevel - 0.25) / 0.75, 0, 1) * ramp
        let cheekSquintBoost = 0.12 * vocalBoost
        let browInnerUpBoost = 0.10 * vocalBoost

        return (
            body: body,
            headPitchOffset: headPitchOffset,
            headYawOffset: headYawOffset,
            headRollOffset: headRollOffset,
            cheekSquintBoost: cheekSquintBoost,
            browInnerUpBoost: browInnerUpBoost
        )
    }

    private func evaluateIdleWander(at time: TimeInterval) -> (pitch: Float, yaw: Float, eye: SIMD2<Float>) {
        if nextWanderAt == nil {
            wanderStartedAt = time
            nextWanderAt = time + Self.lerp(2.5, 5.0, unitRandom())
        } else if let due = nextWanderAt, time >= due {
            let current = currentWanderSample(at: time)
            wanderStartPitch = current.pitch
            wanderStartYaw = current.yaw
            wanderStartEye = current.eye

            let maxYaw: Float = 4 * .pi / 180
            let maxPitch: Float = 3 * .pi / 180
            wanderTargetYaw = Float(Self.lerp(Double(-maxYaw), Double(maxYaw), unitRandom()))
            wanderTargetPitch = Float(Self.lerp(Double(-maxPitch), Double(maxPitch), unitRandom()))
            wanderTargetEye = SIMD2<Float>(
                Float(Self.lerp(-0.45, 0.45, unitRandom())),
                Float(Self.lerp(-0.35, 0.35, unitRandom()))
            )
            wanderStartedAt = time
            nextWanderAt = time + Self.lerp(2.5, 5.0, unitRandom())
        }
        return currentWanderSample(at: time)
    }

    private func currentWanderSample(at time: TimeInterval) -> (pitch: Float, yaw: Float, eye: SIMD2<Float>) {
        guard let started = wanderStartedAt else {
            return (0, 0, .zero)
        }
        let t = Float(Self.clamp((time - started) / wanderTransitionDuration, 0, 1))
        let s = t * t * (3 - 2 * t)
        let pitch = wanderStartPitch + (wanderTargetPitch - wanderStartPitch) * s
        let yaw = wanderStartYaw + (wanderTargetYaw - wanderStartYaw) * s
        let eye = wanderStartEye + (wanderTargetEye - wanderStartEye) * s
        return (pitch, yaw, eye)
    }

    private func unitRandom() -> Double {
        let value = random()
        guard value.isFinite else { return 0.5 }
        return min(max(value, 0), 1)
    }

    private func handleGestureTrigger(_ gesture: GestureEvent, at now: TimeInterval) {
        if gesture.kind == .shush { return }
        if isCueActive || isMutedPostureActive { return }
        guard let (key, emotion, action) = Self.gestureMapping(for: gesture.kind) else { return }

        // S-5：Speaking 期间不被打断，仅在非冷却时叠加轻量微表情（<= 0.3）
        if case .speaking = currentState.kind {
            let inCooldown = currentState.cooldowns[key].map { now < $0 } ?? false
            if !inCooldown {
                speakingOverlay = SpeakingOverlay(
                    emotion: emotion,
                    startedAt: now,
                    duration: Self.durationSeconds(rules.reactionDuration)
                )
                var cooldowns = currentState.cooldowns
                cooldowns[key] = now + rules.cooldown
                currentState = AvatarState(
                    kind: currentState.kind,
                    enteredAt: currentState.enteredAt,
                    baseEmotion: currentState.baseEmotion,
                    cooldowns: cooldowns,
                    scheduled: currentState.scheduled,
                    lastFaceSeenAt: currentState.lastFaceSeenAt,
                    heldCue: storedCue?.cue
                )
            }
            return
        }

        // S-2 + 决策 2A：冷却期内绝不进入 .reacting、不发动作，仅激活柔和底色增强
        if let until = currentState.cooldowns[key], now < until {
            cooldownBoost = CooldownBoost(
                emotion: emotion,
                startedAt: now,
                duration: Self.durationSeconds(rules.reactionDuration)
            )
            return
        }

        // 立即进入 .reacting（0 ms 延迟），旧反应推入 fadingLayers 平滑淡出
        snapshotCurrentReactingIfNeeded(at: now)
        poutOverlay = nil

        let returnTo = Self.underlyingStateKind(of: currentState.kind)
        let reaction = Reaction(
            expression: emotion,
            action: action,
            duration: rules.reactionDuration,
            returnTo: returnTo
        )
        var cooldowns = currentState.cooldowns
        cooldowns[key] = now + rules.cooldown

        currentState = AvatarState(
            kind: .reacting(reaction),
            enteredAt: now,
            baseEmotion: currentState.baseEmotion,
            cooldowns: cooldowns,
            scheduled: currentState.scheduled,
            lastFaceSeenAt: currentState.lastFaceSeenAt,
            heldCue: storedCue?.cue
        )
        activeReactionKey = key
        setPerceptionAction(action)
    }

    private func snapshotCurrentReactingIfNeeded(at evalTime: TimeInterval) {
        if case .reacting(let prev) = currentState.kind,
           let prevPreset = presets[prev.expression] {
            let prevFactor = Self.reactionFactor(
                for: prev,
                elapsed: evalTime - currentState.enteredAt,
                preset: prevPreset
            )
            let fadeOut = Self.durationSeconds(prevPreset.blendOut)
            if prevFactor > 0, fadeOut > 0 {
                var snapshot: [String: Float] = [:]
                for (name, val) in prevPreset.weights {
                    snapshot[name] = val * prevFactor
                }
                fadingLayers.append(FadingLayer(
                    weights: snapshot,
                    startedAt: evalTime,
                    fadeOutDuration: fadeOut
                ))
            }
        }
    }

    private func snapshotCurrentSpeakingIfNeeded(at evalTime: TimeInterval) {
        if case .speaking(let prevEmotion) = currentState.kind,
           let prevPreset = presets[prevEmotion] {
            let prevFactor = Self.speakingFactor(
                elapsed: evalTime - currentState.enteredAt,
                preset: prevPreset
            )
            let fadeOut = Self.durationSeconds(prevPreset.blendOut)
            if prevFactor > 0, fadeOut > 0 {
                var snapshot: [String: Float] = [:]
                for (name, val) in prevPreset.weights {
                    // 说话/唱歌结束后保留眉眼与微笑淡出，但不把 jawOpen / mouthFunnel 带入淡出层，避免下巴持续张开
                    guard name != "jawOpen", name != "mouthFunnel" else { continue }
                    snapshot[name] = val * prevFactor
                }
                if !snapshot.isEmpty {
                    fadingLayers.append(FadingLayer(
                        weights: snapshot,
                        startedAt: evalTime,
                        fadeOutDuration: fadeOut
                    ))
                }
            }
        }
    }

    private func currentEventTime() -> TimeInterval {
        let now = clock.now.timeIntervalSinceReferenceDate
        if now.isFinite {
            return now
        }
        return lastEvaluatedTime ?? currentState.enteredAt
    }

    private func hasFacePresent(at now: TimeInterval) -> Bool {
        if wasFaceTracked { return true }
        guard hasActiveFaceSession, let lastSeen = currentState.lastFaceSeenAt else { return false }
        return now - lastSeen + 1e-9 < rules.idleAfterFaceLost
    }

    private var isCueActive: Bool {
        if case .reacting(let reaction) = currentState.kind {
            return reaction.isCue
        }
        return false
    }

    private var isThinkingCueActive: Bool {
        if case .reacting(let reaction) = currentState.kind {
            return reaction.isCue && reaction.holdsUntilEnded && reaction.action == .thinking
        }
        return false
    }

    private func setAssistantAction(_ action: ActionTag) {
        pendingAction = .play(action)
        pendingActionIsAssistant = true
    }

    private func setPerceptionAction(_ action: ActionTag) {
        guard !pendingActionIsAssistant else { return }
        pendingAction = .play(action)
    }

    private func clearPendingThinkingActionIfNeeded() {
        if !pendingActionIsAssistant, pendingAction == .play(.thinking) {
            pendingAction = nil
        }
    }

    private static func isMouthOrJawBlendShape(_ name: String) -> Bool {
        name.hasPrefix("mouth") || name.hasPrefix("jaw") || name == "tongueOut"
    }

    private static func isConversationState(_ kind: AvatarStateKind) -> Bool {
        switch kind {
        case .listening, .thinking, .speaking:
            return true
        case .idle, .attending, .reacting:
            return false
        }
    }

    private static func baseEmotion(for userEmotion: UserEmotion) -> EmotionTag {
        switch userEmotion {
        case .happy:
            return .happy
        case .calm:
            return .neutral
        case .sad, .tired, .anxious, .angry:
            return .concerned
        }
    }

    private static func reactionFactor(
        for reaction: Reaction,
        elapsed: TimeInterval,
        preset: ExpressionPreset
    ) -> Float {
        if reaction.holdsUntilEnded {
            guard elapsed >= 0 else { return 0 }
            let blendIn = Self.durationSeconds(preset.blendIn)
            if blendIn > 0 {
                return Float(Self.clamp(elapsed / blendIn, 0, 1))
            }
            return 1.0
        }
        return Self.envelope(
            elapsed: elapsed,
            duration: Self.durationSeconds(reaction.duration),
            blendIn: Self.durationSeconds(preset.blendIn),
            blendOut: Self.durationSeconds(preset.blendOut)
        )
    }

    private static func speakingFactor(
        elapsed: TimeInterval,
        preset: ExpressionPreset
    ) -> Float {
        guard elapsed >= 0 else { return 0 }
        let blendIn = Self.durationSeconds(preset.blendIn)
        if blendIn > 0 {
            return Float(Self.clamp(elapsed / blendIn, 0, 1))
        }
        return 1.0
    }

    private static func gestureMapping(for kind: GestureKind) -> (ReactionKey, EmotionTag, ActionTag)? {
        switch kind {
        case .wave: (.wave, .happy, .wave)
        case .heart: (.heart, .shy, .heart)
        case .thumbsUp: (.thumbsUp, .happy, .nod)
        case .shush: nil
        }
    }

    private static func reactionMapping(for expr: UserExpression) -> (ReactionKey, EmotionTag) {
        switch expr {
        case .smiling: (.smile, .happy)
        case .frowning: (.frown, .concerned)
        case .surprised: (.surprise, .surprised)
        }
    }

    private static func underlyingStateKind(of kind: AvatarStateKind) -> AvatarStateKind {
        var cursor = kind
        while case .reacting(let reaction) = cursor {
            cursor = reaction.returnTo
        }
        return cursor
    }

    private static func durationSeconds(_ duration: Duration) -> TimeInterval {
        let c = duration.components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T {
        min(max(value, lower), upper)
    }
}
