import CoreGraphics
import Foundation

public enum InnerLipOpenness {
    /// Measures the opening across the middle of a closed inner-lip contour.
    /// Input axes must use the same scale, such as image pixels.
    public static func compute(innerLips: [CGPoint]) -> Float? {
        guard innerLips.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var contour = innerLips[...]
        while contour.count > 1, contour.first == contour.last {
            contour = contour.dropLast()
        }
        guard contour.count >= 4,
              let minX = contour.map(\.x).min(), let maxX = contour.map(\.x).max(),
              maxX > minX else { return nil }

        let left = corner(at: minX, in: contour)
        let right = corner(at: maxX, in: contour)
        let dx = right.x - left.x
        let dy = right.y - left.y
        let width = hypot(dx, dy)
        guard width.isFinite, width > 0 else { return nil }

        let unitX = dx / width
        let unitY = dy / width
        let aligned = contour.map { point in
            let x = point.x - left.x
            let y = point.y - left.y
            return CGPoint(x: x * unitX + y * unitY, y: y * unitX - x * unitY)
        }
        guard aligned.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }

        let center = width * 0.5
        var heights: [CGFloat] = []
        for index in aligned.indices {
            let first = aligned[index]
            let second = aligned[(index + 1) % aligned.count]
            guard center >= min(first.x, second.x), center <= max(first.x, second.x) else { continue }
            if first.x == second.x {
                heights.append(contentsOf: [first.y, second.y])
            } else {
                let fraction = (center - first.x) / (second.x - first.x)
                heights.append(first.y + fraction * (second.y - first.y))
            }
        }
        guard heights.count >= 2, let bottom = heights.min(), let top = heights.max() else { return nil }
        // Initial empirical upper ratio, to be checked in the R9 device probe.
        let openness = ((top - bottom) / width) / 0.5
        return openness.isFinite ? Float(min(1, max(0, openness))) : nil
    }

    private static func corner(at x: CGFloat, in contour: ArraySlice<CGPoint>) -> CGPoint {
        let points = contour.filter { $0.x == x }
        let count = CGFloat(points.count)
        let meanY = points.reduce(CGFloat.zero) { $0 + $1.y / count }
        return CGPoint(x: x, y: meanY)
    }
}
