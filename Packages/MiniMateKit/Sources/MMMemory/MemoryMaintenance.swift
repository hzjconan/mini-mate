import Foundation
import MMCore

public enum MemoryMaintenanceError: Error, Sendable, Equatable {
    case missingSession, staleSnapshot, invalidExtraction, cancelled
}

/// One FIFO worker owns extraction. No model objects or transactions survive an await.
@MainActor
public final class MemoryMaintenance {
    private struct Key: Hashable { let sessionID: UUID; let kind: String }
    private final class Job {
        let key: Key
        let recorder: TurnRecorder?
        var waiters: [UUID: CheckedContinuation<MaintenanceResult, any Error>] = [:]
        init(key: Key, recorder: TurnRecorder?) { self.key = key; self.recorder = recorder }
    }
    private let store: MemoryStore
    private let provider: any TextLLMProvider
    private let clock: any MMCore.Clock
    private var jobs: [Key: Job] = [:]
    private var queue: [Job] = []
    private var worker: Task<Void, Never>?
    private var generation: UInt64 = 0
    // Internal deterministic scheduling observation, never exposed to product UI.
    var queuedRequestCount: Int { queue.count }
    var queuedRequestKinds: [String] { queue.map { $0.key.kind } }

    public init(store: MemoryStore, provider: any TextLLMProvider, clock: any MMCore.Clock = SystemClock()) {
        self.store = store
        self.provider = provider
        self.clock = clock
    }

