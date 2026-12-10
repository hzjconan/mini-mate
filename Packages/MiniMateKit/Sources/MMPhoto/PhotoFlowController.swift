import Foundation
import MMCore
import MMPerception

/// 语音拍照流程纯逻辑状态机（contracts/photo-flow.md PF-1–PF-14）。
/// 不做任何 I/O，不读系统时钟，所有时间均由调用方传入 `now`。
public struct PhotoFlowController: Sendable {
    public private(set) var state: PhotoFlowState = .idle
    public private(set) var context = ControllerContext()
    public let script: CountdownScript

    private var isFacePresent: Bool = false
    private var isConfirmActive: Bool = false
    private var isCountdownKeywordActive: Bool = false
    private var isMouthSpeaking: Bool = false
    private var hasActiveAvatarCue: Bool = false
    private var isPreviewVisible: Bool = false
    private var attempt: PhotoAttemptTracker?

    public init(script: CountdownScript = .default) {
        self.script = script
    }

    /// 处理一个输入，返回需要按顺序执行的副作用。
    public mutating func handle(_ input: PhotoFlowInput, now: TimeInterval) -> [PhotoFlowEffect] {
        updateContext(for: input, now: now)

        // 除 idle / saving / presenting 外，静音或中断立即安全收尾（PF-6）
        switch input {
        case .muted:
            if shouldAbortOnControlInterruption {
                return finish(outcome: .cancelled(.muted), releaseBefore: .infinity)
            }
            return []
        case .interrupted:
            if shouldAbortOnControlInterruption {
                return finish(outcome: .cancelled(.interrupted), releaseBefore: .infinity)
            }
            return []
        default:
            break
        }

        switch state {
        case .idle:
            return handleIdle(input, now: now)
        case .awaitingReplyEnd(let deadline):
            return handleAwaitingReplyEnd(input, deadline: deadline, now: now)
        case .checkingPermission:
            return handleCheckingPermission(input, now: now)
        case .waitingForFace(let deadline, let confirmed):
            return handleWaitingForFace(input, deadline: deadline, confirmed: confirmed, now: now)
        case .awaitingReady(let confirm):
            return handleAwaitingReady(input, confirm: confirm, now: now)
        case .countingDown(let beat, let beatStartedAt, let audioDone):
            return handleCountingDown(
                input,
                beat: beat,
                beatStartedAt: beatStartedAt,
                audioDone: audioDone,
                now: now
            )
        case .cheese:
            return handleCheese(input, now: now)
        case .capturing:
            return handleCapturing(input, now: now)
        case .saving:
            return handleSaving(input, now: now)
        case .presenting(let until):
            return handlePresenting(input, until: until, now: now)
        }
    }

    // MARK: - Context Update

    private mutating func updateContext(for input: PhotoFlowInput, now: TimeInterval) {
        switch input {
        case .userSpeechStarted:
            context.isUserSpeaking = true
            context.userSpeechStartedAt = now
            context.userSpeechEndedAt = nil
        case .userSpeechEnded:
            context.isUserSpeaking = false
            context.userSpeechEndedAt = now
        case .assistantSpeechStarted:
            context.isAssistantSpeaking = true
        case .assistantSpeechEnded:
            context.isAssistantSpeaking = false
        case .facePresence(let present):
            isFacePresent = present
            if present {
                context.faceAbsentSince = nil
            } else if context.faceAbsentSince == nil {
                context.faceAbsentSince = now
            }
        case .mouthActivity(let isSpeaking):
            guard isConfirmActive else { break }
            if isSpeaking {
                isMouthSpeaking = true
                context.lastMouthSpeakingAt = now
            } else {
                if isMouthSpeaking {
                    context.lastMouthSpeakingAt = now
                }
                isMouthSpeaking = false
            }
        default:
            break
        }
    }

    private var shouldAbortOnControlInterruption: Bool {
        switch state {
        case .idle, .saving, .presenting:
            return false
        case .awaitingReplyEnd, .checkingPermission, .waitingForFace, .awaitingReady, .countingDown, .cheese, .capturing:
            return true
        }
    }

