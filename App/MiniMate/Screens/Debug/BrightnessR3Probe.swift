import Foundation
import Observation
import os
import MMCore
#if os(iOS)
import UIKit
#endif

/// 通过活跃 `UIWindowScene.screen` 获取当前屏幕，彻底避免已弃用的 `UIScreen.main`。
@MainActor
enum WindowSceneScreenResolver {
    #if os(iOS)
    static func activeScreen() -> UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        return active?.screen
    }
    #endif
}

private struct UncheckedObserverToken: @unchecked Sendable {
    let value: NSObjectProtocol
}

/// 非隔离通知观察者清理器：解决 Swift 6 `@MainActor deinit` 不能访问隔离属性的问题。
private final class NotificationObserverBag: @unchecked Sendable {
    private let tokens = OSAllocatedUnfairLock(initialState: [UncheckedObserverToken]())

    func add(_ token: NSObjectProtocol) {
        let boxed = UncheckedObserverToken(value: token)
        tokens.withLock { $0.append(boxed) }
    }

    func removeAll() {
        let existing = tokens.withLock { list -> [UncheckedObserverToken] in
            let copy = list
            list.removeAll()
            return copy
        }
        for token in existing {
            NotificationCenter.default.removeObserver(token.value)
        }
    }

    deinit {
        removeAll()
    }
}

struct BrightnessR3Event: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let category: String
    let message: String
    let brightness: Double?
}

struct BrightnessR3Checkpoint: Codable, Sendable, Equatable {
    let originalBrightness: Double
    let testDimBrightness: Double
    let savedAt: Date
}

struct BrightnessR3AutomatedResult: Sendable, Equatable {
    let originalBrightness: Double
    let targetBrightness: Double
    let immediateReadBack: Double
    let after300msReadBack: Double
    let singleStepMaxReadError: Double
    let singleStepNotificationCount: Int
    let singleStepFiredSynchronously: Bool
    let singleStepFirstNotificationDelayMs: Double?
    let rampStepCount: Int
    let rampMaxReadError: Double
    let rampNotificationCount: Int
    let rampMaxNotificationLagDelta: Double?
    let rampTriggeredFalseUserOverrideInBrightnessSession: Bool
    let completedAt: Date
}

/// 008 R3 临时探测（T019）：验证 iOS 26+ 屏幕亮度读写、通知自触发/30 Hz 过渡滞后、后台/锁屏/强杀恢复与自动亮度交互。
/// 默认完全静默：初始化仅检查是否存在遗留强杀检查点并读取一次当前亮度，不写 UserDefaults、不注册通知、不改亮度。
@MainActor
@Observable
final class BrightnessR3Probe {
    private static let checkpointKey = "minimate.debug.r3_brightness_probe_checkpoint"

    private enum AutomatedPhase {
        case singleStep
        case ramp
    }

    private struct AutomatedRunState {
        var phase: AutomatedPhase
        var singleStepWriteStartedAt: TimeInterval
        var isInSingleStepWrite: Bool
        var singleStepNotificationCount: Int = 0
        var singleStepFiredSynchronously: Bool = false
        var singleStepFirstNotificationDelayMs: Double? = nil
        var latestWrittenBrightness: Double
        var shadowSession: BrightnessSession?
        var rampNotificationCount: Int = 0
        var rampMaxNotificationLagDelta: Double? = nil
    }

    private(set) var currentBrightness: Double?
    private(set) var isRunningAutomatedTest: Bool = false
    private(set) var isMonitoringLifecycle: Bool = false
    private(set) var monitoringOriginalBrightness: Double?
    private(set) var monitoringTestDimBrightness: Double?
    private(set) var shadowSessionSuspendedByUser: Bool = false
    private(set) var lastAutomatedResult: BrightnessR3AutomatedResult?
    private(set) var pendingForceKillCheckpoint: BrightnessR3Checkpoint?
    private(set) var forceKillObservedBrightnessAtLaunch: Double?
    private(set) var statusMessage: String?
    private(set) var events: [BrightnessR3Event] = []

