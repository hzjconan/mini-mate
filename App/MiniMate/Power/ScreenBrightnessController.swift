import Foundation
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

/// 008 US2（T020）屏幕亮度控制器：
/// - 基于 `BrightnessTransitionCoordinator` 驱动 ≤ 30 Hz 线性过渡（无常驻定时器）；
/// - 订阅系统亮度变化与前后台通知，屏蔽自触发滞后通知并即时响应用户控制中心覆盖；
/// - `willResignActive` / `restoreImmediately` / `restoreAndDetach` 同步写回原亮度（A-1 / SC-007）。
@MainActor
final class ScreenBrightnessController {
    var onFirstRestoreWrite: ((TimeInterval) -> Void)?

    var userBrightness: Double? { coordinator?.session.userBrightness }
    var lastAppliedBrightness: Double? { coordinator?.session.lastAppliedBrightness }
    var isSuspendedByUser: Bool { coordinator?.session.isSuspendedByUser ?? false }
    var isDimmedRequested: Bool { coordinator?.isDimmedRequested ?? false }
    var isAttached: Bool { coordinator != nil }

    private var clock: any MMCore.Clock
    private let sessionParams: BrightnessSessionParams
    private let transitionParams: BrightnessTransitionParams
    private var coordinator: BrightnessTransitionCoordinator?
    private let observerBag = NotificationObserverBag()
    private var rampTask: Task<Void, Never>?
    private var rampGeneration: UInt64 = 0

    init(
        clock: any MMCore.Clock = SystemClock(),
        sessionParams: BrightnessSessionParams = BrightnessSessionParams(),
        transitionParams: BrightnessTransitionParams = BrightnessTransitionParams()
    ) {
        self.clock = clock
        self.sessionParams = sessionParams
        self.transitionParams = transitionParams
    }

    func updateClock(_ clock: any MMCore.Clock) {
        self.clock = clock
    }

    /// 页面可见且前台时附着：若尚未附着且可取得活跃 UIScreen，读取当前亮度建立 coordinator 并注册 3 条通知。
    func attachIfNeeded() {
        guard coordinator == nil else { return }
        #if os(iOS)
        guard let screen = WindowSceneScreenResolver.activeScreen() else { return }
        coordinator = BrightnessTransitionCoordinator(
            userBrightness: Double(screen.brightness),
            sessionParams: sessionParams,
            transitionParams: transitionParams
        )
        registerObservers()
        #endif
    }

    /// 下发是否调暗；未附着且 dimmed == true 时先尝试 attachIfNeeded()。
    /// 返回是否同步执行了首次亮度恢复写入（供调用方与 WakeLatencyTracker 闭环）。
    @discardableResult
    func setDimmed(_ dimmed: Bool) -> Bool {
        if coordinator == nil && dimmed {
            attachIfNeeded()
        }
        #if os(iOS)
        guard var coordinator, let screen = WindowSceneScreenResolver.activeScreen() else {
            return false
        }
        let now = clock.now.timeIntervalSinceReferenceDate
        let current = Double(screen.brightness)
        let step = coordinator.setDimmed(dimmed, currentScreenBrightness: current, at: now)
        self.coordinator = coordinator

        guard let step else {
            if !coordinator.isRampActive {
                cancelRamp()
            }
            return false
        }
        return applyStepAndScheduleRamp(step, on: screen, writeTime: now)
        #else
        return false
        #endif
    }

    /// 立即同步恢复亮度并取消过渡（保留附着与 userBrightness，供打开调试面板时使用）。
    func restoreImmediately() {
        cancelRamp()
        #if os(iOS)
        guard var coordinator else { return }
        let now = clock.now.timeIntervalSinceReferenceDate
        let current = currentScreenBrightness()
        let target = coordinator.restoreImmediately(currentScreenBrightness: current, at: now)
        self.coordinator = coordinator
        if let target, let screen = WindowSceneScreenResolver.activeScreen() {
            screen.brightness = CGFloat(target)
        }
        #endif
    }

