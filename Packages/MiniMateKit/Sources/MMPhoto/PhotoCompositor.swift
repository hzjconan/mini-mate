import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PhotoCompositorError: Error, Sendable, Equatable {
    case invalidLayout
    case renderFailed
    case invalidQuality
    case encodeFailed
}

public struct PhotoCompositor: Sendable {
    private static let context = CIContext()
    private let encoder: @Sendable (CGImage, UTType, Double) -> Data?

    public init() {
        self.init(encoder: Self.encodeWithImageIO)
    }

    init(encoder: @escaping @Sendable (CGImage, UTType, Double) -> Data?) {
        self.encoder = encoder
    }

    public func composite(photo: CGImage, avatar: CGImage, layout: CompositeLayout) throws -> CGImage {
        let photoImage = CIImage(cgImage: photo)
        let bounds = photoImage.extent
        let rect = layout.rect
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.width > 0,
              rect.size.height.isFinite, rect.size.height > 0,
              bounds.contains(rect) else {
            throw PhotoCompositorError.invalidLayout
        }

        let placement = CGRect(x: rect.minX, y: bounds.maxY - rect.maxY, width: rect.width, height: rect.height)
        let transform = CGAffineTransform(
            a: placement.width / CGFloat(avatar.width),
            b: 0,
            c: 0,
            d: placement.height / CGFloat(avatar.height),
            tx: placement.minX,
            ty: placement.minY
        )
        let overlay = CIImage(cgImage: avatar)
            .clampedToExtent()
            .transformed(by: transform)
            .cropped(to: placement)
        let composited = overlay.composited(over: photoImage)
        let colorSpace: CGColorSpace? = if let source = photo.colorSpace,
                                           source.model == .rgb || source.model == .monochrome {
            source
        } else {
            // Core Image interprets the input profile and renders unsupported output models in RGB.
            CGColorSpace(name: CGColorSpace.sRGB)
        }
        let format: CIFormat = colorSpace?.model == .monochrome ? .LA8 : .RGBA8
        guard let result = Self.context.createCGImage(composited, from: bounds, format: format, colorSpace: colorSpace) else {
            throw PhotoCompositorError.renderFailed
        }
        return result
    }

    public func encode(_ image: CGImage, quality: Double = 0.9) throws -> EncodedImage {
        guard quality.isFinite else { throw PhotoCompositorError.invalidQuality }
        let quality = min(1, max(0, quality))
        for type in [UTType.heic, .jpeg] {
            if let data = encoder(image, type, quality), !data.isEmpty {
                return EncodedImage(data: data, uti: type)
            }
        }
        throw PhotoCompositorError.encodeFailed
    }

    static func encodeWithImageIO(_ image: CGImage, type: UTType, quality: Double) -> Data? {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil) else {
            return nil
        }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return buffer as Data
    }
}
