import CoreGraphics
import Foundation
@testable import MMAvatar
import Testing

struct TransparentImageCropperTests {
    private func makeImage(width: Int, height: Int, opaqueRect: CGRect?) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        if let opaqueRect {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(opaqueRect)
        }
        return try #require(context.makeImage())
    }

    private func alpha(at x: Int, y: Int, in image: CGImage) throws -> UInt8 {
        let width = image.width
        let height = image.height
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try #require(context.data)
        return data.assumingMemoryBound(to: UInt8.self)[y * context.bytesPerRow + x * 4 + 3]
    }

    @Test func cropAddsOnePixelPaddingAroundOpaqueBounds() throws {
        let image = try makeImage(
            width: 10,
            height: 10,
            opaqueRect: CGRect(x: 3, y: 4, width: 3, height: 4)
        )
        let cropped = try #require(TransparentImageCropper.cropToVisibleBounds(image, padding: 1, alphaThreshold: 0))
        #expect(cropped.width == 5)
        #expect(cropped.height == 6)
        #expect(try alpha(at: 1, y: 1, in: cropped) == 255)
        #expect(try alpha(at: 3, y: 4, in: cropped) == 255)
        #expect(try alpha(at: 0, y: 0, in: cropped) == 0)
        #expect(try alpha(at: 4, y: 0, in: cropped) == 0)
        #expect(try alpha(at: 0, y: 5, in: cropped) == 0)
        #expect(try alpha(at: 4, y: 5, in: cropped) == 0)
    }

    @Test func fullyTransparentInputReturnsNil() throws {
        let image = try makeImage(width: 10, height: 10, opaqueRect: nil)
        #expect(TransparentImageCropper.cropToVisibleBounds(image) == nil)
    }
}
