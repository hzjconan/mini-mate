import Foundation
import MMCore

/// Disposable host authorization. Only the owner of a fresh final can attach it.
@MainActor
package final class TreasureFinalCollection {
    package enum Stage: Equatable {
        case lowScore, invalidScore, extractionFailed, noProposal, evidenceMismatch
        case pending, skipped, invalidated, rejected, writeFailed, created, duplicate
    }
    struct Permission: Sendable {
        let after: Int
        let text: String
    }
    var permissions: [Permission] = []
    var proposalCount = 0
    private(set) var clippedTurnID: UUID?
    var emptyProposal: (turns: Int, permissions: Int, isNull: Bool)?
    package internal(set) var stage: Stage = .pending
    private(set) var matchedDisabled = false
    private let session: UUID
    private let approved: [TreasureListeningEvent]
    private let coldStart: Bool
    private let state: TreasureCollectionGuardState
    let deadline: Date
    nonisolated let extraction: TreasureExtractionSignal
    private let current: @MainActor () -> TreasureCollectionGuardState?
    let strategy: TreasureFinalBridge.Strategy
    var committed: (Data, Prepared)?
    private var claimed = false
    #if DEBUG
    var preview: MemoryRequestPreview.Handle?
    private(set) var hasFinished = false
    var evidenceIssue: String?
    private var savedDerivations = 0
    private var attemptedDerivations = 0

    private var previewResult: String {
        switch stage {
        case .lowScore: "已整理，低于收藏门槛"
        case .invalidScore: "已整理，发现分数无效"
        case .extractionFailed: "已整理，提取失败"
        case .noProposal: "已整理，无收藏提案"
        case .evidenceMismatch: "证据不符 · " + (evidenceIssue ?? "候选未通过完整性或来源复核")
        case .created: attemptedDerivations == 0 ? "已收藏" : "已收藏 · 已写入派生信息 \(savedDerivations)/\(attemptedDerivations)"
        case .duplicate: "已有作品"
        case .rejected: "无有效提案"
        case .writeFailed: "收藏保存失败"
        case .invalidated: "收藏许可失效"
        case .skipped, .pending: "未参与收藏"
        }
    }
    #endif

    package init(session: UUID, approved: [TreasureListeningEvent], state: TreasureCollectionGuardState,
                 deadline: Date, strategy: TreasureFinalBridge.Strategy = .inline,
                 extraction: TreasureExtractionSignal = .init(), coldStart: Bool = false,
                 current: @escaping @MainActor () -> TreasureCollectionGuardState?) {
        self.coldStart = coldStart
        self.extraction = extraction
        self.strategy = strategy
        self.session = session
        self.approved = approved
        self.state = state
        self.deadline = deadline
        self.current = current
    }

    package nonisolated func revoke() {
        extraction.cancel()
    }

    func claim(_ id: UUID) -> Bool {
        guard !claimed else { return false }
        claimed = true
        guard id == session else { stage = .invalidated; return false }
        return true
    }

    func finish() {
        #if DEBUG
        hasFinished = true
        preview?.finish(previewResult)
        preview = nil
        #endif
        if stage == .pending { stage = .skipped }
        committed = nil
        revoke()
    }

    nonisolated static let schema = TextLLMJSONSchema(name: "memory_final_share", schemaJSONData: Data(#"""
    {
      "type":"object","additionalProperties":false,"required":["summary","facts","obsolete","share"],
      "properties":{
        "summary":{"type":"string","minLength":1,"maxLength":200},
        "facts":{"type":"array","items":{"type":"object","additionalProperties":false,
          "required":["category","key","content"],"properties":{
            "category":{"type":"string","enum":["profile","preference","relationship","event","other"]},
            "key":{"type":"string","minLength":1},"content":{"type":"string","minLength":1}
          }}},
        "obsolete":{"type":"array","items":{"type":"string","minLength":1}},
        "share":{"type":["array","null"],"items":{"type":"object","additionalProperties":false,
          "required":["mentioned","token","source","kind","complete","risk","refused","withdrawn","limit","body","hint","answer"],
          "properties":{
            "mentioned":{"type":"boolean"},"token":{"type":"string"},"source":{"type":"string","enum":["user","assistant","unknown"]},
            "kind":{"type":"string","enum":["joke","story","riddle","brainTeaser"]},
            "complete":{"type":"boolean"},"risk":{"type":"string","enum":["safe","unsafe","unknown"]},
            "refused":{"type":"boolean"},"withdrawn":{"type":"boolean"},
            "limit":{"type":"string","enum":["automatic","explicitOnly","disabled"]},
            "body":{"type":"array","items":{"type":"integer"}},
            "hint":{"type":"array","items":{"type":"integer"}},
            "answer":{"type":"array","items":{"type":"integer"}}
          }}}
      }
    }
    """#.utf8))

    struct Prepared {
        let strategy: TreasureFinalBridge.Strategy
        var schema: TextLLMJSONSchema {
            switch strategy {
            case .inline: TreasureFinalCollection.schema
            case .independent: TreasureIndependent.discoverySchema
            }
        }
        fileprivate let snapshot: MemorySessionSnapshot
        let batch: TreasureCollectionBatch
        fileprivate let numbers: [Int]
        fileprivate let token = UUID().uuidString
        var prompt: String {
            if case .independent = strategy { return TreasureIndependent.discoveryPrompt }
            return """

            另加唯一字段 share。摘要按原规则保留普通话题，仅对分享部分简述经历，排除作品正文和谜底，不把作品情节或虚构内容当作用户事实。无分享或不确定时必须返回 null。
            只接受用户明确分享、已讲完且适合收藏的完整作品，不猜原创。判断风险、拒绝、撤回和使用限制。
            若有风险、拒绝、撤回、禁止收藏、混合轮或不能用整轮精确映射则返回 null。
            非空时按先后输出数组，每个作品一项，各项不得重用轮号或交叉。仅当摘要实际提到本次分享经历时标记 mentioned=true。严格按以下结构，不增删字段，不返回正文：
            [{"mentioned":true,"token":"\(token)","source":"user","kind":"joke","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"explicitOnly","body":[],"hint":[],"answer":[]}]
            kind 只选 joke/story/riddle/brainTeaser。limit 只选 automatic 或 explicitOnly（仅点名）。
            body 为正文或题面，至少一轮。谜语和脑筋急转弯另需 answer，可选一轮 hint；其他类型两者为空数组。
            三数组依次仅填以下用户轮号，严格递增不重复，不含助手、已知事实或其他轮：\(numbers)。
            shareToken=\(token)
            """
        }
    }

    private func active(_ store: MemoryStore, _ clock: any MMCore.Clock, version: Int64) -> Bool {
        guard current() == state, state.isFeatureEnabled, !state.isRefused, !state.isWithdrawn,
              state.userLimit != .disabled, let actual = try? store.treasureLibraryVersion(),
              clock.now < deadline, !Task.isCancelled, !extraction.isCancelled else { return false }
        if actual == version { return true }
        guard case .independent = strategy else { return false }
        return store.permitsCollectionAdvance(from: version, to: actual)
    }

    func prepare(_ snapshot: MemorySessionSnapshot, store: MemoryStore, clock: any MMCore.Clock,
                 characterLimit: Int = MemoryBatchLimit.standard) -> Prepared? {
        stage = .invalidated
        let stamp = state.versionStamp
        guard active(store, clock, version: stamp.libraryVersion), snapshot.id == session, !snapshot.isSummarized,
              let mode = try? store.session(session)?.mode, mode != "imported",
              Set(snapshot.turns.map(\.id)).count == snapshot.turns.count else { return nil }
        // 权限语句必须完整，不能因裁掉一句“别记了”把作品变成自动重温。
        let available = characterLimit - permissions.reduce(0) { $0 + $1.text.count }
        guard available > 0 else { return nil }
        let input = MemoryTranscript(snapshot.turns, limit: available)
        clippedTurnID = input.clippedID
        if case .inline = strategy {
            guard approved.count <= 12, input.clippedID == nil,
                  input.turns.count == snapshot.turns.count else { return nil }
        }
        if coldStart {
            // 重启没有实时终稿事件，直接绑定本次普通 Final 的不可变快照。
            guard mode == "online", snapshot.endedAt != nil, case .independent = strategy,
                  state.userLimit == .explicitOnly, approved.isEmpty, permissions.isEmpty else { return nil }
            let turns = input.turns.filter {
                !$0.wasInterrupted && !$0.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let fragments = turns.enumerated().map { index, turn in
                TreasureTurnFragment(sessionID: session, turnID: turn.id, turnNumber: index + 1,
                                     userFinalText: turn.userText, recordedAt: turn.endedAt)
            }
            let batch = TreasureCollectionBatch(batchID: stamp.sessionOrBatchID, sessionID: session,
                                                versionStamp: stamp, fragments: fragments)
            guard TreasurePolicyHost.validateBatchInput(batch) else { return nil }
            stage = .skipped
            return Prepared(strategy: strategy, snapshot: snapshot, batch: batch, numbers: [])
        }
        guard let first = approved.first else { return nil }
        var numbers: [Int] = []
        var fragments: [TreasureTurnFragment] = []
        var previous: UInt64 = 0
        var previousIndex = -1
        let positions = Dictionary(uniqueKeysWithValues: snapshot.turns.enumerated().map { ($1.id, $0) })
        for event in approved {
            guard event.sessionID == session, event.generation > previous,
                  event.connection == first.connection, strategy.acceptsInterruption(of: event), !event.exclusive, event.canCollect,
                  case .finished(let text, true) = event.phase,
                  let index = positions[event.turnID],
                  index > previousIndex else { return nil }
            let turn = snapshot.turns[index]
            guard turn.wasInterrupted == event.interrupted, turn.startedAt <= event.time, event.time <= turn.endedAt,
                  text.utf8.elementsEqual(turn.userText.utf8) else { return nil }
            // Validate every event in snapshot order, including blank and over-budget turns.
            previousIndex = index
            previous = event.generation
            guard index < input.turns.count else { continue }
            let visible = input.turns[index].userText
            guard !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            numbers.append(index + 1)
            fragments.append(.init(sessionID: session, turnID: turn.id, turnNumber: numbers.count,
                                   userFinalText: visible, recordedAt: turn.endedAt))
        }
        guard permissions.allSatisfy({ (0...fragments.count).contains($0.after) }) else { return nil }
        let batch = TreasureCollectionBatch(batchID: stamp.sessionOrBatchID, sessionID: session,
                                            versionStamp: stamp, fragments: fragments)
        guard TreasurePolicyHost.validateBatchInput(batch) else { return nil }
        stage = .skipped
        return Prepared(strategy: strategy, snapshot: snapshot, batch: batch, numbers: numbers)
    }

    private struct Reply: Decodable {
        struct Share: Decodable {
            let token, source, risk: String
            let kind: TreasureKind
            let mentioned, complete, refused, withdrawn: Bool
            let limit: RecallPolicy
            let body, hint, answer: [Int]
        }
        let summary: String
        let facts: [ExtractedFact]
        let obsolete: [String]
        let share: [Share]
    }

    // JSONSerialization and JSONDecoder may resolve conflicting keys differently.
    // Every object member contributes one colon outside strings before key folding.
    func uniqueKeys(_ data: Data, object: [String: Any]) -> Bool {
        var quoted = false, escaped = false, afterComma = false, members = 0
        for byte in data {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            // Foundation tolerates trailing commas. Only structural commas count here.
            switch byte {
            case 9, 10, 13, 32: continue
            case 34: quoted = true
            case 58: members += 1
            case 93, 125: if afterComma { return false }
            default: break
            }
            afterComma = byte == 44
        }
        func count(_ value: Any) -> Int {
            if let fields = value as? [String: Any] {
                return fields.values.reduce(fields.count) { $0 + count($1) }
            }
            if let list = value as? [Any] { return list.reduce(0) { $0 + count($1) } }
            return 0
        }
        return members == count(object)
    }

    private func suggestions(_ data: Data) -> [Reply.Share]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.count == 4, uniqueKeys(data, object: object),
              let fields = object["facts"] as? [[String: Any]], fields.allSatisfy({ $0.count == 3 }),
              let items = object["share"] as? [[String: Any]], (1...12).contains(items.count),
              items.allSatisfy({ $0.count == 12 }),
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              (1...200).contains(reply.summary.unicodeScalars.count),
              reply.obsolete.allSatisfy({ !$0.isEmpty }),
              reply.facts.allSatisfy({
                  ["profile", "preference", "relationship", "event", "other"].contains($0.category) &&
                      !$0.key.isEmpty && !$0.content.isEmpty
              }) else { return nil }
        return reply.share
    }

    private func candidate(_ share: Reply.Share, _ input: Prepared) -> TreasureCandidate? {
        guard share.token == input.token, share.source == "user", share.risk == "safe",
              share.complete, !share.refused, !share.withdrawn, share.limit != .disabled,
              !share.body.isEmpty, share.hint.count <= 1,
              share.kind.requiresAnswer ? !share.answer.isEmpty : share.answer.isEmpty && share.hint.isEmpty
        else { return nil }
        let numbers = share.body + share.hint + share.answer
        let selected = zip(input.numbers, input.batch.fragments).filter { numbers.contains($0.0) }
        guard selected.map({ $0.0 }) == numbers else { return nil }
        let lines = selected.map { $0.1.userFinalText }
        let body = lines.prefix(share.body.count).joined()
        var candidate = TreasureCandidate(kind: share.kind, title: String(body.prefix(32)), body: body,
            answer: share.answer.isEmpty ? nil : lines.suffix(share.answer.count).joined(),
            hint: share.hint.isEmpty ? nil : lines[share.body.count],
            sourceTurnIDs: selected.map { $0.1.turnID }, sourceExcerpt: lines.joined(), isExplicitlyUserOriginal: false)
        candidate.requiresWholeTurnHint = true
        return candidate
    }

    /// Only this file can mint a write, after both ordinary commit and K2.
    struct Write {
        let batch: TreasureCollectionBatch
        let draft: TreasureCommitDraft
        let mentioned: Bool
        let valid: @MainActor (Int64) -> Bool
        fileprivate init(batch: TreasureCollectionBatch, draft: TreasureCommitDraft, mentioned: Bool,
                         valid: @escaping @MainActor (Int64) -> Bool) {
            self.batch = batch
            self.draft = draft
            self.mentioned = mentioned
            self.valid = valid
        }
    }

    func consume(_ data: Data, prepared input: Prepared, store: MemoryStore, clock: any MMCore.Clock,
                 provider: any TextLLMProvider, enableLookup: Bool = false, live: @escaping @MainActor @Sendable () -> Bool) async {
        let stamp = state.versionStamp
        let recheck: @MainActor @Sendable (Int64) -> Bool = { [self] version in
            guard live(), let latest = try? store.memorySession(id: session),
                  latest.isSummarized, latest.endedAt == input.snapshot.endedAt,
                  latest.turns == input.snapshot.turns else { return false }
            return latest.summaries.contains { $0.kind == "final" && $0.lastTurn == latest.turns.count } &&
                active(store, clock, version: version)
        }
        let valid: @MainActor @Sendable () -> Bool = { recheck(stamp.libraryVersion) }
        guard valid() else { stage = .invalidated; return }
        let writes: [Write]
        switch strategy {
        case .independent(let threshold):
            guard let score = TreasureIndependent.score(data, unique: uniqueKeys),
                  (0...100).contains(threshold) else { stage = .invalidScore; return }
            guard score >= threshold else { stage = .lowScore; return }
            let ids = input.batch.fragments.map(\.turnID)
            let scope = TreasureDiscovery.Scope(session: session, stamp: stamp, approved: ids)
            let discovery = TreasureDiscovery { .complete($0, $0.approved) }
            guard let selection = discovery.select(.finalCommitted, scope: scope, finals: input.batch,
                deadline: deadline, now: { clock.now }, current: { valid() ? state : nil }) else {
                stage = .invalidated
                return
            }
            var batch = selection.batch
            if !coldStart, let evidence = TreasureIndependent.GuessInput(turns: input.snapshot.turns,
                batch: batch, approved: approved, clipped: clippedTurnID, breaks: Set(permissions.map(\.after))) {
                let reply: Data
                do {
                    reply = try await extraction.request(user: evidence.user, provider: provider, clock: clock,
                        system: TreasureIndependent.guessPrompt, schema: TreasureIndependent.guessSchema,
                        deadline: deadline, valid: valid)
                } catch {
                    stage = valid() ? .extractionFailed : .invalidated
                    return
                }
                guard valid() else { stage = .invalidated; return }
                guard let bound = TreasureIndependent.bindConfirmations(reply, turns: input.snapshot.turns,
                    batch: batch, input: evidence, unique: uniqueKeys) else {
                    stage = .evidenceMismatch
                    #if DEBUG
                    evidenceIssue = "猜谜确认结构、安全或轮次证据不符"
                    #endif
                    return
                }
                batch = bound
            }
            let reader: @MainActor @Sendable () -> TreasureCollectionGuardState = { [state] in
                .init(isFeatureEnabled: valid(), userLimit: state.userLimit, versionStamp: stamp)
            }
            let capabilities = TreasureCapabilities(strategyVersion: stamp.strategyVersion, clock: clock,
                trigger: { _ in .inspect }, extract: { [self] request in
                    await extract(request, provider: provider, clock: clock, valid: valid)
                }, assess: { TreasurePolicyHost.conservativeAssess($0) }, select: { _ in .fresh })
            let result = await TreasurePolicyHost.evaluateCollection(batch: batch,
                guardReader: { await reader() }, capabilities: capabilities)
            guard valid() else { stage = .invalidated; return }
            guard !result.drafts.isEmpty, result.drafts.count == proposalCount else { return }
            writes = result.drafts.map { draft in
                let selected = batch.fragments.filter { draft.candidate.sourceTurnIDs.contains($0.turnID) }
                let source = TreasureCollectionBatch(batchID: batch.batchID, sessionID: session,
                    versionStamp: stamp, fragments: selected)
                return Write(batch: source, draft: draft, mentioned: false, valid: recheck)
            }
        case .inline:
            guard let shares = suggestions(data) else { stage = .rejected; return }
            let scope = TreasureDiscovery.Scope(session: session, stamp: stamp, approved: approved.map(\.turnID))
            var inline: [Write] = []
            var last = 0
            for share in shares {
                guard let candidate = candidate(share, input), let start = share.body.first, start > last,
                      let end = share.answer.last ?? share.body.last else { stage = .rejected; return }
                last = end
                let limit = share.limit
                let discovery = TreasureDiscovery { _ in .complete(scope, candidate.sourceTurnIDs) }
                guard let selection = discovery.select(.finalCommitted, scope: scope, finals: input.batch,
                    deadline: deadline, now: { clock.now }, current: { valid() ? state : nil }) else {
                    stage = .invalidated
                    return
                }
                let guardReader: @MainActor @Sendable () -> TreasureCollectionGuardState = { [state] in
                    .init(isFeatureEnabled: valid(), userLimit: .strictest(state.userLimit, limit), versionStamp: stamp)
                }
                let capabilities = TreasureCapabilities(strategyVersion: stamp.strategyVersion, clock: clock,
                    trigger: { _ in .inline([candidate]) }, extract: { _ in [] },
                    assess: { TreasurePolicyHost.conservativeAssess($0) }, select: { _ in .fresh })
                let result = await TreasurePolicyHost.evaluateCollection(batch: selection.batch,
                    guardReader: { await guardReader() }, capabilities: capabilities)
                guard valid() else { stage = .invalidated; return }
                guard result.extractCallCount == 0, result.drafts.count == 1, let draft = result.drafts.first else {
                    stage = .rejected
                    return
                }
                inline.append(Write(batch: selection.batch, draft: draft, mentioned: share.mentioned, valid: recheck))
            }
            writes = inline
        }
        do {
            let outcome = try store.saveFinalTreasures(writes, at: clock.now)
            matchedDisabled = outcome.disabled
            stage = outcome.created.isEmpty ? .duplicate : .created
            guard enableLookup, case .independent = strategy else { return }
            let version = outcome.version
            for item in outcome.created {
                let end = min(deadline, clock.now.addingTimeInterval(5))
                let validCommit: @MainActor @Sendable () -> Bool = {
                    clock.now < end && (try? store.treasureLibraryVersion()) == version && recheck(version)
                }
                let permitted: @MainActor @Sendable () -> Bool = {
                    validCommit() && store.canDerive(item)
                }
                guard item.sourceSessionID == session, item.assessmentStrategyVersion == stamp.strategyVersion,
                      permitted(), let request = TreasureDerivation(item) else { continue }
                #if DEBUG
                attemptedDerivations += 1
                #endif
                // Each work owns its own request, cutoff and transaction. Failure never
                // reopens the committed original or retries a partially valid reply.
                do {
                    let data = try await extraction.request(
                        user: request.input, provider: provider, clock: clock, system: request.prompt,
                        schema: request.schema, deadline: end, valid: permitted)
                    guard permitted(), String(data: data, encoding: .utf8) != nil,
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          uniqueKeys(data, object: object),
                          let fields = TreasureDerivation.Fields(object, item: item),
                          try store.saveDerived(fields, for: item, valid: validCommit) else { continue }
                    #if DEBUG
                    savedDerivations += 1
                    #endif
                } catch {
                    if Task.isCancelled || extraction.isCancelled { break }
                    continue
                }
            }
        } catch {
            stage = valid() ? .writeFailed : .invalidated
        }
    }
}
