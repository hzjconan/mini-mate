import MMConversation
import MMCore
import SwiftUI

/// 011 唱歌主界面视觉动效层（T043）：
/// - 2A：准备期（composing / rendering / readyToPerform）顶部轻薄毛玻璃阶段胶囊 + 微动效 + 轻触取消；
/// - 3A：演唱期（performing）双侧多轨道上浮渐隐音符粒子（避开面部中央，遵守 Reduce Motion 与热态/低电量降级）；
/// - 歌词条（方式 A）：演唱期底部双行滚动歌词，轻点可展开/收起全部 4–8 句。
struct SongOverlaysView: View {
    let phase: SongCoordinatorPhase
    let songEmotion: EmotionTag?
    let songTitle: String?
    let songLyrics: [String]
    let songDuration: TimeInterval?
    let songStartedAt: Date?
    let thermalState: ProcessInfo.ThermalState
    let isLowPowerMode: Bool
    let onCancelPreparation: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isLyricsExpanded = false

    private var isPreparing: Bool {
        phase == .composing || phase == .rendering || phase == .readyToPerform
    }

    private var isPerforming: Bool {
        phase == .performing
    }

    private var isThrottled: Bool {
        isLowPowerMode || thermalState == .serious || thermalState == .critical
    }

    var body: some View {
        ZStack {
            if phase == .composing || phase == .rendering {
                SongComposingAmbienceOverlay(
                    phase: phase,
                    isThrottled: isThrottled,
                    reduceMotion: reduceMotion
                )
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if isPerforming {
                SongFloatingNotesOverlay(
                    emotion: songEmotion ?? .happy,
                    isThrottled: isThrottled,
                    reduceMotion: reduceMotion
                )
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if isPerforming, !songLyrics.isEmpty {
                VStack {
                    Spacer()
                    SongLyricsOverlayView(
                        title: songTitle,
                        lyrics: songLyrics,
                        duration: songDuration ?? Double(max(12, songLyrics.count * 4)),
                        startedAt: songStartedAt,
                        emotion: songEmotion ?? .happy,
                        isExpanded: $isLyricsExpanded,
                        reduceMotion: reduceMotion
                    )
                    .padding(.horizontal, 20)
                    .padding(.bottom, 68)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isPreparing {
                VStack {
                    SongPreparationCapsuleView(
                        phase: phase,
                        isThrottled: isThrottled,
                        reduceMotion: reduceMotion,
                        onCancel: onCancelPreparation
                    )
                    .padding(.top, 12)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.28), value: phase)
        .onChange(of: phase) { _, newPhase in
            if newPhase != .performing {
                isLyricsExpanded = false
            }
        }
    }
}

// MARK: - 2A: 准备期顶部阶段胶囊

private struct SongPreparationCapsuleView: View {
    let phase: SongCoordinatorPhase
    let isThrottled: Bool
    let reduceMotion: Bool
    let onCancel: () -> Void

    private var stageText: String {
        switch phase {
        case .composing:
            return "正在构思歌词"
        case .rendering:
            return "正在谱曲录音"
        case .readyToPerform:
            return "歌曲写好了，马上开唱"
        case .idle, .performing:
            return ""
        }
    }

    private var accentColor: Color {
        switch phase {
        case .composing:
            return .orange
        case .rendering:
            return .pink
        case .readyToPerform:
            return .green
        case .idle, .performing:
            return .accentColor
        }
    }

    var body: some View {
        let interval = isThrottled ? 1.0 / 12.0 : 1.0 / 24.0
        TimelineView(.animation(minimumInterval: interval, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let swayDegrees = reduceMotion ? 0.0 : sin(t * 3.2) * 10.0
            let pulseScale = reduceMotion ? 1.0 : 1.0 + 0.07 * sin(t * 3.2)

            HStack(spacing: 8) {
                Image(systemName: phase == .readyToPerform ? "music.note.list" : "music.note")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .rotationEffect(.degrees(swayDegrees))
                    .scaleEffect(pulseScale)

                HStack(spacing: 2) {
                    Text(stageText)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .contentTransition(.numericText())

                    stageTrailingIndicator(time: t)
                }

                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消写歌")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(.thinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(accentColor.opacity(0.25), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(stageText)")
        }
    }

    @ViewBuilder
    private func stageTrailingIndicator(time t: TimeInterval) -> some View {
        if reduceMotion {
            Text("…")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        } else if phase == .rendering {
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = 0.5 + 0.5 * sin(t * 6.0 - Double(index) * 1.1)
                    Capsule()
                        .fill(accentColor.opacity(0.65 + 0.35 * wave))
                        .frame(width: 2.5, height: 4.5 + 7.5 * wave)
                }
            }
            .frame(height: 12)
            .padding(.leading, 3)
        } else {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = max(0.0, sin(t * 4.5 - Double(index) * 0.7))
                    Circle()
                        .fill(Color.secondary.opacity(0.45 + 0.55 * wave))
                        .frame(width: 3.5, height: 3.5)
                        .offset(y: -2.5 * wave)
                }
            }
            .padding(.leading, 2)
        }
    }
}

// MARK: - 2B: 等待谱曲氛围轻粒子（构思星光 / 谱曲轻音符，避开面部中央）

private struct SongComposingAmbienceOverlay: View {
    let phase: SongCoordinatorPhase
    let isThrottled: Bool
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var colorScheme

    private struct AmbienceTrack: Identifiable {
        let id: Int
        let composingSymbol: String
        let renderingSymbol: String
        let baseXFraction: Double   // 严格避开面部中央（0.32...0.68）
        let swayAmplitude: Double
        let periodSeconds: Double
        let phaseOffset: Double
        let fontSize: CGFloat
        let colorIndex: Int
    }

    private static let allTracks: [AmbienceTrack] = [
        AmbienceTrack(id: 0, composingSymbol: "sparkles", renderingSymbol: "music.note", baseXFraction: 0.14, swayAmplitude: 10, periodSeconds: 5.4, phaseOffset: 0.00, fontSize: 16, colorIndex: 0),
        AmbienceTrack(id: 1, composingSymbol: "sparkle", renderingSymbol: "sparkles", baseXFraction: 0.85, swayAmplitude: 11, periodSeconds: 5.8, phaseOffset: 0.22, fontSize: 15, colorIndex: 1),
        AmbienceTrack(id: 2, composingSymbol: "star.fill", renderingSymbol: "music.quarternote.3", baseXFraction: 0.22, swayAmplitude: 8, periodSeconds: 6.2, phaseOffset: 0.45, fontSize: 12, colorIndex: 2),
        AmbienceTrack(id: 3, composingSymbol: "sparkles", renderingSymbol: "music.note", baseXFraction: 0.77, swayAmplitude: 9, periodSeconds: 5.2, phaseOffset: 0.67, fontSize: 15, colorIndex: 0),
        AmbienceTrack(id: 4, composingSymbol: "sparkle", renderingSymbol: "sparkle", baseXFraction: 0.12, swayAmplitude: 8, periodSeconds: 6.6, phaseOffset: 0.83, fontSize: 13, colorIndex: 1),
        AmbienceTrack(id: 5, composingSymbol: "star.fill", renderingSymbol: "music.note.list", baseXFraction: 0.88, swayAmplitude: 10, periodSeconds: 5.6, phaseOffset: 0.34, fontSize: 13, colorIndex: 2),
    ]

    private var activeTracks: [AmbienceTrack] {
        isThrottled ? Array(Self.allTracks.prefix(4)) : Self.allTracks
    }

    private var palette: [Color] {
        if phase == .rendering {
            return [
                Color(red: 0.96, green: 0.46, blue: 0.62),
                Color(red: 0.68, green: 0.54, blue: 0.96),
                Color(red: 0.98, green: 0.64, blue: 0.34),
            ]
        }
        return [
            Color(red: 0.98, green: 0.66, blue: 0.26),
            Color(red: 0.96, green: 0.52, blue: 0.44),
            Color(red: 0.94, green: 0.78, blue: 0.30),
        ]
    }

    var body: some View {
        if reduceMotion {
            staticAmbienceView
        } else {
            let interval = isThrottled ? 1.0 / 12.0 : 1.0 / 24.0
            GeometryReader { proxy in
                TimelineView(.animation(minimumInterval: interval)) { context in
                    ambienceCanvas(size: proxy.size, now: context.date.timeIntervalSinceReferenceDate)
                }
            }
            .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func ambienceCanvas(size: CGSize, now: TimeInterval) -> some View {
        let colors = palette
        let isRendering = phase == .rendering
        let baseAlpha = colorScheme == .dark ? 0.72 : 0.62
        ZStack {
            ForEach(activeTracks) { track in
                let rawProgress = (now / track.periodSeconds + track.phaseOffset)
                    .truncatingRemainder(dividingBy: 1.0)
                let progress = rawProgress < 0 ? rawProgress + 1.0 : rawProgress
                let startY = size.height * 0.66
                let endY = size.height * 0.22
                let y = startY + (endY - startY) * progress
                let x = size.width * track.baseXFraction + sin(progress * .pi * 2.0) * track.swayAmplitude
                let twinkle = 0.76 + 0.28 * sin(progress * .pi * 3.0)
                let opacity = ambienceOpacity(progress: progress) * baseAlpha
                let color = colors[track.colorIndex % colors.count]
                let symbol = isRendering ? track.renderingSymbol : track.composingSymbol

                Image(systemName: symbol)
                    .font(.system(size: track.fontSize, weight: .medium))
                    .foregroundStyle(color)
                    .shadow(color: color.opacity(0.24), radius: 5, y: 1)
                    .scaleEffect(twinkle)
                    .opacity(opacity)
                    .position(x: x, y: y)
            }
        }
    }

    private var staticAmbienceView: some View {
        let colors = palette
        let leftSymbol = phase == .rendering ? "music.note" : "sparkles"
        let rightSymbol = phase == .rendering ? "sparkles" : "sparkle"
        return VStack {
            HStack {
                Image(systemName: leftSymbol)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(colors[0].opacity(0.75))
                Spacer()
                Image(systemName: rightSymbol)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(colors[1].opacity(0.75))
            }
            .padding(.horizontal, 26)
            .padding(.top, 72)
            Spacer()
        }
        .accessibilityHidden(true)
    }

    private func ambienceOpacity(progress: Double) -> Double {
        if progress < 0.22 {
            return progress / 0.22
        }
        if progress > 0.70 {
            return max(0.0, (1.0 - progress) / 0.30)
        }
        return 1.0
    }
}

// MARK: - 3A: 演唱期双侧上浮渐隐音符动效

private struct SongFloatingNotesOverlay: View {
    let emotion: EmotionTag
    let isThrottled: Bool
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var colorScheme

    private struct NoteTrack: Identifiable {
        let id: Int
        let symbolName: String
        let baseXFraction: Double   // 避开面部中央（0.32...0.68）
        let swayAmplitude: Double
        let swayFrequency: Double
        let periodSeconds: Double
        let phaseOffset: Double
        let fontSize: CGFloat
        let colorIndex: Int
    }

    private static let allTracks: [NoteTrack] = [
        NoteTrack(id: 0, symbolName: "music.note", baseXFraction: 0.14, swayAmplitude: 16, swayFrequency: 1.4, periodSeconds: 4.2, phaseOffset: 0.00, fontSize: 24, colorIndex: 0),
        NoteTrack(id: 1, symbolName: "music.note.list", baseXFraction: 0.84, swayAmplitude: 18, swayFrequency: 1.2, periodSeconds: 4.8, phaseOffset: 0.18, fontSize: 22, colorIndex: 1),
        NoteTrack(id: 2, symbolName: "music.quarternote.3", baseXFraction: 0.24, swayAmplitude: 14, swayFrequency: 1.6, periodSeconds: 3.9, phaseOffset: 0.37, fontSize: 20, colorIndex: 2),
        NoteTrack(id: 3, symbolName: "music.note", baseXFraction: 0.74, swayAmplitude: 15, swayFrequency: 1.5, periodSeconds: 4.5, phaseOffset: 0.54, fontSize: 26, colorIndex: 0),
        NoteTrack(id: 4, symbolName: "music.note", baseXFraction: 0.18, swayAmplitude: 12, swayFrequency: 1.3, periodSeconds: 5.1, phaseOffset: 0.71, fontSize: 19, colorIndex: 1),
        NoteTrack(id: 5, symbolName: "music.note.list", baseXFraction: 0.86, swayAmplitude: 14, swayFrequency: 1.7, periodSeconds: 4.0, phaseOffset: 0.86, fontSize: 21, colorIndex: 2),
    ]

    private var activeTracks: [NoteTrack] {
        isThrottled ? Array(Self.allTracks.prefix(4)) : Self.allTracks
    }

    private var palette: [Color] {
        switch emotion {
        case .happy, .playful:
            return [
                Color(red: 1.00, green: 0.56, blue: 0.28),
                Color(red: 0.98, green: 0.38, blue: 0.54),
                Color(red: 0.96, green: 0.74, blue: 0.18),
            ]
        case .gentle, .concerned, .sad:
            return [
                Color(red: 0.36, green: 0.66, blue: 0.98),
                Color(red: 0.62, green: 0.50, blue: 0.96),
                Color(red: 0.32, green: 0.78, blue: 0.84),
            ]
        case .neutral, .surprised, .shy:
            return [
                Color(red: 0.28, green: 0.76, blue: 0.66),
                Color(red: 0.42, green: 0.64, blue: 0.96),
                Color(red: 0.95, green: 0.58, blue: 0.42),
            ]
        }
    }

    var body: some View {
        if reduceMotion {
            reduceMotionView
        } else {
            let interval = isThrottled ? 1.0 / 15.0 : 1.0 / 30.0
            GeometryReader { proxy in
                TimelineView(.animation(minimumInterval: interval)) { context in
                    let now = context.date.timeIntervalSinceReferenceDate
                    let colors = palette
                    ZStack {
                        ForEach(activeTracks) { track in
                            let rawProgress = (now / track.periodSeconds + track.phaseOffset)
                                .truncatingRemainder(dividingBy: 1.0)
                            let progress = rawProgress < 0 ? rawProgress + 1.0 : rawProgress

                            let startY = proxy.size.height * 0.78
                            let endY = proxy.size.height * 0.16
                            let y = startY + (endY - startY) * progress
                            let x = proxy.size.width * track.baseXFraction
                                + sin(progress * .pi * 2.0 * track.swayFrequency) * track.swayAmplitude
                            let tilt = cos(progress * .pi * 2.0 * track.swayFrequency) * 14.0
                            let scale = 0.78 + 0.32 * sin(progress * .pi)
                            let opacity = noteOpacity(progress: progress)
                            let color = colors[track.colorIndex % colors.count]

                            Image(systemName: track.symbolName)
                                .font(.system(size: track.fontSize, weight: .semibold))
                                .foregroundStyle(color.opacity(colorScheme == .dark ? 0.95 : 0.88))
                                .shadow(color: color.opacity(0.28), radius: 6, y: 2)
                                .scaleEffect(scale)
                                .rotationEffect(.degrees(tilt))
                                .opacity(opacity)
                                .position(x: x, y: y)
                        }
                    }
                }
            }
            .ignoresSafeArea()
        }
    }

    private var reduceMotionView: some View {
        let colors = palette
        return VStack {
            HStack {
                Image(systemName: "music.note")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(colors[0])
                    .padding(10)
                    .background(.thinMaterial, in: Circle())
                Spacer()
                Image(systemName: "music.note.list")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(colors[1])
                    .padding(10)
                    .background(.thinMaterial, in: Circle())
            }
            .padding(.horizontal, 20)
            .padding(.top, 56)
            Spacer()
        }
        .accessibilityHidden(true)
    }

    private func noteOpacity(progress: Double) -> Double {
        if progress < 0.18 {
            return progress / 0.18
        }
        if progress > 0.72 {
            return max(0.0, (1.0 - progress) / 0.28)
        }
        return 1.0
    }
}

// MARK: - 方式 A: 演唱期底部双行滚动歌词（轻点展开全词）

private enum SongLyricsTimeline {
    /// 按总时长与每句字数加权估算当前演唱句索引（首尾预留前奏/尾奏缓冲）。
    static func activeLineIndex(
        lyrics: [String],
        elapsed: TimeInterval,
        totalDuration: TimeInterval
    ) -> Int {
        guard !lyrics.isEmpty else { return 0 }
        guard lyrics.count > 1, totalDuration.isFinite, totalDuration > 0 else { return 0 }

        let introLead = min(2.5, totalDuration * 0.12)
        let outroTail = min(3.0, totalDuration * 0.14)
        let vocalSpan = max(1.0, totalDuration - introLead - outroTail)
        let vocalElapsed = elapsed - introLead
        if vocalElapsed <= 0 { return 0 }
        if vocalElapsed >= vocalSpan { return lyrics.count - 1 }

        let weights: [Double] = lyrics.map { line in
            let charCount = line.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            return Double(max(4, charCount))
        }
        let totalWeight = weights.reduce(0, +)
        guard totalWeight > 0 else { return 0 }

        let target = (vocalElapsed / vocalSpan) * totalWeight
        var acc = 0.0
        for (index, weight) in weights.enumerated() {
            acc += weight
            if target < acc {
                return index
            }
        }
        return lyrics.count - 1
    }
}

private struct SongLyricsOverlayView: View {
    let title: String?
    let lyrics: [String]
    let duration: TimeInterval
    let startedAt: Date?
    let emotion: EmotionTag
    @Binding var isExpanded: Bool
    let reduceMotion: Bool

    private var accentColor: Color {
        switch emotion {
        case .happy, .playful:
            return Color(red: 0.98, green: 0.48, blue: 0.36)
        case .gentle, .concerned, .sad:
            return Color(red: 0.36, green: 0.64, blue: 0.96)
        case .neutral, .surprised, .shy:
            return Color(red: 0.28, green: 0.74, blue: 0.64)
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let elapsed = startedAt.map { max(0, context.date.timeIntervalSince($0)) } ?? 0
            let activeIndex = SongLyricsTimeline.activeLineIndex(
                lyrics: lyrics,
                elapsed: elapsed,
                totalDuration: duration
            )
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accentColor)
                    Text(title.map { "《\($0)》" } ?? "小瓜正在唱歌")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                if isExpanded {
                    expandedLyricsView(activeIndex: activeIndex)
                } else {
                    compactLyricsView(activeIndex: activeIndex)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 360)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(accentColor.opacity(0.22), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.22)) {
                    isExpanded.toggle()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(isExpanded ? "轻点收起歌词" : "轻点展开全部歌词")
        }
    }

    private func lineColor(index: Int, activeIndex: Int) -> Color {
        if index == activeIndex {
            return .primary
        }
        return Color.secondary.opacity(index < activeIndex ? 0.55 : 0.85)
    }

    @ViewBuilder
    private func expandedLyricsView(activeIndex: Int) -> some View {
        VStack(spacing: 5) {
            ForEach(Array(lyrics.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(index == activeIndex ? Font.subheadline.weight(.semibold) : Font.footnote)
                    .foregroundStyle(lineColor(index: index, activeIndex: activeIndex))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func compactLyricsView(activeIndex: Int) -> some View {
        VStack(spacing: 3) {
            Text(lyrics[activeIndex])
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .id("active-\(activeIndex)")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))

            if activeIndex + 1 < lyrics.count {
                Text(lyrics[activeIndex + 1])
                    .font(.footnote)
                    .foregroundStyle(Color.secondary.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .id("next-\(activeIndex + 1)")
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.30), value: activeIndex)
    }
}
