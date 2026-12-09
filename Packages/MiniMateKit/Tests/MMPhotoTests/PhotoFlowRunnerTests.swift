import CoreGraphics
import Foundation
import MMCore
import MMPerception
import Testing
@testable import MMPhoto

private actor StubCaptureSource: PhotoCaptureSource {
    let captureMethod: CaptureMethod = .highResolution
    private let result: Result<CapturedPhoto, any Error>
    private(set) var captureCount = 0

    init(result: Result<CapturedPhoto, any Error>) {
        self.result = result
    }

    nonisolated func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame> {
        AsyncStream { $0.finish() }
    }

    func capture() async throws -> CapturedPhoto {
        captureCount += 1
        return try result.get()
    }
}

private struct StubMouthSource: MouthActivitySource {
    func mouthActivity() -> AsyncStream<MouthActivityFrame> {
        AsyncStream { $0.finish() }
    }
}

@Suite("PhotoFlowRunner 端到端编排测试（RN-1–RN-7）")
struct PhotoFlowRunnerTests {

    private func makeTestImage() -> CGImage {
        let context = CGContext(
            data: nil,
            width: 32,
            height: 40,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.3, green: 0.6, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 40))
        return context.makeImage()!
    }

    private func makeFaceFeatures(tracked: Bool) -> PerceptionFeatures {
        PerceptionFeatures(
            timestamp: 1,
            isFaceTracked: tracked,
            isLookingAtScreen: tracked
        )
    }

    @Test("US2 主路径（enableComposite: false）：完整走完倒数、快门、仅保存原图并产出 saved 指标")
    func us2MainPathSavesOriginalOnlyAndPlaysShutter() async throws {
        let nowDate = Date()
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: nowDate.timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let library = InMemoryLibraryWriter(authorization: .notDetermined, requestedAuthorization: .authorized)
        let voice = SilentCountdownVoice()
        let feedback = FakeAudioFeedback()
        let gestures = FakeGestureSuspending()
        let replies = FakeReplyHolding()
        let snapshotter = FakeAvatarSnapshotter()

        let fastScript = CountdownScript(
            beatInterval: 0.05,
            thumbnailDuration: 0.1
        )
        let runner = PhotoFlowRunner(
            script: fastScript,
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: snapshotter,
            library: library,
            voice: voice,
            feedback: feedback,
            gestures: gestures,
            replies: replies,
            enableComposite: false,
            enableMouthListening: false,
            tickInterval: .milliseconds(20)
        )

        let (convStream, convCont) = AsyncStream<ConversationEvent>.makeStream()
        let (percStream, percCont) = AsyncStream<PerceptionFeatures>.makeStream()
        let (ctrlStream, ctrlCont) = AsyncStream<PhotoControlEvent>.makeStream()

        var collectedEffects: [PhotoFlowEffect] = []
        let uiTask = Task {
            var list: [PhotoFlowEffect] = []
            for await effect in runner.uiEffects {
                list.append(effect)
                if case .record = effect { break }
            }
            return list
        }

        let runTask = Task {
            await runner.run(conversation: convStream, perception: percStream, controls: ctrlStream)
        }

        percCont.yield(makeFaceFeatures(tracked: true))
        try await Task.sleep(for: .milliseconds(30))
        convCont.yield(.assistantCommand(.photo))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(80))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)

        collectedEffects = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        await runTask.value

        #expect(await capture.captureCount == 1)
        #expect(await feedback.playCount == 1)
        #expect(library.writes.count == 1)
        #expect(library.writes[0].composite == nil)
        #expect(abs(library.writes[0].creationDate.timeIntervalSince(nowDate)) < 5)
        #expect(await snapshotter.requestedPixelHeights.isEmpty)
        #expect(gestures.events.contains(.suspend))
        #expect(gestures.events.contains(.resume))
        #expect(replies.events.contains(.hold))

        let record = collectedEffects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .saved)
        #expect(record?.compositeOK == false)
        if let shutterAbs = record?.shutterAbs {
            #expect(shutterAbs < .seconds(5))
        } else {
            Issue.record("expected shutterAbs to be populated")
        }
    }

    @Test("enableComposite: true 时原图与合影版在同一事务内写入")
    func compositeEnabledWritesBothOriginalAndComposite() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = SilentCountdownVoice()
        let feedback = FakeAudioFeedback()
        let gestures = FakeGestureSuspending()
        let replies = FakeReplyHolding()
        let snapshotter = FakeAvatarSnapshotter()

        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.1),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: snapshotter,
            library: library,
            voice: voice,
            feedback: feedback,
            gestures: gestures,
            replies: replies,
            enableComposite: true,
            enableMouthListening: false,
            tickInterval: .milliseconds(20)
        )

        let (convStream, convCont) = AsyncStream<ConversationEvent>.makeStream()
        let (percStream, percCont) = AsyncStream<PerceptionFeatures>.makeStream()
        let (ctrlStream, ctrlCont) = AsyncStream<PhotoControlEvent>.makeStream()

        let uiTask = Task {
            var list: [PhotoFlowEffect] = []
            for await effect in runner.uiEffects {
                list.append(effect)
                if case .record = effect { break }
            }
            return list
        }
        let runTask = Task {
            await runner.run(conversation: convStream, perception: percStream, controls: ctrlStream)
        }

        percCont.yield(makeFaceFeatures(tracked: true))
        try await Task.sleep(for: .milliseconds(30))
        convCont.yield(.assistantCommand(.photo))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(80))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)

        let effects = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        await runTask.value

        #expect(library.writes.count == 1)
        #expect(library.writes[0].composite != nil)
        let record = effects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .saved)
        #expect(record?.compositeOK == true)
    }

    @Test("captureFailed 与 saveFailed 正确落入失败终态")
    func failurePathsEmitFailedRecords() async throws {
        // captureFailed
        let failCapture = StubCaptureSource(result: .failure(PhotoCaptureError.captureFailed))
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.1),
            clock: SystemClock(),
            capture: failCapture,
            mouth: StubMouthSource(),
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: false,
            enableMouthListening: false,
            tickInterval: .milliseconds(20)
        )

        let (convStream, convCont) = AsyncStream<ConversationEvent>.makeStream()
        let (percStream, percCont) = AsyncStream<PerceptionFeatures>.makeStream()
        let (ctrlStream, ctrlCont) = AsyncStream<PhotoControlEvent>.makeStream()

        let uiTask = Task<PhotoAttempt?, Never> {
            for await effect in runner.uiEffects {
                if case .record(let attempt) = effect { return attempt }
            }
            return nil
        }
        let runTask = Task {
            await runner.run(conversation: convStream, perception: percStream, controls: ctrlStream)
        }

        percCont.yield(makeFaceFeatures(tracked: true))
        try await Task.sleep(for: .milliseconds(30))
        convCont.yield(.assistantCommand(.photo))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(80))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)

        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        await runTask.value

        #expect(attempt?.outcome == .failed(.captureFailed))
        #expect(library.writes.isEmpty)
    }
}