    /// 立即同步恢复亮度、取消过渡、注销全部通知并清空 coordinator（供离页 / 进后台使用）。
    func restoreAndDetach() {
        restoreImmediately()
        observerBag.removeAll()
        coordinator = nil
    }

    /// 读取活跃屏幕当前亮度（仅用于观测面板展示，不触发任何写入）。
    func currentScreenBrightness() -> Double? {
        #if os(iOS)
        return WindowSceneScreenResolver.activeScreen().map { Double($0.brightness) }
        #else
        return nil
        #endif
    }

    // MARK: - 内部过渡与通知处理

    private func cancelRamp() {
        rampGeneration &+= 1
        rampTask?.cancel()
        rampTask = nil
    }

    #if os(iOS)
    @discardableResult
    private func applyStepAndScheduleRamp(
        _ step: BrightnessRampStep,
        on screen: UIScreen,
        writeTime: TimeInterval
    ) -> Bool {
        cancelRamp()
        screen.brightness = CGFloat(step.brightness)
        if step.isFirstRestoreWrite {
            onFirstRestoreWrite?(writeTime)
        }
        if !step.isFinished {
            startRampTask()
        }
        return step.isFirstRestoreWrite
    }

    private func startRampTask() {
        rampGeneration &+= 1
        let generation = rampGeneration
        let intervalMs = max(1, Int((transitionParams.stepInterval * 1000.0).rounded()))

        rampTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(intervalMs))
                guard !Task.isCancelled, let self, self.rampGeneration == generation else {
                    break
                }
                guard var coordinator = self.coordinator,
                      let screen = WindowSceneScreenResolver.activeScreen()
                else {
                    self.rampTask = nil
                    break
                }
                let now = self.clock.now.timeIntervalSinceReferenceDate
                guard let step = coordinator.advanceRamp(at: now) else {
                    self.coordinator = coordinator
                    self.rampTask = nil
                    break
                }
                self.coordinator = coordinator
                screen.brightness = CGFloat(step.brightness)
                if step.isFinished {
                    self.rampTask = nil
                    break
                }
            }
        }
    }

    private func registerObservers() {
        observerBag.removeAll()

        let brightnessToken = NotificationCenter.default.addObserver(
            forName: UIScreen.brightnessDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let notifiedScreen = notification.object as? UIScreen
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let activeScreen = WindowSceneScreenResolver.activeScreen() else { return }
                    if let notifiedScreen, notifiedScreen !== activeScreen {
                        return
                    }
                    self?.handleSystemBrightnessChanged(Double(activeScreen.brightness))
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let activeScreen = WindowSceneScreenResolver.activeScreen() else { return }
                    if let notifiedScreen, notifiedScreen !== activeScreen {
                        return
                    }
                    self?.handleSystemBrightnessChanged(Double(activeScreen.brightness))
                }
            }
        }
        observerBag.add(brightnessToken)

        let resignToken = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleWillResignActive()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleWillResignActive()
                }
            }
        }
        observerBag.add(resignToken)

        let activeToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleDidBecomeActive()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleDidBecomeActive()
                }
            }
        }
        observerBag.add(activeToken)
    }

    private func handleSystemBrightnessChanged(_ observed: Double) {
        guard var coordinator else { return }
        let now = clock.now.timeIntervalSinceReferenceDate
        let accepted = coordinator.observeSystemBrightness(observed, at: now)
        self.coordinator = coordinator
        if accepted && !coordinator.isRampActive {
            cancelRamp()
        }
    }

    private func handleWillResignActive() {
        restoreImmediately()
    }

    private func handleDidBecomeActive() {
        guard var coordinator,
              let screen = WindowSceneScreenResolver.activeScreen()
        else {
            return
        }
        let now = clock.now.timeIntervalSinceReferenceDate
        let current = Double(screen.brightness)
        let step = coordinator.resumeAfterResignActive(currentScreenBrightness: current, at: now)
        self.coordinator = coordinator
        if let step {
            _ = applyStepAndScheduleRamp(step, on: screen, writeTime: now)
        }
    }
    #endif
}
