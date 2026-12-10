import CoreGraphics
import MMPhoto
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// 拍照流程 UI 覆盖层集合（T036）：浮窗预览、倒数提示、右下角缩略图与权限设置入口。
struct PhotoFlowOverlaysView: View {
    @Bindable var coordinator: PhotoFlowCoordinator

    var body: some View {
        ZStack {
            // 1. 居中偏上倒数 / 确认提示
            if let prompt = coordinator.promptText {
                VStack {
                    Text(prompt)
                        .font(isCountdownNumber(prompt) ? .system(size: 72, weight: .bold, design: .rounded) : .title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, isCountdownNumber(prompt) ? 28 : 20)
                        .padding(.vertical, isCountdownNumber(prompt) ? 14 : 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.18), value: prompt)
                        .padding(.top, 96)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            // 2. 右上角镜像取景预览浮窗
            if coordinator.isPreviewVisible {
                VStack {
                    HStack {
                        Spacer()
                        PhotoPreviewFloatingCard(image: coordinator.latestPreviewImage)
                            .padding(.top, 64)
                            .padding(.trailing, 16)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            // 3. 右下角成片缩略图（独立于大图，4 秒后自动消失；有合影版时优先展示合影版）
            if let thumbnail = coordinator.thumbnailResult {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            coordinator.openFullScreen()
                        } label: {
                            Image(decorative: thumbnail.composite ?? thumbnail.original, scale: 1)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 76, height: 102)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(.white.opacity(0.85), lineWidth: 2)
                                )
                                .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看刚拍的照片")
                        .padding(.trailing, 20)
                        .padding(.bottom, 108)
                    }
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // 4. 无相册权限时的设置引导条
            if coordinator.showSettingsButton {
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .foregroundStyle(.yellow)
                        Text("未获得相册写入权限")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                        Button("前往设置") {
                            openSystemSettings()
                            coordinator.dismissSettingsButton()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button {
                            coordinator.dismissSettingsButton()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .padding(.bottom, 112)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: coordinator.isPreviewVisible)
        .animation(.easeInOut(duration: 0.22), value: coordinator.thumbnailResult != nil)
        .animation(.easeInOut(duration: 0.22), value: coordinator.showSettingsButton)
        .fullScreenCover(
            item: Binding<PresentedPhoto?>(
                get: { coordinator.fullScreenResult.map(PresentedPhoto.init) },
                set: { if $0 == nil { coordinator.dismissFullScreen() } }
            )
        ) { presented in
            PhotoFullScreenViewer(result: presented.result) {
                coordinator.dismissFullScreen()
            }
            .id(presented.id)
        }
    }

    private func isCountdownNumber(_ text: String) -> Bool {
        text == "3" || text == "2" || text == "1"
    }

    private func openSystemSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }
}

private struct PhotoPreviewFloatingCard: View {
    let image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.black.opacity(0.45))

            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(width: 112, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.6), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
    }
}

private struct PresentedPhoto: Identifiable {
    let id: ObjectIdentifier
    let result: PhotoSaveResult

    init(result: PhotoSaveResult) {
        self.id = ObjectIdentifier(result.original)
        self.result = result
    }
}

private struct PhotoFullScreenViewer: View {
    private enum PhotoVariant: Int, Hashable {
        case composite = 0
        case original = 1
    }

    let result: PhotoSaveResult
    let onDismiss: () -> Void
    @State private var selectedVariant: PhotoVariant

    init(result: PhotoSaveResult, onDismiss: @escaping () -> Void) {
        self.result = result
        self.onDismiss = onDismiss
        _selectedVariant = State(initialValue: result.composite != nil ? .composite : .original)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let composite = result.composite {
                TabView(selection: $selectedVariant) {
                    photoPage(image: composite)
                        .tag(PhotoVariant.composite)
                    photoPage(image: result.original)
                        .tag(PhotoVariant.original)
                }
                #if os(iOS)
                .tabViewStyle(.page(indexDisplayMode: .never))
                #endif
            } else {
                photoPage(image: result.original)
            }

            VStack {
                HStack {
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white)
                            .padding(20)
                    }
                    .accessibilityLabel("关闭大图")
                }
                Spacer()
                if result.composite != nil {
                    Picker("照片版本", selection: $selectedVariant) {
                        Text("合影版").tag(PhotoVariant.composite)
                        Text("真实版").tag(PhotoVariant.original)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    .padding(6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 32)
                }
            }
        }
        .onChange(of: result.composite != nil) { _, hasComposite in
            selectedVariant = hasComposite ? .composite : .original
        }
    }

    private func photoPage(image: CGImage) -> some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
