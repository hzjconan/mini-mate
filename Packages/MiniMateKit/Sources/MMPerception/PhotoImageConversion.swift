import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// 拍照链路专用的平台无关图像转换工具；只处理内存中的像素，不写文件。
enum PhotoImageConversion {
    static func copyPixelBuffer(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        let pixelFormat = CVPixelBufferGetPixelFormatType(source)
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            pixelFormat,
            nil,
            &output
        ) == kCVReturnSuccess, let destination = output else {
            return nil
        }

        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(destination, [])
        defer {
            CVPixelBufferUnlockBaseAddress(destination, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }

        let planeCount = CVPixelBufferGetPlaneCount(source)
        if planeCount == 0 {
            guard copyPlane(
                source: source,
                destination: destination,
                planeIndex: nil,
                width: width,
                height: height,
                pixelFormat: pixelFormat
            ) else { return nil }
            return destination
        }

        guard planeCount == CVPixelBufferGetPlaneCount(destination) else { return nil }
        for plane in 0..<planeCount {
            guard copyPlane(
                source: source,
                destination: destination,
                planeIndex: plane,
                width: CVPixelBufferGetWidthOfPlane(source, plane),
                height: CVPixelBufferGetHeightOfPlane(source, plane),
                pixelFormat: pixelFormat
            ) else { return nil }
        }
        return destination
    }

    static func makeCGImage(
        from pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        targetWidth: CGFloat?,
        context: CIContext
    ) -> CGImage? {
        let oriented = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        var output = oriented
        if let targetWidth,
           targetWidth.isFinite,
           targetWidth > 0,
           oriented.extent.width.isFinite,
           oriented.extent.width > 0,
           targetWidth < oriented.extent.width
        {
            let scale = targetWidth / oriented.extent.width
            output = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let extent = output.extent
        guard extent.width.isFinite, extent.height.isFinite, extent.width > 0, extent.height > 0 else {
            return nil
        }
        return context.createCGImage(output, from: extent)
    }

    static func topLeftNormalizedRect(fromVisionNormalizedRect rect: CGRect) -> CGRect? {
        guard rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.width.isFinite,
              rect.height.isFinite,
              rect.width > 0,
              rect.height > 0
        else { return nil }

        let converted = CGRect(
            x: rect.minX,
            y: 1 - rect.maxY,
            width: rect.width,
            height: rect.height
        )
        let clipped = converted.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull,
              clipped.width.isFinite,
              clipped.height.isFinite,
              clipped.width > 0,
              clipped.height > 0
        else { return nil }
        return clipped
    }

    private static func copyPlane(
        source: CVPixelBuffer,
        destination: CVPixelBuffer,
        planeIndex: Int?,
        width: Int,
        height: Int,
        pixelFormat: OSType
    ) -> Bool {
        guard width > 0, height > 0 else { return false }
        let sourceBase: UnsafeMutableRawPointer?
        let destinationBase: UnsafeMutableRawPointer?
        let sourceBytesPerRow: Int
        let destinationBytesPerRow: Int
        if let planeIndex {
            sourceBase = CVPixelBufferGetBaseAddressOfPlane(source, planeIndex)
            destinationBase = CVPixelBufferGetBaseAddressOfPlane(destination, planeIndex)
            sourceBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(source, planeIndex)
            destinationBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(destination, planeIndex)
        } else {
            sourceBase = CVPixelBufferGetBaseAddress(source)
            destinationBase = CVPixelBufferGetBaseAddress(destination)
            sourceBytesPerRow = CVPixelBufferGetBytesPerRow(source)
            destinationBytesPerRow = CVPixelBufferGetBytesPerRow(destination)
        }
        guard let sourceBase, let destinationBase,
              sourceBytesPerRow > 0, destinationBytesPerRow > 0
        else { return false }

        let nominalBytesPerRow: Int?
        if let bytesPerPixel = bytesPerPixel(pixelFormat: pixelFormat, planeIndex: planeIndex ?? 0) {
            nominalBytesPerRow = width * bytesPerPixel
        } else if width > 0, sourceBytesPerRow % width == 0 {
            nominalBytesPerRow = width * (sourceBytesPerRow / width)
        } else {
            nominalBytesPerRow = nil
        }
        let bytesToCopy = min(
            nominalBytesPerRow ?? min(sourceBytesPerRow, destinationBytesPerRow),
            sourceBytesPerRow,
            destinationBytesPerRow
        )
        guard bytesToCopy > 0 else { return false }

        for row in 0..<height {
            memcpy(
                destinationBase.advanced(by: row * destinationBytesPerRow),
                sourceBase.advanced(by: row * sourceBytesPerRow),
                bytesToCopy
            )
        }
        return true
    }

    private static func bytesPerPixel(pixelFormat: OSType, planeIndex: Int) -> Int? {
        switch pixelFormat {
        case kCVPixelFormatType_32BGRA,
             kCVPixelFormatType_32ARGB,
             kCVPixelFormatType_32RGBA,
             kCVPixelFormatType_32ABGR:
            return 4
        case kCVPixelFormatType_24RGB,
             kCVPixelFormatType_24BGR:
            return 3
        case kCVPixelFormatType_OneComponent8,
             kCVPixelFormatType_422YpCbCr8,
             kCVPixelFormatType_420YpCbCr8Planar,
             kCVPixelFormatType_420YpCbCr8PlanarFullRange:
            return planeIndex == 0 ? 1 : 1
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return planeIndex == 0 ? 1 : 2
        case kCVPixelFormatType_TwoComponent8,
             kCVPixelFormatType_16LE555,
             kCVPixelFormatType_16LE5551,
             kCVPixelFormatType_16LE565:
            return planeIndex == 0 ? 1 : 2
        default:
            return nil
        }
    }
}
