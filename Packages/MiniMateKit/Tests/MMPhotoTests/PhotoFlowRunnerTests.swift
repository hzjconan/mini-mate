import CoreGraphics
import Foundation
import ImageIO
import MMCore
import MMPerception
import Testing
import UniformTypeIdentifiers
@testable import MMPhoto

private actor StubCaptureSource: PhotoCaptureSource {
    let captureMethod: CaptureMethod = .highResolution
    private let result: Result<CapturedPhoto, any Error>
    private let delay: Duration
    private(set) var captureCount = 0
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?

    init(result: Result<CapturedPhoto, any Error>, delay: Duration = .zero) {
        self.result = result
        self.delay = delay
    }

    nonisolated func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame> {
        AsyncStream { $0.finish() }
    }

    func capture() async throws -> CapturedPhoto {
        captureCount += 1
        startedAt = Date()
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        finishedAt = Date()
        return try result.get()
    }
}

private actor DelayedAvatarSnapshotter: AvatarSnapshotter {
    enum StubError: Error, Sendable {
        case renderFailed
    }

    private let delay: Duration
    private let shouldFail: Bool
    private let base = FakeAvatarSnapshotter()
    private(set) var requestedPixelHeights: [Int] = []
    private(set) var startedAt: Date?
    private(set) var finishedAt: Date?

    init(delay: Duration = .zero, shouldFail: Bool = false) {
        self.delay = delay
        self.shouldFail = shouldFail
    }

    func snapshot(pixelHeight: Int) async throws -> AvatarSnapshot {
        requestedPixelHeights.append(pixelHeight)
        startedAt = Date()
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        finishedAt = Date()
        if shouldFail {
            throw StubError.renderFailed
        }
        return try await base.snapshot(pixelHeight: pixelHeight)
    }
}

private struct StubMouthSource: MouthActivitySource {
    func mouthActivity() -> AsyncStream<MouthActivityFrame> {
        AsyncStream { $0.finish() }
    }
}

private final class LiveMouthSource: MouthActivitySource, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<MouthActivityFrame>.Continuation?
    private(set) var subscribeCount = 0

    func mouthActivity() -> AsyncStream<MouthActivityFrame> {
        let (stream, cont) = AsyncStream<MouthActivityFrame>.makeStream()
        lock.lock()
        subscribeCount += 1
        continuation = cont
        lock.unlock()
        return stream
    }

    func yield(_ frame: MouthActivityFrame) {
        lock.lock()
        let cont = continuation
        lock.unlock()
        cont?.yield(frame)
    }

    func finish() {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.finish()
    }
}

private final class FakeCountdownKeywordListener: CountdownKeywordListening, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<CountdownVoiceIntent>.Continuation?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func startListening() -> AsyncStream<CountdownVoiceIntent> {
        let (stream, cont) = AsyncStream<CountdownVoiceIntent>.makeStream()
        lock.lock()
        startCount += 1
        continuation = cont
        lock.unlock()
        return stream
    }

    func stopListening() {
        lock.lock()
        stopCount += 1
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.finish()
    }

    func yield(_ intent: CountdownVoiceIntent) {
        lock.lock()
        let cont = continuation
        lock.unlock()
        cont?.yield(intent)
    }
}

