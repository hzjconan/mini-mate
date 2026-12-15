import Foundation
import MMCore
import os

/// Keeps at most one adjacent question for a local answer correction. The deadline task can
/// release the job even if a provider ignores cancellation indefinitely.
public final class TreasureCollectionCoordinator: Sendable {
    public typealias Commit = @MainActor @Sendable (TreasureAuthorizedSave) throws -> TreasureSaveReceipt
    private struct Job {
        let session: UUID
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?
        var amendment: TreasureAuthorizedSave.Amendment?
    }
    private struct SavedQuestion: Sendable {
        let evidence: TreasureSealedEvidence
        let draft: TreasureCommitDraft
        let receipt: TreasureSaveReceipt
        let generation: UInt64
    }
    private struct State {
        var saved: SavedQuestion?
        var jobs: [UUID: Job] = [:]
        var running = 0
        var generation: UInt64 = 0
    }
    private let issuer: TreasureSealIssuer
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let capabilities: TreasureCapabilities
    private let timeout: Duration
    private let enabled: @Sendable () -> Bool
    private let library: @Sendable () -> Int64
    private let strategy: @Sendable () -> String
    private let bridge: TreasureControlBridgeGuard
    private let commit: Commit
    private let diagnostics: TreasureCollectionDiagnostics?

    public init(issuer: TreasureSealIssuer, capabilities: TreasureCapabilities, timeout: Duration, bridge: TreasureControlBridgeGuard,
                enabled: @escaping @Sendable () -> Bool, library: @escaping @Sendable () -> Int64,
                strategy: @escaping @Sendable () -> String, diagnostics: TreasureCollectionDiagnostics? = nil, commit: @escaping Commit) {
        self.issuer = issuer
        self.capabilities = capabilities
        self.timeout = timeout
        self.enabled = enabled
        self.library = library
        self.strategy = strategy
        self.bridge = bridge
        self.commit = commit
        self.diagnostics = diagnostics
    }

    public var pendingCount: Int { state.withLock { $0.jobs.count } }

    // Detached late replies can outlive the jobs table. This count carries no
    // content or task references and lets deterministic tests await their exit.
    var runningCount: Int { state.withLock { $0.running } }

