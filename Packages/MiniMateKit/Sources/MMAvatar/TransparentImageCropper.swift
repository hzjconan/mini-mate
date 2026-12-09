import CoreGraphics
import Foundation

/// 将图像绘制到 canonical 8-bit RGBA bitmap 后按 alpha 边界裁剪；只处理内存图像。
enum TransparentImageCropper {
    static func cropToVisibleBounds(
        _ image: CGImage,
        padding: Int = 1,
        alphaThreshold: UInt8 = 0
    ) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else {
            return nil
        }

        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = context.bytesPerRow

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            let row = bytes.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let alpha = row[x * 4 + 3]
                if alpha > alphaThreshold {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }

        let clampedPadding = max(0, padding)
        let cropMinX = max(0, minX - clampedPadding)
        let cropMinY = max(0, minY - clampedPadding)
        let cropMaxX = min(width - 1, maxX + clampedPadding)
        let cropMaxY = min(height - 1, maxY + clampedPadding)
        let cropRect = CGRect(
            x: cropMinX,
            y: cropMinY,
            width: cropMaxX - cropMinX + 1,
            height: cropMaxY - cropMinY + 1
        )
        return image.cropping(to: cropRect)
    }
}
