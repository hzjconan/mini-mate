import MMCore

/// A single consumer owns this engine's uncommitted events, including across save failures.
public final class TurnRecorder: Sendable {
    @MainActor
    private final class InvalidationState {
        var isInvalidated = false
    }

    private enum Input: Sendable {
        case event(ConversationRecordingEvent)
        case barrier(CheckedContinuation<Void, any Error>)
        case invalidate
    }

    private let input: AsyncStream<Input>.Continuation
    private let invalidation: InvalidationState

    @MainActor
    public init(store: MemoryStore, vendor: String,
                onWriteStatus: @escaping @MainActor @Sendable (Bool) -> Void = { _ in },
                onCommittedEvent: @escaping @MainActor @Sendable (ConversationRecordingEvent) -> Void = { _ in }) {
        let (stream, input) = AsyncStream<Input>.makeStream()
        let invalidation = InvalidationState()
        self.input = input
        self.invalidation = invalidation
        Task { @MainActor in
            var pending: [ConversationRecordingEvent] = []
            for await command in stream {
                if invalidation.isInvalidated {
                    pending.removeAll(keepingCapacity: false)
                    if case .barrier(let waiter) = command { waiter.resume() }
                    continue
                }
                if case .invalidate = command {
                    pending.removeAll(keepingCapacity: false)
                    continue
                }
                if case .event(let event) = command { pending.append(event) }
                var committed = 0
                do {
                    for event in pending {
                        let wasCommitted: Bool
                        switch event {
                        case .sessionStarted(let id, let date):
                            wasCommitted = try store.session(id) != nil
                            try store.start(id, at: date, vendor: vendor, mode: "online")
                        case .turnFinished(let id, let turn):
                            wasCommitted = try store.turns(in: id).contains { $0.turn.id == turn.id }
                            try store.append(turn, to: id)
                        case .sessionEnded(let id, let date):
                            wasCommitted = try store.session(id)?.endedAt != nil
                            try store.end(id, at: date)
                        }
                        committed += 1
                        if !wasCommitted { onCommittedEvent(event) }
                    }
                    pending.removeAll(keepingCapacity: true)
                    if committed > 0 { onWriteStatus(true) }
                    if case .barrier(let waiter) = command { waiter.resume() }
                } catch {
                    pending.removeFirst(committed)
                    onWriteStatus(false)
                    if case .barrier(let waiter) = command { waiter.resume(throwing: error) }
                }
            }
        }
    }

    deinit { input.finish() }

    public func enqueue(_ event: ConversationRecordingEvent) { input.yield(.event(event)) }

    @MainActor
    public func invalidate() {
        invalidation.isInvalidated = true
        input.yield(.invalidate)
    }

    public func flush() async throws {
        try await withCheckedThrowingContinuation { waiter in
            if case .terminated = input.yield(.barrier(waiter)) {
                waiter.resume()
            }
        }
    }
}
