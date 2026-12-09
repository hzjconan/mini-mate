import CoreGraphics
import Foundation
import Metal
import RealityKit
import simd

public enum AvatarOffscreenSnapshotError: Error, Sendable, Equatable {
    case invalidPixelHeight
    case metalUnavailable
    case rendererUnavailable
    case renderFailed
    case emptyImage
    case timeout
}

public struct AvatarOffscreenSnapshotDiagnostics: Sendable, Equatable {
    public let durationMilliseconds: Double
    public let rawPixelWidth: Int
    public let rawPixelHeight: Int
    public let outputPixelWidth: Int
    public let outputPixelHeight: Int
    public let synchronizedEntityCount: Int
    public let copiedSkeletalPoseCount: Int
    public let copiedBlendShapeCount: Int
    public let includedHeartEffect: Bool

    public init(
        durationMilliseconds: Double,
        rawPixelWidth: Int,
        rawPixelHeight: Int,
        outputPixelWidth: Int,
        outputPixelHeight: Int,
        synchronizedEntityCount: Int,
        copiedSkeletalPoseCount: Int,
        copiedBlendShapeCount: Int,
        includedHeartEffect: Bool
    ) {
        self.durationMilliseconds = durationMilliseconds
        self.rawPixelWidth = rawPixelWidth
        self.rawPixelHeight = rawPixelHeight
        self.outputPixelWidth = outputPixelWidth
        self.outputPixelHeight = outputPixelHeight
        self.synchronizedEntityCount = synchronizedEntityCount
        self.copiedSkeletalPoseCount = copiedSkeletalPoseCount
        self.copiedBlendShapeCount = copiedBlendShapeCount
        self.includedHeartEffect = includedHeartEffect
    }
}

/// 离屏影子场景快照器。只克隆/同步内存实体，不暂停、不移动、不重建在屏场景。
@MainActor
public final class AvatarOffscreenSnapshotter {
    public private(set) var lastDiagnostics: AvatarOffscreenSnapshotDiagnostics?

    private struct SynchronizationStats {
        var entityCount = 0
        var skeletalPoseCount = 0
        var blendShapeCount = 0
    }

    private final class RenderCompletionGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var pendingResult: Result<Void, Error>?

        func install(_ continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            if let pendingResult {
                self.pendingResult = nil
                lock.unlock()
                continuation.resume(with: pendingResult)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func finish(_ result: Result<Void, Error>) {
            lock.lock()
            if let continuation {
                self.continuation = nil
                lock.unlock()
                continuation.resume(with: result)
            } else if pendingResult == nil {
                pendingResult = result
                lock.unlock()
            } else {
                lock.unlock()
            }
        }
    }

    private let avatarRenderer: RealityKitAvatarRenderer
    private let framing: AvatarFraming
    private let renderer: RealityRenderer
    private let device: MTLDevice
    private let shadowRoot: Entity
    private let shadowCamera: PerspectiveCamera
    private var dynamicHeartClone: Entity?

    public init(avatarRenderer: RealityKitAvatarRenderer, framing: AvatarFraming) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw AvatarOffscreenSnapshotError.metalUnavailable
        }
        let renderer: RealityRenderer
        do {
            renderer = try RealityRenderer()
        } catch {
            throw AvatarOffscreenSnapshotError.rendererUnavailable
        }

        self.avatarRenderer = avatarRenderer
        self.framing = framing
        self.renderer = renderer
        self.device = device
        self.shadowRoot = avatarRenderer.root.clone(recursive: true)
        self.shadowCamera = PerspectiveCamera()

        renderer.cameraSettings.colorBackground = .outputTexture()
        framing.apply(to: shadowCamera)

        // 爱心是在屏动态实体；基准影子树不能永久包含初始化瞬间的爱心克隆。
        if let heart = avatarRenderer.heartEffectEntityForSnapshot,
           let sourceIndex = Array(avatarRenderer.root.children).firstIndex(where: { $0 === heart })
        {
            let shadowChildren = Array(shadowRoot.children)
            if sourceIndex < shadowChildren.count {
                shadowChildren[sourceIndex].removeFromParent()
            }
        }

