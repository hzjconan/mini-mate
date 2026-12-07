import Testing
import MMCore
@testable import MMConversation

@Suite("GreetingAutoTriggerPolicy AT-1–AT-7")
struct GreetingAutoTriggerPolicyTests {
    private func readyInput() -> GreetingAutoTriggerInput {
        GreetingAutoTriggerInput(
            hasConsumedFirstGreeting: false,
            connectionState: .connected,
            isEngineIdle: true,
            isAvatarScreenVisible: true,
            isAppActive: true,
            isMuted: false,
            isCapturePaused: false,
            isOfflineTransport: false
        )
    }

    private func expect(
        _ input: GreetingAutoTriggerInput,
        reason: GreetingAutoTriggerReason,
        shouldFire: Bool,
        shouldRemainPending: Bool
    ) {
        let evaluation = GreetingAutoTriggerPolicy.evaluate(input)
        #expect(evaluation.reason == reason)
        #expect(evaluation.shouldFire == shouldFire)
        #expect(evaluation.shouldRemainPending == shouldRemainPending)
    }

    @Test("AT-1 alreadyConsumed 最高优先级且不再 pending")
    func alreadyConsumed() {
        var input = readyInput()
        input.hasConsumedFirstGreeting = true
        input.connectionState = .lost
        input.isOfflineTransport = true
        expect(input, reason: .alreadyConsumed, shouldFire: false, shouldRemainPending: false)
    }

    @Test("AT-2 offline 优先于连接与前台状态")
    func offline() {
        var input = readyInput()
        input.isOfflineTransport = true
        input.connectionState = .lost
        input.isAvatarScreenVisible = false
        expect(input, reason: .offline, shouldFire: false, shouldRemainPending: true)
    }

    @Test("AT-3 非 connected（含 reconnecting 关联值）均 notConnected")
    func notConnected() {
        for state in [ConnectionState.connecting, .reconnecting(attempt: 2), .lost] {
            var input = readyInput()
            input.connectionState = state
            input.isAvatarScreenVisible = false
            expect(input, reason: .notConnected, shouldFire: false, shouldRemainPending: true)
        }
    }

    @Test("AT-4 形象页不可见或 App 非前台均 notForeground")
    func notForeground() {
        var invisible = readyInput()
        invisible.isAvatarScreenVisible = false
        invisible.isMuted = true
        expect(invisible, reason: .notForeground, shouldFire: false, shouldRemainPending: true)

        var inactive = readyInput()
        inactive.isAppActive = false
        inactive.isCapturePaused = true
        expect(inactive, reason: .notForeground, shouldFire: false, shouldRemainPending: true)
    }

    @Test("AT-5 静音或暂停优先于 engineBusy")
    func mutedOrPaused() {
        var muted = readyInput()
        muted.isMuted = true
        muted.isEngineIdle = false
        expect(muted, reason: .mutedOrPaused, shouldFire: false, shouldRemainPending: true)

        var paused = readyInput()
        paused.isCapturePaused = true
        paused.isEngineIdle = false
        expect(paused, reason: .mutedOrPaused, shouldFire: false, shouldRemainPending: true)
    }

    @Test("AT-6 引擎忙碌")
    func engineBusy() {
        var input = readyInput()
        input.isEngineIdle = false
        expect(input, reason: .engineBusy, shouldFire: false, shouldRemainPending: true)
    }

    @Test("AT-7 全部条件满足时 ready")
    func ready() {
        expect(readyInput(), reason: .ready, shouldFire: true, shouldRemainPending: false)
    }
}