    @ObservationIgnored private let observerBag = NotificationObserverBag()
    @ObservationIgnored private var shadowSession: BrightnessSession?
    @ObservationIgnored private var automatedRunState: AutomatedRunState?

    init() {
        #if os(iOS)
        currentBrightness = WindowSceneScreenResolver.activeScreen().map { Double($0.brightness) }
        #endif
        if let data = UserDefaults.standard.data(forKey: Self.checkpointKey),
           let checkpoint = try? JSONDecoder().decode(BrightnessR3Checkpoint.self, from: data)
        {
            pendingForceKillCheckpoint = checkpoint
            forceKillObservedBrightnessAtLaunch = currentBrightness
        }
    }

    func refreshCurrentBrightness() {
        #if os(iOS)
        currentBrightness = WindowSceneScreenResolver.activeScreen().map { Double($0.brightness) }
        if pendingForceKillCheckpoint != nil, forceKillObservedBrightnessAtLaunch == nil {
            forceKillObservedBrightnessAtLaunch = currentBrightness
        }
        #endif
    }

    func clearPendingCheckpoint() {
        if let checkpoint = pendingForceKillCheckpoint {
            let observed = forceKillObservedBrightnessAtLaunch ?? currentBrightness
            let observedText = observed.map { String(format: "%.3f", $0) } ?? "—"
            appendEvent(
                category: "检查点",
                message: String(
                    format: "已记录并清除强杀检查点（原 %.3f → 测试 %.3f → 重启后 %@）",
                    checkpoint.originalBrightness,
                    checkpoint.testDimBrightness,
                    observedText
                ),
                brightness: observed
            )
        }
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey)
        pendingForceKillCheckpoint = nil
        forceKillObservedBrightnessAtLaunch = nil
    }

    func clearEvents() {
        events.removeAll()
    }

    /// R3-1 自动测试：单步读写/同步异步通知分辨 + 30 Hz 9 步模拟唤醒过渡影子校验（`BrightnessSession`）。
    func runAutomatedReadWriteAndRampTest() async {
        guard !isRunningAutomatedTest, !isMonitoringLifecycle else { return }
        #if os(iOS)
        guard let screen = WindowSceneScreenResolver.activeScreen() else {
            statusMessage = "未找到活跃 UIWindowScene.screen"
            return
        }

        isRunningAutomatedTest = true
        statusMessage = "正在执行 R3-1 自动测试…"

        let b0 = Double(screen.brightness)
        let b1 = b0 >= 0.45 ? max(0.15, b0 - 0.25) : min(0.85, b0 + 0.25)
        let tempBag = NotificationObserverBag()

        let token = NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification,
            object: screen,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleAutomatedBrightnessNotification()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleAutomatedBrightnessNotification()
                }
            }
        }
        tempBag.add(token)

        defer {
            tempBag.removeAll()
            screen.brightness = CGFloat(b0)
            automatedRunState = nil
            currentBrightness = Double(screen.brightness)
            isRunningAutomatedTest = false
        }

        // 阶段 A：单步写入
        automatedRunState = AutomatedRunState(
            phase: .singleStep,
            singleStepWriteStartedAt: ProcessInfo.processInfo.systemUptime,
            isInSingleStepWrite: true,
            latestWrittenBrightness: b1,
            shadowSession: nil
        )
        screen.brightness = CGFloat(b1)
        automatedRunState?.isInSingleStepWrite = false
        let immediateRead = Double(screen.brightness)

        try? await Task.sleep(for: .milliseconds(300))
        let after300msRead = Double(screen.brightness)
        let singleStepMaxError = max(abs(immediateRead - b1), abs(after300msRead - b1))
        let singleStepNotifCount = automatedRunState?.singleStepNotificationCount ?? 0
        let singleStepFiredSync = automatedRunState?.singleStepFiredSynchronously ?? false
        let singleStepFirstDelay = automatedRunState?.singleStepFirstNotificationDelayMs

        // 阶段 B：30 Hz 9 步模拟唤醒过渡（b1 -> b0），影子 BrightnessSession 同步核验是否误判用户覆盖
        var shadow = BrightnessSession(userBrightness: b0)
        shadow.didApply(b1)
        automatedRunState?.phase = .ramp
        automatedRunState?.latestWrittenBrightness = b1
        automatedRunState?.shadowSession = shadow

        let rampSteps = 9
        var rampMaxReadError = 0.0
        for step in 1...rampSteps {
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(33))
            if Task.isCancelled { break }
            let fraction = Double(step) / Double(rampSteps)
            let value = b1 + (b0 - b1) * fraction
            automatedRunState?.shadowSession?.didApply(value)
            automatedRunState?.latestWrittenBrightness = value
            screen.brightness = CGFloat(value)
            let readBack = Double(screen.brightness)
            rampMaxReadError = max(rampMaxReadError, abs(readBack - value))
        }

        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else {
            statusMessage = "R3-1 自动测试已取消"
            return
        }

        let rampNotifCount = automatedRunState?.rampNotificationCount ?? 0
        let rampMaxLagDelta = automatedRunState?.rampMaxNotificationLagDelta
        let falseOverride = automatedRunState?.shadowSession?.isSuspendedByUser ?? false
        tempBag.removeAll()
        screen.brightness = CGFloat(b0)

        let result = BrightnessR3AutomatedResult(
            originalBrightness: b0,
            targetBrightness: b1,
            immediateReadBack: immediateRead,
            after300msReadBack: after300msRead,
            singleStepMaxReadError: singleStepMaxError,
            singleStepNotificationCount: singleStepNotifCount,
            singleStepFiredSynchronously: singleStepFiredSync,
            singleStepFirstNotificationDelayMs: singleStepFirstDelay,
            rampStepCount: rampSteps,
            rampMaxReadError: rampMaxReadError,
            rampNotificationCount: rampNotifCount,
            rampMaxNotificationLagDelta: rampMaxLagDelta,
            rampTriggeredFalseUserOverrideInBrightnessSession: falseOverride,
            completedAt: Date()
        )
        lastAutomatedResult = result
        statusMessage = String(
            format: "R3-1 完成：单步误差 %.4f，通知 %d 次（%@），30Hz 影子误判=%@",
            singleStepMaxError,
            singleStepNotifCount,
            singleStepFiredSync ? "含同步" : "无同步",
            falseOverride ? "是" : "否"
        )
        appendEvent(
            category: "R3-1",
            message: statusMessage ?? "R3-1 完成",
            brightness: Double(screen.brightness)
        )
        #else
        statusMessage = "当前平台不支持屏幕亮度探测"
        #endif
    }

    /// R3-2 / R3-3 / R3-4 / R3-5：写入测试暗度（切后台不自动恢复）并订阅 7 条亮度/生命周期通知 + 落盘临时检查点。
    func startLifecycleAndAutoBrightnessTest() {
        guard !isRunningAutomatedTest, !isMonitoringLifecycle else { return }
        #if os(iOS)
        guard let screen = WindowSceneScreenResolver.activeScreen() else {
            statusMessage = "未找到活跃 UIWindowScene.screen"
            return
        }

        let original = Double(screen.brightness)
        let testDim = original >= 0.25
            ? min(max(original * 0.4, 0.08), original)
            : min(0.80, original + 0.35)

        var session = BrightnessSession(userBrightness: original)
        session.didApply(testDim)
        shadowSession = session
        shadowSessionSuspendedByUser = false
        monitoringOriginalBrightness = original
        monitoringTestDimBrightness = testDim
        isMonitoringLifecycle = true

        registerLifecycleObservers(for: screen)

        screen.brightness = CGFloat(testDim)
        let observedAfterWrite = Double(screen.brightness)
        currentBrightness = observedAfterWrite

        let checkpoint = BrightnessR3Checkpoint(
            originalBrightness: original,
            testDimBrightness: testDim,
            savedAt: Date()
        )
        if let encoded = try? JSONEncoder().encode(checkpoint) {
            UserDefaults.standard.set(encoded, forKey: Self.checkpointKey)
        }
        pendingForceKillCheckpoint = nil
        forceKillObservedBrightnessAtLaunch = nil

        statusMessage = String(
            format: "监测中：原 %.2f → 测试 %.2f（切后台不会自动恢复）",
            original,
            testDim
        )
        appendEvent(
            category: "操作",
            message: String(format: "开始监测并写入测试暗度：%.3f → %.3f（读回 %.3f）", original, testDim, observedAfterWrite),
            brightness: observedAfterWrite
        )
        #else
        statusMessage = "当前平台不支持屏幕亮度探测"
        #endif
    }

    /// 恢复原亮度、注销全部通知并清除临时检查点。
    func restoreOriginalBrightnessAndStop() {
        observerBag.removeAll()
        #if os(iOS)
        if let original = monitoringOriginalBrightness,
           let screen = WindowSceneScreenResolver.activeScreen()
        {
            screen.brightness = CGFloat(original)
            currentBrightness = Double(screen.brightness)
        } else {
            refreshCurrentBrightness()
        }
        #endif
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey)
        pendingForceKillCheckpoint = nil
        forceKillObservedBrightnessAtLaunch = nil
        isMonitoringLifecycle = false
        monitoringOriginalBrightness = nil
        monitoringTestDimBrightness = nil
        shadowSession = nil
        shadowSessionSuspendedByUser = false
        statusMessage = "已恢复原亮度并结束监测"
        appendEvent(
            category: "操作",
            message: "已恢复原亮度、注销通知并清除临时检查点",
            brightness: currentBrightness
        )
    }

    func summaryMarkdown() -> String {
        let timeFormatter = ISO8601DateFormatter()
        timeFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var lines: [String] = []
        lines.append("# 008 R3 屏幕亮度 API 与生命周期实测报告（T019）")
        lines.append("")
        lines.append("- **当前亮度**：\(currentBrightness.map { String(format: "%.3f", $0) } ?? "—")")
        lines.append("- **监测状态**：\(isMonitoringLifecycle ? "运行中" : "未运行")")
        lines.append("")

        lines.append("## R3-1 自动读写与 30 Hz 过渡影子校验")
        if let r = lastAutomatedResult {
            lines.append("- 测试时间：\(timeFormatter.string(from: r.completedAt))")
            lines.append(String(format: "- 原亮度 → 目标亮度：%.3f → %.3f", r.originalBrightness, r.targetBrightness))
            lines.append(String(format: "- 单步立即读回 / 300ms 读回：%.3f / %.3f（最大误差 %.4f）", r.immediateReadBack, r.after300msReadBack, r.singleStepMaxReadError))
            lines.append("- 单步期间 `brightnessDidChangeNotification` 次数：\(r.singleStepNotificationCount)")
            lines.append("- 单步是否同步自触发：\(r.singleStepFiredSynchronously ? "是" : "否")")
            lines.append("- 单步首条通知延迟：\(r.singleStepFirstNotificationDelayMs.map { String(format: "%.2f ms", $0) } ?? "—")")
            lines.append(String(format: "- 30 Hz %d 步过渡最大读回误差：%.4f", r.rampStepCount, r.rampMaxReadError))
            lines.append("- 30 Hz 过渡期间通知次数：\(r.rampNotificationCount)")
            lines.append("- 30 Hz 过渡通知滞后最大偏差：\(r.rampMaxNotificationLagDelta.map { String(format: "%.4f", $0) } ?? "—")")
            lines.append("- 30 Hz 过渡是否误触发 `BrightnessSession.isSuspendedByUser`：\(r.rampTriggeredFalseUserOverrideInBrightnessSession ? "是（存在滞后误判风险）" : "否")")
        } else {
            lines.append("- 尚未运行 R3-1 自动测试")
        }
        lines.append("")

        lines.append("## R3-4 强杀检查点对比")
        if let cp = pendingForceKillCheckpoint {
            let observed = forceKillObservedBrightnessAtLaunch ?? currentBrightness
            lines.append("- 检查点保存时间：\(timeFormatter.string(from: cp.savedAt))")
            lines.append(String(format: "- 写入前原亮度：%.3f", cp.originalBrightness))
            lines.append(String(format: "- 强杀前测试暗度：%.3f", cp.testDimBrightness))
            lines.append("- 重启后观测亮度：\(observed.map { String(format: "%.3f", $0) } ?? "—")")
        } else {
            lines.append("- 无遗留强杀检查点")
        }
        lines.append("")

        lines.append("## R3-2–R3-5 事件日志（\(events.count) 条）")
        if events.isEmpty {
            lines.append("- （空）")
        } else {
            lines.append("| 时间 | 类别 | 亮度 | 说明 |")
            lines.append("| :--- | :--- | :-: | :--- |")
            for event in events {
                let ts = timeFormatter.string(from: event.timestamp)
                let bText = event.brightness.map { String(format: "%.3f", $0) } ?? "—"
                let safeMessage = event.message.replacingOccurrences(of: "|", with: "\\|")
                lines.append("| \(ts) | \(event.category) | \(bText) | \(safeMessage) |")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 内部通知处理

    #if os(iOS)
    private func handleAutomatedBrightnessNotification() {
        guard var runState = automatedRunState else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let observed = WindowSceneScreenResolver.activeScreen().map { Double($0.brightness) }
        currentBrightness = observed

        switch runState.phase {
        case .singleStep:
            runState.singleStepNotificationCount += 1
            if runState.isInSingleStepWrite {
                runState.singleStepFiredSynchronously = true
            }
            if runState.singleStepFirstNotificationDelayMs == nil {
                runState.singleStepFirstNotificationDelayMs = max(0, (now - runState.singleStepWriteStartedAt) * 1000)
            }
        case .ramp:
            runState.rampNotificationCount += 1
            if let observed {
                let lagDelta = abs(observed - runState.latestWrittenBrightness)
                if let existing = runState.rampMaxNotificationLagDelta {
                    runState.rampMaxNotificationLagDelta = max(existing, lagDelta)
                } else {
                    runState.rampMaxNotificationLagDelta = lagDelta
                }
                runState.shadowSession?.observeSystemBrightness(observed)
            }
        }
        automatedRunState = runState
    }

    private func registerLifecycleObservers(for screen: UIScreen) {
        observerBag.removeAll()

        let brightnessToken = NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification,
            object: screen,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleMonitoredBrightnessChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleMonitoredBrightnessChanged()
                }
            }
        }
        observerBag.add(brightnessToken)

        let lifecycleNotifications: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "willResignActive"),
            (UIApplication.didEnterBackgroundNotification, "didEnterBackground"),
            (UIApplication.willEnterForegroundNotification, "willEnterForeground"),
            (UIApplication.didBecomeActiveNotification, "didBecomeActive"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "protectedDataWillBecomeUnavailable (锁屏)"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "protectedDataDidBecomeAvailable (解锁)"),
        ]

        for (name, label) in lifecycleNotifications {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleLifecycleNotification(label: label)
                }
            }
            observerBag.add(token)
        }
    }

    private func handleMonitoredBrightnessChanged() {
        guard isMonitoringLifecycle else { return }
        let observed = WindowSceneScreenResolver.activeScreen().map { Double($0.brightness) }
        currentBrightness = observed
        var shadowNote = ""
        if let observed, var session = shadowSession {
            session.observeSystemBrightness(observed)
            shadowSession = session
            shadowSessionSuspendedByUser = session.isSuspendedByUser
            shadowNote = session.isSuspendedByUser ? " · 影子判为用户手动覆盖" : " · 容差内"
        }
        appendEvent(
            category: "亮度通知",
            message: "brightnessDidChangeNotification\(shadowNote)",
            brightness: observed
        )
    }

    private func handleLifecycleNotification(label: String) {
        guard isMonitoringLifecycle else { return }
        let observed = WindowSceneScreenResolver.activeScreen().map { Double($0.brightness) }
        currentBrightness = observed
        appendEvent(
            category: "生命周期",
            message: label,
            brightness: observed
        )
    }
    #endif

    private func appendEvent(category: String, message: String, brightness: Double?) {
        events.append(
            BrightnessR3Event(
                timestamp: Date(),
                category: category,
                message: message,
                brightness: brightness
            )
        )
    }
}
