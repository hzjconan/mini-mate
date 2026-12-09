import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
@testable import MMPerception
import Testing

struct PhotoImageConversionTests {
    private func makePixelBuffer(width: Int, height: Int, fill: (Int, Int) -> UInt8 = { x, y in UInt8((x + y) % 251) }) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        #expect(CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &output
        ) == kCVReturnSuccess)
        let buffer = try #require(output)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                base.storeBytes(of: fill(x, y), toByteOffset: offset, as: UInt8.self)
                base.storeBytes(of: UInt8(x % 251), toByteOffset: offset + 1, as: UInt8.self)
                base.storeBytes(of: UInt8(y % 251), toByteOffset: offset + 2, as: UInt8.self)
                base.storeBytes(of: 255, toByteOffset: offset + 3, as: UInt8.self)
            }
        }
        return buffer
    }

    private func bytes(buffer: CVPixelBuffer, pixels: [(x: Int, y: Int)]) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var output: [UInt8] = []
        for pixel in pixels {
            for channel in 0..<4 {
                output.append(base.load(fromByteOffset: pixel.y * bytesPerRow + pixel.x * 4 + channel, as: UInt8.self))
            }
        }
        return output
    }

    @Test func copiedPixelBufferRetainsBytesAfterSourceMutation() throws {
        let source = try makePixelBuffer(width: 8, height: 6)
        let original = bytes(buffer: source, pixels: [(x: 0, y: 0), (x: 4, y: 1)])
        let copied = try #require(PhotoImageConversion.copyPixelBuffer(source))

        CVPixelBufferLockBaseAddress(source, [])
        if let base = CVPixelBufferGetBaseAddress(source) {
            base.storeBytes(of: 0, toByteOffset: 0, as: UInt8.self)
            base.storeBytes(of: 0, toByteOffset: 1, as: UInt8.self)
            base.storeBytes(of: 0, toByteOffset: 2, as: UInt8.self)
            base.storeBytes(of: 0, toByteOffset: 3, as: UInt8.self)
        }
        CVPixelBufferUnlockBaseAddress(source, [])

        #expect(CVPixelBufferGetWidth(copied) == 8)
        #expect(CVPixelBufferGetHeight(copied) == 6)
        #expect(CVPixelBufferGetPixelFormatType(copied) == kCVPixelFormatType_32BGRA)
        #expect(bytes(buffer: copied, pixels: [(x: 0, y: 0), (x: 4, y: 1)]) == original)
    }

    @Test func orientationSwapsDimensionsAndPreviewScalesToExactWidth() throws {
        let input = try makePixelBuffer(width: 1920, height: 1080)
        let context = CIContext()

        let upright = try #require(PhotoImageConversion.makeCGImage(
            from: input,
            orientation: .right,
            targetWidth: nil,
            context: context
        ))
        #expect(upright.width == 1080)
        #expect(upright.height == 1920)

        let preview = try #require(PhotoImageConversion.makeCGImage(
            from: input,
            orientation: .leftMirrored,
            targetWidth: 360,
            context: context
        ))
        #expect(preview.width == 360)
        #expect(preview.height == 640)

        let unchanged = try #require(PhotoImageConversion.makeCGImage(
            from: input,
            orientation: .right,
            targetWidth: 2_000,
            context: context
        ))
        #expect(unchanged.width == 1080)
        #expect(unchanged.height == 1920)
    }

    @Test func visionRectConvertsAndClipsToTopLeftUnitSquare() throws {
        let converted = try #require(PhotoImageConversion.topLeftNormalizedRect(
            fromVisionNormalizedRect: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.5)
        ))
        #expect(abs(converted.minX - 0.2) <= 1e-6)
        #expect(abs(converted.minY - 0.2) <= 1e-6)
        #expect(abs(converted.width - 0.4) <= 1e-6)
        #expect(abs(converted.height - 0.5) <= 1e-6)

        let clipped = try #require(PhotoImageConversion.topLeftNormalizedRect(
            fromVisionNormalizedRect: CGRect(x: -0.25, y: 0.2, width: 0.5, height: 2)
        ))
        #expect(abs(clipped.minX - 0) <= 1e-6)
        #expect(abs(clipped.width - 0.25) <= 1e-6)
        #expect(clipped.minY >= 0)
        #expect(clipped.maxY <= 1)

        #expect(PhotoImageConversion.topLeftNormalizedRect(
            fromVisionNormalizedRect: CGRect(x: 2, y: 2, width: 0.5, height: 0.5)
        ) == nil)
        #expect(PhotoImageConversion.topLeftNormalizedRect(
            fromVisionNormalizedRect: CGRect(x: 0, y: 0, width: 0, height: 0.5)
        ) == nil)
        #expect(PhotoImageConversion.topLeftNormalizedRect(
            fromVisionNormalizedRect: CGRect(x: .nan, y: 0, width: 0.5, height: 0.5)
        ) == nil)
    }
}
