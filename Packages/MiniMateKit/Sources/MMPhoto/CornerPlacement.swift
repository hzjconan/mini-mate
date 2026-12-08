import CoreGraphics

public enum CornerPlacement {
    private static let preferredCorners: [Corner] = [.bottomRight, .bottomLeft, .topRight, .topLeft]

    public static func layout(faceRects: [CGRect], photoSize: CGSize, avatarAspect: Double) -> CompositeLayout {
        let standardRatio = 0.30
        guard photoSize.width.isFinite, photoSize.width > 0,
              photoSize.height.isFinite, photoSize.height > 0,
              avatarAspect.isFinite, avatarAspect > 0 else {
            return CompositeLayout(corner: .bottomRight, rect: .zero, widthRatio: standardRatio, overlapsFace: false)
        }

        let photo = CGRect(origin: .zero, size: photoSize)
        let faces = faceRects.compactMap { expandedFace($0, in: photo) }
        let margin = min(photo.width * 0.04, photo.height * 0.25)
        let standard = candidates(in: photoSize, avatarAspect: avatarAspect, margin: margin, ratio: standardRatio)
        if let available = standard.first(where: { coverage(of: $0.rect, by: faces) == 0 }) {
            return available
        }

        let small = candidates(in: photoSize, avatarAspect: avatarAspect, margin: margin, ratio: 0.20)
        var best = small[0]
        var leastCoverage = coverage(of: best.rect, by: faces)
        for candidate in small.dropFirst() {
            let coveredArea = coverage(of: candidate.rect, by: faces)
            if coveredArea < leastCoverage {
                best = candidate
                leastCoverage = coveredArea
            }
        }
        return CompositeLayout(corner: best.corner, rect: best.rect, widthRatio: best.widthRatio, overlapsFace: true)
    }

    private static func candidates(
        in size: CGSize,
        avatarAspect: Double,
        margin: CGFloat,
        ratio: Double
    ) -> [CompositeLayout] {
        let nominalWidth = size.width * ratio
        let availableHeight = size.height - 2 * margin
        let width = min(nominalWidth, availableHeight * avatarAspect)
        let height = min(availableHeight, width / avatarAspect)
        return preferredCorners.map { corner in
            let x = corner == .bottomRight || corner == .topRight ? size.width - margin - width : margin
            let y = corner == .bottomRight || corner == .bottomLeft ? size.height - margin - height : margin
            return CompositeLayout(
                corner: corner,
                rect: CGRect(x: x, y: y, width: width, height: height),
                widthRatio: ratio,
                overlapsFace: false
            )
        }
    }

    private static func expandedFace(_ face: CGRect, in photo: CGRect) -> CGRect? {
        guard face.origin.x.isFinite, face.origin.y.isFinite,
              face.size.width.isFinite, face.size.width > 0,
              face.size.height.isFinite, face.size.height > 0 else { return nil }
        let pixels = CGRect(
            x: face.origin.x * photo.width,
            y: face.origin.y * photo.height,
            width: face.size.width * photo.width,
            height: face.size.height * photo.height
        )
        let expanded = pixels.insetBy(dx: -pixels.width * 0.10, dy: -pixels.height * 0.10)
        guard expanded.minX.isFinite, expanded.maxX.isFinite,
              expanded.minY.isFinite, expanded.maxY.isFinite else { return nil }
        let clipped = expanded.intersection(photo)
        return clipped.isEmpty ? nil : clipped
    }

    private static func coverage(of candidate: CGRect, by faces: [CGRect]) -> Double {
        faces.reduce(0) { total, face in
            let intersection = candidate.intersection(face)
            return intersection.isEmpty ? total : total + intersection.width * intersection.height
        }
    }
}
