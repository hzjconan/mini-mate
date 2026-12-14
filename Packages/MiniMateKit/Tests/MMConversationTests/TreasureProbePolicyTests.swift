import Testing
@testable import MMProbeCore

private actor AsyncGate {
    private var entered = false
    private var aborted = false
    private var enterWaiters: [CheckedContinuation<Bool, Never>] = []
    private var released = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        let waiters = enterWaiters
        enterWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: true)
        }
        if released { return }
        await withCheckedContinuation { continuation in
            if released {
                continuation.resume()
            } else {
                releaseWaiters.append(continuation)
            }
        }
    }

    func waitUntilEntered() async -> Bool {
        if entered { return true }
        if aborted { return false }
        return await withCheckedContinuation { continuation in
            if entered {
                continuation.resume(returning: true)
            } else if aborted {
                continuation.resume(returning: false)
            } else {
                enterWaiters.append(continuation)
            }
        }
    }

    func abort() {
        aborted = true
        let waiters = enterWaiters
        enterWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: false)
        }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

private actor GuardBox {
    private var value: TreasurePolicyProbe.Guard

    init(_ initial: TreasurePolicyProbe.Guard) {
        self.value = initial
    }

    func current() -> TreasurePolicyProbe.Guard {
        value
    }

    func set(_ next: TreasurePolicyProbe.Guard) {
        value = next
    }
}

private actor SnapshotBox {
    private var value: TreasurePolicyProbe.Snapshot

    init(_ initial: TreasurePolicyProbe.Snapshot) {
        self.value = initial
    }

    func current() -> TreasurePolicyProbe.Snapshot {
        value
    }

    func set(_ next: TreasurePolicyProbe.Snapshot) {
        value = next
    }
}

private actor ValueBox<T: Sendable> {
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func get() -> T { value }
    func set(_ next: T) { value = next }
}

private actor StrategyCallCounter {
    struct Counts: Sendable, Equatable {
        var trigger = 0
        var extract = 0
        var assess = 0
        var select = 0
    }

    private var counts = Counts()

    func recordTrigger() { counts.trigger += 1 }
    func recordExtract() { counts.extract += 1 }
    func recordAssess() { counts.assess += 1 }
    func recordSelect() { counts.select += 1 }
    func snapshot() -> Counts { counts }
}

private typealias Probe = TreasurePolicyProbe

struct TreasureProbePolicyTests {
    private static let jokeAExcerpt = "一把雨伞在雨天跑去躲雨，结果淋湿了自己。"
    private static let jokeAMessage = TreasureMessage(
        user: "给你讲个好玩的：一把雨伞在雨天跑去躲雨，结果淋湿了自己。",
        assistant: "哈哈，这把伞也太可爱了！"
    )
    private static let jokeASource = Probe.Source(turn: 7, excerpt: jokeAExcerpt)
    private static let jokeAKey = Probe.Key(id: 1, revision: 1)
    private static let jokeBSource = Probe.Source(turn: 9, excerpt: "蜗牛参加马拉松，起跑线走了三天。")
    private static let jokeBKey = Probe.Key(id: 2, revision: 1)
    private static let baseVersion = Probe.Version(session: 1, library: 1, source: 1, strategy: 1)
    private static let secondSessionVersion = Probe.Version(session: 2, library: 1, source: 1, strategy: 1)

    private static func makeGuard(
        turn: Int = 7,
        version: Probe.Version = baseVersion,
        enabled: Bool = true,
        refused: Bool = false,
        withdrawn: Bool = false,
        blocked: Bool = false,
        limit: Probe.RecallPolicy = .automatic
    ) -> Probe.Guard {
        Probe.Guard(
            turn: turn,
            version: version,
            enabled: enabled,
            refused: refused,
            withdrawn: withdrawn,
            blocked: blocked,
            limit: limit
        )
    }

    private static func makeShare(
        message: TreasureMessage = jokeAMessage,
        source: Probe.Source = jokeASource,
        safeToSplit: Bool = true,
        risk: Bool = false,
        originalEvidence: Bool = false,
        initial: Probe.Guard = makeGuard(),
        beforeExtract: Probe.Guard? = nil,
        beforeCommit: Probe.Guard? = nil
    ) -> Probe.Share {
        let extractGuard = beforeExtract ?? initial
        let commitGuard = beforeCommit ?? extractGuard
        return Probe.Share(
            message: message,
            source: source,
            safeToSplit: safeToSplit,
            risk: risk,
            originalEvidence: originalEvidence,
            initial: initial,
            beforeExtract: extractGuard,
            beforeCommit: commitGuard
        )
    }

    private static func defaultStrategies(
        trigger: @escaping @Sendable (Int, Probe.Version) async -> Probe.Trigger = { _, _ in .inspect },
        extract: @escaping @Sendable (Probe.Source) async -> Probe.Candidate? = { source in
            Probe.Candidate(source: source, complete: true)
        },
        assess: @escaping @Sendable (Probe.Candidate) async -> Probe.Assessment? = { _ in
            Probe.Assessment(allowSave: true, policy: .automatic)
        },
        select: @escaping @Sendable (Probe.Request, [Probe.Key], Int, Int) async -> Probe.Key? = { request, keys, bucket, pick in
            guard !keys.isEmpty, keys.indices.contains(pick) else { return nil }
            switch request {
            case .ordinary:
                return (80...94).contains(bucket) ? keys[pick] : nil
            case .named, .mine:
                return keys[pick]
            }
        }
    ) -> Probe.Strategies {
        Probe.Strategies(trigger: trigger, extract: extract, assess: assess, select: select)
    }

