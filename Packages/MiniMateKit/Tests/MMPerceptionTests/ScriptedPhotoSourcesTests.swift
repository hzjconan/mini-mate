import CoreGraphics
import Foundation
import MMCore
import MMPerception
import Testing

private struct CaptureClock: MMCore.Clock {
    let onSleep: @Sendable (Duration) async throws -> Void

    var now: Date { Date(timeIntervalSinceReferenceDate: 0) }

    func sleep(for duration: Duration) async throws {
        try await onSleep(duration)
    }
}

struct ScriptedPhotoSourcesTests {
    private func image() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    @Test func captureReturnsConfiguredFrameAndWaitsOnce() async throws {
        let image = try image()
        let box = CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)
        let photo = CapturedPhoto(image: image, timestamp: 42, method: .currentFrame, faceRects: [box])
        let sleeps = AsyncStream<Duration>.makeStream()
        let source = ScriptedPhotoCaptureSource(
            captureMethod: .highResolution,
            result: .success(photo),
            delay: .milliseconds(123),
            clock: CaptureClock { sleeps.continuation.yield($0) }
        )

        let captured = try await source.capture()
        sleeps.continuation.finish()
        let durations = await Array(sleeps.stream)
        #expect(durations == [.milliseconds(123)])
        #expect(source.captureMethod == .highResolution)
        #expect(captured.image === image)
        #expect(captured.timestamp == 42)
        #expect(captured.method == .currentFrame)
        #expect(captured.faceRects == [box])
    }

    @Test(arguments: [
        PhotoCaptureError.sessionNotRunning, .captureFailed, .timeout,
    ])
    func captureThrowsConfiguredError(_ error: PhotoCaptureError) async {
        let source = ScriptedPhotoCaptureSource(captureMethod: .currentFrame, result: .failure(error))
        await #expect(throws: error) { try await source.capture() }
    }

    @Test func capturePropagatesCancellation() async {
        let sleeps = AsyncStream<Duration>.makeStream()
        let source = ScriptedPhotoCaptureSource(
            captureMethod: .currentFrame,
            result: .failure(.captureFailed),
            delay: .seconds(1),
            clock: CaptureClock {
                sleeps.continuation.yield($0)
                sleeps.continuation.finish()
                try await Task.sleep(for: .seconds(60))
            }
        )
        let capture = Task { try await source.capture() }
        var iterator = sleeps.stream.makeAsyncIterator()
        #expect(await iterator.next() == .seconds(1))
        capture.cancel()
        await #expect(throws: CancellationError.self) { try await capture.value }
    }

    @Test func previewThrottlesByTimestampAndReplaysIndependently() async throws {
        let image = try image()
        let frames = [Double.nan, 0, 0.05, 0.10, 0.10, 0.09, 0.12, 0.25].map {
            PreviewFrame(image: image, timestamp: $0)
        }
        let source = ScriptedPhotoCaptureSource(
            captureMethod: .currentFrame,
            result: .failure(.captureFailed),
            preview: frames
        )
        async let first = Array(source.previewFrames(maxFPS: 10))
        async let second = Array(source.previewFrames(maxFPS: 10))
        for received in await [first, second] {
            #expect(received.map(\.timestamp) == [0, 0.10, 0.25])
            #expect(received.allSatisfy { $0.image === image })
        }
        for fps in [0, -1, Double.infinity, Double.nan] {
            #expect(await Array(source.previewFrames(maxFPS: fps)).isEmpty)
        }
    }

    @Test func mouthFramesPreserveChannelsAndEmptyFacesInEachSubscription() async {
        let frames = [
            MouthActivityFrame(
                timestamp: 1,
                channel: .arkit,
                faces: [FaceMouthSample(trackID: 0, rect: nil, openness: 0.5)]
            ),
            MouthActivityFrame(timestamp: 1, channel: .vision, faces: []),
            MouthActivityFrame(timestamp: 2, channel: .arkit, faces: []),
        ]
        let source = ScriptedMouthActivitySource(frames: frames)
        async let first = Array(source.mouthActivity())
        async let second = Array(source.mouthActivity())
        #expect(await first == frames)
        #expect(await second == frames)
        #expect(await Array(ScriptedMouthActivitySource(frames: []).mouthActivity()).isEmpty)
    }

    @Test func includesExactPreviewBoundaryAtReferenceDateScale() async throws {
        let image = try image()
        let start = 1_080_000_000.0
        let boundary = start + 0.1
        let source = ScriptedPhotoCaptureSource(
            captureMethod: .currentFrame,
            result: .failure(.captureFailed),
            preview: [start, boundary.nextDown, boundary].map { PreviewFrame(image: image, timestamp: $0) }
        )
        #expect(await Array(source.previewFrames(maxFPS: 10)).map(\.timestamp) == [start, boundary])
    }
}

private extension Array where Element: Sendable {
    init(_ stream: AsyncStream<Element>) async {
        self.init()
        for await value in stream { append(value) }
    }
}