    public func submit(_ evidence: TreasureSealedEvidence) {
        let id = evidence.batch
        let generation = capabilities.collectionGeneration()
        let clock = capabilities.clock
        let duration = timeout.components
        let deadline = clock.now.addingTimeInterval(Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
        guard evidence.claim(from: issuer), evidence.version == evidence.fragments.count, evidence.limit != .disabled,
              evidence.fragments.allSatisfy({ $0.sessionID == evidence.session }) else {
            diagnostics?.update(id, .blocked)
            return
        }
        if evidence.version == 1, let line = evidence.fragments.first,
           let answer = TreasureCollectionPolicy.newAnswer(line.userFinalText) {
            amend(evidence, answer: answer, deadline: deadline)
            return
        }
        guard TreasureTextExtractor.admissible(evidence.fragments),
              let kind = ShareDraft.kind(evidence.fragments.map(\.userFinalText).joined()),
              state.withLock({ s in
                  guard s.generation == evidence.generation, s.jobs[id] == nil else { return false }
                  s.running += 1
                  s.saved = nil
                  s.jobs[id] = Job(session: evidence.session)
                  return true
              }) else {
            diagnostics?.update(id, .blocked)
            return
        }
        bridge.confirmKind(kind, batch: id, session: evidence.session)
        let stamp = TreasureVersionStamp(sessionOrBatchID: id, operationGeneration: evidence.generation,
                                         libraryVersion: evidence.library, strategyVersion: capabilities.strategyVersion)
        let batch = TreasureCollectionBatch(batchID: id, sessionID: evidence.session,
                                             versionStamp: stamp, fragments: evidence.fragments)
        let scope = bridge.scope(for: id)
        let limit: @Sendable () -> RecallPolicy? = { [weak self] in
            guard let self, evidence.isCurrent, !Task.isCancelled, clock.now < deadline, self.enabled(),
                  self.capabilities.collectionGeneration() == generation,
                  self.library() == stamp.libraryVersion, self.strategy() == stamp.strategyVersion,
                  let job = self.state.withLock({ $0.jobs[id] }),
                  self.bridge.snapshot().isEnabled else { return nil }
            if let edit = job.amendment {
                guard edit.seal.isCurrent, edit.seal.library == stamp.libraryVersion,
                      self.bridge.correctionTarget(for: edit.seal.batch, session: evidence.session) == id
                else { return nil }
                return scope.limit(.strictest(evidence.limit, edit.seal.limit))
            }
            return scope.limit(evidence.limit)
        }

        // The compatibility host supports multiple works in legacy batches.
        // A listening seal, however, must describe exactly one verified work.
        let validate: @Sendable ([TreasureCandidate]) -> Bool = { items in
            guard items.count == 1, let item = items.first else { return false }
            return TreasureTextExtractor.locate(evidence.fragments, kind: item.kind, body: item.body,
                                                  answer: item.answer, hint: item.hint) == item
        }
        let base = capabilities
        let checked = TreasureCapabilities(strategyVersion: base.strategyVersion, clock: clock,
            trigger: { input in
                guard limit() != nil else { return .skip }
                let token = UUID()
                let signal = TreasureTriggerInput(batchID: input.batchID, sessionID: token,
                    versionStamp: input.versionStamp, fragments: input.fragments.map {
                        .init(sessionID: token, turnID: UUID(), turnNumber: $0.turnNumber,
                              userFinalText: "", recordedAt: .distantPast)
                    }, isFeatureEnabled: input.isFeatureEnabled)
                let proposal = await base.trigger(signal)
                if case .inline(let candidates) = proposal, !validate(candidates) { return .skip }
                return proposal
            }, extract: { input in
                guard limit() != nil else { return [] }
                let candidates = await base.extract(input.authorized(while: { limit() != nil }))
                return validate(candidates) ? candidates : []
            }, assess: { input in
                guard limit() != nil else { return nil }
                return await base.assess(input)
            }, select: base.select)

        let timer = Task { [weak self] in
            let remaining = deadline.timeIntervalSince(clock.now)
            if remaining > 0 {
                do { try await clock.sleep(for: .seconds(remaining)) } catch { return }
            }
            self?.finish(id, fallback: .timeout)
        }
        let work = Task { [self] in
            defer {
                finish(id, fallback: clock.now >= deadline ? .timeout : .cancelled)
                state.withLock { $0.running -= 1 }
            }
            guard limit() != nil else { return }
            let result = await TreasurePolicyHost.evaluateCollection(batch: batch, guardReader: {
                let policy = limit()
                return .init(isFeatureEnabled: policy != nil, userLimit: policy ?? .disabled, versionStamp: stamp)
            }, capabilities: checked)
            guard result.drafts.count == 1, let draft = result.drafts.first,
                  validate([draft.candidate]), limit() != nil else {
                if limit() != nil { diagnostics?.update(id, .invalid) }
                return
            }
            await MainActor.run {
                guard limit() != nil else { return }
                let edit = state.withLock { $0.jobs[id]?.amendment }
                let batchID = edit?.seal.batch ?? id
                let editScope = bridge.scope(for: batchID)
                let check: @Sendable () -> RecallPolicy? = { [self] in
                    guard let policy = limit() else { return nil }
                    if let edit {
                        guard edit.seal.isCurrent, bridge.correctionTarget(for: batchID, session: evidence.session) == id
                        else { return nil }
                        return editScope.limit(policy)
                    }
                    return state.withLock { $0.jobs[id]?.amendment == nil } ? policy : nil
                }
                do {
                    guard check() != nil else { return }
                    let receipt = try commit(.init(evidence: evidence, draft: draft, amendment: edit, currentLimit: check))
                    if edit == nil, kind.requiresAnswer, receipt.created {
                        state.withLock { s in
                            if s.generation == evidence.generation {
                                s.saved = SavedQuestion(evidence: evidence, draft: draft, receipt: receipt, generation: generation)
                            }
                        }
                    }
                    bridge.record(receipt, batch: batchID, session: evidence.session)
                    diagnostics?.update(batchID, receipt.corrected ? .corrected : receipt.created ? .saved : .duplicate)
                } catch {
                    diagnostics?.update(batchID, .storeError)
                }
            }
        }
        let installed = state.withLock { s in
            guard s.jobs[id] != nil else { return false }
            s.jobs[id]?.timer = timer
            s.jobs[id]?.work = work
            return true
        }
        if !installed { work.cancel(); timer.cancel() }
    }

    // No second request. Until the original assessment returns the edit
    // replaces only the proposed answer. Both seals are checked at commit.
    private func amend(_ seal: TreasureSealedEvidence, answer: String, deadline: Date) {
        guard let id = bridge.correctionTarget(for: seal.batch, session: seal.session) else {
            diagnostics?.update(seal.batch, .blocked)
            return
        }
        diagnostics?.link(seal.batch, to: id)
        let saved = state.withLock { s -> SavedQuestion? in
            guard s.generation == seal.generation else { return nil }
            if let saved = s.saved, saved.evidence.batch == id {
                s.saved = nil
                s.running += 1
                s.jobs[seal.batch] = Job(session: seal.session)
                return saved
            }
            if s.jobs[id]?.session == seal.session {
                s.jobs[id]?.amendment = .init(seal: seal, answer: answer, receipt: nil)
            }
            return nil
        }
        guard let saved else {
            if !state.withLock({ $0.jobs[id]?.amendment?.seal.batch == seal.batch }) {
                diagnostics?.update(seal.batch, .blocked)
            }
            return
        }
        let scope = bridge.scope(for: seal.batch)
        let check: @Sendable () -> RecallPolicy? = { [self] in
            guard !Task.isCancelled, capabilities.clock.now < deadline, enabled(),
                  seal.isCurrent, saved.evidence.isCurrent, library() == seal.library,
                  capabilities.collectionGeneration() == saved.generation,
                  let at = saved.evidence.fragments.last?.recordedAt,
                  capabilities.clock.now.timeIntervalSince(at) < 300,
                  strategy() == capabilities.strategyVersion,
                  bridge.correctionTarget(for: seal.batch, session: seal.session) == id,
                  state.withLock({ $0.generation == seal.generation && $0.jobs[seal.batch] != nil }) else { return nil }
            return scope.limit(saved.draft.effectivePolicy)
        }
        Task { @MainActor [self] in
            defer {
                finish(seal.batch, fallback: capabilities.clock.now >= deadline ? .timeout : .cancelled)
                state.withLock { $0.running -= 1 }
            }
            guard check() != nil else { return }
            do {
                let receipt = try commit(.init(evidence: saved.evidence, draft: saved.draft,
                    amendment: .init(seal: seal, answer: answer, receipt: saved.receipt), currentLimit: check))
                bridge.record(receipt, batch: seal.batch, session: seal.session)
                diagnostics?.update(seal.batch, .corrected)
            } catch { diagnostics?.update(seal.batch, .storeError) }
        }
    }

    public func cancel(batch: UUID) {
        finish(batch, fallback: .cancelled)
    }

    private func finish(_ batch: UUID, fallback: TreasureCollectionDiagnostics.Phase) {
        let job = state.withLock { s in
            let key = s.jobs.first { $0.value.amendment?.seal.batch == batch }?.key ?? batch
            return s.jobs.removeValue(forKey: key)
        }
        guard let job else { return }
        diagnostics?.update(job.amendment?.seal.batch ?? batch, fallback)
        job.work?.cancel()
        job.timer?.cancel()
    }

    public func invalidateAll() {
        let jobs = state.withLock { s in
            s.generation &+= 1
            s.saved = nil
            let jobs = s.jobs
            s.jobs.removeAll()
            return jobs
        }
        for (id, job) in jobs {
            diagnostics?.update(job.amendment?.seal.batch ?? id, .cancelled)
            job.work?.cancel()
            job.timer?.cancel()
        }
    }
}