    public func maintain(sessionID: UUID, kind: String, recorder: TurnRecorder?) async throws -> MaintenanceResult {
        try Task.checkCancellation()
        guard ["rolling", "final"].contains(kind) else { throw MemoryMaintenanceError.staleSnapshot }
        let waiterID = UUID(), key = Key(sessionID: sessionID, kind: kind)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                let job: Job
                if let existing = jobs[key] { job = existing }
                else if kind == "rolling", let final = jobs[Key(sessionID: sessionID, kind: "final")] { job = final }
                else {
                    job = Job(key: key, recorder: recorder)
                    if kind == "final", let index = queue.firstIndex(where: { $0.key.sessionID == sessionID && $0.key.kind == "rolling" }) {
                        let rolling = queue.remove(at: index)
                        jobs.removeValue(forKey: rolling.key)
                        job.waiters = rolling.waiters
                        queue.insert(job, at: index)
                    } else { queue.append(job) }
                    jobs[key] = job
                }
                job.waiters[waiterID] = continuation
                if worker == nil {
                    let current = generation
                    worker = Task { [weak self] in await self?.drain(generation: current) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelWaiter(waiterID) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        for job in jobs.values {
            if let waiter = job.waiters.removeValue(forKey: id) { waiter.resume(throwing: CancellationError()); return }
        }
    }

    private func drain(generation current: UInt64) async {
        defer { if generation == current { worker = nil } }
        while generation == current, !Task.isCancelled, !queue.isEmpty {
            let job = queue.removeFirst()
            let result: Result<MaintenanceResult, any Error>
            do {
                if let completed = try await perform(job, generation: current) { result = .success(completed) }
                else { queue.append(job); continue }
            }
            catch { result = .failure(error) }
            guard generation == current else { return }
            jobs.removeValue(forKey: job.key)
            let waiters = job.waiters.values
            job.waiters.removeAll()
            for waiter in waiters { waiter.resume(with: result) }
        }
    }

    public func recoverPending() async {
        guard let ids = try? store.pendingMemorySessionIDs() else { return }
        let current = generation
        for id in ids {
            guard current == generation, !Task.isCancelled else { return }
            _ = try? await maintain(sessionID: id, kind: "final", recorder: nil)
        }
    }

    public func cancel() {
        generation &+= 1
        worker?.cancel()
        worker = nil
        for job in jobs.values {
            for waiter in job.waiters.values { waiter.resume(throwing: CancellationError()) }
            job.waiters.removeAll()
        }
        jobs.removeAll()
        queue.removeAll()
    }

    private func perform(_ job: Job, generation current: UInt64) async throws -> MaintenanceResult? {
        try await job.recorder?.flush()
        try checkGeneration(current)
        guard let snapshot = try store.memorySession(id: job.key.sessionID) else { throw MemoryMaintenanceError.missingSession }
        let covered = snapshot.turns.count
        guard covered > 0, job.key.kind != "final" || snapshot.endedAt != nil else { throw MemoryMaintenanceError.staleSnapshot }
        if snapshot.summaries.contains(where: { $0.kind == job.key.kind && $0.lastTurn == covered }) {
            return MaintenanceResult(sessionID: snapshot.id, kind: job.key.kind, coveredTurns: covered, committed: false)
        }
        let facts = try store.memoryFacts().filter { !$0.isObsolete }
        let request = Self.request(turns: snapshot.turns, facts: facts, rolling: job.key.kind == "rolling")
        var extraction: MemoryExtraction?
        for attempt in 0..<2 {
            let system = request.system + (attempt == 0 ? "" : "\n上次输出不是合法 JSON")
            let data = try await Self.complete(provider: provider, system: system, user: request.user, clock: clock)
            try checkGeneration(current)
            do {
                let decoded = try JSONDecoder().decode(MemoryExtraction.self, from: data)
                guard !decoded.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, decoded.summary.count <= 200 else {
                    throw MemoryMaintenanceError.invalidExtraction
                }
                let normalized = decoded.facts.compactMap { fact -> ExtractedFact? in
                    let key = fact.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let content = fact.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty, !content.isEmpty else { return nil }
                    let category = ["profile", "preference", "relationship", "event", "other"].contains(fact.category) ? fact.category : "other"
                    return ExtractedFact(category: category, key: key, content: content)
                }
                extraction = MemoryExtraction(summary: decoded.summary, facts: normalized, obsolete: decoded.obsolete)
                break
            } catch {
                if attempt == 1 { throw MemoryMaintenanceError.invalidExtraction }
            }
        }
        try checkGeneration(current)
        guard let latest = try store.memorySession(id: snapshot.id) else { throw MemoryMaintenanceError.missingSession }
        if job.key.kind == "final", latest.turns.count != covered {
            return nil // Requeue at the FIFO tail with the latest snapshot.
        }
        guard let extraction else { throw MemoryMaintenanceError.invalidExtraction }
        return try store.commitMemory(sessionID: snapshot.id, kind: job.key.kind, coveredTurns: covered,
                                      extraction: extraction, at: clock.now)
    }

    private func checkGeneration(_ current: UInt64) throws {
        try Task.checkCancellation()
        guard current == generation else { throw CancellationError() }
    }

    private static func complete(provider: any TextLLMProvider, system: String, user: String,
                                 clock: any MMCore.Clock) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await provider.completeJSON(system: system, user: user, timeout: .seconds(30)) }
            group.addTask { try await clock.sleep(for: .seconds(30)); try Task.checkCancellation(); throw TextLLMError.timedOut }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }

    package static func request(turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) -> (system: String, user: String) {
        var system = """
        你是对话记忆整理助手。根据给出的对话记录与已知事实，输出 JSON，不要输出任何其他内容。
        规则：
        1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
        2. facts：只抽取关于用户本人的、之后可能有用的事实；每条一句话；为每条给出 category 与 key。
           category 只能是 profile / preference / relationship / event / other。
           key 用小写英文点分路径表示主题，如 pet.cat.name、study.exam。
        3. obsolete：列出已知事实中，被这段对话明确否定或已经过时的 key。
        4. 不要抽取关于助手自己的内容；不要猜测。
        """
        if rolling { system += "\n仅生成summary，facts与obsolete为空" }
        let known = facts.sorted { $0.id.uuidString < $1.id.uuidString }.map { "- [\($0.key)] \($0.content)" }.joined(separator: "\n")
        let transcript = turns.enumerated().map { index, turn in
            "#\(index + 1) 用户（语气：\(turn.userEmotion ?? "unknown")）：\(turn.userText)\n#\(index + 1) 助手：\(turn.assistantText)"
        }.joined(separator: "\n")
        return (system, "【已知事实】\n" + known + "\n\n【对话记录】\n" + transcript)
    }
}