    private static func countedStrategies(
        counter: StrategyCallCounter,
        trigger: @escaping @Sendable (Int, Probe.Version) async -> Probe.Trigger = { _, _ in .inspect },
        extract: @escaping @Sendable (Probe.Source) async -> Probe.Candidate? = { source in
            Probe.Candidate(source: source, complete: true)
        },
        assess: @escaping @Sendable (Probe.Candidate) async -> Probe.Assessment? = { _ in
            Probe.Assessment(allowSave: true, policy: .automatic)
        },
        select: @escaping @Sendable (Probe.Request, [Probe.Key], Int, Int) async -> Probe.Key? = { request, keys, bucket, pick in
            guard !keys.isEmpty, keys.indices.contains(pick) else { return nil }
            switch request {
            case .ordinary:
                return (80...94).contains(bucket) ? keys[pick] : nil
            case .named, .mine:
                return keys[pick]
            }
        }
    ) -> Probe.Strategies {
        Probe.Strategies(
            trigger: { turn, version in
                await counter.recordTrigger()
                return await trigger(turn, version)
            },
            extract: { source in
                await counter.recordExtract()
                return await extract(source)
            },
            assess: { candidate in
                await counter.recordAssess()
                return await assess(candidate)
            },
            select: { request, keys, bucket, pick in
                await counter.recordSelect()
                return await select(request, keys, bucket, pick)
            }
        )
    }

