import CoreGraphics
import MMPhoto
import Testing

struct CornerPlacementTests {
    private let square = CGSize(width: 100, height: 100)
    private let bottomRight = CGRect(x: 0.74, y: 0.74, width: 0.18, height: 0.18)
    private let bottomLeft = CGRect(x: 0.08, y: 0.74, width: 0.18, height: 0.18)
    private let topRight = CGRect(x: 0.74, y: 0.08, width: 0.18, height: 0.18)
    private let topLeft = CGRect(x: 0.08, y: 0.08, width: 0.18, height: 0.18)

    @Test func portraitDimensionsUsePixelCoordinates() {
        for height in [1_200.0, 1_600.0] {
            let layout = CornerPlacement.layout(faceRects: [], photoSize: CGSize(width: 900, height: height), avatarAspect: 1)
            #expect(layout == CompositeLayout(
                corner: .bottomRight,
                rect: CGRect(x: 594, y: height - 306, width: 270, height: 270),
                widthRatio: 0.30,
                overlapsFace: false
            ))
        }
    }

    @Test func landscapeLayoutPreservesAvatarAspect() {
        let layout = CornerPlacement.layout(faceRects: [], photoSize: CGSize(width: 1200, height: 900), avatarAspect: 2)
        #expect(layout.rect == CGRect(x: 792, y: 672, width: 360, height: 180))
        #expect(layout.corner == .bottomRight)
    }

    @Test func expandsEachFaceByTenPercentAndAllowsTouchingBoundary() {
        let touching = CGRect(x: 0.44, y: 0.75, width: 0.20, height: 0.15)
        let overlapsAfterExpansion = CGRect(x: 0.441, y: 0.75, width: 0.20, height: 0.15)
        #expect(CornerPlacement.layout(faceRects: [touching], photoSize: square, avatarAspect: 1).corner == .bottomRight)
        #expect(CornerPlacement.layout(faceRects: [overlapsAfterExpansion], photoSize: square, avatarAspect: 1).corner == .bottomLeft)
    }

    @Test func selectsFirstAvailableCornerAcrossAllFaces() {
        let arrangements: [([CGRect], Corner, CGRect)] = [
            ([bottomRight], .bottomLeft, CGRect(x: 4, y: 66, width: 30, height: 30)),
            ([bottomRight, bottomLeft], .topRight, CGRect(x: 66, y: 4, width: 30, height: 30)),
            ([bottomRight, bottomLeft, topRight], .topLeft, CGRect(x: 4, y: 4, width: 30, height: 30)),
        ]
        for (faces, corner, rect) in arrangements {
            #expect(CornerPlacement.layout(faceRects: faces, photoSize: square, avatarAspect: 1)
                == CompositeLayout(corner: corner, rect: rect, widthRatio: 0.30, overlapsFace: false))
        }
    }

    @Test func choosesMinimumOverlapAtSmallSizeAndRetainsTieOrder() {
        let smallerTopLeft = CGRect(x: 0.10, y: 0.10, width: 0.05, height: 0.05)
        let layout = CornerPlacement.layout(
            faceRects: [bottomRight, bottomLeft, topRight, smallerTopLeft],
            photoSize: square,
            avatarAspect: 1
        )
        #expect(layout == CompositeLayout(
            corner: .topLeft, rect: CGRect(x: 4, y: 4, width: 20, height: 20), widthRatio: 0.20, overlapsFace: true
        ))
        let tie = CornerPlacement.layout(
            faceRects: [CGRect(x: 0, y: 0, width: 1, height: 1)],
            photoSize: square,
            avatarAspect: 1
        )
        #expect(tie == CompositeLayout(
            corner: .bottomRight, rect: CGRect(x: 76, y: 76, width: 20, height: 20), widthRatio: 0.20, overlapsFace: true
        ))
    }

    @Test func ignoresInvalidFacesAndReturnsEmptyForInvalidInput() {
        #expect(CornerPlacement.layout(faceRects: [.null, .zero], photoSize: square, avatarAspect: 1).corner == .bottomRight)
        #expect(CornerPlacement.layout(faceRects: [], photoSize: .zero, avatarAspect: 1).rect == .zero)
        #expect(CornerPlacement.layout(faceRects: [], photoSize: square, avatarAspect: .nan).rect == .zero)
    }

    @Test func sumsEachOverlappingFaceWhenTwoFacesCoverAllFourCorners() {
        let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let layout = CornerPlacement.layout(faceRects: [fullFrame, bottomRight], photoSize: square, avatarAspect: 1)
        // The full-frame face contributes equally to every corner. The second face penalizes only bottom right.
        #expect(layout == CompositeLayout(
            corner: .bottomLeft, rect: CGRect(x: 4, y: 76, width: 20, height: 20), widthRatio: 0.20, overlapsFace: true
        ))
    }

    @Test func fitsExtremeAspectRatioWithinPhoto() {
        let size = CGSize(width: 100, height: 10)
        let layout = CornerPlacement.layout(faceRects: [], photoSize: size, avatarAspect: 0.125)
        #expect(layout.rect == CGRect(x: 96.875, y: 2.5, width: 0.625, height: 5))
        #expect(layout.widthRatio == 0.30)
    }
}
