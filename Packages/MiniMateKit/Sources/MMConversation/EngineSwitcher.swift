import Foundation
import Network

struct ConversationNetworkPath: Sendable, Equatable {
    static let unavailable = Self(reachable: false, interfaces: [])
    let reachable: Bool
    let interfaces: [String]
    private let systemPath: NWPath?

    init(reachable: Bool, interfaces: [String], systemPath: NWPath? = nil) {
        self.reachable = reachable
        self.interfaces = interfaces
        self.systemPath = systemPath
    }

    static func monitor() -> AsyncStream<Self> {
        let monitor = NWPathMonitor()
        return AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            monitor.pathUpdateHandler = { path in
                // On-demand paths can require a connection attempt to become satisfied.
                let canDial = path.status != .unsatisfied
                let interfaces = path.availableInterfaces
                    .filter { path.usesInterfaceType($0.type) }
                    .map(\.name).sorted()
                continuation.yield(canDial ? Self(reachable: true, interfaces: interfaces, systemPath: path) : .unavailable)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "MiniMate.ConversationNetworkPath"))
        }
    }
}

/// Runs inside the conversation actor. The actor owns audio, transport and the clocks.
struct EngineSwitcher: Sendable {
    enum State: Equatable { case online, offline, probing }

    enum Event {
        case path(ConversationNetworkPath)
        case lost(retryable: Bool)
        case probeSucceeded
        case probeFailed(retryable: Bool)
        case retryDue
        case manualRetry
        case pause
        case resume
    }

    enum Effect: Equatable {
        case none
        case enterOffline(retry: Bool)
        case startProbe
        case retryLater
        case cancelProbe
        case enterOnline
    }

    private(set) var state: State = .online
    private(set) var path: ConversationNetworkPath?
    private var paused = false
    private var allowsAutomaticRetry = true

    mutating func receive(_ event: Event) -> Effect {
        switch event {
        case .path(let update):
            guard update != path else { return .none }
            path = update
            guard update.reachable else {
                switch state {
                case .online:
                    state = .offline
                    return .enterOffline(retry: false)
                case .offline, .probing:
                    state = .offline
                    return .cancelProbe
                }
            }
            if state == .probing { return .startProbe }
            return beginProbeIfPossible(automatic: true)

        case .lost(let retryable):
            guard state == .online else { return .none }
            state = .offline
            allowsAutomaticRetry = retryable
            return .enterOffline(retry: canProbe && retryable)

        case .probeSucceeded:
            guard state == .probing else { return .none }
            state = .online
            allowsAutomaticRetry = true
            return .enterOnline

        case .probeFailed(let retryable):
            guard state == .probing else { return .none }
            state = .offline
            allowsAutomaticRetry = retryable
            return canProbe && retryable ? .retryLater : .none

        case .retryDue:
            return beginProbeIfPossible(automatic: true)

        case .manualRetry:
            return beginProbeIfPossible(automatic: false)

        case .pause:
            paused = true
            if state == .probing { state = .offline }
            return .cancelProbe

        case .resume:
            guard paused else { return .none }
            paused = false
            return beginProbeIfPossible(automatic: true)
        }
    }

    private var canProbe: Bool { !paused && path?.reachable != false }

    private mutating func beginProbeIfPossible(automatic: Bool) -> Effect {
        guard state == .offline, canProbe, !automatic || allowsAutomaticRetry else { return .none }
        state = .probing
        return .startProbe
    }
}

/// Close can race a timeout, path replacement and stop. All callers join the same close.
actor ConversationSessionDial {
    let session: any RealtimeTextSession
    private var closeTask: Task<Void, Never>?

    init(_ session: any RealtimeTextSession) {
        self.session = session
    }

    func close() async {
        if let closeTask {
            await closeTask.value
            return
        }
        let closure = Task { await session.close() }
        closeTask = closure
        await closure.value
    }
}
