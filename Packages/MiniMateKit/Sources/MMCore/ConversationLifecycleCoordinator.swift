import Foundation

/// 跨页面实例的全局单一对话生命周期协调器（运行在 `@MainActor`）。
/// 保证任意时刻全进程最多只有 1 个活跃对话引擎槽位，且新启动必先等待前序异步清理彻底完成。
@MainActor
public final class ConversationLifecycleCoordinator {
    public struct Lease: Sendable, Equatable {
        public let ownerID: UUID
        public let generation: UInt64

        init(ownerID: UUID, generation: UInt64) {
            self.ownerID = ownerID
            self.generation = generation
        }
    }

    private var nextGeneration: UInt64 = 0
    private var pendingClaim: (ownerID: UUID, generation: UInt64)?
    private var activeSlot: (lease: Lease, teardown: (@MainActor () async -> Void)?)?
    private var pendingTeardownTask: Task<Void, Never>?
    private var pendingTeardownID: UUID?
    private var ownerTeardownTasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]

    public init() {}

    public var activeOwnerID: UUID? {
        activeSlot?.lease.ownerID
    }

    public var hasPendingTeardown: Bool {
        pendingTeardownTask != nil
    }

    /// 申请全局唯一对话槽位：
    /// 1. 递增请求代际，记录待获租请求；
    /// 2. 若当前已存在活跃槽位（含另一页面未触发 onDisappear 的旧引擎），立即摘除并将其 teardown 串联入队；
    /// 3. 循环等待 `pendingTeardownTask` 彻底排空；
    /// 4. 若等待期间未被更新请求抢占、未被 `beginStop(for: ownerID)` 取消且 `!Task.isCancelled`，颁发新 `Lease`，否则返回 `nil`。
    public func acquireLease(for ownerID: UUID) async -> Lease? {
        guard !Task.isCancelled else {
            return nil
        }

        nextGeneration &+= 1
        let gen = nextGeneration
        pendingClaim = (ownerID, gen)

        if let existing = activeSlot {
            activeSlot = nil
            if let teardown = existing.teardown {
                _ = enqueueTeardown(for: existing.lease.ownerID, teardown)
            }
        }

        while let task = pendingTeardownTask {
            await task.value
            guard !Task.isCancelled,
                  pendingClaim?.ownerID == ownerID,
                  pendingClaim?.generation == gen,
                  activeSlot == nil
            else {
                if pendingClaim?.generation == gen {
                    pendingClaim = nil
                }
                return nil
            }
        }

        guard !Task.isCancelled,
              pendingClaim?.ownerID == ownerID,
              pendingClaim?.generation == gen,
              activeSlot == nil
        else {
            if pendingClaim?.generation == gen {
                pendingClaim = nil
            }
            return nil
        }

        pendingClaim = nil
        let lease = Lease(ownerID: ownerID, generation: gen)
        activeSlot = (lease: lease, teardown: nil)
        return lease
    }

    /// 为已颁发的 `lease` 绑定异步停止闭包（在 `engine.start()` 前调用）。
    /// 仅当 `lease` 仍为当前活跃槽位时绑定并返回 `true`；否则返回 `false`（不执行副作用）。
    @discardableResult
    public func attachTeardown(
        for lease: Lease,
        teardown: @escaping @MainActor () async -> Void
    ) -> Bool {
        guard activeSlot?.lease == lease else {
            return false
        }
        activeSlot = (lease: lease, teardown: teardown)
        return true
    }

    /// 校验 `lease` 是否仍为当前活跃槽位。
    public func isCurrent(_ lease: Lease) -> Bool {
        activeSlot?.lease == lease
    }

    /// 同步发起指定 `ownerID` 的停止（供 `onDisappear` 等同步回调直接调用，不依赖调用方 `self` 存活）：
    /// - 若 `ownerID` 正在 `acquireLease` 等待，立即失效该待获租请求；
    /// - 若 `ownerID` 是当前活跃槽位，立即摘除槽位；若已绑定 teardown，立即串联至 FIFO `pendingTeardownTask` 尾部并登记到 `ownerTeardownTasks[ownerID]`；
    /// - 返回属于该 `ownerID` 的在途清理任务（若已提前开始仍在运行，返回既有任务；若 `ownerID` 非当前所有者且无在途清理，返回 `nil`，绝不干扰新所有者）。
    @discardableResult
    public func beginStop(for ownerID: UUID) -> Task<Void, Never>? {
        if pendingClaim?.ownerID == ownerID {
            pendingClaim = nil
        }

        if let active = activeSlot, active.lease.ownerID == ownerID {
            activeSlot = nil
            if let teardown = active.teardown {
                return enqueueTeardown(for: ownerID, teardown)
            }
            return ownerTeardownTasks[ownerID]?.task
        }

        return ownerTeardownTasks[ownerID]?.task
    }

    /// 异步停止指定 `ownerID` 并等待其清理彻底完成。
    public func stop(for ownerID: UUID) async {
        if let task = beginStop(for: ownerID) {
            await task.value
        }
    }

    /// 仅当 `lease` 仍是当前活跃槽位时释放槽位，并可选将清理闭包串行入队（用于 `start()` 失败或中途取消回滚）。
    /// 若 `lease` 已失效（已被 `beginStop` 或新启动方驱逐），返回 `nil` 且绝不重复入队 `teardown`。
    @discardableResult
    public func release(
        lease: Lease,
        teardown: (@MainActor () async -> Void)? = nil
    ) -> Task<Void, Never>? {
        guard activeSlot?.lease == lease else {
            return nil
        }
        activeSlot = nil
        if let teardown {
            return enqueueTeardown(for: lease.ownerID, teardown)
        }
        return nil
    }

    private func enqueueTeardown(
        for ownerID: UUID,
        _ teardown: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let previous = pendingTeardownTask
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            if let previous {
                await previous.value
            }
            await teardown()
            guard let self else { return }
            if self.pendingTeardownID == id {
                self.pendingTeardownTask = nil
                self.pendingTeardownID = nil
            }
            if self.ownerTeardownTasks[ownerID]?.id == id {
                self.ownerTeardownTasks.removeValue(forKey: ownerID)
            }
        }
        pendingTeardownTask = task
        pendingTeardownID = id
        ownerTeardownTasks[ownerID] = (id: id, task: task)
        return task
    }
}