    // MARK: - State Handlers

    private mutating func handleIdle(_ input: PhotoFlowInput, now: TimeInterval) -> [PhotoFlowEffect] {
        guard case .command(.photo) = input else { return [] }
        attempt = PhotoAttemptTracker(startedAt: now)
        state = .awaitingReplyEnd(deadline: now + script.replyEndTimeout)
        return []
    }

    private mutating func handleAwaitingReplyEnd(
        _ input: PhotoFlowInput,
        deadline: TimeInterval,
        now: TimeInterval
    ) -> [PhotoFlowEffect] {
        switch input {
        case .assistantSpeechEnded:
            if !context.isUserSpeaking {
                attempt?.markPermissionRequested(at: now)
                state = .checkingPermission
                return [.requestPermission]
            } else {
                // E-2：应答被用户插话打断，重置超时等待新一轮回应结束
                state = .awaitingReplyEnd(deadline: now + script.replyEndTimeout)
                return []
            }
        case .command(.photoCancel):
            return finish(outcome: .cancelled(.userCancelled))
        case .tick where now > deadline:
            return finish(outcome: .cancelled(.replyTimeout), finalPhrase: .giveUp)
        default:
            return []
        }
    }

    private mutating func handleCheckingPermission(
        _ input: PhotoFlowInput,
        now: TimeInterval
    ) -> [PhotoFlowEffect] {
        switch input {
        case .permission(.authorized):
            attempt?.markPermissionResolved(at: now)
            var effects: [PhotoFlowEffect] = []
            isPreviewVisible = true
            effects.append(.showPreview(true))
            if isFacePresent {
                var confirm = ConfirmState(asks: 0, enteredAt: now)
                attempt?.markConfirmEntered(at: now)
                effects.append(contentsOf: enterConfirmIfNeeded())
                effects.append(contentsOf: askOnce(confirm: &confirm))
                state = .awaitingReady(confirm)
            } else {
                attempt?.markFaceWaitStarted(at: now)
                state = .waitingForFace(deadline: now + script.faceWaitTimeout, confirmed: false)
                effects.append(.playPhrase(.whereAreYou, interruptible: true))
                effects.append(.showPrompt("你在哪呀？"))
                effects.append(emitAvatarCue(script.askCue))
            }
            return effects

        case .permission(.denied):
            attempt?.markPermissionResolved(at: now)
            return finish(
                outcome: .cancelled(.permissionDenied),
                finalPhrase: .noPermission,
                showSettingsButton: true
            )

        case .command(.photoCancel):
            return finish(outcome: .cancelled(.userCancelled))

        default:
            return []
        }
    }

    private mutating func handleWaitingForFace(
        _ input: PhotoFlowInput,
        deadline: TimeInterval,
        confirmed: Bool,
        now: TimeInterval
    ) -> [PhotoFlowEffect] {
        switch input {
        case .facePresence(true):
            attempt?.markFaceFound(at: now)
            if confirmed {
                return startCountdown(now: now)
            } else {
                var confirm = ConfirmState(asks: 0, enteredAt: now)
                attempt?.markConfirmEntered(at: now)
                var effects = enterConfirmIfNeeded()
                effects.append(contentsOf: askOnce(confirm: &confirm))
                state = .awaitingReady(confirm)
                return effects
            }

        case .command(.photoCancel):
            return finish(outcome: .cancelled(.userCancelled))

        case .tick where now > deadline:
            return finish(outcome: .cancelled(.faceTimeout), finalPhrase: .giveUp)

        default:
            return []
        }
    }

