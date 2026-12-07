import Foundation
import Testing
import simd
import MMCore
import MMEmotion
import MMAvatar
import MMPerception

private final class ManualClock: MMCore.Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var currentSeconds: TimeInterval

    init(seconds: TimeInterval = 100.0) {
        self.currentSeconds = seconds
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return Date(timeIntervalSinceReferenceDate: currentSeconds)
    }

    func set(_ seconds: TimeInterval) {
        lock.lock()
        currentSeconds = seconds
        lock.unlock()
    }

    func advance(by delta: TimeInterval) {
        lock.lock()
        currentSeconds += delta
        lock.unlock()
    }

    func sleep(for duration: Duration) async throws {}
}

@Suite("ConversationTransition")
struct ConversationTransitionTests {

    private func makeFaceFeature(
        at t: TimeInterval,
        isTracked: Bool = true,
        isLooking: Bool = true,
        position: SIMD3<Float>? = SIMD3<Float>(0, 0, 0.5),
        activeExpression: UserExpression? = nil,
        gesture: GestureEvent? = nil
    ) -> PerceptionFeatures {
        PerceptionFeatures(
            timestamp: t,
            isFaceTracked: isTracked,
            rawBlendShapes: [:],
            signals: FaceSignals(activeExpression: activeExpression),
            facePosition: isTracked ? position : nil,
            isLookingAtScreen: isTracked ? isLooking : false,
            gesture: gesture
        )
    }

    private func enterAttending(
        _ sm: RuleBasedEmotionStateMachine,
        clock: ManualClock,
        at t0: TimeInterval = 100.0
    ) async {
        clock.set(t0)
        await sm.handle(makeFaceFeature(at: t0))
        clock.set(t0 + 0.25)
        await sm.handle(makeFaceFeature(at: t0 + 0.25))
    }

    // MARK: - 主干流程 & S-4

