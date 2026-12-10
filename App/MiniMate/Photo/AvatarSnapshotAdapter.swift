import CoreGraphics
import Foundation
import MMAvatar
import MMPhoto

/// 将 `@MainActor` 的 `AvatarOffscreenSnapshotter` 适配为 `MMPhoto.AvatarSnapshotter`（AS-1–AS-4）。
/// 通过闭包惰性获取 `AvatarScene` 共享快照器，不在屏移动实体、不修改在屏相机；
/// 若模型尚未就绪或离屏渲染器创建/渲染失败则抛错，由 `PhotoFlowRunner` 优雅降级为只存真实原图。
struct AvatarSnapshotAdapter: AvatarSnapshotter {
    private let provider: @MainActor @Sendable () throws -> AvatarOffscreenSnapshotter

    init(provider: @escaping @MainActor @Sendable () throws -> AvatarOffscreenSnapshotter) {
        self.provider = provider
    }

    func snapshot(pixelHeight: Int) async throws -> AvatarSnapshot {
        let image = try await runOnMainActor(pixelHeight: pixelHeight)
        return AvatarSnapshot(image: image, isLivePose: true)
    }

    @MainActor
    private func runOnMainActor(pixelHeight: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let snapshotter = try provider()
        return try await snapshotter.snapshot(pixelHeight: pixelHeight)
    }
}