    private mutating func handleAwaitingReady(
        _ input: PhotoFlowInput,
        confirm initialConfirm: ConfirmState,
        now: TimeInterval
    ) -> [PhotoFlowEffect] {
        var confirm = initialConfirm

        switch input {
        case .phraseFinished(.askReady):
            if !context.isUserSpeaking && !context.isAssistantSpeaking {
                confirm.nextAskAt = now + script.reaskInterval
                confirm.currentTurnHadUserSpeech = false
                confirm.currentTurnHadMouthActivity = false
                confirm.currentTurnHadFaceDuringSpeech = false
                state = .awaitingReady(confirm)
            }
            return []

        case .userSpeechStarted:
            confirm.nextAskAt = nil
            confirm.replyDeadline = nil
            confirm.readyPending = false
            confirm.currentTurnHadUserSpeech = true
            confirm.currentTurnHadFaceDuringSpeech = isFacePresent
            let mouthRecentlyActive = context.lastMouthSpeakingAt.map {
                $0 >= now - script.preSpeechMouthWindow
            } ?? false
            confirm.currentTurnHadMouthActivity = isMouthSpeaking || mouthRecentlyActive
            state = .awaitingReady(confirm)
            return [.stopPhrase]

        case .facePresence(true):
            if context.isUserSpeaking {
                confirm.currentTurnHadFaceDuringSpeech = true
                state = .awaitingReady(confirm)
            }
            return []

        case .mouthActivity(true):
            let withinPostSpeechGrace = context.userSpeechEndedAt.map {
                now - $0 <= script.preSpeechMouthWindow
            } ?? false
            if context.isUserSpeaking || (confirm.currentTurnHadUserSpeech && withinPostSpeechGrace) {
                confirm.currentTurnHadMouthActivity = true
                state = .awaitingReady(confirm)
            }
            return []

        case .userSpeechEnded:
            confirm.replyDeadline = now + script.replyWaitTimeout
            state = .awaitingReady(confirm)
            return []

        case .assistantSpeechStarted:
            confirm.nextAskAt = nil
            confirm.replyDeadline = nil
            state = .awaitingReady(confirm)
            return []

        case .command(.photoReady), .command(.photo):
            // C5：若本轮说话期间画面内有人脸，防环境杂音/电视人声误触发确认倒数，收音轮次须伴随镜头内嘴部说话动作；
            // 若本轮说话期间全程无人脸，放行（无人时进 waitingForFace(confirmed: true) 等 10s 自动放弃；
            // 若说完后回到画面则直接倒数，避免命令延迟导致离画确认被误吞或画面内杂音因低头绕过守卫）。
            if script.requireMouthForReadyConfirm,
               confirm.currentTurnHadFaceDuringSpeech,
               confirm.currentTurnHadUserSpeech,
               !confirm.currentTurnHadMouthActivity
            {
                attempt?.ambientVoiceIgnored += 1
                return []
            }
            confirm.readyPending = true
            state = .awaitingReady(confirm)
            return []

        case .command(.photoCancel):
            return finish(outcome: .cancelled(.userCancelled))

        case .assistantSpeechEnded:
            if context.isUserSpeaking {
                // PF-4：被插话打断的旧一轮结束，不作为结论
                return []
            }
            if confirm.readyPending {
                if isFacePresent {
                    attempt?.markReadyConfirmed(at: now)
                    return startCountdown(now: now)
                } else {
                    attempt?.markReadyConfirmed(at: now)
                    attempt?.markFaceWaitStarted(at: now)
                    state = .waitingForFace(deadline: now + script.faceWaitTimeout, confirmed: true)
                    var effects = leaveConfirmIfNeeded()
                    effects.append(.playPhrase(.whereAreYou, interruptible: true))
                    effects.append(.showPrompt("你在哪呀？"))
                    effects.append(emitAvatarCue(script.askCue))
                    return effects
                }
            } else {
                confirm.nextAskAt = now + script.reaskInterval
                confirm.replyDeadline = nil
                confirm.currentTurnHadUserSpeech = false
                confirm.currentTurnHadMouthActivity = false
                confirm.currentTurnHadFaceDuringSpeech = false
                state = .awaitingReady(confirm)
                return []
            }

        case .tick:
            if let deadline = confirm.replyDeadline, now >= deadline, !context.isAssistantSpeaking {
                confirm.nextAskAt = now + script.reaskInterval
                confirm.replyDeadline = nil
                state = .awaitingReady(confirm)
            }
            if let nextAsk = confirm.nextAskAt, now >= nextAsk {
                if confirm.asks < script.maxAsks {
                    let effects = askOnce(confirm: &confirm)
                    state = .awaitingReady(confirm)
                    return effects
                } else {
                    return finish(outcome: .cancelled(.readyTimeout), finalPhrase: .giveUp)
                }
            }
            return []

        default:
            return []
        }
    }

