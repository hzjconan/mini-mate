import Foundation
import os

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

/// 进程级 `AVAudioSession` 启停串行锁与所有权租约协调器：
/// 保证新旧实例的 `activate`/`deactivate` 严格互斥，且旧实例停用绝不会误关已被新实例接管的活跃会话。
final class AudioSessionLeaseCoordinator: @unchecked Sendable {
    static let shared = AudioSessionLeaseCoordinator()
    private let activeToken = OSAllocatedUnfairLock<UUID?>(initialState: nil)

    init() {}

    /// 串行执行激活回调并在成功后颁发新租约令牌；若 `body` 抛错则不覆盖现有租约。
    func activate(_ body: () throws -> Void) rethrows -> UUID {
        try activeToken.withLockUnchecked { current in
            try body()
            let token = UUID()
            current = token
            return token
        }
    }

    /// 仅当 `token` 仍是当前活跃租约时，串行清空租约并执行停用回调；返回是否实际执行了停用。
    @discardableResult
    func deactivate(token: UUID, _ body: () -> Void) -> Bool {
        activeToken.withLockUnchecked { current in
            guard current == token else { return false }
            current = nil
            body()
            return true
        }
    }

    var hasActiveLease: Bool {
        activeToken.withLock { $0 != nil }
    }
}

#if os(iOS)
import AVFoundation

/// iOS 音频会话配置、权限与中断/路由通知桥。
public final class AudioSessionController: @unchecked Sendable {
    private struct ObserverToken: @unchecked Sendable {
        let value: NSObjectProtocol
    }

    private struct ObserverState {
        var observers: [ObserverToken] = []
        var activeLeaseToken: UUID?
    }

    private let session: AVAudioSession
    private let leaseCoordinator: AudioSessionLeaseCoordinator
    private let eventsContinuation: AsyncStream<AudioSessionEvent>.Continuation
    private let observerState = OSAllocatedUnfairLock(initialState: ObserverState())

    public let events: AsyncStream<AudioSessionEvent>

    public convenience init(session: AVAudioSession = .sharedInstance()) {
        self.init(session: session, leaseCoordinator: .shared)
    }

    init(session: AVAudioSession, leaseCoordinator: AudioSessionLeaseCoordinator) {
        self.session = session
        self.leaseCoordinator = leaseCoordinator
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
        let token: UUID
        do {
            token = try leaseCoordinator.activate {
                try session.setCategory(
                    .playAndRecord,
                    mode: .voiceChat,
                    options: [.defaultToSpeaker, .allowBluetoothHFP]
                )
                try session.setPreferredIOBufferDuration(0.02)
                try session.setActive(true)
            }
        } catch {
            throw AudioIOError.audioSessionConfigurationFailed(error.localizedDescription)
        }
        observerState.withLock { s in
            s.activeLeaseToken = token
        }
    }

    public func deactivate() {
        let token = observerState.withLock { s -> UUID? in
            let current = s.activeLeaseToken
            s.activeLeaseToken = nil
            return current
        }
        guard let token else { return }
        leaseCoordinator.deactivate(token: token) {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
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
        deactivate()
        eventsContinuation.finish()
    }
}
#endif
