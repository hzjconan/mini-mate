import Foundation
import simd
import MMAvatar
import Testing

struct AvatarFramingTests {
    @Test func fixedBoundsMatchOriginalFrameCameraFormula() throws {
        let framing = try #require(AvatarFraming.frame(
            boundsMin: SIMD3<Float>(-1, -2, -1),
            boundsMax: SIMD3<Float>(1, 2, 1)
        ))
        let center = SIMD3<Float>(0, 0, 0)
        let fovRadians = AvatarFraming.defaultFieldOfViewInDegrees * .pi / 180
        let distance = (Float(4) / 2) / tan(fovRadians / 2) * AvatarFraming.defaultMargin
        let eye = SIMD3<Float>(center.x, center.y, 1 + distance)

        #expect(abs(framing.target.x - center.x) <= 1e-5)
        #expect(abs(framing.target.y - center.y) <= 1e-5)
        #expect(abs(framing.target.z - center.z) <= 1e-5)
        #expect(abs(framing.eye.x - eye.x) <= 1e-5)
        #expect(abs(framing.eye.y - eye.y) <= 1e-5)
        #expect(abs(framing.eye.z - eye.z) <= 1e-5)
        #expect(abs(framing.fieldOfViewInDegrees - AvatarFraming.defaultFieldOfViewInDegrees) <= 1e-5)
        #expect(abs(framing.near - AvatarFraming.defaultNear) <= 1e-5)
        #expect(abs(framing.far - AvatarFraming.defaultFar) <= 1e-5)
    }

    @Test func invalidInputsReturnNil() {
        let minBounds = SIMD3<Float>(-1, -1, -1)
        let maxBounds = SIMD3<Float>(1, 1, 1)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: SIMD3<Float>(1, -1, 1)) == nil)
        #expect(AvatarFraming.frame(boundsMin: SIMD3<Float>(.nan, 0, 0), boundsMax: maxBounds) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, fieldOfViewInDegrees: 0) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, fieldOfViewInDegrees: 180) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, fieldOfViewInDegrees: .nan) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, margin: 0) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, margin: .infinity) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, near: 0) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, near: 2, far: 1) == nil)
        #expect(AvatarFraming.frame(boundsMin: minBounds, boundsMax: maxBounds, far: .nan) == nil)
    }
}