    private mutating func handleCountingDown(
        _ input: PhotoFlowInput,
        beat: CountdownBeat,
        beatStartedAt: TimeInterval,
        audioDone: Bool,
        now: TimeInterval
    ) -> [PhotoFlowEffect] {
        let beatDuration = (beat == .one) ? script.beatOneInterval : script.beatInterval

        switch input {
        case .phraseFinished(let phrase) where phrase == Self.phrase(for: beat):
            if now - beatStartedAt >= beatDuration {
                return advanceCountdown(from: beat, now: now)
            } else {
                state = .countingDown(beat: beat, beatStartedAt: beatStartedAt, audioDone: true)
                return []
            }

        case .tick:
            if let absentSince = context.faceAbsentSince, now - absentSince > script.faceLostTolerance {
                attempt?.markFaceWaitStarted(at: now)
                state = .waitingForFace(deadline: now + script.faceWaitTimeout, confirmed: false)
                var effects: [PhotoFlowEffect] = [.stopPhrase]
                effects.append(contentsOf: leaveCountdownKeywordIfNeeded())
                if context.repliesHeld {
                    context.repliesHeld = false
                    effects.append(.releaseReplies(discardingTurnsStartedBefore: .infinity))
                }
                effects.append(contentsOf: leaveConfirmIfNeeded())
                effects.append(.playPhrase(.whereAreYou, interruptible: true))
                effects.append(.showPrompt("你在哪呀？"))
                effects.append(emitAvatarCue(script.askCue))
                return effects
            }
            if audioDone && now - beatStartedAt >= beatDuration {
                return advanceCountdown(from: beat, now: now)
            }
            return []

        case .countdownVoiceIntent(let intent):
            // C7–C11：倒数阶段仅响应端侧命中的暂停/取消关键词，并叠加嘴部说话校验防背景电视人声误触。
            let mouthRecentlyActive = context.lastMouthSpeakingAt.map {
                $0 >= now - script.keywordMouthWindow
            } ?? false
            guard isMouthSpeaking || mouthRecentlyActive else {
                attempt?.ambientVoiceIgnored += 1
                return []
            }
            switch intent {
            case .pause:
                return stopCountdown(now: now)
            case .cancel:
                return finish(
                    outcome: .cancelled(.userCancelled),
                    releaseBefore: .infinity
                )
            }

        case .userSpeechEnded:
            let mouthRecentlyActive = context.lastMouthSpeakingAt.map {
                $0 >= now - script.keywordMouthWindow
            } ?? false
            if !isMouthSpeaking && !mouthRecentlyActive {
                attempt?.ambientVoiceIgnored += 1
            }
            return []

        case .command(.photoCancel):
            // 端侧语音识别不可用/未授权时，保留云端取消兜底。
            return finish(
                outcome: .cancelled(.userCancelled),
                releaseBefore: context.userSpeechStartedAt ?? now
            )

        case .command(.photo), .command(.photoReady):
            return []

        default:
            return []
        }
    }

    private mutating func handleCheese(_ input: PhotoFlowInput, now: TimeInterval) -> [PhotoFlowEffect] {
        // PF-5：cheese 阶段对语音、口型、指令、人脸变化都不做反应
        guard case .phraseFinished(.cheese) = input else { return [] }
        attempt?.markCheeseFinished(at: now)
        state = .capturing
        var effects: [PhotoFlowEffect] = [
            .capture,
            .shutterFeedback,
            .showPrompt(nil),
        ]
        effects.append(contentsOf: leaveConfirmIfNeeded())
        return effects
    }

