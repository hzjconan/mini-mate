#if os(iOS)
import Foundation
import Photos

/// 真机系统相册写入器（contracts/photo-output.md PL-1–PL-4）。
/// 仅申请 `.addOnly` 权限；不读取相册、不建相簿；原图与合影版在同一次 `performChanges` 事务内写入。
public final class PhotosLibraryWriter: PhotoLibraryWriter, Sendable {
    public enum WriteError: Error, Sendable {
        case unauthorized
    }

    public init() {}

    public func authorizationStatus() -> PhotoPermission {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    public func requestAuthorization() async -> PhotoPermission {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return Self.map(status)
    }

    public func save(original: EncodedImage, composite: EncodedImage?, creationDate: Date) async throws {
        guard authorizationStatus() == .authorized else {
            throw WriteError.unauthorized
        }

        try await PHPhotoLibrary.shared().performChanges {
            Self.addAsset(encoded: original, creationDate: creationDate)
            if let composite {
                Self.addAsset(encoded: composite, creationDate: creationDate)
            }
        }
    }

    private static func addAsset(encoded: EncodedImage, creationDate: Date) {
        let request = PHAssetCreationRequest.forAsset()
        request.creationDate = creationDate
        let options = PHAssetResourceCreationOptions()
        options.uniformTypeIdentifier = encoded.uti.identifier
        request.addResource(with: .photo, data: encoded.data, options: options)
    }

    private static func map(_ status: PHAuthorizationStatus) -> PhotoPermission {
        switch status {
        case .authorized, .limited:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied, .restricted:
            return .denied
        @unknown default:
            return .denied
        }
    }
}
#endif