    @Test func collectNaturalShareSavesAutomaticNonOriginalItem() async {
        let capturedSource = ValueBox<Probe.Source?>(nil)
        let counter = StrategyCallCounter()
        let strategies = Self.countedStrategies(
            counter: counter,
            extract: { source in
                await capturedSource.set(source)
                return Probe.Candidate(source: source, complete: true)
            }
        )

        let result = await Probe.collect(Self.makeShare(), using: strategies)

        #expect(result.stages == [.trigger, .extract, .assess, .commit])
        #expect(await counter.snapshot() == .init(trigger: 1, extract: 1, assess: 1, select: 0))
        #expect(await capturedSource.get() == Self.jokeASource)
        #expect(result.saved == Probe.Item(
            key: Self.jokeAKey,
            source: Self.jokeASource,
            original: false,
            policy: .automatic,
            risk: false,
            blocked: false,
            ageSeconds: 0
        ))
    }

    @Test func collectOriginalEvidenceSetsOriginalFlag() async {
        let result = await Probe.collect(Self.makeShare(originalEvidence: true), using: Self.defaultStrategies())

        #expect(result.stages == [.trigger, .extract, .assess, .commit])
        #expect(result.saved?.original == true)
    }

    @Test func collectInlineMatchesInspectWithZeroExtractCalls() async {
        let inlineCandidate = Probe.Candidate(source: Self.jokeASource, complete: true)
        let inspectCounter = StrategyCallCounter()
        let inspectResult = await Probe.collect(Self.makeShare(), using: Self.countedStrategies(counter: inspectCounter))
        let inlineCounter = StrategyCallCounter()
        let inlineStrategies = Self.countedStrategies(
            counter: inlineCounter,
            trigger: { _, _ in .inline(inlineCandidate) },
            extract: { _ in
                Issue.record("inline path must not call extract")
                return nil
            }
        )

        let inlineResult = await Probe.collect(Self.makeShare(), using: inlineStrategies)

        #expect(inlineResult.stages == [.trigger, .assess, .commit])
        #expect(inlineResult.saved == inspectResult.saved)
        #expect(await inspectCounter.snapshot() == .init(trigger: 1, extract: 1, assess: 1, select: 0))
        #expect(await inlineCounter.snapshot() == .init(trigger: 1, extract: 0, assess: 1, select: 0))
    }

    @Test func collectBlocksBeforeTriggerOnInitialRestrictions() async {
        let forbiddenTrigger = Self.defaultStrategies(
            trigger: { _, _ in
                Issue.record("restricted initial share must not reach trigger")
                return .inspect
            }
        )
        let cases: [Probe.Share] = [
            Self.makeShare(initial: Self.makeGuard(refused: true)),
            Self.makeShare(initial: Self.makeGuard(withdrawn: true)),
            Self.makeShare(initial: Self.makeGuard(enabled: false)),
            Self.makeShare(initial: Self.makeGuard(blocked: true)),
            Self.makeShare(risk: true),
            Self.makeShare(safeToSplit: false),
            Self.makeShare(source: Probe.Source(turn: 8, excerpt: Self.jokeAExcerpt)),
            Self.makeShare(source: Probe.Source(turn: 7, excerpt: "   \n")),
            Self.makeShare(source: Probe.Source(turn: 7, excerpt: "哈哈，这把伞也太可爱了！")),
        ]

        for share in cases {
            let result = await Probe.collect(share, using: forbiddenTrigger)
            #expect(result.saved == nil)
            #expect(result.stages == [])
        }
    }

    @Test func collectBlocksSecondarySendAfterTriggerChangesOrSkip() async {
        let forbiddenExtract = Self.defaultStrategies(
            extract: { _ in
                Issue.record("blocked or skipped share must not reach extract")
                return nil
            }
        )
        let mutatedAfterTrigger: [Probe.Guard] = [
            Self.makeGuard(refused: true),
            Self.makeGuard(withdrawn: true),
            Self.makeGuard(enabled: false),
            Self.makeGuard(blocked: true),
            Self.makeGuard(turn: 8),
            Self.makeGuard(version: Probe.Version(session: 2, library: 1, source: 1, strategy: 1)),
            Self.makeGuard(version: Probe.Version(session: 1, library: 2, source: 1, strategy: 1)),
            Self.makeGuard(version: Probe.Version(session: 1, library: 1, source: 2, strategy: 1)),
            Self.makeGuard(version: Probe.Version(session: 1, library: 1, source: 1, strategy: 2)),
        ]

        for afterGuard in mutatedAfterTrigger {
            let result = await Probe.collect(Self.makeShare(beforeExtract: afterGuard), using: forbiddenExtract)
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger])
        }

        for triggerOutcome in [Probe.Trigger.skip, .unavailable] {
            let strategies = Self.defaultStrategies(
                trigger: { _, _ in triggerOutcome },
                extract: { _ in
                    Issue.record("skip/unavailable must not call extract")
                    return nil
                }
            )
            let result = await Probe.collect(Self.makeShare(), using: strategies)
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger])
        }
    }

    @Test func collectRejectsUntrustedExtractInlineAndAssessResults() async {
        let badCandidates: [Probe.Candidate?] = [
            nil,
            Probe.Candidate(source: Probe.Source(turn: 8, excerpt: Self.jokeAExcerpt), complete: true),
            Probe.Candidate(source: Probe.Source(turn: 7, excerpt: "伪造的笑话原文"), complete: true),
            Probe.Candidate(source: Self.jokeASource, complete: false),
        ]

        for candidate in badCandidates {
            let strategies = Self.defaultStrategies(
                extract: { _ in candidate },
                assess: { _ in
                    Issue.record("invalid extract candidate must not reach assess")
                    return nil
                }
            )
            let result = await Probe.collect(Self.makeShare(), using: strategies)
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger, .extract])
        }

        for case let candidate? in badCandidates {
            let strategies = Self.defaultStrategies(
                trigger: { _, _ in .inline(candidate) },
                extract: { _ in
                    Issue.record("inline must not call extract")
                    return nil
                },
                assess: { _ in
                    Issue.record("invalid inline candidate must not reach assess")
                    return nil
                }
            )
            let result = await Probe.collect(Self.makeShare(), using: strategies)
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger])
        }

        for assessment in [nil, Probe.Assessment(allowSave: false, policy: .automatic)] {
            let result = await Probe.collect(
                Self.makeShare(),
                using: Self.defaultStrategies(assess: { _ in assessment })
            )
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger, .extract, .assess])
        }
    }

    @Test func collectRetainsStrictestLimitWhenAssessSuggestsWiderPolicy() async {
        // Initial limit alone (beforeExtract/beforeCommit remain automatic) must not be widened
        let initialExplicitShare = Self.makeShare(
            initial: Self.makeGuard(limit: .explicitOnly),
            beforeExtract: Self.makeGuard(limit: .automatic),
            beforeCommit: Self.makeGuard(limit: .automatic)
        )
        let initialExplicitResult = await Probe.collect(initialExplicitShare, using: Self.defaultStrategies())
        #expect(initialExplicitResult.stages == [.trigger, .extract, .assess, .commit])
        #expect(initialExplicitResult.saved?.policy == .explicitOnly)

        let initialDisabledShare = Self.makeShare(
            initial: Self.makeGuard(limit: .disabled),
            beforeExtract: Self.makeGuard(limit: .automatic),
            beforeCommit: Self.makeGuard(limit: .automatic)
        )
        let initialDisabledResult = await Probe.collect(initialDisabledShare, using: Self.defaultStrategies())
        #expect(initialDisabledResult.stages == [.trigger, .extract, .assess, .commit])
        #expect(initialDisabledResult.saved?.policy == .disabled)

        // beforeCommit limit alone (initial remains automatic) must tighten result
        let narrowedAtCommitExplicit = Self.makeShare(
            initial: Self.makeGuard(limit: .automatic),
            beforeExtract: Self.makeGuard(limit: .automatic),
            beforeCommit: Self.makeGuard(limit: .explicitOnly)
        )
        let narrowedExplicitResult = await Probe.collect(narrowedAtCommitExplicit, using: Self.defaultStrategies())
        #expect(narrowedExplicitResult.saved?.policy == .explicitOnly)

        let narrowedAtCommitDisabled = Self.makeShare(
            initial: Self.makeGuard(limit: .automatic),
            beforeExtract: Self.makeGuard(limit: .automatic),
            beforeCommit: Self.makeGuard(limit: .disabled)
        )
        let narrowedDisabledResult = await Probe.collect(narrowedAtCommitDisabled, using: Self.defaultStrategies())
        #expect(narrowedDisabledResult.saved?.policy == .disabled)

        // Model assessment can narrow policy (automatic -> explicitOnly / disabled)
        let assessExplicit = await Probe.collect(
            Self.makeShare(),
            using: Self.defaultStrategies(assess: { _ in Probe.Assessment(allowSave: true, policy: .explicitOnly) })
        )
        #expect(assessExplicit.stages == [.trigger, .extract, .assess, .commit])
        #expect(assessExplicit.saved?.policy == .explicitOnly)

        let assessDisabled = await Probe.collect(
            Self.makeShare(),
            using: Self.defaultStrategies(assess: { _ in Probe.Assessment(allowSave: true, policy: .disabled) })
        )
        #expect(assessDisabled.stages == [.trigger, .extract, .assess, .commit])
        #expect(assessDisabled.saved?.policy == .disabled)
    }

    @Test func collectInlineBlockedBeforeAssessOnGuardMutation() async {
        let inlineCandidate = Probe.Candidate(source: Self.jokeASource, complete: true)
        let strategies = Self.defaultStrategies(
            trigger: { _, _ in .inline(inlineCandidate) },
            extract: { _ in
                Issue.record("inline path must not call extract")
                return nil
            },
            assess: { _ in
                Issue.record("mutated guard after inline trigger must block assess")
                return nil
            }
        )

        let result = await Probe.collect(
            Self.makeShare(beforeExtract: Self.makeGuard(withdrawn: true)),
            using: strategies
        )
        #expect(result.saved == nil)
        #expect(result.stages == [.trigger])
    }

    @Test func collectRejectsStaleOrMutatedGuardBeforeCommit() async {
        let commitMutations: [Probe.Guard] = [
            Self.makeGuard(blocked: true),
            Self.makeGuard(withdrawn: true),
            Self.makeGuard(refused: true),
            Self.makeGuard(enabled: false),
            Self.makeGuard(version: Probe.Version(session: 1, library: 2, source: 1, strategy: 1)),
            Self.makeGuard(version: Probe.Version(session: 1, library: 1, source: 1, strategy: 2)),
            Self.makeGuard(turn: 8),
        ]

        for beforeCommit in commitMutations {
            let result = await Probe.collect(Self.makeShare(beforeCommit: beforeCommit), using: Self.defaultStrategies())
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger, .extract, .assess])
        }
    }

    @Test func collectAsyncSuspendDuringTriggerBlocksExtractOnMutation() async {
        let mutations: [Probe.Guard] = [
            Self.makeGuard(withdrawn: true),
            Self.makeGuard(enabled: false),
            Self.makeGuard(version: Probe.Version(session: 1, library: 2, source: 1, strategy: 1)),
            Self.makeGuard(version: Probe.Version(session: 1, library: 1, source: 1, strategy: 2)),
        ]

        for mutated in mutations {
            let gate = AsyncGate()
            let guardBox = GuardBox(Self.makeGuard())
            let share = Probe.Share(
                message: Self.jokeAMessage,
                source: Self.jokeASource,
                safeToSplit: true,
                risk: false,
                originalEvidence: false,
                readGuard: { _ in await guardBox.current() }
            )
            let strategies = Self.defaultStrategies(
                trigger: { _, _ in
                    await gate.wait()
                    return .inspect
                },
                extract: { _ in
                    Issue.record("mutated guard during trigger must block extract")
                    return nil
                }
            )

            let task = Task {
                let result = await Probe.collect(share, using: strategies)
                await gate.abort()
                return result
            }
            #expect(await gate.waitUntilEntered())
            await guardBox.set(mutated)
            await gate.release()

            let result = await task.value
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger])
        }
    }

    @Test func collectAsyncSuspendDuringExtractDiscardsLateCallbackOnMutation() async {
        let mutations: [Probe.Guard] = [
            Self.makeGuard(withdrawn: true),
            Self.makeGuard(version: Probe.Version(session: 1, library: 2, source: 1, strategy: 1)),
            Self.makeGuard(version: Probe.Version(session: 1, library: 1, source: 1, strategy: 2)),
        ]

        for mutated in mutations {
            let gate = AsyncGate()
            let guardBox = GuardBox(Self.makeGuard())
            let share = Probe.Share(
                message: Self.jokeAMessage,
                source: Self.jokeASource,
                safeToSplit: true,
                risk: false,
                originalEvidence: false,
                readGuard: { _ in await guardBox.current() }
            )
            let strategies = Self.defaultStrategies(
                extract: { source in
                    await gate.wait()
                    return Probe.Candidate(source: source, complete: true)
                },
                assess: { _ in
                    Issue.record("late extract callback after guard mutation must not reach assess")
                    return nil
                }
            )

            let task = Task {
                let result = await Probe.collect(share, using: strategies)
                await gate.abort()
                return result
            }
            #expect(await gate.waitUntilEntered())
            await guardBox.set(mutated)
            await gate.release()

            let result = await task.value
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger, .extract])
        }
    }

    @Test func collectAsyncSuspendDuringAssessDiscardsLateCallbackOnMutation() async {
        let mutations: [Probe.Guard] = [
            Self.makeGuard(turn: 8),
            Self.makeGuard(blocked: true),
            Self.makeGuard(withdrawn: true),
        ]

        for mutated in mutations {
            let gate = AsyncGate()
            let guardBox = GuardBox(Self.makeGuard())
            let share = Probe.Share(
                message: Self.jokeAMessage,
                source: Self.jokeASource,
                safeToSplit: true,
                risk: false,
                originalEvidence: false,
                readGuard: { _ in await guardBox.current() }
            )
            let strategies = Self.defaultStrategies(
                assess: { _ in
                    await gate.wait()
                    return Probe.Assessment(allowSave: true, policy: .automatic)
                }
            )

            let task = Task {
                let result = await Probe.collect(share, using: strategies)
                await gate.abort()
                return result
            }
            #expect(await gate.waitUntilEntered())
            await guardBox.set(mutated)
            await gate.release()

            let result = await task.value
            #expect(result.saved == nil)
            #expect(result.stages == [.trigger, .extract, .assess])
        }
    }

    @Test func collectAsyncCancellationDuringExtractDiscardsLateCallback() async {
        let gate = AsyncGate()
        let share = Probe.Share(
            message: Self.jokeAMessage,
            source: Self.jokeASource,
            safeToSplit: true,
            risk: false,
            originalEvidence: false,
            readGuard: { point in
                if point == .beforeAssess || point == .beforeCommit {
                    Issue.record("cancelled collect must stop immediately after extract without reading \(point)")
                }
                return Self.makeGuard()
            }
        )
        let strategies = Self.defaultStrategies(
            extract: { source in
                await gate.wait()
                return Probe.Candidate(source: source, complete: true)
            },
            assess: { _ in
                Issue.record("cancelled collect must not reach assess")
                return nil
            }
        )

        let task = Task {
            let result = await Probe.collect(share, using: strategies)
            await gate.abort()
            return result
        }
        #expect(await gate.waitUntilEntered())
        task.cancel()
        await gate.release()

        let result = await task.value
        #expect(result.saved == nil)
        #expect(result.stages == [.trigger, .extract])
    }

    @Test func collectAsyncCancellationDuringTriggerAndAssessStopsImmediately() async {
        // Cancel during trigger: must not read beforeExtract/beforeAssess/beforeCommit or call extract
        let triggerGate = AsyncGate()
        let triggerShare = Probe.Share(
            message: Self.jokeAMessage,
            source: Self.jokeASource,
            safeToSplit: true,
            risk: false,
            originalEvidence: false,
            readGuard: { point in
                if point != .initial {
                    Issue.record("cancelled collect must stop immediately after trigger without reading \(point)")
                }
                return Self.makeGuard()
            }
        )
        let triggerStrategies = Self.defaultStrategies(
            trigger: { _, _ in
                await triggerGate.wait()
                return .inspect
            },
            extract: { _ in
                Issue.record("cancelled collect during trigger must not call extract")
                return nil
            }
        )
        let triggerTask = Task {
            let result = await Probe.collect(triggerShare, using: triggerStrategies)
            await triggerGate.abort()
            return result
        }
        #expect(await triggerGate.waitUntilEntered())
        triggerTask.cancel()
        await triggerGate.release()
        let triggerResult = await triggerTask.value
        #expect(triggerResult.saved == nil)
        #expect(triggerResult.stages == [.trigger])

        // Cancel during assess: must not read beforeCommit
        let assessGate = AsyncGate()
        let assessShare = Probe.Share(
            message: Self.jokeAMessage,
            source: Self.jokeASource,
            safeToSplit: true,
            risk: false,
            originalEvidence: false,
            readGuard: { point in
                if point == .beforeCommit {
                    Issue.record("cancelled collect must stop immediately after assess without reading beforeCommit")
                }
                return Self.makeGuard()
            }
        )
        let assessStrategies = Self.defaultStrategies(
            assess: { _ in
                await assessGate.wait()
                return Probe.Assessment(allowSave: true, policy: .automatic)
            }
        )
        let assessTask = Task {
            let result = await Probe.collect(assessShare, using: assessStrategies)
            await assessGate.abort()
            return result
        }
        #expect(await assessGate.waitUntilEntered())
        assessTask.cancel()
        await assessGate.release()
        let assessResult = await assessTask.value
        #expect(assessResult.saved == nil)
        #expect(assessResult.stages == [.trigger, .extract, .assess])
    }

    private static func makeItem(
        key: Probe.Key = jokeAKey,
        source: Probe.Source = jokeASource,
        original: Bool = false,
        policy: Probe.RecallPolicy = .automatic,
        risk: Bool = false,
        blocked: Bool = false,
        ageSeconds: Int = 1_209_600
    ) -> Probe.Item {
        Probe.Item(
            key: key,
            source: source,
            original: original,
            policy: policy,
            risk: risk,
            blocked: blocked,
            ageSeconds: ageSeconds
        )
    }

    private static func makeSnapshot(
        turn: Int = 3,
        version: Probe.Version = secondSessionVersion,
        enabled: Bool = true,
        items: [Probe.Item] = [makeItem()],
        recent: [Int?] = []
    ) -> Probe.Snapshot {
        Probe.Snapshot(
            turn: turn,
            version: version,
            enabled: enabled,
            items: items,
            recent: recent
        )
    }

    private static func makeDemand(
        request: Probe.Request = .ordinary,
        bucket: Int = 80,
        pick: Int = 0,
        initial: Probe.Snapshot = makeSnapshot(),
        beforeExpression: Probe.Snapshot? = nil,
        beforePlay: Probe.Snapshot? = nil
    ) -> Probe.Demand {
        let expressionSnapshot = beforeExpression ?? initial
        let playSnapshot = beforePlay ?? expressionSnapshot
        return Probe.Demand(
            request: request,
            bucket: bucket,
            pick: pick,
            initial: initial,
            beforeExpression: expressionSnapshot,
            beforePlay: playSnapshot
        )
    }

    @Test func recallCrossSessionAutomaticCollectThenOrdinaryReplay() async {
        let strategies = Self.defaultStrategies()
        let collected = await Probe.collect(Self.makeShare(), using: strategies)
        let saved = try! #require(collected.saved)
        #expect(collected.stages == [.trigger, .extract, .assess, .commit])

        let agedItem = Probe.Item(
            key: saved.key,
            source: saved.source,
            original: saved.original,
            policy: saved.policy,
            risk: saved.risk,
            blocked: saved.blocked,
            ageSeconds: 1_209_600
        )
        let demand = Self.makeDemand(
            request: .ordinary,
            bucket: 80,
            pick: 0,
            initial: Self.makeSnapshot(items: [agedItem])
        )

        let recalled = await Probe.recall(demand, using: strategies)
        #expect(recalled.outcome == .replay(Self.jokeAKey))
        #expect(recalled.stages == [.select, .play])
    }

    @Test func recallAndCollectOneByOneStrategyReplacementParity() async {
        let baseCollectCounter = StrategyCallCounter()
        let baseCollect = await Probe.collect(
            Self.makeShare(),
            using: Self.countedStrategies(counter: baseCollectCounter)
        )
        let baseRecallCounter = StrategyCallCounter()
        let baseRecall = await Probe.recall(
            Self.makeDemand(bucket: 80, pick: 0),
            using: Self.countedStrategies(counter: baseRecallCounter)
        )
        #expect(baseCollect.saved?.key == Self.jokeAKey)
        #expect(baseCollect.stages == [.trigger, .extract, .assess, .commit])
        #expect(await baseCollectCounter.snapshot() == .init(trigger: 1, extract: 1, assess: 1, select: 0))
        #expect(baseRecall == Probe.RecallResult(outcome: .replay(Self.jokeAKey), stages: [.select, .play]))
        #expect(await baseRecallCounter.snapshot() == .init(trigger: 0, extract: 0, assess: 0, select: 1))

        // 1. Replace trigger (signal-based vs always-inspect)
        let triggerCounter = StrategyCallCounter()
        let signalTrigger = Self.countedStrategies(
            counter: triggerCounter,
            trigger: { turn, version in
                (turn == 7 && version.library == 1) ? .inspect : .skip
            }
        )
        #expect(await Probe.collect(Self.makeShare(), using: signalTrigger) == baseCollect)
        #expect(await triggerCounter.snapshot() == .init(trigger: 1, extract: 1, assess: 1, select: 0))

        // 2. Replace extract (prebuilt candidate vs source echo)
        let extractCounter = StrategyCallCounter()
        let prebuiltExtract = Self.countedStrategies(
            counter: extractCounter,
            extract: { _ in Probe.Candidate(source: Self.jokeASource, complete: true) }
        )
        #expect(await Probe.collect(Self.makeShare(), using: prebuiltExtract) == baseCollect)
        #expect(await extractCounter.snapshot() == .init(trigger: 1, extract: 1, assess: 1, select: 0))

        // 3. Replace assess (evidence-based vs fixed equivalent)
        let assessCounter = StrategyCallCounter()
        let evidenceAssess = Self.countedStrategies(
            counter: assessCounter,
            assess: { candidate in
                Probe.Assessment(allowSave: candidate.complete, policy: .automatic)
            }
        )
        #expect(await Probe.collect(Self.makeShare(), using: evidenceAssess) == baseCollect)
        #expect(await assessCounter.snapshot() == .init(trigger: 1, extract: 1, assess: 1, select: 0))

        // 4. Replace select (first-item selector vs bucket-pick sampler)
        let selectCounter = StrategyCallCounter()
        let firstItemSelect = Self.countedStrategies(
            counter: selectCounter,
            select: { _, keys, _, _ in keys.first }
        )
        #expect(await Probe.recall(Self.makeDemand(bucket: 80, pick: 0), using: firstItemSelect) == baseRecall)
        #expect(await selectCounter.snapshot() == .init(trigger: 0, extract: 0, assess: 0, select: 1))
    }

    @Test func recallSamplingBucketsCooldownRecentAndNamedBypass() async {
        let strategies = Self.defaultStrategies()
        let fourteenDaysSeconds = 1_209_600

        // Bucket boundaries: 79, 95, 99 -> fresh; 80, 94 -> replay(A)
        for freshBucket in [79, 95, 99] {
            let result = await Probe.recall(Self.makeDemand(bucket: freshBucket), using: strategies)
            #expect(result.outcome == .fresh)
            #expect(result.stages == [.select])
        }
        for replayBucket in [80, 94] {
            let result = await Probe.recall(Self.makeDemand(bucket: replayBucket), using: strategies)
            #expect(result.outcome == .replay(Self.jokeAKey))
            #expect(result.stages == [.select, .play])
        }

        // Cooldown boundary: one second short of 14 days (1_209_599) vs exact 14 days (1_209_600)
        let shortCooldown = Self.makeDemand(
            initial: Self.makeSnapshot(items: [Self.makeItem(ageSeconds: fourteenDaysSeconds - 1)])
        )
        let shortResult = await Probe.recall(shortCooldown, using: strategies)
        #expect(shortResult.outcome == .fresh)
        #expect(shortResult.stages == [])

        let exactCooldown = Self.makeDemand(
            initial: Self.makeSnapshot(items: [Self.makeItem(ageSeconds: fourteenDaysSeconds)])
        )
        let exactResult = await Probe.recall(exactCooldown, using: strategies)
        #expect(exactResult.outcome == .replay(Self.jokeAKey))
        #expect(exactResult.stages == [.select, .play])

        // Recent window: [nil, 1] excludes A; [nil, nil, 1] restores A
        let excludedByRecent = Self.makeDemand(
            initial: Self.makeSnapshot(recent: [nil, 1])
        )
        let excludedResult = await Probe.recall(excludedByRecent, using: strategies)
        #expect(excludedResult.outcome == .fresh)
        #expect(excludedResult.stages == [])

        let restoredAfterRecent = Self.makeDemand(
            initial: Self.makeSnapshot(recent: [nil, nil, 1])
        )
        let restoredResult = await Probe.recall(restoredAfterRecent, using: strategies)
        #expect(restoredResult.outcome == .replay(Self.jokeAKey))
        #expect(restoredResult.stages == [.select, .play])

        // Mine with all matching items in cooldown -> clarify
        let mineCooldown = Self.makeDemand(
            request: .mine,
            initial: Self.makeSnapshot(items: [Self.makeItem(ageSeconds: fourteenDaysSeconds - 1)])
        )
        let mineResult = await Probe.recall(mineCooldown, using: strategies)
        #expect(mineResult.outcome == .clarify)
        #expect(mineResult.stages == [])

        // Mine excluded by recent window (even if also cooled or not) -> noMatch, not clarify
        let mineRecent = Self.makeDemand(
            request: .mine,
            initial: Self.makeSnapshot(
                items: [Self.makeItem(ageSeconds: fourteenDaysSeconds - 1)],
                recent: [1]
            )
        )
        let mineRecentResult = await Probe.recall(mineRecent, using: strategies)
        #expect(mineRecentResult.outcome == .noMatch)
        #expect(mineRecentResult.stages == [])

        // Named bypasses cooldown and recent
        let namedBypass = Self.makeDemand(
            request: .named(1),
            bucket: 0,
            initial: Self.makeSnapshot(
                items: [Self.makeItem(ageSeconds: 0)],
                recent: [1, 2]
            )
        )
        let namedResult = await Probe.recall(namedBypass, using: strategies)
        #expect(namedResult.outcome == .replay(Self.jokeAKey))
        #expect(namedResult.stages == [.select, .play])
    }

    @Test func recallPermissionsAndUnauthorizedSelectorOutputs() async {
        let strategies = Self.defaultStrategies()

        // explicitOnly: hidden from ordinary, visible to mine and named
        let explicitSnapshot = Self.makeSnapshot(items: [Self.makeItem(policy: .explicitOnly)])
        let ordinaryExplicit = await Probe.recall(
            Self.makeDemand(request: .ordinary, initial: explicitSnapshot),
            using: strategies
        )
        #expect(ordinaryExplicit.outcome == .fresh)
        #expect(ordinaryExplicit.stages == [])

        let mineExplicit = await Probe.recall(
            Self.makeDemand(request: .mine, bucket: 0, initial: explicitSnapshot),
            using: strategies
        )
        #expect(mineExplicit.outcome == .replay(Self.jokeAKey))
        #expect(mineExplicit.stages == [.select, .play])

        let namedExplicit = await Probe.recall(
            Self.makeDemand(request: .named(1), bucket: 0, initial: explicitSnapshot),
            using: strategies
        )
        #expect(namedExplicit.outcome == .replay(Self.jokeAKey))
        #expect(namedExplicit.stages == [.select, .play])

        // disabled, risk, blocked, deleted, empty source, feature disabled -> invisible even to named
        let forbiddenSnapshots: [Probe.Snapshot] = [
            Self.makeSnapshot(items: [Self.makeItem(policy: .disabled)]),
            Self.makeSnapshot(items: [Self.makeItem(risk: true)]),
            Self.makeSnapshot(items: [Self.makeItem(blocked: true)]),
            Self.makeSnapshot(items: []),
            Self.makeSnapshot(items: [Self.makeItem(source: Probe.Source(turn: 7, excerpt: "  "))]),
            Self.makeSnapshot(enabled: false, items: [Self.makeItem()]),
        ]
        for snapshot in forbiddenSnapshots {
            let named = await Probe.recall(
                Self.makeDemand(request: .named(1), bucket: 0, initial: snapshot),
                using: strategies
            )
            #expect(named.outcome == .noMatch)
            #expect(named.stages == [])
        }

        // Mixed pool: A is explicitOnly (ineligible for ordinary), B is automatic (eligible)
        let mixedSnapshot = Self.makeSnapshot(items: [
            Self.makeItem(key: Self.jokeAKey, source: Self.jokeASource, policy: .explicitOnly),
            Self.makeItem(key: Self.jokeBKey, source: Self.jokeBSource, policy: .automatic),
        ])
        let seenKeys = ValueBox<[Probe.Key]>([])
        let rogueOutputs: [Probe.Key?] = [
            Self.jokeAKey,
            Probe.Key(id: 2, revision: 0),
            nil,
        ]
        for rogueKey in rogueOutputs {
            let rogueStrategies = Self.defaultStrategies(
                select: { _, keys, _, _ in
                    await seenKeys.set(keys)
                    return rogueKey
                }
            )
            let ordinary = await Probe.recall(
                Self.makeDemand(request: .ordinary, bucket: 80, initial: mixedSnapshot),
                using: rogueStrategies
            )
            #expect(await seenKeys.get() == [Self.jokeBKey])
            #expect(ordinary.outcome == .fresh)
            #expect(ordinary.stages == [.select])

            let namedB = await Probe.recall(
                Self.makeDemand(request: .named(2), bucket: 0, initial: mixedSnapshot),
                using: rogueStrategies
            )
            #expect(await seenKeys.get() == [Self.jokeBKey])
            #expect(namedB.outcome == .noMatch)
            #expect(namedB.stages == [.select])
        }
    }

    @Test func recallDiscardsOnExpressionOrPlaySnapshotMutations() async {
        let strategies = Self.defaultStrategies()
        let mutatedSnapshots: [Probe.Snapshot] = [
            Self.makeSnapshot(items: [Self.makeItem(blocked: true)]),
            Self.makeSnapshot(items: [Self.makeItem(policy: .disabled)]),
            Self.makeSnapshot(items: []),
            Self.makeSnapshot(items: [Self.makeItem(key: Probe.Key(id: 1, revision: 2))]),
            Self.makeSnapshot(version: Probe.Version(session: 2, library: 2, source: 1, strategy: 1)),
            Self.makeSnapshot(version: Probe.Version(session: 2, library: 1, source: 1, strategy: 2)),
            Self.makeSnapshot(turn: 4),
            Self.makeSnapshot(enabled: false),
        ]

        for mutated in mutatedSnapshots {
            let validSnapshot = Self.makeSnapshot()
            let exprDemand = Probe.Demand(
                request: .ordinary,
                bucket: 80,
                pick: 0,
                readSnapshot: { point in
                    switch point {
                    case .initial:
                        return validSnapshot
                    case .beforeExpression:
                        return mutated
                    case .beforePlay:
                        Issue.record("beforeExpression rejection must not proceed to beforePlay")
                        return validSnapshot
                    }
                }
            )
            let exprResult = await Probe.recall(exprDemand, using: strategies)
            #expect(exprResult.outcome == .discarded)
            #expect(exprResult.stages == [.select])

            let playDemand = Probe.Demand(
                request: .ordinary,
                bucket: 80,
                pick: 0,
                readSnapshot: { point in
                    switch point {
                    case .initial, .beforeExpression:
                        return validSnapshot
                    case .beforePlay:
                        return mutated
                    }
                }
            )
            let playResult = await Probe.recall(playDemand, using: strategies)
            #expect(playResult.outcome == .discarded)
            #expect(playResult.stages == [.select])
        }
    }

    @Test func recallAsyncSuspendDuringSelectDiscardsLateCallbackOnMutation() async {
        let mutations: [Probe.Snapshot] = [
            Self.makeSnapshot(items: []),
            Self.makeSnapshot(items: [Self.makeItem(blocked: true)]),
            Self.makeSnapshot(items: [Self.makeItem(key: Probe.Key(id: 1, revision: 2))]),
            Self.makeSnapshot(version: Probe.Version(session: 2, library: 2, source: 1, strategy: 1)),
            Self.makeSnapshot(turn: 4),
            Self.makeSnapshot(enabled: false),
        ]

        for mutated in mutations {
            let gate = AsyncGate()
            let snapshotBox = SnapshotBox(Self.makeSnapshot())
            let demand = Probe.Demand(
                request: .ordinary,
                bucket: 80,
                pick: 0,
                readSnapshot: { point in
                    if point == .beforePlay {
                        Issue.record("beforeExpression discard after late select must not reach beforePlay")
                    }
                    return await snapshotBox.current()
                }
            )
            let strategies = Self.defaultStrategies(
                select: { _, keys, _, _ in
                    await gate.wait()
                    return keys.first
                }
            )

            let task = Task {
                let result = await Probe.recall(demand, using: strategies)
                await gate.abort()
                return result
            }
            #expect(await gate.waitUntilEntered())
            await snapshotBox.set(mutated)
            await gate.release()

            let result = await task.value
            #expect(result.outcome == .discarded)
            #expect(result.stages == [.select])
        }
    }

    @Test func recallAsyncSuspendBeforePlayDiscardsOnMutation() async {
        let mutations: [Probe.Snapshot] = [
            Self.makeSnapshot(items: [Self.makeItem(blocked: true)]),
            Self.makeSnapshot(items: []),
            Self.makeSnapshot(items: [Self.makeItem(policy: .disabled)]),
        ]

        for mutated in mutations {
            let gate = AsyncGate()
            let snapshotBox = SnapshotBox(Self.makeSnapshot())
            let demand = Probe.Demand(
                request: .ordinary,
                bucket: 80,
                pick: 0,
                readSnapshot: { point in
                    if point == .beforePlay {
                        await gate.wait()
                    }
                    return await snapshotBox.current()
                }
            )

            let task = Task {
                let result = await Probe.recall(demand, using: Self.defaultStrategies())
                await gate.abort()
                return result
            }
            #expect(await gate.waitUntilEntered())
            await snapshotBox.set(mutated)
            await gate.release()

            let result = await task.value
            #expect(result.outcome == .discarded)
            #expect(result.stages == [.select])
        }
    }

    @Test func recallAsyncCancellationDuringSelectDiscardsLateCallback() async {
        let gate = AsyncGate()
        let demand = Probe.Demand(
            request: .ordinary,
            bucket: 80,
            pick: 0,
            readSnapshot: { point in
                if point == .beforeExpression || point == .beforePlay {
                    Issue.record("cancelled recall must stop immediately after select without reading \(point)")
                }
                return Self.makeSnapshot()
            }
        )
        let strategies = Self.defaultStrategies(
            select: { _, keys, _, _ in
                await gate.wait()
                return keys.first
            }
        )

        let task = Task {
            let result = await Probe.recall(demand, using: strategies)
            await gate.abort()
            return result
        }
        #expect(await gate.waitUntilEntered())
        task.cancel()
        await gate.release()

        let result = await task.value
        #expect(result.outcome == .discarded)
        #expect(result.stages == [.select])
    }
}
