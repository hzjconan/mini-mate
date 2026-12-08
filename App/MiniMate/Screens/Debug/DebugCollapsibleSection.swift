import SwiftUI

/// 调试面板通用折叠分组：使用系统 List 可展开 Section，保留行级布局并持久化展开状态。
struct DebugCollapsibleSection<Content: View>: View {
    private let title: String
    private let summary: String?
    private let systemImage: String?
    private let content: Content
    @AppStorage private var isExpanded: Bool

    init(
        _ title: String,
        summary: String? = nil,
        systemImage: String? = nil,
        storageKey: String,
        defaultExpanded: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.summary = summary
        self.systemImage = systemImage
        self.content = content()
        self._isExpanded = AppStorage(wrappedValue: defaultExpanded, storageKey)
    }

    var body: some View {
        Section(isExpanded: $isExpanded) {
            content
        } header: {
            Button {
                withAnimation {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        if !isExpanded, let summary, !summary.isEmpty {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// 折叠分组内部的二级小节标题。
struct DebugSubsectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }
}