    @Test("全流程主干：Attending → Listening → Thinking → userEmotion → Speaking → assistantEmotion → Attending")
    func fullConversationFlowReturnsToAttendingWhenFacePresent() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 100.0)
        #expect(await sm.state.kind == .attending)

        clock.set(101.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm.state.kind == .listening)

        // S-4：userSpeechEnded 后 0 ms（< 100 ms）进入 Thinking
        clock.set(102.0)
        await sm.handle(ConversationEvent.userSpeechEnded)
        let thinkingState = await sm.state
        #expect(thinkingState.kind == .thinking)
        #expect(abs(thinkingState.enteredAt - 102.0) < 1e-6)

        clock.set(102.1)
        await sm.handle(ConversationEvent.userEmotion(.sad))
        #expect(await sm.state.kind == .thinking)
        #expect(await sm.state.baseEmotion == .concerned)

        clock.set(102.5)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        #expect(await sm.state.kind == .speaking(.concerned))

        clock.set(102.6)
        await sm.handle(ConversationEvent.assistantEmotion(.gentle))
        #expect(await sm.state.kind == .speaking(.gentle))

        clock.set(104.0)
        await sm.handle(ConversationEvent.assistantSpeechEnded)
        #expect(await sm.state.kind == .attending)
    }

    @Test("009：idle 直接收到 assistantSpeechStarted 可进入 speaking（主动发言入口）")
    func idleCanStartAssistantSpeechDirectly() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        #expect(await sm.state.kind == .idle)

        await sm.handle(ConversationEvent.assistantSpeechStarted)
        let kind = await sm.state.kind
        guard case .speaking = kind else {
            Issue.record("预期 idle 直接进入 speaking，实际：\(kind)")
            return
        }
    }

    @Test("009：attending 直接收到 assistantSpeechStarted 可进入 speaking（主动发言入口）")
    func attendingCanStartAssistantSpeechDirectly() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 100.0)
        #expect(await sm.state.kind == .attending)

        clock.set(101.0)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        let kind = await sm.state.kind
        guard case .speaking = kind else {
            Issue.record("预期 attending 直接进入 speaking，实际：\(kind)")
            return
        }
    }

    @Test("无人脸或离屏 >= 3s 时，assistantSpeechEnded 返回 Idle 且不意外触发 lookAround")
    func assistantSpeechEndedReturnsToIdleWhenNoFaceOrFaceLost() async {
        // 1. 从 Idle 开始对话（从未见人脸）
        let clock1 = ManualClock(seconds: 100.0)
        let sm1 = RuleBasedEmotionStateMachine(clock: clock1, random: { 0.5 })
        await sm1.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm1.state.kind == .listening)
        clock1.set(101.0)
        await sm1.handle(ConversationEvent.userSpeechEnded)
        clock1.set(101.2)
        await sm1.handle(ConversationEvent.assistantSpeechStarted)
        clock1.set(102.0)
        await sm1.handle(ConversationEvent.assistantSpeechEnded)
        #expect(await sm1.state.kind == .idle)
        let pose1 = await sm1.pose(at: 102.0)
        #expect(pose1.action == nil)

        // 2. 原本有人脸，在对话期间离屏 >= 3 s
        let clock2 = ManualClock(seconds: 200.0)
        let sm2 = RuleBasedEmotionStateMachine(clock: clock2, random: { 0.5 })
        await enterAttending(sm2, clock: clock2, at: 200.0)
        clock2.set(201.0)
        await sm2.handle(ConversationEvent.userSpeechStarted)
        clock2.set(201.5)
        await sm2.handle(makeFaceFeature(at: 201.5, isTracked: false, isLooking: false))
        clock2.set(202.0)
        await sm2.handle(ConversationEvent.userSpeechEnded)
        clock2.set(202.2)
        await sm2.handle(ConversationEvent.assistantSpeechStarted)
        // lastFaceSeenAt == 200.25，到 205.0 已离屏 4.75 s >= 3 s
        clock2.set(205.0)
        await sm2.handle(ConversationEvent.assistantSpeechEnded)
        #expect(await sm2.state.kind == .idle)
        let pose2 = await sm2.pose(at: 205.0)
        #expect(pose2.action == nil)
    }

    // MARK: - userEmotion 6 映射与 Thinking 姿态/微仰视视线

    @Test("userEmotion 全 6 值映射精确（按 3A：happy→happy, calm→neutral, sad/tired/anxious/angry→concerned）")
    func userEmotionSixMappingsInThinking() async {
        let cases: [(UserEmotion, EmotionTag)] = [
            (.happy, .happy),
            (.calm, .neutral),
            (.sad, .concerned),
            (.tired, .concerned),
            (.anxious, .concerned),
            (.angry, .concerned),
        ]

        for (userEmo, expectedBase) in cases {
            let clock = ManualClock(seconds: 100.0)
            let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
            await sm.handle(ConversationEvent.userSpeechStarted)
            clock.set(101.0)
            await sm.handle(ConversationEvent.userSpeechEnded)
            #expect(await sm.state.kind == .thinking)

            clock.set(101.1)
            await sm.handle(ConversationEvent.userEmotion(userEmo))
            #expect(await sm.state.kind == .thinking)
            #expect(await sm.state.baseEmotion == expectedBase)
        }
    }

    private static let mouthJawTongueKeys: [String] = [
        "jawForward", "jawLeft", "jawOpen", "jawRight",
        "mouthClose", "mouthDimpleLeft", "mouthDimpleRight",
        "mouthFrownLeft", "mouthFrownRight", "mouthFunnel",
        "mouthLeft", "mouthLowerDownLeft", "mouthLowerDownRight",
        "mouthPressLeft", "mouthPressRight", "mouthPucker",
        "mouthRight", "mouthRollLower", "mouthRollUpper",
        "mouthShrugLower", "mouthShrugUpper",
        "mouthSmileLeft", "mouthSmileRight",
        "mouthStretchLeft", "mouthStretchRight",
        "mouthUpperUpLeft", "mouthUpperUpRight",
        "tongueOut",
    ]

    @Test("Thinking 姿态：首帧触发 .play(.thinking)、保持静息 ω 嘴形、保留上半脸共情并确定性微仰歪头")
    func thinkingPoseExpressionAndUpwardGaze() async {
        let clock = ManualClock(seconds: 100.0)
        let idleConfig = IdleMotionLayer.Config(breathAmplitude: 0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 }, idleConfig: idleConfig)

        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(101.0)
        await sm.handle(ConversationEvent.userSpeechEnded)

        let neutralPose = await sm.pose(at: 101.0)
        #expect(neutralPose.action == .play(.thinking))
        let secondPose = await sm.pose(at: 101.05)
        #expect(secondPose.action == nil)

        for key in Self.mouthJawTongueKeys {
            #expect((neutralPose.expressionWeights[key] ?? 0) == 0, "neutral thinking 应保持静息 ω 嘴形，\(key) 必须为 0")
        }
        let gentleEyeSquint = ExpressionPreset.bundledDefaults[.gentle]?.weights["eyeSquintLeft"] ?? 0
        #expect(abs((neutralPose.expressionWeights["eyeSquintLeft"] ?? 0) - gentleEyeSquint * 0.35) < 1e-4)
        // 确定性微仰视 + 微歪头
        #expect(abs(neutralPose.headRotation.x - RuleBasedEmotionStateMachine.thinkingHeadPitchRadians) < 1e-4)
        #expect(abs(neutralPose.headRotation.z - RuleBasedEmotionStateMachine.thinkingHeadRollRadians) < 1e-4)
        #expect(neutralPose.headRotation.x < 0)
        #expect(neutralPose.eyeTarget == RuleBasedEmotionStateMachine.thinkingEyeTarget)
        #expect((neutralPose.expressionWeights["eyeLookUpLeft"] ?? 0) > 0)
        #expect((neutralPose.expressionWeights["eyeLookUpRight"] ?? 0) > 0)

        // 注入 <user:sad> → baseEmotion == .concerned：上半脸保留共情，全部嘴/颌/舌键仍为 0
        clock.set(101.2)
        await sm.handle(ConversationEvent.userEmotion(.sad))
        let sadPose = await sm.pose(at: 101.2)
        for key in Self.mouthJawTongueKeys {
            #expect((sadPose.expressionWeights[key] ?? 0) == 0, "sad thinking 应保持静息 ω 嘴形，\(key) 必须为 0")
        }
        let concernedBrow = ExpressionPreset.bundledDefaults[.concerned]?.weights["browInnerUp"] ?? 0
        #expect((sadPose.expressionWeights["browInnerUp"] ?? 0) >= concernedBrow * 0.65 - 1e-4)
        #expect(abs(sadPose.headRotation.x - RuleBasedEmotionStateMachine.thinkingHeadPitchRadians) < 1e-4)
        #expect(abs(sadPose.headRotation.z - RuleBasedEmotionStateMachine.thinkingHeadRollRadians) < 1e-4)
        #expect(sadPose.eyeTarget == RuleBasedEmotionStateMachine.thinkingEyeTarget)

        // 注入 <user:happy> → baseEmotion == .happy：上半脸保留笑眼，全部嘴/颌/舌键仍为 0
        clock.set(101.4)
        await sm.handle(ConversationEvent.userEmotion(.happy))
        let happyPose = await sm.pose(at: 101.4)
        for key in Self.mouthJawTongueKeys {
            #expect((happyPose.expressionWeights[key] ?? 0) == 0, "happy thinking 应保持静息 ω 嘴形，\(key) 必须为 0")
        }
        #expect((happyPose.expressionWeights["cheekSquintLeft"] ?? 0) > 0)
    }

    @Test("Thinking 期间滤除 fadingLayers 嘴部淡出残影与残留音频口型电平")
    func thinkingStripsFadingMouthLayersAndAudioLevel() async {
        let clock = ManualClock(seconds: 100.0)
        let idleConfig = IdleMotionLayer.Config(breathAmplitude: 0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 }, idleConfig: idleConfig)

        await enterAttending(sm, clock: clock, at: 100.0)
        // 触发 .reacting(.happy) 产生高权重 mouthSmile 与 jawOpen
        clock.set(101.0)
        await sm.handle(ConversationEvent.assistantCue(AvatarCue(emotion: .happy, hold: true)))
        _ = await sm.pose(at: 101.2)

        // 打断进入 Listening（fadingLayers 留存 happy 嘴部权重）并塞入残留音频电平
        clock.set(101.25)
        await sm.handle(ConversationEvent.userSpeechStarted)
        await sm.handle(ConversationEvent.assistantAudioLevel(0.8))

        // 立即进入 Thinking
        clock.set(101.3)
        await sm.handle(ConversationEvent.userSpeechEnded)
        let pose = await sm.pose(at: 101.3)
        #expect(pose.action == .play(.thinking))
        for key in Self.mouthJawTongueKeys {
            #expect((pose.expressionWeights[key] ?? 0) == 0, "fadingLayers 与音频电平不得泄漏到 thinking \(key)")
        }
    }

    @Test("未消费的 .play(.thinking) 在离开 Thinking 时自动清理，但显式 assistantAction 不被覆盖或误清")
    func unconsumedThinkingActionClearedOnExitWithoutAffectingAssistantActions() async {
        // 1. Thinking → assistantSpeechStarted（未调用 pose 消费）
        let clock1 = ManualClock(seconds: 100.0)
        let sm1 = RuleBasedEmotionStateMachine(clock: clock1, random: { 0.5 })
        await sm1.handle(ConversationEvent.userSpeechStarted)
        clock1.set(101.0)
        await sm1.handle(ConversationEvent.userSpeechEnded)
        clock1.set(101.1)
        await sm1.handle(ConversationEvent.assistantSpeechStarted)
        #expect(await sm1.pose(at: 101.1).action == nil)

        // 2. Thinking → userSpeechStarted（未调用 pose 消费）
        let clock2 = ManualClock(seconds: 200.0)
        let sm2 = RuleBasedEmotionStateMachine(clock: clock2, random: { 0.5 })
        await sm2.handle(ConversationEvent.userSpeechStarted)
        clock2.set(201.0)
        await sm2.handle(ConversationEvent.userSpeechEnded)
        clock2.set(201.1)
        await sm2.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm2.pose(at: 201.1).action == nil)

        // 3. Thinking 同帧显式 assistantAction(.wave) 覆盖 .thinking；显式 assistantAction(.thinking) 切状态后不被误清
        let clock3 = ManualClock(seconds: 300.0)
        let sm3 = RuleBasedEmotionStateMachine(clock: clock3, random: { 0.5 })
        await sm3.handle(ConversationEvent.userSpeechStarted)
        clock3.set(301.0)
        await sm3.handle(ConversationEvent.userSpeechEnded)
        await sm3.handle(ConversationEvent.assistantAction(.wave))
        #expect(await sm3.pose(at: 301.0).action == .play(.wave))

        clock3.set(302.0)
        await sm3.handle(ConversationEvent.assistantAction(.thinking))
        clock3.set(302.1)
        await sm3.handle(ConversationEvent.assistantSpeechStarted)
        #expect(await sm3.pose(at: 302.1).action == .play(.thinking))
    }

    // MARK: - 边界转换

    @Test("Listening 直接收 assistantSpeechStarted；非 Speaking 忽略 assistantEmotion；Speaking 情绪切换平滑过渡")
    func listeningDirectToSpeakingAndEmotionTransitions() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })

        // Idle / Attending 收到 assistantEmotion 忽略
        await sm.handle(ConversationEvent.assistantEmotion(.happy))
        #expect(await sm.state.kind == .idle)

        await enterAttending(sm, clock: clock, at: 100.0)
        clock.set(100.5)
        await sm.handle(ConversationEvent.assistantEmotion(.happy))
        #expect(await sm.state.kind == .attending)

        // Listening 直接收 assistantSpeechStarted
        clock.set(101.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(101.2)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        #expect(await sm.state.kind == .speaking(.neutral))

        // Speaking(.happy) 切 Speaking(.sad)：在 t+0.1s 同时存在淡出微笑与淡入撇嘴
        clock.set(101.5)
        await sm.handle(ConversationEvent.assistantEmotion(.happy))
        _ = await sm.pose(at: 101.8) // 充分渐入 happy

        clock.set(102.0)
        await sm.handle(ConversationEvent.assistantEmotion(.sad))
        #expect(await sm.state.kind == .speaking(.sad))

        let transitionPose = await sm.pose(at: 102.1)
        #expect((transitionPose.expressionWeights["mouthSmileLeft"] ?? 0) > 0)
        #expect((transitionPose.expressionWeights["mouthFrownLeft"] ?? 0) > 0)

        // Thinking 收到 assistantEmotion 忽略
        clock.set(103.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(103.5)
        await sm.handle(ConversationEvent.userSpeechEnded)
        clock.set(103.6)
        await sm.handle(ConversationEvent.assistantEmotion(.happy))
        #expect(await sm.state.kind == .thinking)
    }

    // MARK: - 打断清空计划反应 & 003 E-2 乱序保护

    @Test("Listening/Thinking/Speaking 收到 userSpeechStarted 均切 Listening、清空计划反应，且 003 E-2 乱序不误踢")
    func interruptionClearsScheduledAndResistsOutOfOrderSpeechEnded() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 100.0)

        // 排程一个微笑反应（延迟 0.55 s，将在 101.05 到期）
        clock.set(100.5)
        await sm.handle(makeFaceFeature(at: 100.5, activeExpression: .smiling))
        #expect(!(await sm.state.scheduled.isEmpty))

        // 100.7 打断进入 Listening，应清空 scheduled
        clock.set(100.7)
        await sm.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm.state.kind == .listening)
        #expect(await sm.state.scheduled.isEmpty)

        // 到 101.2（已超过原定 101.05）不触发 .reacting
        _ = await sm.pose(at: 101.2)
        #expect(await sm.state.kind == .listening)

        // Thinking -> userSpeechStarted -> Listening
        clock.set(102.0)
        await sm.handle(ConversationEvent.userSpeechEnded)
        #expect(await sm.state.kind == .thinking)
        clock.set(102.2)
        await sm.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm.state.kind == .listening)

        // Speaking -> userSpeechStarted -> 迟到的旧轮 assistantSpeechEnded（003 E-2）
        clock.set(103.0)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        #expect(await sm.state.kind == .speaking(.neutral))

        clock.set(103.5)
        await sm.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm.state.kind == .listening)

        clock.set(103.6)
        await sm.handle(ConversationEvent.assistantSpeechEnded)
        #expect(await sm.state.kind == .listening)
    }

    // MARK: - assistantAction 高优先级动作 & Speaking S-5 保护

    @Test("assistantAction 在任意状态不改 state.kind 且高于同帧感知动作；Speaking 期间 S-5 保护")
    func assistantActionPriorityAndSpeakingProtection() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })

        // Idle 状态
        await sm.handle(ConversationEvent.assistantAction(.spin))
        #expect(await sm.state.kind == .idle)
        #expect(await sm.pose(at: 100.0).action == .play(.spin))

        // Attending 状态 + 同帧感知手势不覆盖 assistantAction
        await enterAttending(sm, clock: clock, at: 101.0)
        clock.set(102.0)
        await sm.handle(ConversationEvent.assistantAction(.spin))
        await sm.handle(makeFaceFeature(
            at: 102.0,
            gesture: GestureEvent(kind: .wave, confidence: 0.9, timestamp: 102.0)
        ))
        // 动作保持 .spin 不被 .wave 覆写
        #expect(await sm.pose(at: 102.0).action == .play(.spin))

        // Reacting 态收到 assistantAction 不改状态且动作高优先级生效
        clock.set(105.0)
        await sm.handle(ConversationEvent.assistantCue(AvatarCue(emotion: .playful, hold: true)))
        let reactingBefore = await sm.state.kind
        await sm.handle(ConversationEvent.assistantAction(.heart))
        #expect(await sm.state.kind == reactingBefore)
        #expect(await sm.pose(at: 105.0).action == .play(.heart))
        await sm.handle(ConversationEvent.assistantCueEnded)

        // Thinking 态收到 assistantAction 不改状态且动作生效
        clock.set(108.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(108.2)
        await sm.handle(ConversationEvent.userSpeechEnded)
        #expect(await sm.state.kind == .thinking)
        await sm.handle(ConversationEvent.assistantAction(.wave))
        #expect(await sm.state.kind == .thinking)
        #expect(await sm.pose(at: 108.2).action == .play(.wave))

        // Speaking(.gentle) 期间：微笑、挥手、快速靠近均不打断
        clock.set(110.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(110.2)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        clock.set(110.3)
        await sm.handle(ConversationEvent.assistantEmotion(.gentle))
        #expect(await sm.state.kind == .speaking(.gentle))

        // Speaking 中发 assistantAction 仍可执行且不改 state
        clock.set(110.5)
        await sm.handle(ConversationEvent.assistantAction(.nod))
        #expect(await sm.state.kind == .speaking(.gentle))
        #expect(await sm.pose(at: 110.5).action == .play(.nod))

        // Speaking 中微笑 / 挥手 / 快速靠近
        clock.set(111.0)
        await sm.handle(makeFaceFeature(
            at: 111.0,
            position: SIMD3<Float>(0, 0, 0.6),
            activeExpression: .smiling
        ))
        clock.set(111.2)
        await sm.handle(makeFaceFeature(
            at: 111.2,
            position: SIMD3<Float>(0, 0, 0.35),
            activeExpression: .smiling,
            gesture: GestureEvent(kind: .wave, confidence: 0.9, timestamp: 111.2)
        ))
        #expect(await sm.state.kind == .speaking(.gentle))
        let speakingPose = await sm.pose(at: 111.5)
        #expect(speakingPose.action == nil)
        // gentle 本身无 cheekSquintLeft，叠加 happy 最多 0.25 * 0.5 <= 0.30
        #expect((speakingPose.expressionWeights["cheekSquintLeft"] ?? 0) <= 0.30 + 1e-4)
    }

    // MARK: - Step 4 口型层

    @Test("Step 4 口型层：覆盖而非 max，0 闭嘴，越界/NaN 满足 S-6，结束后释放")
    func lipSyncOverridesAndReleasesCleanly() async {
        let clock = ManualClock(seconds: 100.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 100.0)

        clock.set(101.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(101.1)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        clock.set(101.2)
        await sm.handle(ConversationEvent.assistantEmotion(.surprised))

        // 充分渐入 surprised（jawOpen == 0.65, eyeWideLeft == 0.90）
        clock.set(102.0)
        await sm.handle(ConversationEvent.assistantAudioLevel(0.5))
        let poseHalf = await sm.pose(at: 102.0)
        // 严格覆盖：0.5 * 0.80 == 0.40（而非 max(0.65, 0.40)）
        #expect(abs((poseHalf.expressionWeights["jawOpen"] ?? -1) - 0.40) < 1e-4)
        #expect(abs((poseHalf.expressionWeights["mouthFunnel"] ?? -1) - 0.175) < 1e-4)
        #expect(abs((poseHalf.expressionWeights["eyeWideLeft"] ?? -1) - 0.90) < 1e-4)

        // Speaking 期间 0.0 保持覆盖闭嘴
        clock.set(102.2)
        await sm.handle(ConversationEvent.assistantAudioLevel(0.0))
        let poseZero = await sm.pose(at: 102.2)
        #expect((poseZero.expressionWeights["jawOpen"] ?? -1) == 0)
        #expect((poseZero.expressionWeights["mouthFunnel"] ?? -1) == 0)

        // 越界与 NaN 满足 S-6 ∈ [0, 1]
        for level: Float in [1.5, -0.2, .nan, .infinity] {
            clock.advance(by: 0.05)
            await sm.handle(ConversationEvent.assistantAudioLevel(level))
            let pose = await sm.pose(at: clock.now.timeIntervalSinceReferenceDate)
            for (_, v) in pose.expressionWeights {
                #expect(v.isFinite)
                #expect(v >= 0 && v <= 1)
            }
        }

        // assistantSpeechEnded 释放覆盖
        clock.set(103.0)
        await sm.handle(ConversationEvent.assistantAudioLevel(0.8))
        clock.set(103.1)
        await sm.handle(ConversationEvent.assistantSpeechEnded)
        let afterPose = await sm.pose(at: 103.5)
        #expect((afterPose.expressionWeights["jawOpen"] ?? 0) == 0)
        #expect((afterPose.expressionWeights["mouthFunnel"] ?? 0) == 0)
    }

    // MARK: - FeedbackLatencyTracker

    @Test("FeedbackLatencyTracker：Listening 武装记录精确时延、非 Listening 忽略、超时/负值/reset 清理")
    func feedbackLatencyTrackerBehavior() {
        var tracker = FeedbackLatencyTracker(timeout: 3.0)

        // 1. Listening 正常武装 + 12 ms 后观测 .thinking
        tracker.observeUserSpeechEnded(previousState: .listening, at: 10.000)
        #expect(tracker.observeAppliedState(.listening, at: 10.005) == nil)
        let sample = tracker.observeAppliedState(.thinking, at: 10.012)
        #expect(sample != nil)
        if let sample {
            #expect(abs(sample - 0.012) < 1e-6)
        }
        // 已解除武装，再次观测返回 nil
        #expect(tracker.observeAppliedState(.thinking, at: 10.020) == nil)

        // 2. 非 Listening（如 Idle / Attending / Speaking / Cue Reacting）不武装
        tracker.observeUserSpeechEnded(previousState: .attending, at: 20.0)
        #expect(tracker.observeAppliedState(.thinking, at: 20.010) == nil)

        let cueReaction = Reaction(expression: .happy, returnTo: .listening, isCue: true, holdsUntilEnded: true)
        tracker.observeUserSpeechEnded(previousState: .reacting(cueReaction), at: 21.0)
        #expect(tracker.observeAppliedState(.thinking, at: 21.010) == nil)

        // 3. 超时 (>= 3.0 s) 返回 nil 并清零
        tracker.observeUserSpeechEnded(previousState: .listening, at: 30.0)
        #expect(tracker.observeAppliedState(.thinking, at: 33.0) == nil)
        #expect(tracker.observeAppliedState(.thinking, at: 30.5) == nil)

        // 4. 负时间返回 nil 并清零
        tracker.observeUserSpeechEnded(previousState: .listening, at: 40.0)
        #expect(tracker.observeAppliedState(.thinking, at: 39.9) == nil)
        #expect(tracker.observeAppliedState(.thinking, at: 40.01) == nil)

        // 5. reset() 清理状态
        tracker.observeUserSpeechEnded(previousState: .listening, at: 50.0)
        tracker.reset()
        #expect(tracker.observeAppliedState(.thinking, at: 50.01) == nil)
    }

    @Test("M2 扩展事件：connectionStateChanged 不改变状态，gateStateChanged(.open/.closed) 不改变状态")
    func connectionAndGateStateEventsDoNotMutateState() async {
        let clock = ManualClock(seconds: 200.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 200.0)

        let beforeAttending = await sm.state
        #expect(beforeAttending.kind == .attending)

        clock.advance(by: 0.1)
        await sm.handle(ConversationEvent.connectionStateChanged(.reconnecting(attempt: 1)))
        await sm.handle(ConversationEvent.gateStateChanged(.closed(threshold: .normal)))

        let afterAttending = await sm.state
        #expect(afterAttending.kind == beforeAttending.kind)
        #expect(afterAttending.baseEmotion == beforeAttending.baseEmotion)

        // Speaking(.happy) 状态下同样无副作用
        clock.advance(by: 0.1)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.advance(by: 0.1)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        clock.advance(by: 0.1)
        await sm.handle(ConversationEvent.assistantEmotion(.happy))

        let beforeSpeaking = await sm.state
        #expect(beforeSpeaking.kind == .speaking(.happy))

        clock.advance(by: 0.1)
        await sm.handle(ConversationEvent.connectionStateChanged(.lost))
        await sm.handle(ConversationEvent.gateStateChanged(.open(threshold: .playback)))

        let afterSpeaking = await sm.state
        #expect(afterSpeaking.kind == beforeSpeaking.kind)
        #expect(afterSpeaking.baseEmotion == beforeSpeaking.baseEmotion)
    }

    // MARK: - 003 US4 被打断内部嘟嘴反馈（pout）

    @Test("US4 1a：打断后叠加于 Listening、衰减冲突嘴型，进入 Thinking 或 Speaking 立即提前退出")
    func bargeIn1aPoutOverlaysListeningAndExitsOnThinkingOrSpeaking() async {
        let clock = ManualClock(seconds: 300.0)
        let idleConfig = IdleMotionLayer.Config(breathAmplitude: 0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 }, idleConfig: idleConfig)
        await enterAttending(sm, clock: clock, at: 300.0)

        // 进入 .speaking(.happy) 并让 happy 表情完全展开
        clock.set(301.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(301.5)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        await sm.handle(ConversationEvent.assistantEmotion(.happy))
        _ = await sm.pose(at: 302.0)

        // 1a 严格事件序：.userSpeechStarted → .assistantSpeechEnded → .assistantSpeechInterrupted(.userBargeIn)
        clock.set(302.1)
        await sm.handle(ConversationEvent.userSpeechStarted)
        await sm.handle(ConversationEvent.assistantSpeechEnded)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.userBargeIn))

        #expect(await sm.state.kind == .listening)
        #expect(await sm.isPouting == true)

        // +0.3 s：pout 完全展开，残余 mouthSmileLeft 被 (1 - poutFactor) 压制
        let poutPose = await sm.pose(at: 302.4)
        #expect((poutPose.expressionWeights["mouthPucker"] ?? 0) >= 0.80)
        #expect((poutPose.expressionWeights["cheekPuff"] ?? 0) >= 0.30)
        #expect((poutPose.expressionWeights["mouthSmileLeft"] ?? 0) < 0.05)

        // +0.6 s 收到 .userSpeechEnded 进入 .thinking，立即提前结束 pout
        clock.set(302.7)
        await sm.handle(ConversationEvent.userSpeechEnded)
        #expect(await sm.state.kind == .thinking)
        #expect(await sm.isPouting == false)
        let thinkingPose = await sm.pose(at: 302.7)
        #expect((thinkingPose.expressionWeights["mouthPucker"] ?? 0) == 0)
        #expect((thinkingPose.expressionWeights["cheekPuff"] ?? 0) == 0)

        // 再测 1a 后直接收到 .assistantSpeechStarted 进入 .speaking，同样立即提前结束 pout
        clock.set(303.0)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        clock.set(303.5)
        await sm.handle(ConversationEvent.userSpeechStarted)
        await sm.handle(ConversationEvent.assistantSpeechEnded)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.userBargeIn))
        #expect(await sm.isPouting == true)

        clock.set(304.1)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        #expect(await sm.isPouting == false)
        let speakingPose = await sm.pose(at: 304.1)
        #expect((speakingPose.expressionWeights["mouthPucker"] ?? 0) == 0)
    }

    @Test("US4 1b：停口令打断在 Attending/Idle 保持满 2.0 s 嘟嘴后自然回退")
    func bargeIn1bPoutHoldsFullDurationInAttendingAndIdle() async {
        // 1. 有人脸 → Attending
        let clock1 = ManualClock(seconds: 400.0)
        let sm1 = RuleBasedEmotionStateMachine(clock: clock1, random: { 0.5 })
        await enterAttending(sm1, clock: clock1, at: 400.0)

        clock1.set(401.0)
        await sm1.handle(ConversationEvent.userSpeechStarted)
        clock1.set(401.2)
        await sm1.handle(ConversationEvent.assistantSpeechStarted)
        await sm1.handle(ConversationEvent.assistantEmotion(.happy))
        _ = await sm1.pose(at: 401.6)

        clock1.set(402.0)
        await sm1.handle(ConversationEvent.assistantSpeechEnded)
        await sm1.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))

        #expect(await sm1.state.kind == .attending)
        #expect(await sm1.isPouting == true)

        let midPose = await sm1.pose(at: 402.5)
        #expect(await sm1.isPouting == true)
        #expect((midPose.expressionWeights["mouthPucker"] ?? 0) >= 0.80)

        let endPose = await sm1.pose(at: 404.05)
        #expect(await sm1.isPouting == false)
        #expect((endPose.expressionWeights["mouthPucker"] ?? 0) == 0)

        // 2. 无人脸 → Idle
        let clock2 = ManualClock(seconds: 500.0)
        let sm2 = RuleBasedEmotionStateMachine(clock: clock2, random: { 0.5 })
        await sm2.handle(ConversationEvent.userSpeechStarted)
        clock2.set(500.5)
        await sm2.handle(ConversationEvent.assistantSpeechStarted)
        clock2.set(501.0)
        await sm2.handle(ConversationEvent.assistantSpeechEnded)
        await sm2.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))

        #expect(await sm2.state.kind == .idle)
        #expect(await sm2.isPouting == true)
        let idleMidPose = await sm2.pose(at: 501.5)
        #expect((idleMidPose.expressionWeights["mouthPucker"] ?? 0) >= 0.80)
        let idleEndPose = await sm2.pose(at: 503.05)
        #expect(await sm2.isPouting == false)
        #expect((idleEndPose.expressionWeights["mouthPucker"] ?? 0) == 0)
    }

    @Test("US4 嘟嘴边界：poutDuration == 0 禁用、updateInternalPreset 热更新夹紧、heldCue 保护")
    func poutDurationZeroPresetUpdateAndCueProtection() async {
        let clock = ManualClock(seconds: 600.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 600.0)

        // 1. poutDuration == 0 禁用
        await sm.updatePoutDuration(0)
        clock.set(601.0)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))
        #expect(await sm.isPouting == false)
        let disabledPose = await sm.pose(at: 601.3)
        #expect((disabledPose.expressionWeights["mouthPucker"] ?? 0) == 0)

        // 2. 恢复时长 + updateInternalPreset 热更新且夹紧 [0, 1]
        await sm.updatePoutDuration(2.0)
        let customPreset = InternalExpressionPreset(
            kind: .pout,
            weights: ["mouthPucker": 1.5, "cheekPuff": -0.2, "browInnerUp": 0.6],
            blendIn: .milliseconds(100),
            blendOut: .milliseconds(100)
        )
        await sm.updateInternalPreset(customPreset)
        clock.set(602.0)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))
        let tunedPose = await sm.pose(at: 602.5)
        #expect((tunedPose.expressionWeights["mouthPucker"] ?? 0) == 1.0)
        #expect((tunedPose.expressionWeights["cheekPuff"] ?? 0) == 0.0)
        #expect(abs((tunedPose.expressionWeights["browInnerUp"] ?? 0) - 0.6) < 1e-4)

        // 运行中把 poutDuration 改为 0 立即清除
        await sm.updatePoutDuration(0)
        #expect(await sm.isPouting == false)

        // 3. heldCue 活跃期间不被 .assistantSpeechInterrupted 覆盖
        await sm.updatePoutDuration(2.0)
        clock.set(603.0)
        await sm.handle(ConversationEvent.assistantCue(AvatarCue(emotion: .playful, hold: true)))
        clock.set(603.1)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))
        #expect(await sm.isPouting == false)
    }

    @Test("US4 1a 纯停口令拦截：Listening 收到 .assistantSpeechInterrupted(.stopPhrase) 平滑退回 Attending/Idle 且不破坏既有 pout")
    func bargeIn1aPureStopPhraseExitsListeningSmoothlyPreservingPout() async {
        // 1. 有人脸：Listening（1a pout 中）→ .assistantSpeechInterrupted(.stopPhrase) → Attending，保留既有 pout 且不触发 thinking
        let clock = ManualClock(seconds: 700.0)
        let idleConfig = IdleMotionLayer.Config(breathAmplitude: 0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 }, idleConfig: idleConfig)
        await enterAttending(sm, clock: clock, at: 700.0)

        clock.set(701.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(701.2)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        clock.set(702.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        await sm.handle(ConversationEvent.assistantSpeechEnded)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.userBargeIn))
        #expect(await sm.state.kind == .listening)
        #expect(await sm.isPouting == true)

        // +0.8 s 拦截纯停口令，退出 Listening 回到 Attending，pout 仍在原 2.0 s 窗口内（702.0 + 2.0 = 704.0）
        clock.set(702.8)
        await sm.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))
        #expect(await sm.state.kind == .attending)
        #expect(await sm.isPouting == true)
        let midPose = await sm.pose(at: 703.0)
        #expect(midPose.action == nil)
        #expect((midPose.expressionWeights["mouthPucker"] ?? 0) >= 0.80)

        // 原 2.0 s 窗口到期后自然结束（不会被 702.8 重置成 704.8）
        let afterOriginalWindow = await sm.pose(at: 704.05)
        #expect(await sm.isPouting == false)
        #expect((afterOriginalWindow.expressionWeights["mouthPucker"] ?? 0) == 0)

        // 2. 无人脸：Listening → .assistantSpeechInterrupted(.stopPhrase) → Idle
        let clock2 = ManualClock(seconds: 800.0)
        let sm2 = RuleBasedEmotionStateMachine(clock: clock2, random: { 0.5 }, idleConfig: idleConfig)
        await sm2.handle(ConversationEvent.userSpeechStarted)
        clock2.set(800.5)
        await sm2.handle(ConversationEvent.assistantSpeechInterrupted(.stopPhrase))
        #expect(await sm2.state.kind == .idle)
        #expect(await sm2.isPouting == false)
    }

    // MARK: - 003 US5（T051）静音持续姿态「嘟嘴 + 猫耳耷拉」与 paused → Idle

    @Test("T051：.gateStateChanged(.muted) 持续嘟嘴+猫耳耷拉、眨眼呼吸注视共存、暂抑感知反应与张望、退出平滑恢复")
    func mutedPostureSustainsPoutAndEarDroopAndSuppressesReactions() async {
        let clock = ManualClock(seconds: 900.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 900.0)

        // 先进入 Speaking(.happy) 验证 .muted 会退回 Attending 并发 .stop 中断动作
        clock.set(901.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(901.2)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        await sm.handle(ConversationEvent.assistantEmotion(.happy))
        _ = await sm.pose(at: 901.3)

        clock.set(902.0)
        await sm.handle(ConversationEvent.gateStateChanged(.muted))
        #expect(await sm.isMuted == true)
        #expect(await sm.state.kind == .attending)

        let immediate = await sm.pose(at: 902.0)
        #expect(immediate.action == .stop)
        #expect(immediate.earDroop == 0)

        // 0.25 s 完整淡入：mouthPucker >= 0.80, earDroop == 1.0
        let atBlendIn = await sm.pose(at: 902.25)
        #expect((atBlendIn.expressionWeights["mouthPucker"] ?? 0) >= 0.80)
        #expect(abs(atBlendIn.earDroop - 1.0) < 1e-4)

        // 10 s 后仍持续保持（不会像 US4 临时嘟嘴那样 2 s 结束），且注视头部朝向与眨眼/呼吸正常运转
        await sm.handle(PerceptionFeatures(
            timestamp: 912.0,
            isFaceTracked: true,
            signals: FaceSignals(smile: 0.9, activeExpression: .smiling),
            facePosition: SIMD3<Float>(0.18, 0.05, 0.60),
            isLookingAtScreen: true,
            gesture: GestureEvent(kind: .wave, confidence: 0.95, timestamp: 912.0)
        ))
        // 2A：静音期暂抑笑/挥手触发 .reacting
        #expect(await sm.state.kind == .attending)
        let atTenSeconds = await sm.pose(at: 912.0)
        #expect((atTenSeconds.expressionWeights["mouthPucker"] ?? 0) >= 0.80)
        #expect(abs(atTenSeconds.earDroop - 1.0) < 1e-4)
        #expect(abs(atTenSeconds.headRotation.y) > 0.05) // 视线跟随有效
        #expect(atTenSeconds.action == nil)

        // 静音期无人脸退回 Idle 且长待机不触发 lookAround
        await sm.handle(PerceptionFeatures(timestamp: 913.0, isFaceTracked: false))
        _ = await sm.pose(at: 916.5)
        #expect(await sm.state.kind == .idle)
        for step in 1...20 {
            let p = await sm.pose(at: 916.5 + Double(step) * 1.0)
            #expect(p.action == nil)
            #expect(abs(p.earDroop - 1.0) < 1e-4)
        }

        // 退出静音（.closed）：0.30 s 内平滑恢复 earDroop == 0.0 与嘴型归零
        clock.set(940.0)
        await sm.handle(ConversationEvent.gateStateChanged(.closed(threshold: .normal)))
        #expect(await sm.isMuted == false)
        let midExit = await sm.pose(at: 940.15)
        #expect(midExit.earDroop > 0.3 && midExit.earDroop < 0.7)
        let doneExit = await sm.pose(at: 940.30)
        #expect(abs(doneExit.earDroop) < 1e-4)
        #expect((doneExit.expressionWeights["mouthPucker"] ?? 0) == 0)
    }

    @Test("T051：.gateStateChanged(.paused) 退回 Idle，.shush 手势不触发 .reacting")
    func pausedTransitionsToIdleAndShushGestureIgnoredByEmotionMachine() async {
        let clock = ManualClock(seconds: 1000.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 1000.0)
        #expect(await sm.state.kind == .attending)

        // .shush 手势在状态机中直接忽略，不进 .reacting
        await sm.handle(PerceptionFeatures(
            timestamp: 1001.0,
            isFaceTracked: true,
            facePosition: SIMD3<Float>(0, 0, 0.5),
            isLookingAtScreen: true,
            gesture: GestureEvent(kind: .shush, confidence: 0.92, timestamp: 1001.0)
        ))
        #expect(await sm.state.kind == .attending)
        let poseAfterShush = await sm.pose(at: 1001.05)
        #expect(poseAfterShush.action == nil)

        // .gateStateChanged(.paused) → 退回 .idle 且清静音姿态
        clock.set(1002.0)
        await sm.handle(ConversationEvent.gateStateChanged(.paused))
        #expect(await sm.state.kind == .idle)
        #expect(await sm.isMuted == false)
        let poseAfterPaused = await sm.pose(at: 1002.05)
        #expect(poseAfterPaused.earDroop == 0)

        // 非阻断 #2：在 .idle/.attending 进入 .muted 也统一发 .stop 中断可能正在播放的 notice/lookAround
        clock.set(1003.0)
        await sm.handle(ConversationEvent.gateStateChanged(.muted))
        let poseAfterIdleMute = await sm.pose(at: 1003.05)
        #expect(poseAfterIdleMute.action == .stop)
        #expect(await sm.isMuted == true)
    }

    @Test("MMAvatar：catEarDeltaRotation 精确匹配 Blender 5.3 + USDZ Head-frame 四元数实测基线")
    func catEarDeltaRotationMatchesBlenderUSDZBaseline() {
        #expect(RealityKitAvatarRenderer.isLeftCatEarJointName("J_Opt_L_CatEar") == true)
        #expect(RealityKitAvatarRenderer.isRightCatEarJointName("J_Opt_R_CatEar") == true)
        #expect(RealityKitAvatarRenderer.isLeftCatEarJointName("J_Bip_C_Head") == false)

        let zero = RealityKitAvatarRenderer.catEarDeltaRotation(isLeft: true, droop: 0)
        #expect(abs(zero.real - 1.0) < 1e-6)
        #expect(simd_length(zero.imag) < 1e-6)

        let leftFull = RealityKitAvatarRenderer.catEarDeltaRotation(isLeft: true, droop: 1.0)
        #expect(abs(leftFull.real - 0.93327) < 1e-4)
        #expect(abs(leftFull.imag.x - 0.07013) < 1e-4)
        #expect(abs(leftFull.imag.y - (-0.02640)) < 1e-4)
        #expect(abs(leftFull.imag.z - (-0.35128)) < 1e-4)

        let rightFull = RealityKitAvatarRenderer.catEarDeltaRotation(isLeft: false, droop: 1.0)
        #expect(abs(rightFull.real - 0.93327) < 1e-4)
        #expect(abs(rightFull.imag.x - 0.07013) < 1e-4)
        #expect(abs(rightFull.imag.y - 0.02640) < 1e-4)
        #expect(abs(rightFull.imag.z - 0.35128) < 1e-4)

        // NaN 与越界夹紧安全
        let nanQ = RealityKitAvatarRenderer.catEarDeltaRotation(isLeft: true, droop: .nan)
        #expect(abs(nanQ.real - 1.0) < 1e-6)
    }

    // MARK: - 003-006 口型守卫与底色层过滤回归

    @Test("Step 4 状态守卫：非说话/非 Cue 态忽略残余 assistantAudioLevel 并清零")
    func nonSpeakingAndNonCueStatesIgnoreAssistantAudioLevel() async {
        let clock = ManualClock(seconds: 2000.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.0 })

        // 1. .idle
        #expect(await sm.state.kind == .idle)
        for level: Float in [0.075, 0.6] {
            clock.advance(by: 0.05)
            await sm.handle(ConversationEvent.assistantAudioLevel(level))
            let pose = await sm.pose(at: clock.now.timeIntervalSinceReferenceDate)
            #expect((pose.expressionWeights["jawOpen"] ?? 0) == 0)
            #expect((pose.expressionWeights["mouthFunnel"] ?? 0) == 0)
        }

        // 2. .attending
        clock.set(2005.0)
        await enterAttending(sm, clock: clock, at: 2005.0)
        #expect(await sm.state.kind == .attending)
        for level: Float in [0.075, 0.6] {
            clock.advance(by: 0.05)
            await sm.handle(ConversationEvent.assistantAudioLevel(level))
            let pose = await sm.pose(at: clock.now.timeIntervalSinceReferenceDate)
            #expect((pose.expressionWeights["jawOpen"] ?? 0) == 0)
            #expect((pose.expressionWeights["mouthFunnel"] ?? 0) == 0)
        }

        // 3. .listening
        clock.set(2006.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        #expect(await sm.state.kind == .listening)
        for level: Float in [0.075, 0.6] {
            clock.advance(by: 0.05)
            await sm.handle(ConversationEvent.assistantAudioLevel(level))
            let pose = await sm.pose(at: clock.now.timeIntervalSinceReferenceDate)
            #expect((pose.expressionWeights["jawOpen"] ?? 0) == 0)
            #expect((pose.expressionWeights["mouthFunnel"] ?? 0) == 0)
        }

        // 4. .thinking
        clock.set(2007.0)
        await sm.handle(ConversationEvent.userSpeechEnded)
        #expect(await sm.state.kind == .thinking)
        for level: Float in [0.075, 0.6] {
            clock.advance(by: 0.05)
            await sm.handle(ConversationEvent.assistantAudioLevel(level))
            let pose = await sm.pose(at: clock.now.timeIntervalSinceReferenceDate)
            #expect((pose.expressionWeights["jawOpen"] ?? 0) == 0)
            #expect((pose.expressionWeights["mouthFunnel"] ?? 0) == 0)
        }

        // 5. 普通感知 .reacting(.happy, isCue: false)：保持预设 jawOpen = 0.20，不被 0.075*0.80=0.06 或 0.6*0.80=0.48 覆写
        let clock2 = ManualClock(seconds: 2100.0)
        let sm2 = RuleBasedEmotionStateMachine(clock: clock2, random: { 0.0 })
        await enterAttending(sm2, clock: clock2, at: 2100.0)
        clock2.set(2101.0)
        await sm2.handle(makeFaceFeature(at: 2101.0, activeExpression: .smiling))
        clock2.set(2101.3)
        _ = await sm2.pose(at: 2101.3)
        guard case .reacting(let reaction) = await sm2.state.kind else {
            Issue.record("微笑应进入普通感知 .reacting")
            return
        }
        #expect(reaction.isCue == false)
        #expect(reaction.expression == .happy)

        // 充分渐入 happy 峰值期（enteredAt=2101.3, blendIn=0.25 -> 2101.8 满载）
        for level: Float in [0.075, 0.6] {
            clock2.advance(by: 0.05)
            let t = 2101.8 + (level == 0.075 ? 0.0 : 0.05)
            clock2.set(t)
            await sm2.handle(ConversationEvent.assistantAudioLevel(level))
            let pose = await sm2.pose(at: t)
            #expect(abs((pose.expressionWeights["jawOpen"] ?? -1) - 0.20) < 1e-4)
            #expect((pose.expressionWeights["mouthFunnel"] ?? 0) == 0)
        }
    }

    @Test("Step 1 底色层过滤 jawOpen：userEmotion(.happy) 回落 .attending 与 .idle 保持闭合微笑 ω 嘴")
    func baseEmotionHappyFiltersJawOpenInAttendingAndIdle() async {
        let clock = ManualClock(seconds: 3000.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.5 })
        await enterAttending(sm, clock: clock, at: 3000.0)

        clock.set(3001.0)
        await sm.handle(ConversationEvent.userSpeechStarted)
        clock.set(3001.05)
        await sm.handle(ConversationEvent.userSpeechEnded)
        clock.set(3001.1)
        await sm.handle(ConversationEvent.userEmotion(.happy))
        clock.set(3001.2)
        await sm.handle(ConversationEvent.assistantSpeechStarted)
        clock.set(3001.5)
        await sm.handle(ConversationEvent.assistantSpeechEnded)

        // 回到 .attending，baseEmotion == .happy
        let attendingState = await sm.state
        #expect(attendingState.kind == .attending)
        #expect(attendingState.baseEmotion == .happy)

        // 等待可能的过渡层完全淡出后检查 .attending 稳态底色
        let attendingPose = await sm.pose(at: 3003.0)
        #expect((attendingPose.expressionWeights["jawOpen"] ?? 0) == 0)
        #expect(abs((attendingPose.expressionWeights["mouthSmileLeft"] ?? 0) - 0.8 * 0.3) < 1e-4)
        #expect(abs((attendingPose.expressionWeights["cheekSquintLeft"] ?? 0) - 0.4 * 0.3) < 1e-4)

        // 人脸离开超过 idleAfterFaceLost 回到 .idle，仍保留 baseEmotion == .happy 且 jawOpen == 0
        clock.set(3003.5)
        await sm.handle(makeFaceFeature(at: 3003.5, isTracked: false, isLooking: false, position: nil))
        clock.set(3010.0)
        let idlePose = await sm.pose(at: 3010.0)
        let idleState = await sm.state
        #expect(idleState.kind == .idle)
        #expect(idleState.baseEmotion == .happy)
        #expect((idlePose.expressionWeights["jawOpen"] ?? 0) == 0)
        #expect(abs((idlePose.expressionWeights["mouthSmileLeft"] ?? 0) - 0.8 * 0.3) < 1e-4)
        #expect(abs((idlePose.expressionWeights["cheekSquintLeft"] ?? 0) - 0.4 * 0.3) < 1e-4)
    }

    @Test("Step 1 冷却期柔和增强过滤 jawOpen：cooldownBoost(.happy) 保留笑意且不撑开嘴")
    func cooldownBoostHappyFiltersJawOpen() async {
        let clock = ManualClock(seconds: 4000.0)
        let sm = RuleBasedEmotionStateMachine(clock: clock, random: { 0.0 })
        await enterAttending(sm, clock: clock, at: 4000.0)

        // 首次微笑进入 .reacting(.happy)
        clock.set(4001.0)
        await sm.handle(makeFaceFeature(at: 4001.0, activeExpression: .smiling))
        clock.set(4001.3)
        _ = await sm.pose(at: 4001.3)
        guard case .reacting = await sm.state.kind else {
            Issue.record("首次微笑应进入 .reacting")
            return
        }

        // 等首次反应结束并退出微笑回到 .attending
        clock.set(4003.5)
        await sm.handle(makeFaceFeature(at: 4003.5, activeExpression: nil))
        _ = await sm.pose(at: 4003.5)
        #expect(await sm.state.kind == .attending)

        // 冷却期内再次微笑触发 cooldownBoost(.happy)
        clock.set(4004.0)
        await sm.handle(makeFaceFeature(at: 4004.0, activeExpression: .smiling))
        #expect(await sm.state.kind == .attending)

        // 增强峰值期（+0.4 s）：保留笑意且 jawOpen == 0
        clock.set(4004.4)
        let boostPose = await sm.pose(at: 4004.4)
        #expect((boostPose.expressionWeights["jawOpen"] ?? 0) == 0)
        #expect((boostPose.expressionWeights["mouthSmileLeft"] ?? 0) > 0)
    }
}