    private mutating func handleCapturing(_ input: PhotoFlowInput, now: TimeInterval) -> [PhotoFlowEffect] {
        switch input {
        case .captured(let photo):
            attempt?.recordCaptured(photo, at: now)
            state = .saving
            var effects: [PhotoFlowEffect] = []
            if isPreviewVisible {
                isPreviewVisible = false
                effects.append(.showPreview(false))
            }
            if context.repliesHeld {
                context.repliesHeld = false
                effects.append(.releaseReplies(discardingTurnsStartedBefore: .infinity))
            }
            effects.append(.composeAndSave(photo))
            return effects

        case .captureFailed:
            return finish(
                outcome: .failed(.captureFailed),
                finalPhrase: .saveFailed,
                releaseBefore: .infinity
            )

        default:
            return []
        }
    }

    private mutating func handleSaving(_ input: PhotoFlowInput, now: TimeInterval) -> [PhotoFlowEffect] {
        switch input {
        case .saved(let result):
            attempt?.recordSaved(result)
            state = .presenting(until: now + script.thumbnailDuration)
            return [
                emitAvatarCue(script.doneCue),
                .showThumbnail(result),
            ]

        case .saveFailed:
            return finish(outcome: .failed(.saveFailed), finalPhrase: .saveFailed)

        default:
            return []
        }
    }

    private mutating func handlePresenting(
        _ input: PhotoFlowInput,
        until: TimeInterval,
        now: TimeInterval
    ) -> [PhotoFlowEffect] {
        switch input {
        case .tick where now > until:
            var effects: [PhotoFlowEffect] = [.hideThumbnail]
            effects.append(contentsOf: finish(outcome: .saved))
            return effects
        default:
            return []
        }
    }

    // MARK: - Composite Helpers (Macro Operations in Contract)

    private mutating func enterConfirmIfNeeded() -> [PhotoFlowEffect] {
        guard !isConfirmActive else { return [] }
        isConfirmActive = true
        return [.mouthDetection(true), .suspendGestures]
    }

    private mutating func leaveConfirmIfNeeded() -> [PhotoFlowEffect] {
        guard isConfirmActive else { return [] }
        isConfirmActive = false
        isMouthSpeaking = false
        context.lastMouthSpeakingAt = nil
        return [.mouthDetection(false), .resumeGestures]
    }

    private mutating func enterCountdownKeywordIfNeeded() -> [PhotoFlowEffect] {
        guard !isCountdownKeywordActive else { return [] }
        isCountdownKeywordActive = true
        return [.countdownKeywordListening(true)]
    }

    private mutating func leaveCountdownKeywordIfNeeded() -> [PhotoFlowEffect] {
        guard isCountdownKeywordActive else { return [] }
        isCountdownKeywordActive = false
        return [.countdownKeywordListening(false)]
    }

    private mutating func emitAvatarCue(_ cue: AvatarCue) -> PhotoFlowEffect {
        hasActiveAvatarCue = true
        return .avatarCue(cue)
    }

    private mutating func askOnce(confirm: inout ConfirmState) -> [PhotoFlowEffect] {
        confirm.asks += 1
        confirm.nextAskAt = nil
        confirm.currentTurnHadUserSpeech = false
        confirm.currentTurnHadMouthActivity = false
        confirm.currentTurnHadFaceDuringSpeech = false
        attempt?.asks += 1
        return [
            .stopPhrase,
            .playPhrase(.askReady, interruptible: true),
            .showPrompt("准备好了吗？"),
            emitAvatarCue(script.askCue),
        ]
    }

    private mutating func startCountdown(now: TimeInterval) -> [PhotoFlowEffect] {
        var effects: [PhotoFlowEffect] = [.stopPhrase]
        effects.append(contentsOf: enterConfirmIfNeeded())
        effects.append(contentsOf: enterCountdownKeywordIfNeeded())
        if !context.repliesHeld {
            context.repliesHeld = true
            effects.append(.holdReplies)
        }
        effects.append(.playPhrase(.beat3, interruptible: false))
        effects.append(.showPrompt("3"))
        if let cue = script.beatCues[.three] {
            effects.append(emitAvatarCue(cue))
        }
        state = .countingDown(beat: .three, beatStartedAt: now, audioDone: false)
        return effects
    }

