import Foundation

/// 系统音频会话事件（IO-3 / IO-4，跨平台公共模型）。
public enum AudioSessionEvent: Sendable, Equatable {
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    case routeChanged(reason: String)
}

/// 音频采集/播放错误（跨平台公共模型；错误文本不得包含密钥）。
public enum AudioIOError: Error, Sendable, Equatable {
    case microphonePermissionDenied
    case audioSessionConfigurationFailed(String)
    case engineStartFailed(String)
    case invalidInputFormat
}

#if os(iOS)
import AVFoundation
import os

/// iOS 音频会话配置、权限与中断/路由通知桥。
public final class AudioSessionController: @unchecked Sendable {
    private struct ObserverToken: @unchecked Sendable {
        let value: NSObjectProtocol
    }

    private struct ObserverState {
        var observers: [ObserverToken] = []
    }

    private let session: AVAudioSession
    private let eventsContinuation: AsyncStream<AudioSessionEvent>.Continuation
    private let observerState = OSAllocatedUnfairLock(initialState: ObserverState())

    public let events: AsyncStream<AudioSessionEvent>

    public init(session: AVAudioSession = .sharedInstance()) {
        self.session = session
        let (stream, continuation) = AsyncStream<AudioSessionEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        self.events = stream
        self.eventsContinuation = continuation
    }

    /// 请求麦克风权限；已确定授权状态时不重复弹窗。
    public func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    /// IO-1：配置语音聊天会话并激活；必须在启用 voice processing 与启动引擎前调用。
    public func configureAndActivate() throws {
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetoothHFP]
            )
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            throw AudioIOError.audioSessionConfigurationFailed(error.localizedDescription)
        }
    }

    public func deactivate() {
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 开始监听系统中断与路由变更。重复调用会先移除旧 observer，保证幂等。
    public func startObserving() {
        stopObserving()

        let center = NotificationCenter.default
        let interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            self?.handleInterruption(notification)
        }
        let routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            self?.handleRouteChange(notification)
        }

        let tokens = [ObserverToken(value: interruptionObserver), ObserverToken(value: routeObserver)]
        observerState.withLock { s in
            s.observers = tokens
        }
    }

    public func stopObserving() {
        let observers = observerState.withLock { s -> [ObserverToken] in
            let list = s.observers
            s.observers.removeAll()
            return list
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer.value)
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue)
        else { return }

        switch type {
        case .began:
            eventsContinuation.yield(.interruptionBegan)
        case .ended:
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            eventsContinuation.yield(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notification: Notification) {
        let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
        eventsContinuation.yield(.routeChanged(reason: reason.map(String.init(describing:)) ?? "unknown"))
    }

    deinit {
        let observers = observerState.withLock { s -> [ObserverToken] in
            let list = s.observers
            s.observers.removeAll()
            return list
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer.value)
        }
        eventsContinuation.finish()
    }
}
#endif
