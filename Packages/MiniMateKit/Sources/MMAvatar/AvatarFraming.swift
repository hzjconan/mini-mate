import Foundation
import RealityKit
import simd

/// 形象取景参数的单一事实源；App 屏幕相机与离屏快照共用，保证构图一致。
public struct AvatarFraming: Sendable, Equatable {
    public static let defaultFieldOfViewInDegrees: Float = 35
    public static let defaultNear: Float = 0.05
    public static let defaultFar: Float = 100
    public static let defaultMargin: Float = 1.2

    public let fieldOfViewInDegrees: Float
    public let near: Float
    public let far: Float
    public let target: SIMD3<Float>
    public let eye: SIMD3<Float>

    public init(
        fieldOfViewInDegrees: Float,
        near: Float,
        far: Float,
        target: SIMD3<Float>,
        eye: SIMD3<Float>
    ) {
        self.fieldOfViewInDegrees = fieldOfViewInDegrees
        self.near = near
        self.far = far
        self.target = target
        self.eye = eye
    }

    public static func frame(
        boundsMin: SIMD3<Float>,
        boundsMax: SIMD3<Float>,
        fieldOfViewInDegrees: Float = Self.defaultFieldOfViewInDegrees,
        near: Float = Self.defaultNear,
        far: Float = Self.defaultFar,
        margin: Float = Self.defaultMargin
    ) -> AvatarFraming? {
        guard boundsMin.x.isFinite, boundsMin.y.isFinite, boundsMin.z.isFinite,
              boundsMax.x.isFinite, boundsMax.y.isFinite, boundsMax.z.isFinite,
              fieldOfViewInDegrees.isFinite,
              fieldOfViewInDegrees > 0,
              fieldOfViewInDegrees < 180,
              near.isFinite, near > 0,
              far.isFinite, far > 0,
              near < far,
              margin.isFinite, margin > 0
        else { return nil }

        let height = boundsMax.y - boundsMin.y
        guard height.isFinite, height > 0 else { return nil }
        let center = (boundsMin + boundsMax) / 2
        let fovRadians = fieldOfViewInDegrees * .pi / 180
        let distance = (height / 2) / tan(fovRadians / 2) * margin
        guard distance.isFinite, distance > 0 else { return nil }
        let eye = SIMD3<Float>(center.x, center.y, boundsMax.z + distance)
        return AvatarFraming(
            fieldOfViewInDegrees: fieldOfViewInDegrees,
            near: near,
            far: far,
            target: center,
            eye: eye
        )
    }

    @MainActor
    public func apply(to camera: PerspectiveCamera) {
        camera.camera.fieldOfViewInDegrees = fieldOfViewInDegrees
        camera.camera.near = near
        camera.camera.far = far
        camera.look(at: target, from: eye, relativeTo: nil)
    }
}