    private mutating func advanceCountdown(from beat: CountdownBeat, now: TimeInterval) -> [PhotoFlowEffect] {
        switch beat {
        case .three:
            state = .countingDown(beat: .two, beatStartedAt: now, audioDone: false)
            var effects: [PhotoFlowEffect] = [
                .playPhrase(.beat2, interruptible: false),
                .showPrompt("2"),
            ]
            if let cue = script.beatCues[.two] {
                effects.append(emitAvatarCue(cue))
            }
            return effects

        case .two:
            state = .countingDown(beat: .one, beatStartedAt: now, audioDone: false)
            var effects: [PhotoFlowEffect] = [
                .playPhrase(.beat1, interruptible: false),
                .showPrompt("1"),
            ]
            if let cue = script.beatCues[.one] {
                effects.append(emitAvatarCue(cue))
            }
            return effects

        case .one:
            state = .cheese
            var effects = leaveCountdownKeywordIfNeeded()
            effects.append(.playPhrase(.cheese, interruptible: false))
            effects.append(.showPrompt("茄子"))
            if let cue = script.beatCues[.cheese] {
                effects.append(emitAvatarCue(cue))
            }
            return effects

        case .cheese:
            return []
        }
    }

    private mutating func stopCountdown(now: TimeInterval) -> [PhotoFlowEffect] {
        attempt?.recordStop(triggerAt: now, now: now)
        var effects: [PhotoFlowEffect] = [.stopPhrase]
        effects.append(contentsOf: leaveCountdownKeywordIfNeeded())
        if context.repliesHeld {
            context.repliesHeld = false
            effects.append(.releaseReplies(discardingTurnsStartedBefore: context.userSpeechStartedAt ?? now))
        }
        effects.append(.showPrompt("准备好了吗？"))
        effects.append(emitAvatarCue(script.askCue))

        let replyDeadline: TimeInterval? = context.isUserSpeaking ? nil : (now + script.replyWaitTimeout)
        state = .awaitingReady(
            ConfirmState(
                asks: 0,
                nextAskAt: nil,
                replyDeadline: replyDeadline,
                readyPending: false,
                enteredAt: now
            )
        )
        return effects
    }

    private mutating func finish(
        outcome: PhotoAttemptOutcome,
        finalPhrase: PhotoPhrase? = nil,
        showSettingsButton: Bool = false,
        releaseBefore: TimeInterval? = nil
    ) -> [PhotoFlowEffect] {
        var effects: [PhotoFlowEffect] = [.stopPhrase]
        effects.append(contentsOf: leaveCountdownKeywordIfNeeded())
        if isPreviewVisible {
            isPreviewVisible = false
            effects.append(.showPreview(false))
        }
        effects.append(.showPrompt(nil))
        if hasActiveAvatarCue {
            hasActiveAvatarCue = false
            effects.append(.endAvatarCue)
        }
        effects.append(contentsOf: leaveConfirmIfNeeded())
        if context.repliesHeld {
            context.repliesHeld = false
            effects.append(.releaseReplies(discardingTurnsStartedBefore: releaseBefore ?? .infinity))
        }
        if let finalPhrase {
            effects.append(.playPhrase(finalPhrase, interruptible: true))
        }
        if showSettingsButton {
            effects.append(.showSettingsButton)
        }
        let finalized = (attempt ?? PhotoAttemptTracker(startedAt: 0)).finalize(outcome: outcome)
        attempt = nil
        state = .idle
        effects.append(.record(finalized))
        return effects
    }

    private static func phrase(for beat: CountdownBeat) -> PhotoPhrase {
        switch beat {
        case .three: return .beat3
        case .two: return .beat2
        case .one: return .beat1
        case .cheese: return .cheese
        }
    }
}