        renderer.entities.append(shadowRoot)
        renderer.entities.append(shadowCamera)
        renderer.activeCamera = shadowCamera
    }

    public func snapshot(pixelHeight: Int) async throws -> CGImage {
        guard pixelHeight > 0, pixelHeight <= 4096 else {
            throw AvatarOffscreenSnapshotError.invalidPixelHeight
        }
        if Task.isCancelled {
            throw CancellationError()
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        // 500 ms 预算从 snapshot 入口开始；completion、timeout、cancel 通过 gate 单次生效。
        let gate = RenderCompletionGate()
        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .milliseconds(500))
            gate.finish(.failure(AvatarOffscreenSnapshotError.timeout))
        }

        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pixelHeight,
            height: pixelHeight,
            mipmapped: false
        )
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        textureDescriptor.storageMode = .shared
        guard let colorTexture = device.makeTexture(descriptor: textureDescriptor) else {
            throw AvatarOffscreenSnapshotError.renderFailed
        }

        dynamicHeartClone?.removeFromParent()
        dynamicHeartClone = nil
        var stats = SynchronizationStats()
        synchronize(source: avatarRenderer.root, target: shadowRoot, stats: &stats)

        var includesHeart = false
        if let heart = avatarRenderer.heartEffectEntityForSnapshot {
            let clone = heart.clone(recursive: true)
            shadowRoot.addChild(clone)
            dynamicHeartClone = clone
            includesHeart = true
        }

        let output: RealityRenderer.CameraOutput
        do {
            let descriptor = RealityRenderer.CameraOutput.Descriptor.singleProjection(colorTexture: colorTexture)
            output = try RealityRenderer.CameraOutput(descriptor)
        } catch {
            throw AvatarOffscreenSnapshotError.renderFailed
        }

        do {
            try await withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    gate.install(continuation)
                    do {
                        try renderer.updateAndRender(
                            deltaTime: 0,
                            cameraOutput: output,
                            onComplete: { _ in
                                gate.finish(.success(()))
                            }
                        )
                    } catch {
                        gate.finish(.failure(AvatarOffscreenSnapshotError.renderFailed))
                    }
                }
            }, onCancel: {
                gate.finish(.failure(CancellationError()))
            })
        } catch {
            lastDiagnostics = AvatarOffscreenSnapshotDiagnostics(
                durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1000,
                rawPixelWidth: pixelHeight,
                rawPixelHeight: pixelHeight,
                outputPixelWidth: 0,
                outputPixelHeight: 0,
                synchronizedEntityCount: stats.entityCount,
                copiedSkeletalPoseCount: stats.skeletalPoseCount,
                copiedBlendShapeCount: stats.blendShapeCount,
                includedHeartEffect: includesHeart
            )
            throw error
        }

        guard let rawImage = makeCGImage(fromBGRATexture: colorTexture) else {
            throw AvatarOffscreenSnapshotError.renderFailed
        }
        guard let cropped = TransparentImageCropper.cropToVisibleBounds(rawImage) else {
            lastDiagnostics = AvatarOffscreenSnapshotDiagnostics(
                durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1000,
                rawPixelWidth: pixelHeight,
                rawPixelHeight: pixelHeight,
                outputPixelWidth: 0,
                outputPixelHeight: 0,
                synchronizedEntityCount: stats.entityCount,
                copiedSkeletalPoseCount: stats.skeletalPoseCount,
                copiedBlendShapeCount: stats.blendShapeCount,
                includedHeartEffect: includesHeart
            )
            throw AvatarOffscreenSnapshotError.emptyImage
        }

        lastDiagnostics = AvatarOffscreenSnapshotDiagnostics(
            durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1000,
            rawPixelWidth: pixelHeight,
            rawPixelHeight: pixelHeight,
            outputPixelWidth: cropped.width,
            outputPixelHeight: cropped.height,
            synchronizedEntityCount: stats.entityCount,
            copiedSkeletalPoseCount: stats.skeletalPoseCount,
            copiedBlendShapeCount: stats.blendShapeCount,
            includedHeartEffect: includesHeart
        )
        return cropped
    }

    private func synchronize(source: Entity, target: Entity, stats: inout SynchronizationStats) {
        stats.entityCount += 1
        target.transform = source.transform
        target.isEnabled = source.isEnabled

        var copiedSkeletalPose = false
        if let skeletalPoses = source.components[SkeletalPosesComponent.self] {
            target.components[SkeletalPosesComponent.self] = skeletalPoses
            stats.skeletalPoseCount += 1
            copiedSkeletalPose = true
        }
        if !copiedSkeletalPose,
           let sourceModel = source as? ModelEntity,
           let targetModel = target as? ModelEntity
        {
            targetModel.jointTransforms = sourceModel.jointTransforms
        }
        if let blendShapeWeights = source.components[BlendShapeWeightsComponent.self] {
            target.components[BlendShapeWeightsComponent.self] = blendShapeWeights
            stats.blendShapeCount += 1
        }

        let activeHeart = avatarRenderer.heartEffectEntityForSnapshot
        let sourceChildren = Array(source.children).filter { child in
            if let activeHeart {
                return child !== activeHeart
            }
            return true
        }
        let targetChildren = Array(target.children)
        for index in 0..<min(sourceChildren.count, targetChildren.count) {
            synchronize(source: sourceChildren[index], target: targetChildren[index], stats: &stats)
        }
    }

    private func makeCGImage(fromBGRATexture texture: MTLTexture) -> CGImage? {
        let width = texture.width
        let height = texture.height
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let data = context.data
        else { return nil }

        let bytesPerRow = width * 4
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = bytes.advanced(by: y * bytesPerRow)
            texture.getBytes(
                row,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, y, width, 1),
                mipmapLevel: 0
            )
            for x in 0..<width {
                let offset = x * 4
                let blue = row[offset]
                row[offset] = row[offset + 2]
                row[offset + 2] = blue
            }
        }
        return context.makeImage()
    }
}