private actor ControllableCountdownVoice: CountdownVoice {
    struct PlayCall: Sendable {
        let phrase: PhotoPhrase
        let turnID: UUID
        let interruptible: Bool
    }

    private(set) var playCalls: [PlayCall] = []
    private(set) var stoppedTurnIDs: [UUID] = []
    private var continuations: [UUID: CheckedContinuation<PlaybackResult, Never>] = [:]
    private let stopDelay: Duration

    init(stopDelay: Duration = .zero) {
        self.stopDelay = stopDelay
    }

    func isReady() async -> Bool { true }

    func play(_ phrase: PhotoPhrase, turnID: UUID, interruptible: Bool) async -> PlaybackResult {
        playCalls.append(PlayCall(phrase: phrase, turnID: turnID, interruptible: interruptible))
        return await withCheckedContinuation { continuation in
            continuations[turnID] = continuation
        }
    }

    func stop(turnID: UUID) async {
        if stopDelay > .zero {
            try? await Task.sleep(for: stopDelay)
        }
        stoppedTurnIDs.append(turnID)
        if let cont = continuations.removeValue(forKey: turnID) {
            cont.resume(returning: .stopped)
        }
    }

    func complete(phrase: PhotoPhrase) {
        guard let call = playCalls.last(where: { $0.phrase == phrase }),
              let cont = continuations.removeValue(forKey: call.turnID)
        else { return }
        cont.resume(returning: .completed)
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

    @Test("US4/T042: enableComposite: true 时原图与合影版在同一事务内写入，格式随数据传递且默认请求 768px 快照")
    func compositeEnabledWritesBothOriginalAndComposite() async throws {
        let captureDate = Date()
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: captureDate.timeIntervalSinceReferenceDate,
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

        #expect(await snapshotter.requestedPixelHeights == [768])
        #expect(library.writes.count == 1)
        let write = library.writes[0]
        #expect(!write.original.data.isEmpty)
        #expect(write.original.uti == .heic || write.original.uti == .jpeg)
        guard let composite = write.composite else {
            Issue.record("expected composite image to be written in same transaction")
            return
        }
        #expect(!composite.data.isEmpty)
        #expect(composite.uti == .heic || composite.uti == .jpeg)
        #expect(write.original.uti == composite.uti)
        #expect(abs(write.creationDate.timeIntervalSince(captureDate)) < 2)

        let thumbnail = effects.compactMap { if case .showThumbnail(let r) = $0 { return r }; return nil }.first
        #expect(thumbnail?.composite != nil)
        #expect(thumbnail?.compositeFailure == nil)

        let record = effects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .saved)
        #expect(record?.compositeOK == true)
    }

    @Test("US4/T042: 快照超时（AS-4）时优雅降级只写原图，记录 compositeFailure 且流程正常完成")
    func compositeSnapshotTimeoutFallsBackToOriginalOnly() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let slowSnapshotter = DelayedAvatarSnapshotter(delay: .seconds(5))

        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: slowSnapshotter,
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: true,
            enableMouthListening: false,
            tickInterval: .milliseconds(20),
            snapshotTimeout: .milliseconds(40)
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
        #expect(library.writes[0].composite == nil)
        let thumbnail = effects.compactMap { if case .showThumbnail(let r) = $0 { return r }; return nil }.first
        #expect(thumbnail?.composite == nil)
        #expect(thumbnail?.compositeFailure == "snapshot_timeout")
        let record = effects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .saved)
        #expect(record?.compositeOK == false)
    }

    @Test("US4/T042: 快照抛错时优雅降级只写原图，记录 compositeFailure 且流程正常完成")
    func compositeSnapshotFailureFallsBackToOriginalOnly() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let failingSnapshotter = DelayedAvatarSnapshotter(shouldFail: true)

        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: failingSnapshotter,
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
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
        #expect(library.writes[0].composite == nil)
        let thumbnail = effects.compactMap { if case .showThumbnail(let r) = $0 { return r }; return nil }.first
        #expect(thumbnail?.composite == nil)
        #expect(thumbnail?.compositeFailure != nil)
        let record = effects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .saved)
        #expect(record?.compositeOK == false)
    }

    @Test("US4/T042: enableComposite: true 下相册写入失败时两张均不写入并落入 saveFailed")
    func compositeSaveFailureEmitsSaveFailed() async throws {
        enum DiskError: Error { case writeFailed }
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let library = InMemoryLibraryWriter(authorization: .authorized, saveError: DiskError.writeFailed)

        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: true,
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

        #expect(attempt?.outcome == .failed(.saveFailed))
        #expect(library.writes.isEmpty)
    }

    @Test("US4/T042 (RN-3/AS-1): capture 与 snapshot 同一时刻并行启动而非串行等待")
    func captureAndSnapshotRunInParallel() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo), delay: .milliseconds(120))
        let snapshotter = DelayedAvatarSnapshotter(delay: .milliseconds(120))
        let library = InMemoryLibraryWriter(authorization: .authorized)

        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: snapshotter,
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: true,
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

        #expect(attempt?.outcome == .saved)
        #expect(attempt?.compositeOK == true)
        let captureStart = try #require(await capture.startedAt)
        let captureFinish = try #require(await capture.finishedAt)
        let snapshotStart = try #require(await snapshotter.startedAt)
        let snapshotFinish = try #require(await snapshotter.finishedAt)
        // 并行执行时，两者的时间区间必定重叠（彼此都在对方结束前已启动）
        #expect(captureStart < snapshotFinish)
        #expect(snapshotStart < captureFinish)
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

    @Test("RN-5/C9: enableMouthListening 开启后，真实口型检测+端侧暂停关键词停止倒数、取消倒数音并记录 R7 stopLatency")
    func mouthListeningStopsCountdownAndRecordsStopLatency() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let keywords = FakeCountdownKeywordListener()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = ControllableCountdownVoice(stopDelay: .milliseconds(25))
        let feedback = FakeAudioFeedback()
        let gestures = FakeGestureSuspending()
        let replies = FakeReplyHolding()
        let snapshotter = FakeAvatarSnapshotter()

        let fastARKitParams = SpeakingMotionParams(
            window: 0.5,
            minSamples: 4,
            minStdDev: 0.04,
            minPeakToPeak: 0.12,
            minDirectionChanges: 1,
            directionEpsilon: 0.01
        )
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.5, reaskInterval: 5.0, thumbnailDuration: 0.1),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: snapshotter,
            library: library,
            voice: voice,
            feedback: feedback,
            gestures: gestures,
            replies: replies,
            countdownKeywords: keywords,
            enableComposite: false,
            enableMouthListening: true,
            arkitMouthParams: fastARKitParams,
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
        try await Task.sleep(for: .milliseconds(60))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))

        // 进入 beat3 倒数后：人声打开 + ARKit 口型反复开合 + 端侧识别命中暂停关键词
        convCont.yield(.userSpeechStarted)
        try await Task.sleep(for: .milliseconds(30))
        let opennesses: [Float] = [0.05, 0.35, 0.08, 0.40, 0.06]
        for (idx, openness) in opennesses.enumerated() {
            mouth.yield(MouthActivityFrame(
                timestamp: 10.0 + Double(idx) * 0.04,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: openness)]
            ))
        }
        try await Task.sleep(for: .milliseconds(30))
        keywords.yield(.pause)
        try await Task.sleep(for: .milliseconds(100))

        // 确认已回到 awaitingReady，且 beat3 被主动停播、关键词监听已关闭、replies 按有限时间戳释放
        let stateAfterStop = await runner.currentState
        guard case .awaitingReady(let confirm) = stateAfterStop else {
            Issue.record("Expected awaitingReady after mouth+keyword stop, got \(stateAfterStop)")
            convCont.finish(); percCont.finish(); ctrlCont.finish(); mouth.finish()
            await runTask.value
            return
        }
        #expect(confirm.asks == 0)
        #expect(keywords.startCount == 1)
        #expect(keywords.stopCount >= 1)
        #expect(!(await voice.stoppedTurnIDs.isEmpty))
        #expect(replies.events.contains { if case .release(let cutoff) = $0 { return cutoff.isFinite }; return false })

        // 取消结束流程，检查 PhotoAttempt 指标含 countdownStops == 1 与 R7 stopLatency
        convCont.yield(.assistantCommand(.photoCancel))
        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        #expect(attempt?.outcome == .cancelled(.userCancelled))
        #expect(attempt?.countdownStops == 1)
        #expect(attempt?.stopLatency.count == 1)
        if let latency = attempt?.stopLatency.first {
            #expect(PhotoAttemptMetricsFormatter.durationMilliseconds(latency) >= 15)
        }
    }

    @Test("RN-5 环境声过滤：enableMouthListening 开启但口型安静时，人声不停止倒数并计入 ambientVoiceIgnored")
    func quietMouthIgnoresAmbientVoiceDuringCountdown() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = SilentCountdownVoice()
        let feedback = FakeAudioFeedback()
        let gestures = FakeGestureSuspending()
        let replies = FakeReplyHolding()

        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: voice,
            feedback: feedback,
            gestures: gestures,
            replies: replies,
            enableComposite: false,
            enableMouthListening: true,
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
        try await Task.sleep(for: .milliseconds(60))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))

        // 倒数期间只给安静闭嘴帧 + 环境声开闭闸门 → 不停止倒数，最终正常保存
        for idx in 0..<6 {
            mouth.yield(MouthActivityFrame(
                timestamp: 20.0 + Double(idx) * 0.02,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: 0.02)]
            ))
        }
        convCont.yield(.userSpeechStarted)
        try await Task.sleep(for: .milliseconds(30))
        convCont.yield(.userSpeechEnded)

        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        #expect(attempt?.outcome == .saved)
        #expect(attempt?.countdownStops == 0)
        #expect((attempt?.ambientVoiceIgnored ?? 0) >= 1)
        #expect(library.writes.count == 1)
    }

    @Test("RN-2: 问句被用户打断返回 .stopped 时不送入 phraseFinished，不触发 5s 自动再问")
    func stoppedAskPhraseDoesNotStartReaskTimer() async throws {
        let capture = StubCaptureSource(result: .failure(PhotoCaptureError.captureFailed))
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = ControllableCountdownVoice()
        let runner = PhotoFlowRunner(
            script: CountdownScript(reaskInterval: 0.08, replyWaitTimeout: 5.0),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: voice,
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

        let runTask = Task {
            await runner.run(conversation: convStream, perception: percStream, controls: ctrlStream)
        }

        percCont.yield(makeFaceFeatures(tracked: true))
        try await Task.sleep(for: .milliseconds(30))
        convCont.yield(.assistantCommand(.photo))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))

        // 用户开口打断 askReady → voice.stop 返回 .stopped
        convCont.yield(.userSpeechStarted)
        try await Task.sleep(for: .milliseconds(160))

        // 超过 reaskInterval（0.08s）仍只问过 1 次，未因 .stopped 启动再问
        let askCount = await voice.playCalls.filter { $0.phrase == .askReady }.count
        #expect(askCount == 1)

        convCont.yield(.assistantCommand(.photoCancel))
        try await Task.sleep(for: .milliseconds(30))
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        await runTask.value
    }

    @Test("R7 混合停播：awaitingReady 打断 askReady 与倒数喊停共存时 stopLatency 计数与真实耗时准确无泄漏")
    func awaitingReadyInterruptThenCountdownStopRecordsExactStopLatency() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let keywords = FakeCountdownKeywordListener()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = ControllableCountdownVoice(stopDelay: .milliseconds(25))
        let fastARKitParams = SpeakingMotionParams(
            window: 0.5,
            minSamples: 4,
            minStdDev: 0.04,
            minPeakToPeak: 0.12,
            minDirectionChanges: 1,
            directionEpsilon: 0.01
        )
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.5, reaskInterval: 5.0, thumbnailDuration: 0.1),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: voice,
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            countdownKeywords: keywords,
            enableComposite: false,
            enableMouthListening: true,
            arkitMouthParams: fastARKitParams,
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
        try await Task.sleep(for: .milliseconds(60))

        // 1) awaitingReady 阶段用户本人张口打断 askReady 并确认（满足 C5 口型校验，触发非倒数期 .stopPhrase）
        convCont.yield(.userSpeechStarted)
        let readyOpennesses: [Float] = [0.05, 0.35, 0.08, 0.40, 0.06]
        for (idx, openness) in readyOpennesses.enumerated() {
            mouth.yield(MouthActivityFrame(
                timestamp: 20.0 + Double(idx) * 0.04,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: openness)]
            ))
        }
        try await Task.sleep(for: .milliseconds(40))
        convCont.yield(.userSpeechEnded)
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))

        // 2) 进入倒数后口型+端侧暂停关键词喊停（触发倒数期 .stopPhrase）
        convCont.yield(.userSpeechStarted)
        try await Task.sleep(for: .milliseconds(20))
        let opennesses: [Float] = [0.05, 0.35, 0.08, 0.40, 0.06]
        for (idx, openness) in opennesses.enumerated() {
            mouth.yield(MouthActivityFrame(
                timestamp: 30.0 + Double(idx) * 0.04,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: openness)]
            ))
        }
        try await Task.sleep(for: .milliseconds(30))
        keywords.yield(.pause)
        try await Task.sleep(for: .milliseconds(100))

        convCont.yield(.assistantCommand(.photoCancel))
        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        #expect(attempt?.outcome == .cancelled(.userCancelled))
        #expect(attempt?.countdownStops == 1)
        #expect(attempt?.stopLatency.count == 1)
        if let latency = attempt?.stopLatency.first {
            #expect(PhotoAttemptMetricsFormatter.durationMilliseconds(latency) >= 15)
        }
    }

    @Test("C7/C8 端到端: 倒数期间张口说任意无关话（未命中关键词）不停止倒数，顺利完成拍摄保存")
    func countdownArbitrarySpeechWithMouthDoesNotStopAndCompletesSave() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let keywords = FakeCountdownKeywordListener()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let fastARKitParams = SpeakingMotionParams(
            window: 0.5,
            minSamples: 4,
            minStdDev: 0.04,
            minPeakToPeak: 0.12,
            minDirectionChanges: 1,
            directionEpsilon: 0.01
        )
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, beatOneInterval: 0.08, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            countdownKeywords: keywords,
            enableComposite: false,
            enableMouthListening: true,
            arkitMouthParams: fastARKitParams,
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
        try await Task.sleep(for: .milliseconds(60))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(40))

        // 倒数中张口说话（「茄子」/「讲个笑话」），但不触发 keywords.yield
        convCont.yield(.userSpeechStarted)
        let opennesses: [Float] = [0.05, 0.35, 0.08, 0.40, 0.06]
        for (idx, openness) in opennesses.enumerated() {
            mouth.yield(MouthActivityFrame(
                timestamp: 40.0 + Double(idx) * 0.02,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: openness)]
            ))
        }
        convCont.yield(.userSpeechEnded)

        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        #expect(attempt?.outcome == .saved)
        #expect(attempt?.countdownStops == 0)
        #expect(keywords.startCount == 1)
        #expect(keywords.stopCount >= 1)
        #expect(library.writes.count == 1)
    }

    @Test("C10 端到端: 倒数期间张口命中端侧取消关键词立即退出拍照流程")
    func countdownCancelKeywordWithMouthExitsCleanly() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [CGRect(x: 0.25, y: 0.25, width: 0.3, height: 0.3)]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let keywords = FakeCountdownKeywordListener()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let fastARKitParams = SpeakingMotionParams(
            window: 0.5,
            minSamples: 4,
            minStdDev: 0.04,
            minPeakToPeak: 0.12,
            minDirectionChanges: 1,
            directionEpsilon: 0.01
        )
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.5, beatOneInterval: 0.8, thumbnailDuration: 0.1),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: ControllableCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            countdownKeywords: keywords,
            enableComposite: false,
            enableMouthListening: true,
            arkitMouthParams: fastARKitParams,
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
        try await Task.sleep(for: .milliseconds(60))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))

        let opennesses: [Float] = [0.05, 0.35, 0.08, 0.40, 0.06]
        for (idx, openness) in opennesses.enumerated() {
            mouth.yield(MouthActivityFrame(
                timestamp: 50.0 + Double(idx) * 0.04,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: openness)]
            ))
        }
        try await Task.sleep(for: .milliseconds(30))
        keywords.yield(.cancel)

        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        #expect(attempt?.outcome == .cancelled(.userCancelled))
        #expect(keywords.startCount == 1)
        #expect(keywords.stopCount >= 1)
        #expect(library.writes.isEmpty)
    }

    // MARK: - US6 多人端到端集成测试（T049）

    private func makeSolidImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: r, green: g, blue: b, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func decodeImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func renderRGBA(_ image: CGImage) -> [UInt8] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }

    private func sampleRGB(pixels: [UInt8], width: Int, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let offset = (y * width + x) * 4
        return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
    }

    private func countGreenPixels(pixels: [UInt8]) -> Int {
        var count = 0
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let r = pixels[idx]
            let g = pixels[idx + 1]
            let b = pixels[idx + 2]
            if g > 170 && r < 90 && b < 90 {
                count += 1
            }
        }
        return count
    }

    @Test("US6/T049: 多人倒数中 ARKit 主人脸离开但 Vision 仍有一人留在画面，倒数继续完成保存并记录 maxFaceCount")
    func multiPersonOneLeavesDuringCountdownContinues() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: [
                CGRect(x: 0.1, y: 0.2, width: 0.25, height: 0.25),
                CGRect(x: 0.6, y: 0.2, width: 0.25, height: 0.25),
            ]
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let library = InMemoryLibraryWriter(authorization: .authorized)

        let runner = PhotoFlowRunner(
            script: CountdownScript(
                beatInterval: 0.12,
                beatOneInterval: 0.15,
                faceLostTolerance: 0.06,
                thumbnailDuration: 0.08
            ),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: false,
            enableMouthListening: true,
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

        // 进入流程并上报 Vision 双人脸
        percCont.yield(makeFaceFeatures(tracked: true))
        try await Task.sleep(for: .milliseconds(30))
        convCont.yield(.assistantCommand(.photo))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))
        mouth.yield(MouthActivityFrame(
            timestamp: 100.0,
            channel: .vision,
            faces: [
                FaceMouthSample(trackID: 1, rect: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
                FaceMouthSample(trackID: 2, rect: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
            ]
        ))
        try await Task.sleep(for: .milliseconds(30))

        // 确认开始倒数
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(30))

        // 倒数中途 ARKit 丢失主脸，但 Vision 仍持续检测到第 2 张人脸（超过 faceLostTolerance=0.06s）
        percCont.yield(makeFaceFeatures(tracked: false))
        for idx in 1...4 {
            mouth.yield(MouthActivityFrame(
                timestamp: 100.0 + Double(idx) * 0.04,
                channel: .vision,
                faces: [
                    FaceMouthSample(trackID: 2, rect: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
                ]
            ))
            try await Task.sleep(for: .milliseconds(35))
        }

        let effects = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        let record = effects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .saved)
        #expect(record?.maxFaceCount == 2)
        #expect(library.writes.count == 1)
        let showedWhereAreYou = effects.contains {
            if case .showPrompt(let text) = $0 { return text == "你在哪呀？" }
            return false
        }
        #expect(!showedWhereAreYou)
    }

    @Test("US6/T049: 多人倒数中所有人全部离开（ARKit 与 Vision 均无人脸）超过容忍后停止倒数并进入 waitingForFace")
    func multiPersonAllLeaveDuringCountdownStopsAndWaits() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: []
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = ControllableCountdownVoice()

        let runner = PhotoFlowRunner(
            script: CountdownScript(
                beatInterval: 0.5,
                beatOneInterval: 0.8,
                faceWaitTimeout: 5.0,
                faceLostTolerance: 0.06,
                thumbnailDuration: 0.08
            ),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: voice,
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: false,
            enableMouthListening: true,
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
        try await Task.sleep(for: .milliseconds(60))
        mouth.yield(MouthActivityFrame(
            timestamp: 200.0,
            channel: .vision,
            faces: [
                FaceMouthSample(trackID: 1, rect: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
                FaceMouthSample(trackID: 2, rect: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
            ]
        ))
        try await Task.sleep(for: .milliseconds(30))

        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(40))

        // 两路人脸同时消失超过 faceLostTolerance（0.06s），轮询等待状态收敛（避免 CI 调度抖动）
        percCont.yield(makeFaceFeatures(tracked: false))
        mouth.yield(MouthActivityFrame(timestamp: 200.2, channel: .vision, faces: []))
        var stateAfterLeave = await runner.currentState
        for _ in 0..<75 {
            if case .waitingForFace = stateAfterLeave { break }
            try await Task.sleep(for: .milliseconds(20))
            stateAfterLeave = await runner.currentState
        }
        guard case .waitingForFace(_, let confirmed) = stateAfterLeave else {
            Issue.record("Expected waitingForFace after all faces left, got \(stateAfterLeave)")
            convCont.finish(); percCont.finish(); ctrlCont.finish(); mouth.finish()
            await runTask.value
            return
        }
        #expect(confirmed == false)

        convCont.yield(.assistantCommand(.photoCancel))
        let effects = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        let showedWhereAreYou = effects.contains {
            if case .showPrompt(let text) = $0 { return text == "你在哪呀？" }
            return false
        }
        #expect(showedWhereAreYou)
        let record = effects.compactMap { if case .record(let a) = $0 { return a }; return nil }.first
        #expect(record?.outcome == .cancelled(.userCancelled))
        #expect(record?.maxFaceCount == 2)
        #expect(library.writes.isEmpty)
    }

    @Test("US6/T049: 多人倒数中非主脸（Vision trackID 2）张口并命中暂停关键词，立即停倒数回到 awaitingReady")
    func multiPersonSecondaryVisionFaceStopsCountdown() async throws {
        let photo = CapturedPhoto(
            image: makeTestImage(),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: []
        )
        let capture = StubCaptureSource(result: .success(photo))
        let mouth = LiveMouthSource()
        let keywords = FakeCountdownKeywordListener()
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let voice = ControllableCountdownVoice(stopDelay: .milliseconds(25))

        let fastVisionParams = SpeakingMotionParams(
            window: 0.5,
            minSamples: 4,
            minStdDev: 0.04,
            minPeakToPeak: 0.12,
            minDirectionChanges: 1,
            directionEpsilon: 0.01
        )
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.5, reaskInterval: 5.0, thumbnailDuration: 0.1),
            clock: SystemClock(),
            capture: capture,
            mouth: mouth,
            snapshotter: FakeAvatarSnapshotter(),
            library: library,
            voice: voice,
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            countdownKeywords: keywords,
            enableComposite: false,
            enableMouthListening: true,
            visionMouthParams: fastVisionParams,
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
        try await Task.sleep(for: .milliseconds(60))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)
        try await Task.sleep(for: .milliseconds(60))

        // 负向对照：全员闭嘴时仅命中端侧暂停关键词，不得中断倒数（确保后续暂停真正依赖 Vision 第 2 人脸口型）
        convCont.yield(.userSpeechStarted)
        for idx in 0..<4 {
            let ts = 299.0 + Double(idx) * 0.08
            mouth.yield(MouthActivityFrame(
                timestamp: ts,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: 0.02)]
            ))
            mouth.yield(MouthActivityFrame(
                timestamp: ts,
                channel: .vision,
                faces: [
                    FaceMouthSample(trackID: 1, rect: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
                    FaceMouthSample(trackID: 2, rect: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
                ]
            ))
        }
        try await Task.sleep(for: .milliseconds(30))
        keywords.yield(.pause)
        try await Task.sleep(for: .milliseconds(60))
        if case .countingDown = await runner.currentState {
            // expected: 闭嘴时暂停词不生效
        } else {
            Issue.record("Expected still countingDown when all faces have closed mouths")
        }

        // 正向触发：ARKit 主脸与 Vision trackID 1 仍闭嘴，仅 Vision trackID 2 反复张口 + 端侧暂停关键词
        let opennesses: [Float] = [0.05, 0.35, 0.08, 0.40, 0.06]
        for (idx, openness) in opennesses.enumerated() {
            let ts = 300.0 + Double(idx) * 0.08
            mouth.yield(MouthActivityFrame(
                timestamp: ts,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: 0.02)]
            ))
            mouth.yield(MouthActivityFrame(
                timestamp: ts,
                channel: .vision,
                faces: [
                    FaceMouthSample(trackID: 1, rect: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.2), openness: 0.02),
                    FaceMouthSample(trackID: 2, rect: CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2), openness: openness),
                ]
            ))
        }
        try await Task.sleep(for: .milliseconds(40))
        keywords.yield(.pause)
        var stateAfterStop = await runner.currentState
        for _ in 0..<50 {
            if case .awaitingReady = stateAfterStop { break }
            try await Task.sleep(for: .milliseconds(20))
            stateAfterStop = await runner.currentState
        }

        guard case .awaitingReady = stateAfterStop else {
            Issue.record("Expected awaitingReady after secondary Vision face pause, got \(stateAfterStop)")
            convCont.finish(); percCont.finish(); ctrlCont.finish(); mouth.finish()
            await runTask.value
            return
        }
        #expect(!(await voice.stoppedTurnIDs.isEmpty))

        convCont.yield(.assistantCommand(.photoCancel))
        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        mouth.finish()
        await runTask.value

        #expect(attempt?.outcome == .cancelled(.userCancelled))
        #expect(attempt?.countdownStops == 1)
        #expect(attempt?.stopLatency.count == 1)
        #expect((attempt?.maxFaceCount ?? 0) >= 2)
    }

    private actor SolidGreenAvatarSnapshotter: AvatarSnapshotter {
        func snapshot(pixelHeight: Int) async throws -> AvatarSnapshot {
            let side = max(16, pixelHeight)
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            return AvatarSnapshot(image: context.makeImage()!, isLivePose: true)
        }
    }

    private func runCompositeForFaces(_ faceRects: [CGRect]) async throws -> CGImage {
        let photo = CapturedPhoto(
            image: makeSolidImage(width: 200, height: 200, r: 0, g: 0, b: 1),
            timestamp: Date().timeIntervalSinceReferenceDate,
            method: .highResolution,
            faceRects: faceRects
        )
        let capture = StubCaptureSource(result: .success(photo))
        let library = InMemoryLibraryWriter(authorization: .authorized)
        let runner = PhotoFlowRunner(
            script: CountdownScript(beatInterval: 0.05, thumbnailDuration: 0.08),
            clock: SystemClock(),
            capture: capture,
            mouth: StubMouthSource(),
            snapshotter: SolidGreenAvatarSnapshotter(),
            library: library,
            voice: SilentCountdownVoice(),
            feedback: FakeAudioFeedback(),
            gestures: FakeGestureSuspending(),
            replies: FakeReplyHolding(),
            enableComposite: true,
            enableMouthListening: false,
            tickInterval: .milliseconds(20),
            snapshotPixelHeight: 64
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
        try await Task.sleep(for: .milliseconds(60))
        convCont.yield(.assistantCommand(.photoReady))
        convCont.yield(.assistantSpeechEnded)

        let attempt = await uiTask.value
        convCont.finish()
        percCont.finish()
        ctrlCont.finish()
        await runTask.value

        #expect(attempt?.outcome == .saved)
        #expect(attempt?.compositeOK == true)
        let compositeData = try #require(library.writes.first?.composite?.data)
        return try #require(decodeImage(compositeData))
    }

    @Test("US6/T049: 多人脸 faceRects 传入 CornerPlacement，3 角占满时避让至空角，4 角占满时缩小至 20% 宽度")
    func multiPersonFaceRectsPassedToCornerPlacementAndAvoidsFaces() async throws {
        // 1) 3 张人脸占据右下、左下、右上（top-left 归一化坐标）→ 形象落在空余的左上角（30% 宽度 = 60x60）
        let threeCornerFaces: [CGRect] = [
            CGRect(x: 0.65, y: 0.65, width: 0.28, height: 0.28), // bottomRight
            CGRect(x: 0.05, y: 0.65, width: 0.28, height: 0.28), // bottomLeft
            CGRect(x: 0.65, y: 0.05, width: 0.28, height: 0.28), // topRight
        ]
        let composed3 = try await runCompositeForFaces(threeCornerFaces)
        let pixels3 = renderRGBA(composed3)

        // 左上角形象中心 (38, 38) 为绿色；三张人脸中心为纯蓝背景（未遮挡人脸）
        let topLeftPixel = sampleRGB(pixels: pixels3, width: composed3.width, x: 38, y: 38)
        #expect(topLeftPixel.g > 170 && topLeftPixel.b < 90)
        for center in [(158, 158), (38, 158), (158, 38)] {
            let p = sampleRGB(pixels: pixels3, width: composed3.width, x: center.0, y: center.1)
            #expect(p.b > 170 && p.g < 90)
        }
        let greenCount3 = countGreenPixels(pixels: pixels3)
        #expect(greenCount3 > 2800 && greenCount3 < 4400)

        // 2) 4 张人脸占满全部 4 角 → 形象缩小至 20% 宽度（40x40 = 1600 像素）
        let fourCornerFaces = threeCornerFaces + [
            CGRect(x: 0.05, y: 0.05, width: 0.28, height: 0.28), // topLeft
        ]
        let composed4 = try await runCompositeForFaces(fourCornerFaces)
        let pixels4 = renderRGBA(composed4)
        let greenCount4 = countGreenPixels(pixels: pixels4)
        #expect(greenCount4 > 1000 && greenCount4 < 2200)
        #expect(greenCount4 < greenCount3 * 2 / 3)
    }
}
