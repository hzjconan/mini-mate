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
        #expect(e4.contains { if case .countdownKeywordListening(true) = $0 { return true }; return false })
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

        // 7. 拍 1 → cheese（beatOneInterval = 1.5s，满 1.0s 时不推进，满 1.5s 推进并关闭端侧关键词监听）
        _ = c.handle(.phraseFinished(.beat1), now: 16.8)
        #expect(c.handle(.tick, now: 17.3).isEmpty)
        let e7 = c.handle(.tick, now: 17.8)
        #expect(c.state == .cheese)
        #expect(e7.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        #expect(e7.contains { if case .playPhrase(.cheese, interruptible: false) = $0 { return true }; return false })
        #expect(e7.contains { if case .showPrompt("茄子") = $0 { return true }; return false })

        // 8. PF-5：cheese 期间忽略语音、口型、指令与人脸变化
        #expect(c.handle(.userSpeechStarted, now: 17.9).isEmpty)
        #expect(c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 18.0).isEmpty)
        #expect(c.handle(.command(.photoCancel), now: 18.1).isEmpty)
        #expect(c.handle(.facePresence(false), now: 18.2).isEmpty)
        #expect(c.state == .cheese)

        // 9. cheese 播完 → capturing + capture + shutterFeedback + 离开确认
        let e8 = c.handle(.phraseFinished(.cheese), now: 18.6)
        #expect(c.state == .capturing)
        #expect(e8.contains { if case .capture = $0 { return true }; return false })
        #expect(e8.contains { if case .shutterFeedback = $0 { return true }; return false })
        #expect(e8.contains { if case .mouthDetection(false) = $0 { return true }; return false })
        #expect(e8.contains { if case .resumeGestures = $0 { return true }; return false })

        // 10. captured → saving + hide preview + releaseReplies(.infinity) + composeAndSave
        let photo = makeTestPhoto(timestamp: 18.75)
        let e9 = c.handle(.captured(photo), now: 18.75)
        #expect(c.state == .saving)
        #expect(e9.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(e9.contains { if case .releaseReplies(let t) = $0 { return t == .infinity }; return false })
        #expect(e9.contains { if case .composeAndSave = $0 { return true }; return false })

        // 11. saved → presenting（4s）
        let e10 = c.handle(.saved(makeSaveResult(composite: false)), now: 19.0)
        #expect(c.state == .presenting(until: 23.0))
        #expect(e10.contains { if case .showThumbnail = $0 { return true }; return false })

        // PF-1：presenting 中忽略新 photo 命令
        #expect(c.handle(.command(.photo), now: 20.5).isEmpty)
        #expect(c.state == .presenting(until: 23.0))

        // 12. 超过 4s → hideThumbnail + record(.saved) + idle
        let e11 = c.handle(.tick, now: 23.1)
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

    // MARK: - 倒数关键词喊停、环境声过滤与人脸丢失（C7–C11 / PF-9 / PF-12）

    @Test("C9/C11: 口型窗口（1.2s）内命中端侧暂停关键词停倒数；超窗口闭嘴命中关键词视为背景电视人声忽略并计 ambientVoiceIgnored")
    func preSpeechMouthWindowAndAmbientVoiceFiltering() {
        // 0.2s 内有口型 + 命中暂停关键词 → 停止倒数回到 awaitingReady
        var c1 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c1, startTime: 10)
        _ = c1.handle(.userSpeechStarted, now: 14.3)
        _ = c1.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.3)
        let eStop = c1.handle(.countdownVoiceIntent(.pause), now: 14.5)
        guard case .awaitingReady(let confirm) = c1.state else {
            Issue.record("Expected awaitingReady after mouth+keyword stop")
            return
        }
        #expect(confirm.asks == 0)
        #expect(confirm.replyDeadline == nil) // 用户仍在说话
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eStop.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        #expect(eStop.contains { if case .releaseReplies(let t) = $0 { return t == 14.3 }; return false })

        // 1.5s 前有口型随后闭嘴（超过 1.2s keywordMouthWindow）→ 背景电视喊「等一下」不停止并计 ambientVoiceIgnored
        var c2 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c2, startTime: 10)
        _ = c2.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.0)
        _ = c2.handle(.mouthActivity(isAnyoneSpeaking: false), now: 14.1)
        #expect(c2.handle(.countdownVoiceIntent(.pause), now: 15.4).isEmpty)
        guard case .countingDown = c2.state else {
            Issue.record("Expected to remain countingDown when mouth window expired")
            return
        }
        let eCancel = c2.handle(.command(.photoCancel), now: 15.5)
        let record = eCancel.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.ambientVoiceIgnored == 1)
    }

    @Test("PF-12/PF-9: 持续环境声跨拍期间仅开口无关键词不停止，命中暂停关键词后停倒数并支持到期再问")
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
        // 仅张口不命中关键词（例如跟着说别的话）→ 不停止
        #expect(c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 15.2).isEmpty)
        guard case .countingDown(beat: .two, _, _) = c.state else {
            Issue.record("Expected to remain in beat two without keyword")
            return
        }
        // 端侧识别命中暂停关键词 → 停止
        let eStop = c.handle(.countdownVoiceIntent(.pause), now: 15.3)
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eStop.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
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
        _ = c1.handle(.phraseFinished(.beat1), now: 17.5)
        _ = c1.handle(.phraseFinished(.cheese), now: 18.5)
        let eCapFail = c1.handle(.captureFailed, now: 18.7)
        #expect(c1.state == .idle)
        #expect(eCapFail.contains { if case .playPhrase(.saveFailed, interruptible: true) = $0 { return true }; return false })
        #expect(eCapFail.contains { if case .record(let a) = $0 { return a.outcome == .failed(.captureFailed) }; return false })

        var c2 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c2, startTime: 10)
        _ = c2.handle(.phraseFinished(.beat3), now: 15)
        _ = c2.handle(.phraseFinished(.beat2), now: 16)
        _ = c2.handle(.phraseFinished(.beat1), now: 17.5)
        _ = c2.handle(.phraseFinished(.cheese), now: 18.5)
        _ = c2.handle(.captured(makeTestPhoto(timestamp: 18.6)), now: 18.6)
        let eSaveFail = c2.handle(.saveFailed, now: 18.8)
        #expect(c2.state == .idle)
        #expect(eSaveFail.contains { if case .playPhrase(.saveFailed, interruptible: true) = $0 { return true }; return false })
        #expect(eSaveFail.contains { if case .record(let a) = $0 { return a.outcome == .failed(.saveFailed) }; return false })
    }

    // MARK: - US3 确认环节与倒数喊停补充契约（PF-1 / PF-2 / PF-5 / PF-9–PF-14）

    @Test("PF-1/PF-2: 确认环节 <cmd:photo> 等价 ready；确认与倒数中 <cmd:photoCancel> 立即结束且不补播 App 短句")
    func confirmPhotoAliasAndCancelPlaysNoAppPhrase() {
        // PF-1：awaitingReady 收到 .photo 等同 .photoReady
        var c1 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c1, facePresent: true, startTime: 10)
        _ = c1.handle(.command(.photo), now: 13)
        let eStart = c1.handle(.assistantSpeechEnded, now: 14)
        #expect(c1.state == .countingDown(beat: .three, beatStartedAt: 14, audioDone: false))
        #expect(eStart.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })
        // PF-1：countingDown 忽略 .photo 与 .photoReady
        #expect(c1.handle(.command(.photo), now: 14.2).isEmpty)
        #expect(c1.handle(.command(.photoReady), now: 14.3).isEmpty)

        // PF-2：awaitingReady 取消不补播任何 App 短句
        var c2 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c2, facePresent: true, startTime: 10)
        let eCancelConfirm = c2.handle(.command(.photoCancel), now: 13)
        #expect(c2.state == .idle)
        #expect(!eCancelConfirm.contains { if case .playPhrase = $0 { return true }; return false })
        #expect(eCancelConfirm.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.userCancelled) }; return false })

        // PF-2：countingDown 取消以 userSpeechStartedAt 释放暂缓回应，且不补播任何 App 短句
        var c3 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c3, startTime: 10)
        _ = c3.handle(.userSpeechStarted, now: 14.4)
        let eCancelCountdown = c3.handle(.command(.photoCancel), now: 14.9)
        #expect(c3.state == .idle)
        #expect(!eCancelCountdown.contains { if case .playPhrase = $0 { return true }; return false })
        #expect(eCancelCountdown.contains { if case .releaseReplies(let t) = $0 { return t == 14.4 }; return false })
        #expect(eCancelCountdown.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.userCancelled) }; return false })
    }

    @Test("PF-10: 确认环节说「还没好」不倒数，说话/回应期间暂停再问，回应播完 5s 后再问；replyDeadline 回应中屏蔽")
    func awaitingReadyPauseAndReaskMatrix() {
        var c = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c, facePresent: true, startTime: 0) // ask #1 at t=2

        // 用户开口打断 askReady：清 nextAskAt/replyDeadline/readyPending 并 stopPhrase
        let eSpeak = c.handle(.userSpeechStarted, now: 2.5)
        #expect(eSpeak.contains { if case .stopPhrase = $0 { return true }; return false })
        // 用户说话期间就算收到 phraseFinished(.askReady) 也不启动再问计时
        #expect(c.handle(.phraseFinished(.askReady), now: 2.6).isEmpty)
        if case .awaitingReady(let confirm) = c.state {
            #expect(confirm.nextAskAt == nil)
        } else {
            Issue.record("Expected awaitingReady")
        }

        // 用户说完「还没好」→ replyDeadline = 3.0 + 8.0 = 11.0
        _ = c.handle(.userSpeechEnded, now: 3.0)
        // 模型开始回应 → 清空 replyDeadline 与 nextAskAt
        _ = c.handle(.assistantSpeechStarted, now: 3.5)
        // 回应期间经过 > 5s 不插嘴再问
        #expect(c.handle(.tick, now: 12.0).isEmpty)
        // 回应播完且无指令 → 从播完时刻（12.5）起算 5s 再问
        #expect(c.handle(.assistantSpeechEnded, now: 12.5).isEmpty)
        #expect(c.handle(.tick, now: 17.4).isEmpty)
        let eReask = c.handle(.tick, now: 17.5)
        #expect(eReask.contains { if case .playPhrase(.askReady, interruptible: true) = $0 { return true }; return false })
        if case .awaitingReady(let confirm) = c.state {
            #expect(confirm.asks == 2)
        } else {
            Issue.record("Expected awaitingReady with asks == 2")
        }
    }

    @Test("PF-12: 持续张口或闭嘴 1.2s 内命中暂停关键词触发喊停；R7 stopLatency 不混入前置等待时长")
    func continuousMouthSpeakingAndStopLatencyAccuracy() {
        // 场景 1：t=14.0 进入说话口型且持续不停（无 false 边沿），t=15.6（>1.2s）命中暂停关键词 → 必须停止
        var c1 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c1, startTime: 10)
        _ = c1.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.0)
        let eStopContinuous = c1.handle(.countdownVoiceIntent(.pause), now: 15.6)
        #expect(eStopContinuous.contains { if case .stopPhrase = $0 { return true }; return false })
        guard case .awaitingReady(let confirm1) = c1.state else {
            Issue.record("Expected awaitingReady when mouth stayed speaking")
            return
        }
        #expect(confirm1.asks == 0)

        // 场景 2：t=14.0 张口，t=14.35 闭嘴（true→false 刷新时间戳），t=15.2（0.85s <= 1.2s）命中暂停关键词 → 必须停止
        var c2 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c2, startTime: 10)
        _ = c2.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.0)
        _ = c2.handle(.mouthActivity(isAnyoneSpeaking: false), now: 14.35)
        let eStopWindow = c2.handle(.countdownVoiceIntent(.pause), now: 15.2)
        #expect(eStopWindow.contains { if case .stopPhrase = $0 { return true }; return false })
        guard case .awaitingReady = c2.state else {
            Issue.record("Expected awaitingReady within 1.2s after mouth stopped")
            return
        }

        // 场景 3：持续环境声 t=14.2 开闸门，t=15.3 画面内人开口命中暂停关键词 → R7 stopLatency 为 0s
        var c3 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c3, startTime: 10)
        #expect(c3.handle(.userSpeechStarted, now: 14.2).isEmpty)
        _ = c3.handle(.mouthActivity(isAnyoneSpeaking: true), now: 15.2)
        let eStopAmbient = c3.handle(.countdownVoiceIntent(.pause), now: 15.3)
        #expect(eStopAmbient.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eStopAmbient.contains { if case .releaseReplies(let t) = $0 { return t == 14.2 }; return false })
        let eFinish = c3.handle(.command(.photoCancel), now: 15.6)
        let attempt = eFinish.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(attempt?.countdownStops == 1)
        #expect(attempt?.stopLatency == [.seconds(0)])
    }

    @Test("PF-9/PF-13: 倒数喊停后 asks 归零，再次确认从 3 重数；离开确认清零旧口型状态避免污染下次拍照")
    func stopResetsAsksAndRestartFromThreeWithoutStaleMouthState() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10) // ask #1 → beat3 at t=14
        // beat3 期间喊「等一下」
        _ = c.handle(.userSpeechStarted, now: 14.2)
        _ = c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.3)
        let eStop = c.handle(.countdownVoiceIntent(.pause), now: 14.4)
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        guard case .awaitingReady(let confirmAfterStop) = c.state else {
            Issue.record("Expected awaitingReady after stop")
            return
        }
        #expect(confirmAfterStop.asks == 0)

        // 用户接着说「好了拍吧」→ 重新从 beat .three 开始且 interruptible: false
        _ = c.handle(.command(.photoReady), now: 14.8)
        _ = c.handle(.userSpeechEnded, now: 14.9)
        let eRestart = c.handle(.assistantSpeechEnded, now: 15.2)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 15.2, audioDone: false))
        #expect(eRestart.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })

        // 中断结束后即使收到迟到的 mouthActivity(true) 并在窗口内开启新一轮拍照，
        // 也不得泄漏旧口型状态或时间戳导致无口型关键词误停
        _ = c.handle(.interrupted, now: 15.5)
        #expect(c.state == .idle)
        #expect(c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 15.55).isEmpty)

        // 立刻开启新一轮拍照并进入倒数
        _ = c.handle(.command(.photo), now: 15.6)
        _ = c.handle(.assistantSpeechEnded, now: 15.62)
        _ = c.handle(.permission(.authorized), now: 15.65)
        _ = c.handle(.command(.photoReady), now: 15.68)
        _ = c.handle(.assistantSpeechEnded, now: 15.70)
        #expect(c.handle(.countdownVoiceIntent(.pause), now: 15.75).isEmpty)
        guard case .countingDown(beat: .three, _, _) = c.state else {
            Issue.record("Stale or late mouth state should not stop new countdown")
            return
        }
    }

    @Test("PF-5/PF-6: capturing 忽略语音/口型/指令；saving 与 presenting 不受 muted/interrupted 中断")
    func capturingIgnoresSpeechAndSavingPresentingSurviveControlEvents() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10)
        _ = c.handle(.phraseFinished(.beat3), now: 15)
        _ = c.handle(.phraseFinished(.beat2), now: 16)
        _ = c.handle(.phraseFinished(.beat1), now: 17.5)
        _ = c.handle(.phraseFinished(.cheese), now: 18.5)
        #expect(c.state == .capturing)

        // PF-5：capturing 忽略语音、口型、指令与人脸变化
        #expect(c.handle(.userSpeechStarted, now: 18.55).isEmpty)
        #expect(c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 18.56).isEmpty)
        #expect(c.handle(.command(.photoCancel), now: 18.57).isEmpty)
        #expect(c.handle(.facePresence(false), now: 18.58).isEmpty)
        #expect(c.state == .capturing)

        // 进入 saving 后 muted / interrupted 不中止
        _ = c.handle(.captured(makeTestPhoto(timestamp: 18.6)), now: 18.6)
        #expect(c.state == .saving)
        #expect(c.handle(.muted, now: 18.65).isEmpty)
        #expect(c.handle(.interrupted, now: 18.66).isEmpty)
        #expect(c.state == .saving)

        // 进入 presenting 后 muted / interrupted 不中止
        _ = c.handle(.saved(makeSaveResult(composite: false)), now: 18.7)
        #expect(c.state == .presenting(until: 22.7))
        #expect(c.handle(.muted, now: 19.5).isEmpty)
        #expect(c.handle(.interrupted, now: 20.0).isEmpty)
        #expect(c.state == .presenting(until: 22.7))
    }

    @Test("C7/C8/C9/C10: 倒数任意拍喊「茄子」或「讲个笑话」不误停；拍 1 延长至 1.5s 内喊暂停/取消均生效")
    func beatOneExtendedWindowAndNonKeywordSpeechContinues() {
        // 1) C7/C8：倒数 3/2/1 期间张口说话（未命中关键词），始终继续倒数直至按 1.5s 进入 .cheese
        var c1 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c1, startTime: 10) // beat3 at 14
        #expect(c1.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.2).isEmpty)
        #expect(c1.handle(.userSpeechStarted, now: 14.25).isEmpty)
        #expect(c1.handle(.userSpeechEnded, now: 14.6).isEmpty)
        _ = c1.handle(.phraseFinished(.beat3), now: 15.0) // beat2 at 15.0
        #expect(c1.handle(.userSpeechStarted, now: 15.2).isEmpty)
        #expect(c1.handle(.userSpeechEnded, now: 15.5).isEmpty)
        _ = c1.handle(.phraseFinished(.beat2), now: 16.0) // beat1 at 16.0
        _ = c1.handle(.phraseFinished(.beat1), now: 16.4) // audioDone = true
        #expect(c1.handle(.userSpeechStarted, now: 16.6).isEmpty)
        #expect(c1.handle(.userSpeechEnded, now: 16.9).isEmpty)
        // 满 1.0s（17.0）仍在拍 1，满 1.5s（17.5）才进 .cheese
        #expect(c1.handle(.tick, now: 17.0).isEmpty)
        #expect(c1.state == .countingDown(beat: .one, beatStartedAt: 16.0, audioDone: true))
        let eCheese = c1.handle(.tick, now: 17.5)
        #expect(c1.state == .cheese)
        #expect(eCheese.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        #expect(eCheese.contains { if case .playPhrase(.cheese, interruptible: false) = $0 { return true }; return false })

        // 2) C9：拍 1 延长的 +0.5s 宽容窗口内（elapsed = 1.2s）喊「等一下」仍可回 awaitingReady
        var c2 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c2, startTime: 10)
        _ = c2.handle(.phraseFinished(.beat3), now: 15.0)
        _ = c2.handle(.phraseFinished(.beat2), now: 16.0) // beat1 at 16.0
        _ = c2.handle(.phraseFinished(.beat1), now: 16.4)
        _ = c2.handle(.mouthActivity(isAnyoneSpeaking: true), now: 17.0)
        let ePause = c2.handle(.countdownVoiceIntent(.pause), now: 17.2)
        #expect(ePause.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(ePause.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        guard case .awaitingReady = c2.state else {
            Issue.record("Expected awaitingReady when pause keyword arrives in extended beat 1 window")
            return
        }

        // 3) C10：拍 1 延长的 +0.5s 宽容窗口内喊「不拍了」立即取消且丢弃暂缓回复
        var c3 = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c3, startTime: 10)
        _ = c3.handle(.phraseFinished(.beat3), now: 15.0)
        _ = c3.handle(.phraseFinished(.beat2), now: 16.0)
        _ = c3.handle(.phraseFinished(.beat1), now: 16.4)
        _ = c3.handle(.mouthActivity(isAnyoneSpeaking: true), now: 17.0)
        let eCancel = c3.handle(.countdownVoiceIntent(.cancel), now: 17.2)
        #expect(c3.state == .idle)
        #expect(eCancel.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        #expect(eCancel.contains { if case .releaseReplies(let t) = $0 { return t == .infinity }; return false })
        #expect(eCancel.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.userCancelled) }; return false })
    }

    @Test("C5: 准备阶段背景杂音无嘴动触发的 photoReady 被拦截；短词音画延迟 0.1s 后补到口型仍放行")
    func awaitingReadyNoiseGuardBlocksAmbientReadyConfirm() {
        var c = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c, facePresent: true, startTime: 10)

        // 轮次 1：背景整理东西噪音触发 userSpeechStarted，无口型活动 → 忽略模型误发的 photoReady
        _ = c.handle(.userSpeechStarted, now: 13.0)
        _ = c.handle(.userSpeechEnded, now: 13.4)
        #expect(c.handle(.command(.photoReady), now: 13.8).isEmpty)
        _ = c.handle(.assistantSpeechEnded, now: 14.0)
        guard case .awaitingReady(let confirmAfterNoise) = c.state else {
            Issue.record("Expected to remain awaitingReady after ambient noise turn")
            return
        }
        #expect(!confirmAfterNoise.readyPending)

        // 轮次 2：短词「好」先触发 userSpeechEnded，100ms 后 Vision 才补报 mouthActivity(true) → 仍放行
        _ = c.handle(.userSpeechStarted, now: 15.0)
        _ = c.handle(.userSpeechEnded, now: 15.2)
        _ = c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 15.3)
        _ = c.handle(.command(.photoReady), now: 15.6)
        let eStart = c.handle(.assistantSpeechEnded, now: 15.8)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 15.8, audioDone: false))
        #expect(eStart.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })
    }

    @Test("倒数期无口型背景误命中被忽略后，监听保持活跃，后续有口型命中仍可停倒数")
    func countdownRemainsResponsiveAfterRejectedKeywordMatch() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10)

        // 背景电视喊「等一下」但无口型 → 忽略且不关闭关键词监听
        let eIgnored = c.handle(.countdownVoiceIntent(.pause), now: 14.3)
        #expect(eIgnored.isEmpty)
        guard case .countingDown(beat: .three, _, _) = c.state else {
            Issue.record("Expected to remain countingDown after ambient keyword")
            return
        }

        // 0.5s 后用户本人开口喊「等一下」→ 正常停倒数
        _ = c.handle(.mouthActivity(isAnyoneSpeaking: true), now: 14.7)
        let eStop = c.handle(.countdownVoiceIntent(.pause), now: 14.8)
        #expect(eStop.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eStop.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        guard case .awaitingReady = c.state else {
            Issue.record("Expected awaitingReady after user mouth+keyword")
            return
        }
    }

    @Test("CountdownKeywordCatalog 准确区分暂停词与取消词，忽略无关短语")
    func countdownKeywordCatalogMapsPauseAndCancelIntents() {
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "等一下") == .pause)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "先别拍") == .pause)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "暂停") == .pause)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "不拍了") == .cancel)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "取消拍照") == .cancel)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "算了") == .cancel)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "茄子") == nil)
        #expect(CountdownKeywordCatalog.intent(forMatchedPhrase: "讲个笑话") == nil)
    }

    // MARK: - US5 不在画面与权限被拒（T045 / SC-008）

    @Test("US5: waitingForFace(confirmed:true) 超时 10s 播 giveUp + 关预览；取消不补播 App 短句")
    func waitingForFaceConfirmedTrueTimeoutAndCancel() {
        // 路径 1：超时 10s → faceTimeout + giveUp + 关预览 + 清提示
        var c1 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c1, facePresent: true, startTime: 10)
        _ = c1.handle(.facePresence(false), now: 13)
        _ = c1.handle(.command(.photoReady), now: 13.5)
        let eWait1 = c1.handle(.assistantSpeechEnded, now: 14)
        #expect(c1.state == .waitingForFace(deadline: 24, confirmed: true))
        #expect(eWait1.contains { if case .showPrompt("你在哪呀？") = $0 { return true }; return false })

        #expect(c1.handle(.tick, now: 24.0).isEmpty)
        let eTimeout = c1.handle(.tick, now: 24.1)
        #expect(c1.state == .idle)
        #expect(eTimeout.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(eTimeout.contains { if case .showPrompt(nil) = $0 { return true }; return false })
        #expect(eTimeout.contains { if case .playPhrase(.giveUp, interruptible: true) = $0 { return true }; return false })
        #expect(eTimeout.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.faceTimeout) }; return false })

        // 路径 2：waitingForFace(confirmed:true) 取消 → userCancelled + 关预览 + 不补播短句
        var c2 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c2, facePresent: true, startTime: 10)
        _ = c2.handle(.facePresence(false), now: 13)
        _ = c2.handle(.command(.photoReady), now: 13.5)
        _ = c2.handle(.assistantSpeechEnded, now: 14)
        let eCancel = c2.handle(.command(.photoCancel), now: 16)
        #expect(c2.state == .idle)
        #expect(eCancel.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(eCancel.contains { if case .showPrompt(nil) = $0 { return true }; return false })
        #expect(!eCancel.contains { if case .playPhrase = $0 { return true }; return false })
        #expect(eCancel.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.userCancelled) }; return false })
    }

    @Test("US5 Quickstart 7.4: 确认环节离开画面后说「好了」（无口型）仍放行进 waitingForFace(confirmed:true)，回来直接倒数")
    func readyAfterLeavingFrameWithSpeechEntersWaitingForFace() {
        var c = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c, facePresent: true, startTime: 10)

        // 用户离开画面后再说「好了」，镜头里无人脸因此不会产生 mouthActivity
        _ = c.handle(.facePresence(false), now: 13.0)
        _ = c.handle(.userSpeechStarted, now: 13.2)
        _ = c.handle(.userSpeechEnded, now: 13.6)
        _ = c.handle(.command(.photoReady), now: 13.8)
        let eWait = c.handle(.assistantSpeechEnded, now: 14.0)

        #expect(c.state == .waitingForFace(deadline: 24.0, confirmed: true))
        #expect(eWait.contains { if case .mouthDetection(false) = $0 { return true }; return false })
        #expect(eWait.contains { if case .resumeGestures = $0 { return true }; return false })
        #expect(eWait.contains { if case .playPhrase(.whereAreYou, interruptible: true) = $0 { return true }; return false })
        #expect(eWait.contains { if case .showPrompt("你在哪呀？") = $0 { return true }; return false })

        // 回到画面后直接进入倒数 3
        let eBack = c.handle(.facePresence(true), now: 16.5)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 16.5, audioDone: false))
        #expect(eBack.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })
        #expect(eBack.contains { if case .showPrompt("3") = $0 { return true }; return false })
    }

    @Test("US5: 倒数中短暂丢脸（< 0.5s）后人脸恢复，清零丢失计时并继续正常倒数")
    func countdownBriefFaceLossUnderToleranceContinues() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10) // beat3 at t=14

        // 14.2 丢脸，14.45（0.25s < 0.5s）恢复
        _ = c.handle(.facePresence(false), now: 14.2)
        #expect(c.handle(.tick, now: 14.4).isEmpty)
        #expect(c.handle(.facePresence(true), now: 14.45).isEmpty)

        // 即使到达 14.8（原丢脸时刻 + 0.6s > 0.5s）也不得误回退 waitingForFace
        _ = c.handle(.phraseFinished(.beat3), now: 14.6)
        #expect(c.handle(.tick, now: 14.8).isEmpty)
        #expect(c.state == .countingDown(beat: .three, beatStartedAt: 14, audioDone: true))

        // 满 1s 正常推进到 beat2
        let eNext = c.handle(.tick, now: 15.0)
        #expect(c.state == .countingDown(beat: .two, beatStartedAt: 15.0, audioDone: false))
        #expect(eNext.contains { if case .playPhrase(.beat2, interruptible: false) = $0 { return true }; return false })
    }

    @Test("US5 Quickstart 7.3: 倒数中丢脸超过 0.5s 完整清理并提示「你在哪呀？」，回来后重新问「准备好了吗？」")
    func countdownFaceLossOverToleranceWaitsAndReasksOnReturn() {
        var c = PhotoFlowController()
        _ = advanceToCountingDown(controller: &c, startTime: 10) // beat3 at t=14

        _ = c.handle(.facePresence(false), now: 14.2)
        let eLost = c.handle(.tick, now: 14.8) // 0.6s > 0.5s
        #expect(c.state == .waitingForFace(deadline: 24.8, confirmed: false))
        #expect(eLost.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eLost.contains { if case .countdownKeywordListening(false) = $0 { return true }; return false })
        #expect(eLost.contains { if case .releaseReplies(let t) = $0 { return t == .infinity }; return false })
        #expect(eLost.contains { if case .mouthDetection(false) = $0 { return true }; return false })
        #expect(eLost.contains { if case .resumeGestures = $0 { return true }; return false })
        #expect(eLost.contains { if case .playPhrase(.whereAreYou, interruptible: true) = $0 { return true }; return false })
        #expect(eLost.contains { if case .showPrompt("你在哪呀？") = $0 { return true }; return false })

        // 人脸回来 → 重新进入 awaitingReady(asks: 1) 并问「准备好了吗？」
        let eReturn = c.handle(.facePresence(true), now: 17.0)
        guard case .awaitingReady(let confirm) = c.state else {
            Issue.record("Expected awaitingReady after face returns from countdown loss, got \(c.state)")
            return
        }
        #expect(confirm.asks == 1)
        #expect(eReturn.contains { if case .mouthDetection(true) = $0 { return true }; return false })
        #expect(eReturn.contains { if case .suspendGestures = $0 { return true }; return false })
        #expect(eReturn.contains { if case .playPhrase(.askReady, interruptible: true) = $0 { return true }; return false })
        #expect(eReturn.contains { if case .showPrompt("准备好了吗？") = $0 { return true }; return false })
    }

    @Test("US5 SC-008: 相册权限被拒时无论是否有人脸均 0 次进入确认环节或开启预览")
    func permissionDeniedNeverEntersConfirmOrPreview() {
        for facePresent in [true, false] {
            var c = PhotoFlowController()
            _ = c.handle(.facePresence(facePresent), now: 10)
            _ = c.handle(.command(.photo), now: 10)
            _ = c.handle(.assistantSpeechEnded, now: 11)
            let effects = c.handle(.permission(.denied), now: 12)

            #expect(c.state == .idle)
            #expect(effects.contains { if case .playPhrase(.noPermission, interruptible: true) = $0 { return true }; return false })
            #expect(effects.contains { if case .showSettingsButton = $0 { return true }; return false })
            #expect(effects.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.permissionDenied) && a.asks == 0 }; return false })

            // SC-008 核心断言：0 次进入确认或取景
            #expect(!effects.contains { if case .showPreview(true) = $0 { return true }; return false })
            #expect(!effects.contains { if case .mouthDetection(true) = $0 { return true }; return false })
            #expect(!effects.contains { if case .suspendGestures = $0 { return true }; return false })
            #expect(!effects.contains { if case .playPhrase(.askReady, interruptible: true) = $0 { return true }; return false })
            #expect(!effects.contains { if case .playPhrase(.whereAreYou, interruptible: true) = $0 { return true }; return false })
        }
    }

    @Test("US5 PF-6: waitingForFace(confirmed:false/true) 收到 muted 与 interrupted 成对清理预览、提示与形象动作")
    func waitingForFaceInterruptedAndMutedCleanup() {
        // 1) waitingForFace(confirmed: false) + muted
        var c1 = PhotoFlowController()
        let eWait1 = advanceToAwaitingReady(controller: &c1, facePresent: false, startTime: 10)
        #expect(eWait1.contains { if case .showPrompt("你在哪呀？") = $0 { return true }; return false })
        let eMuted = c1.handle(.muted, now: 15)
        #expect(c1.state == .idle)
        #expect(eMuted.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eMuted.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(eMuted.contains { if case .showPrompt(nil) = $0 { return true }; return false })
        #expect(eMuted.contains { if case .endAvatarCue = $0 { return true }; return false })
        #expect(eMuted.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.muted) }; return false })

        // 2) waitingForFace(confirmed: true) + interrupted
        var c2 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c2, facePresent: true, startTime: 10)
        _ = c2.handle(.facePresence(false), now: 13)
        _ = c2.handle(.command(.photoReady), now: 13.5)
        _ = c2.handle(.assistantSpeechEnded, now: 14)
        let eInterrupted = c2.handle(.interrupted, now: 16)
        #expect(c2.state == .idle)
        #expect(eInterrupted.contains { if case .stopPhrase = $0 { return true }; return false })
        #expect(eInterrupted.contains { if case .showPreview(false) = $0 { return true }; return false })
        #expect(eInterrupted.contains { if case .showPrompt(nil) = $0 { return true }; return false })
        #expect(eInterrupted.contains { if case .endAvatarCue = $0 { return true }; return false })
        #expect(eInterrupted.contains { if case .record(let a) = $0 { return a.outcome == .cancelled(.interrupted) }; return false })
    }

    @Test("US5 C5 竞态回归：离画说完「好了」在命令到达前回画仍放行；在画内遇无口型杂音后低头离画仍拦截")
    func readyFaceTransitionRaceDuringSpeechAndCommand() {
        // 1) 离画说完「好了」→ 命令到达前走回画面 → 说话期间无人脸，放行并直接倒数
        var c1 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c1, facePresent: true, startTime: 10)
        _ = c1.handle(.facePresence(false), now: 13.0)
        _ = c1.handle(.userSpeechStarted, now: 13.2)
        _ = c1.handle(.userSpeechEnded, now: 13.5)
        // 模型返回 <cmd:photoReady> 前用户已走回画面
        _ = c1.handle(.facePresence(true), now: 13.7)
        _ = c1.handle(.command(.photoReady), now: 13.8)
        let eStart = c1.handle(.assistantSpeechEnded, now: 14.0)
        #expect(c1.state == .countingDown(beat: .three, beatStartedAt: 14.0, audioDone: false))
        #expect(eStart.contains { if case .playPhrase(.beat3, interruptible: false) = $0 { return true }; return false })

        // 2) 人在画面内时电视杂音触发（无口型）→ 命令到达前用户恰好低头离画 → 说话期间有人脸，C5 仍拦截
        var c2 = PhotoFlowController()
        _ = advanceToAwaitingReady(controller: &c2, facePresent: true, startTime: 10)
        _ = c2.handle(.userSpeechStarted, now: 13.2)
        _ = c2.handle(.userSpeechEnded, now: 13.5)
        _ = c2.handle(.facePresence(false), now: 13.7)
        #expect(c2.handle(.command(.photoReady), now: 13.8).isEmpty)
        _ = c2.handle(.assistantSpeechEnded, now: 14.0)
        guard case .awaitingReady(let confirm) = c2.state else {
            Issue.record("Expected to remain awaitingReady when ambient voice occurred while face was present")
            return
        }
        #expect(!confirm.readyPending)
    }
}
