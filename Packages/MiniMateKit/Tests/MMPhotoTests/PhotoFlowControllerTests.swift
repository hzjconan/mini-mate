import CoreGraphics
import Foundation
import MMCore
import MMPerception
import Testing
@testable import MMPhoto

@Suite("PhotoFlowController 纯逻辑状态机测试（PF-1–PF-14）")
struct PhotoFlowControllerTests {

    private func makeTestPhoto(timestamp: TimeInterval = 100, faceCount: Int = 1) -> CapturedPhoto {
        let context = CGContext(
            data: nil,
            width: 16,
            height: 20,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 20))
        let image = context.makeImage()!
        let faces = (0..<faceCount).map { _ in CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3) }
        return CapturedPhoto(image: image, timestamp: timestamp, method: .highResolution, faceRects: faces)
    }

    private func makeSaveResult(composite: Bool = true) -> PhotoSaveResult {
        let photo = makeTestPhoto()
        return PhotoSaveResult(
            original: photo.image,
            composite: composite ? photo.image : nil,
            compositeFailure: composite ? nil : "disabled"
        )
    }

    private func advanceToAwaitingReady(
        controller: inout PhotoFlowController,
        facePresent: Bool = true,
        startTime: TimeInterval = 100
    ) -> [PhotoFlowEffect] {
        _ = controller.handle(.facePresence(facePresent), now: startTime)
        _ = controller.handle(.command(.photo), now: startTime)
        _ = controller.handle(.assistantSpeechEnded, now: startTime + 1)
        return controller.handle(.permission(.authorized), now: startTime + 2)
    }

    private func advanceToCountingDown(
        controller: inout PhotoFlowController,
        startTime: TimeInterval = 100
    ) -> [PhotoFlowEffect] {
        _ = advanceToAwaitingReady(controller: &controller, facePresent: true, startTime: startTime)
        _ = controller.handle(.command(.photoReady), now: startTime + 3)
        return controller.handle(.assistantSpeechEnded, now: startTime + 4)
    }

    // MARK: - 主路径（US2 MVP）

    @Test("US2 主路径：photo → 授权 → 确认 → 3-2-1-茄子 → 拍摄 → 保存 → 缩略图 4s 消失 → idle")
    func happyPathEndToEnd() {
        var c = PhotoFlowController()
        #expect(c.state == .idle)

        // idle 忽略非 photo 输入
        #expect(c.handle(.command(.photoReady), now: 0).isEmpty)
        #expect(c.handle(.tick, now: 1).isEmpty)

        // 1. 有人脸 + command(.photo)
        _ = c.handle(.facePresence(true), now: 10)
        let e1 = c.handle(.command(.photo), now: 10)
        #expect(e1.isEmpty)
        #expect(c.state == .awaitingReplyEnd(deadline: 18))

        // 2. assistantSpeechEnded → checkingPermission
        let e2 = c.handle(.assistantSpeechEnded, now: 11)
        #expect(c.state == .checkingPermission)
        #expect(e2.contains { if case .requestPermission = $0 { return true }; return false })

        // 3. permission(.authorized) 有人脸 → awaitingReady + showPreview + mouth + suspendGestures + askOnce
        let e3 = c.handle(.permission(.authorized), now: 12)
        guard case .awaitingReady(let confirm1) = c.state else {
            Issue.record("Expected awaitingReady, got \(c.state)")
            return
        }
        #expect(confirm1.asks == 1)
        #expect(e3.contains { if case .showPreview(true) = $0 { return true }; return false })
        #expect(e3.contains { if case .mouthDetection(true) = $0 { return true }; return false })
        #expect(e3.contains { if case .suspendGestures = $0 { return true }; return false })
        #expect(e3.contains { if case .playPhrase(.askReady, interruptible: true) = $0 { return true }; return false })

        // 4. 用户说好了（photoReady）→ 模型回应结束 → 开始倒数 3
        _ = c.handle(.command(.photoReady), now: 13)
        let e4 = c.handle(.assistantSpeechEnded, now: 14)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 14, audioDone: false))
        #expect(e4.contains { if case .holdReplies = $0 { return true }; return false })
        #expect(e4.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })
        #expect(e4.contains { if case .showPrompt("3") = $0 { return true }; return false })

        // 5. PF-3：音频先播完（0.5s）但不满 beatInterval（1s）时不提前推进
        let e5Early = c.handle(.phraseFinished(.beat3), now: 14.5)
        #expect(e5Early.isEmpty)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 14, audioDone: true))

        // 满 1s 后 tick 推进到 2
        let e5 = c.handle(.tick, now: 15.0)
        #expect(c.state == .countingDown(beat: .two, beatStartedAt: 15.0, audioDone: false))
        #expect(e5.contains { if case .playPhrase(.beat2, interruptible: false) = $0 { return true }; return false })

        // 6. 拍 2：满 1s 但音频未完不推进；音频晚到完成时直接推进到 1
        #expect(c.handle(.tick, now: 16.2).isEmpty)
        let e6 = c.handle(.phraseFinished(.beat2), now: 16.3)
        #expect(c.state == .countingDown(beat: .one, beatStartedAt: 16.3, audioDone: false))
        #expect(e6.contains { if case .playPhrase(.beat1, interruptible: false) = $0 { return true }; return false })

        // 7. 拍 1 → cheese
        _ = c.handle(.phraseFinished(.beat1), now: 16.8)
        let e7 = c.handle(.tick, now: 17.3)
        #expect(c.state == .cheese)
        #expect(e7.contains { if case .playPhrase(.cheese, interruptible: false) = $0 { return true }; return false })
        #expect(e7.contains { if case .showPrompt("茄子") = $0 { return true }; return false })

        // 8. PF-5：cheese 期间忽略语音、口型、指令与人脸变化
        #expect(c.handle(.userSpeechStarted, now: 17.4).isEmpty)
        #expect(c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 17.5).isEmpty)
        #expect(c.handle(.command(.photoCancel), now: 17.6).isEmpty)
        #expect(c.handle(.facePresence(false), now: 17.7).isEmpty)
        #expect(c.state == .cheese)

        // 9. cheese 播完 → capturing + capture + shutterFeedback + 离开确认
        let e8 = c.handle(.phraseFinished(.cheese), now: 18.1)
        #expect(c.state == .capturing)
        #expect(e8.contains { if case .capture = $0 { return true }; return false })
        #expect(e8.contains { if case .shutterFeedback = $0 { return true }; return false })
        #expect(e8.contains { if case .mouthDetection(false) = $0 { return true }; return false })
        #expect(e8.contains { if case .resumeGestures = $0 { return true }; return false })

        // 10. captured → saving + hide preview + releaseReplies(.infinity) + composeAndSave
        let photo = makeTestPhoto(timestamp: 18.25)
        let e9 = c.handle(.captured(photo), now: 18.25)
        #expect(c.state == .saving)
        #expect(e9.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(e9.contains { if case .releaseReplies(let t) = $0 { return t == .infinity }; return false })
        #expect(e9.contains { if case .composeAndSave = $0 { return true }; return false })

        // 11. saved → presenting（4s）
        let e10 = c.handle(.saved(makeSaveResult(composite: false)), now: 18.5)
        #expect(c.state == .presenting(until: 22.5))
        #expect(e10.contains { if case .showThumbnail = $0 { return true }; return false })

        // PF-1：presenting 中忽略新 photo 命令
        #expect(c.handle(.command(.photo), now: 20).isEmpty)
        #expect(c.state == .presenting(until: 22.5))

        // 12. 超过 4s → hideThumbnail + record(.saved) + idle
        let e11 = c.handle(.tick, now: 22.6)
        #expect(c.state == .idle)
        #expect(e11.contains { if case .hideThumbnail = $0 { return true }; return false })
        let records = e11.compactMap { effect -> PhotoAttempt? in
            if case .record(let attempt) = effect { return attempt }
            return nil
        }
        #expect(records.count == 1)
        #expect(records[0].outcome == .saved)
        #expect(records[0].asks == 1)
        #expect(records[0].method == .highResolution)
        #expect(records[0].compositeOK == false)
        #expect(records[0].photoStart != nil)
        #expect(records[0].shutterAbs != nil)
    }

    // MARK: - 权限、等待人脸与超时

    @Test("权限被拒绝：播 noPermission + showSettingsButton + record(.permissionDenied)")
    func permissionDeniedShowsSettingsButton() {
        var c = PhotoFlowController()
        _ = c.handle(.command(.photo), now: 10)
        _ = c.handle(.assistantSpeechEnded, now: 11)
        let effects = c.handle(.permission(.denied), now: 12)
        #expect(c.state == .idle)
        #expect(effects.contains { if case .playPhrase(.noPermission, interruptible: true) = $0 { return true }; return false })
        #expect(effects.contains { if case .showSettingsButton = $0 { return true }; return false })
        #expect(effects.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.permissionDenied) }; return false })
    }

    @Test("授权时无人脸 → waitingForFace(confirmed:false) → 人脸出现进确认 / 超时 giveUp / 取消")
    func waitingForFacePaths() {
        // 路径 1：人脸出现 → 进确认
        var c1 = PhotoFlowController()
        let e = advanceToAwaitingReady(controller: &c1, facePresent: false, startTime: 10)
        #expect(c1.state == .waitingForFace(deadline: 22, confirmed: false))
        #expect(e.contains { if case .playPhrase(.whereAreYou, interruptible: true) = $0 { return true }; return false })
        let eFound = c1.handle(.facePresence(true), now: 15)
        guard case .awaitingReady = c1.state else {
            Issue.record("Expected awaitingReady after face found")
            return
        }
        #expect(eFound.contains { if case .mouthDetection(true) = $0 { return true }; return false })

        // 路径 2：超时 → faceTimeout
        var c2 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c2, facePresent: false, startTime: 10)
        let eTimeout = c2.handle(.tick, now: 22.1)
        #expect(c2.state == .idle)
        #expect(eTimeout.contains { if case .playPhrase(.giveUp, interruptible: true) = $0 { return true }; return false })
        #expect(eTimeout.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.faceTimeout) }; return false })

        // 路径 3：等待人脸时取消
        var c3 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c3, facePresent: false, startTime: 10)
        let eCancel = c3.handle(.command(.photoCancel), now: 15)
        #expect(c3.state == .idle)
        #expect(eCancel.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.userCancelled) }; return false })
    }

    @Test("确认时人离开画面 → waitingForFace(confirmed:true) → 回来直接倒数（PF-14）")
    func readyWithoutFaceWaitsThenStartsCountdownDirectly() {
        var c = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c, facePresent: true, startTime: 10)
        _ = c.handle(.facePresence(false), now: 13)
        _ = c.handle(.command(.photoReady), now: 13.5)
        let eWait = c.handle(.assistantSpeechEnded, now: 14)

        #expect(c.state == .waitingForFace(deadline: 24, confirmed: true))
        #expect(eWait.contains { if case .mouthDetection(false) = $0 { return true }; return false })
        #expect(eWait.contains { if case .resumeGestures = $0 { return true }; return false })
        #expect(eWait.contains { if case .playPhrase(.whereAreYou, interruptible: true) = $0 { return true }; return false })

        let eBack = c.handle(.facePresence(true), now: 16)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 16, audioDone: false))
        #expect(eBack.contains { if case .mouthDetection(true) = $0 { return true }; return false })
        #expect(eBack.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })
    }

    @Test("收到 <cmd:photo> 后断网 8s 超时 replyTimeout；E-2 插话打断应答不提前进授权")
    func awaitingReplyEndTimeoutAndInterruption() {
        var c1 = PhotoFlowController()
        _ = c1.handle(.command(.photo), now: 100)
        let eTimeout = c1.handle(.tick, now: 108.1)
        #expect(c1.state == .idle)
        #expect(eTimeout.contains { if case .playPhrase(.giveUp, interruptible: true) = $0 { return true }; return false })
        #expect(eTimeout.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.replyTimeout) }; return false })

        var c2 = PhotoFlowController()
        _ = c2.handle(.command(.photo), now: 100)
        _ = c2.handle(.userSpeechStarted, now: 102)
        // 旧轮结束时用户正在说话 → 重置 deadline，不进入 checkingPermission
        let eInterrupted = c2.handle(.assistantSpeechEnded, now: 102.5)
        #expect(eInterrupted.isEmpty)
        #expect(c2.state == .awaitingReplyEnd(deadline: 110.5))
    }

    // MARK: - 确认环节竞态与重问（PF-4 / PF-10 / maxAsks）

    @Test("PF-4: 好了之后模型回应被用户插话打断，旧轮结束不开始倒数")
    func bargeInClearsReadyPendingAndIgnoresOldAssistantEnd() {
        var c = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c, facePresent: true, startTime: 10)
        _ = c.handle(.command(.photoReady), now: 13)
        _ = c.handle(.assistantSpeechStarted, now: 13.1)
        // 用户插话"等一下"
        let eStop = c.handle(.userSpeechStarted, now: 13.2)
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        // 旧轮 assistantSpeechEnded 在 isUserSpeaking == true 时到达 → 忽略
        let eOldEnd = c.handle(.assistantSpeechEnded, now: 13.3)
        #expect(eOldEnd.isEmpty)
        guard case .awaitingReady(let confirm) = c.state else {
            Issue.record("Should remain in awaitingReady")
            return
        }
        #expect(!confirm.readyPending)
    }

    @Test("问满 5 次（maxAsks）后超时放弃 readyTimeout")
    func maxAsksLeadsToReadyTimeout() {
        var c = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c, facePresent: true, startTime: 0) // ask #1 at t=2

        var t: TimeInterval = 3
        for expectedAsk in 2...5 {
            _ = c.handle(.phraseFinished(.askReady), now: t)
            t += 5.1
            let e = c.handle(.tick, now: t)
            #expect(e.contains { if case .playPhrase(.askReady, interruptible: true) = $0 { return true }; return false })
            guard case .awaitingReady(let confirm) = c.state else {
                Issue.record("Expected awaitingReady at ask \(expectedAsk)")
                return
            }
            #expect(confirm.asks == expectedAsk)
            t += 1
        }

        // 第 5 次播完后 5s 到期 → readyTimeout
        _ = c.handle(.phraseFinished(.askReady), now: t)
        let eGiveUp = c.handle(.tick, now: t + 5.1)
        #expect(c.state == .idle)
        #expect(eGiveUp.contains { if case .playPhrase(.giveUp, interruptible: true) = $0 { return true }; return false })
        #expect(eGiveUp.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.readyTimeout) && a.asks == 5 }; return false })
    }

    // MARK: - 倒数喊停、环境声过滤与人脸丢失（PF-9 / PF-12）

    @Test("PF-12: 口型先于人声 0.2s 触发喊停；早于 0.5s 且闸门开期间无口型则不停止并计 ambientVoiceIgnored")
    func preSpeechMouthWindowAndAmbientVoiceFiltering() {
        // 0.2s 内有口型 → 停止倒数
        var c1 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c1, startTime: 10)
        _ = c1.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.3)
        let eStop = c1.handle(.userSpeechStarted, now: 14.5)
        guard case .awaitingReady(let confirm) = c1.state else {
            Issue.record("Expected awaitingReady after mouth+voice stop")
            return
        }
        #expect(confirm.asks == 0)
        #expect(confirm.replyDeadline == nil) // 用户仍在说话
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eStop.contains { if case .releaseReplies(let t) = $0 { return t == 14.5 }; return false })

        // 0.5s 前有口型（超过 0.3s 窗口）且闸门开期间无口型 → 不停止
        var c2 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c2, startTime: 10)
        _ = c2.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.0)
        #expect(c2.handle(.userSpeechStarted, now: 14.5).isEmpty)
        #expect(c2.handle(.userSpeechEnded, now: 14.8).isEmpty)
        guard case .countingDown = c2.state else {
            Issue.record("Expected to remain countingDown")
            return
        }
        let eCancel = c2.handle(.command(.photoCancel), now: 14.9)
        let record = eCancel.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.ambientVoiceIgnored == 1)
    }

    @Test("PF-12/PF-9: 持续环境声跨拍期间画面内的人开口可停止；用户已停说时设置 replyDeadline")
    func mouthActivityDuringOngoingSpeechStopsAcrossBeats() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10) // beat3 at t=14
        // 持续环境声开启闸门
        #expect(c.handle(.userSpeechStarted, now: 14.2).isEmpty)
        // 跨到 beat2
        _ = c.handle(.phraseFinished(.beat3), now: 14.6)
        _ = c.handle(.tick, now: 15.1)
        guard case .countingDown(beat: .two, _, _) = c.state else {
            Issue.record("Expected beat two")
            return
        }
        // 闸门仍开，此时画面内的人开口 → 停止
        let eStop = c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 15.3)
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        guard case .awaitingReady = c.state else {
            Issue.record("Expected awaitingReady")
            return
        }
        // 用户很快结束说话且模型不回应 → replyDeadline 到期后 5s 再问
        _ = c.handle(.userSpeechEnded, now: 15.5)
        _ = c.handle(.tick, now: 23.6) // replyWaitTimeout = 8s 到期 → nextAskAt = 23.6 + 5
        let eReask = c.handle(.tick, now: 28.7)
        #expect(eReask.contains { if case .playPhrase(.askReady, interruptible: true) = $0 { return true }; return false })
    }

    @Test("倒数中人脸丢失超过容忍度回退等人脸，恢复后重新问（confirmed:false）")
    func faceLostDuringCountdownReturnsToWaitingForFace() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10)
        _ = c.handle(.facePresence(false), now: 14.2)
        // 0.3s 未超 0.5s 容忍度
        #expect(c.handle(.tick, now: 14.5).isEmpty)
        // 超过 0.5s
        let eLost = c.handle(.tick, now: 14.8)
        #expect(c.state == .waitingForFace(deadline: 24.8, confirmed: false))
        #expect(eLost.contains { if case .releaseReplies(let t) = $0 { return t == .infinity }; return false })
        #expect(eLost.contains { if case .mouthDetection(false) = $0 { return true }; return false })
    }

    // MARK: - 失败与中断成对清理（PF-6）

    @Test("PF-6: 静音 / 后台中断成对关闭口型、手势、暂缓与形象提示；saving/presenting 不被中断")
    func mutedAndInterruptedCleanupSymmetry() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10)
        let e = c.handle(.interrupted, now: 14.5)
        #expect(c.state == .idle)
        #expect(e.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(e.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(e.contains { if case .endAvatarCue = $0 { return true }; return false })
        #expect(e.contains { if case .mouthDetection(false) = $0 { return true }; return false })
        #expect(e.contains { if case .resumeGestures = $0 { return true }; return false })
        #expect(e.contains { if case .releaseReplies(let t) = $0 { return t == .infinity }; return false })
        #expect(e.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.interrupted) }; return false })
    }

    @Test("captureFailed 与 saveFailed 均播 saveFailed 并产出对应失败记录")
    func captureAndSaveFailurePaths() {
        var c1 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c1, startTime: 10)
        _ = c1.handle(.phraseFinished(.beat3), now: 15)
        _ = c1.handle(.phraseFinished(.beat2), now: 16)
        _ = c1.handle(.phraseFinished(.beat1), now: 17)
        _ = c1.handle(.phraseFinished(.cheese), now: 18)
        let eCapFail = c1.handle(.captureFailed, now: 18.2)
        #expect(c1.state == .idle)
        #expect(eCapFail.contains { if case .playPhrase(.saveFailed, interruptible: true) = $0 { return true }; return false })
        #expect(eCapFail.contains { if case .record(let a) = $0 { return a.outcome == .failed(.captureFailed) }; return false })

        var c2 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c2, startTime: 10)
        _ = c2.handle(.phraseFinished(.beat3), now: 15)
        _ = c2.handle(.phraseFinished(.beat2), now: 16)
        _ = c2.handle(.phraseFinished(.beat1), now: 17)
        _ = c2.handle(.phraseFinished(.cheese), now: 18)
        _ = c2.handle(.captured(makeTestPhoto(timestamp: 18.1)), now: 18.1)
        let eSaveFail = c2.handle(.saveFailed, now: 18.3)
        #expect(c2.state == .idle)
        #expect(eSaveFail.contains { if case .playPhrase(.saveFailed, interruptible: true) = $0 { return true }; return false })
        #expect(eSaveFail.contains { if case .record(let a) = $0 { return a.outcome == .failed(.saveFailed) }; return false })
    }
}
