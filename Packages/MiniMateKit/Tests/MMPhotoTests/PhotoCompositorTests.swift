import CoreGraphics
import Foundation
import ImageIO
@testable import MMPhoto
import Testing
import UniformTypeIdentifiers

struct PhotoCompositorTests {
    private typealias Pixel = [UInt8]

    @Test func compositesTopLeftCoordinatesAndAlphaWithoutChangingOutsidePixels() throws {
        let linear = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        let photo = try image(width: 6, height: 6, colorSpace: linear) { _, row in
            row < 3 ? [0, 200, 0, 255] : [0, 0, 200, 255]
        }
        let avatar = try image(width: 3, height: 1, colorSpace: linear) { x, _ in
            [[0, 0, 0, 0], [128, 0, 0, 128], [255, 0, 0, 255]][x]
        }
        let layout = CompositeLayout(
            corner: .topLeft, rect: CGRect(x: 1, y: 1, width: 3, height: 1), widthRatio: 0.30, overlapsFace: false
        )
        let output = try PhotoCompositor().composite(photo: photo, avatar: avatar, layout: layout)
        #expect(output.width == 6)
        #expect(output.height == 6)
        #expect(output.colorSpace?.name == linear.name)
        let samples: [(Int, Int, Pixel)] = [
            (0, 1, [0, 200, 0, 255]),
            (1, 1, [0, 200, 0, 255]),
            (2, 1, [128, 100, 0, 255]),
            (3, 1, [255, 0, 0, 255]),
            (4, 1, [0, 200, 0, 255]),
            (2, 3, [0, 0, 200, 255]),
            (2, 4, [0, 0, 200, 255]),
        ]
        for (x, y, expected) in samples {
            let actual = try readPixel(output, x: x, y: y, colorSpace: linear)
            #expect(zip(actual, expected).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        }
    }

    @Test func preservesDisplayP3WhenScalingAvatar() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let photo = try image(width: 8, height: 6, colorSpace: p3) { _, _ in [0, 255, 0, 255] }
        let avatar = try image(width: 1, height: 1, colorSpace: p3) { _, _ in [255, 0, 0, 255] }
        let layout = CompositeLayout(
            corner: .topLeft, rect: CGRect(x: 1, y: 2, width: 4, height: 2), widthRatio: 0.30, overlapsFace: false
        )
        let output = try PhotoCompositor().composite(photo: photo, avatar: avatar, layout: layout)
        #expect(output.colorSpace?.name == p3.name)
        #expect(try readPixel(output, x: 3, y: 2, colorSpace: p3) == [255, 0, 0, 255])
        #expect(try readPixel(output, x: 3, y: 4, colorSpace: p3) == [0, 255, 0, 255])
    }

    @Test func compositesIndexedSourceIntoSRGBAndPreservesPixelsOutsideOverlay() throws {
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let palette: [UInt8] = [0, 255, 0, 0, 0, 255]
        let indexed = try #require(palette.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.flatMap { CGColorSpace(indexedBaseSpace: sRGB, last: 1, colorTable: $0) }
        })
        let provider = try #require(CGDataProvider(data: Data([0, 1, 1, 0]) as CFData))
        let photo = try #require(CGImage(
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: 2,
            space: indexed,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        #expect(photo.colorSpace?.model == .indexed)
        let avatar = try image(width: 1, height: 1, colorSpace: sRGB) { _, _ in [255, 0, 0, 255] }
        let layout = CompositeLayout(
            corner: .topLeft, rect: CGRect(x: 0, y: 0, width: 1, height: 1), widthRatio: 0.30, overlapsFace: false
        )

        let output = try PhotoCompositor().composite(photo: photo, avatar: avatar, layout: layout)

        #expect(output.colorSpace?.name == CGColorSpace.sRGB)
        #expect(output.width == 2 && output.height == 2)
        #expect(try readPixel(output, x: 0, y: 0, colorSpace: sRGB) == [255, 0, 0, 255])
        #expect(try readPixel(output, x: 1, y: 0, colorSpace: sRGB) == [0, 0, 255, 255])
        #expect(try readPixel(output, x: 0, y: 1, colorSpace: sRGB) == [0, 0, 255, 255])
        #expect(try readPixel(output, x: 1, y: 1, colorSpace: sRGB) == [0, 255, 0, 255])
    }

    @Test func nativeEncoderUsesHEICWhenImageIOSupportsIt() throws {
        let photo = try encodingFixture()
        let probe = NSMutableData()
        let supportsHEIC: Bool
        if let destination = CGImageDestinationCreateWithData(probe, UTType.heic.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, photo, nil)
            supportsHEIC = CGImageDestinationFinalize(destination)
        } else {
            supportsHEIC = false
        }

        let expected: UTType = supportsHEIC ? .heic : .jpeg
        let encoded = try PhotoCompositor().encode(photo)
        try expectImage(encoded, type: expected, dimensions: CGSize(width: 64, height: 64))
        print("PhotoCompositor ImageIO fixture encoded and decoded as \(expected.identifier)")
    }

    @Test func injectedHEICFailureUsesRealJPEG() throws {
        let compositor = PhotoCompositor { image, type, quality in
            guard type == .jpeg else { return nil }
            return PhotoCompositor.encodeWithImageIO(image, type: type, quality: quality)
        }
        let encoded = try compositor.encode(encodingFixture(), quality: 1.2)
        try expectImage(encoded, type: .jpeg, dimensions: CGSize(width: 64, height: 64))
    }

    @Test func invalidInputsAndDoubleEncodeFailureAreTyped() throws {
        let photo = try encodingFixture()
        let compositor = PhotoCompositor { _, _, _ in nil }
        #expect(throws: PhotoCompositorError.encodeFailed) { try compositor.encode(photo) }
        #expect(throws: PhotoCompositorError.invalidQuality) { try compositor.encode(photo, quality: .nan) }
        for rect in [CGRect.zero, CGRect(x: -1, y: 0, width: 1, height: 1), CGRect(x: 63, y: 0, width: 2, height: 1)] {
            let layout = CompositeLayout(corner: .topLeft, rect: rect, widthRatio: 0.30, overlapsFace: false)
            #expect(throws: PhotoCompositorError.invalidLayout) {
                try compositor.composite(photo: photo, avatar: photo, layout: layout)
            }
        }
    }

    private func encodingFixture() throws -> CGImage {
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try image(width: 64, height: 64, colorSpace: srgb) { x, y in
            [UInt8(x * 4), UInt8(y * 4), 50, 255]
        }
    }

    private func image(
        width: Int,
        height: Int,
        colorSpace: CGColorSpace,
        pixel: (Int, Int) -> Pixel
    ) throws -> CGImage {
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                bytes.append(contentsOf: pixel(x, y))
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    private func readPixel(
        _ image: CGImage,
        x: Int,
        y: Int,
        colorSpace: CGColorSpace
    ) throws -> Pixel {
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setBlendMode(.copy)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 4))
    }

    private func expectImage(_ image: EncodedImage, type: UTType, dimensions: CGSize) throws {
        #expect(image.uti == type)
        let source = try #require(CGImageSourceCreateWithData(image.data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == type.identifier)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(CGSize(width: decoded.width, height: decoded.height) == dimensions)
    }
}
