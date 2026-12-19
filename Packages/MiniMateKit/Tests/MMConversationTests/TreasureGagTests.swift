import Foundation
import MMCore
import Testing
@testable import MMConversation

struct TreasureGagTests {
    @Test func gagStreaming() {
        var parser = TagParser()
        #expect(parser.feed("<user:calm><ga") == [.userEmotion(.calm)])
        #expect(parser.feed("g:G01>你好！") == [.text("你好！")])
        #expect(parser.warnings.isEmpty)
    }
}

extension TreasureGagTests {
    @Test func gagCompression() {
        let cue = "超过第二名是接替位置，不是变第一"
        #expect(TreasureGag.validate(cue, kind: .brainTeaser, answer: "第二名，你接替了他的位置。") == cue)
        let fish = "小鱼上课吐泡泡，老师：别在下面冒泡"
        #expect(TreasureGag.validate(fish, kind: .joke, answer: nil) == fish)
    }
}

extension TreasureGagTests {
    @Test func gagNumberAnywhere() {
        for output in ["<gag:G01><user:calm>你好", "<user:calm><gag:G01>你好",
                       "<user:calm>你<gag:G01>好", "<user:calm>你好<gag:G01>"] {
            var parser = TagParser()
            #expect(parser.feed(output) == [.userEmotion(.calm), .text("你好")])
            #expect(parser.gagNumber == 1 && parser.gagFeedback == nil)
        }
        var parser = TagParser()
        #expect(parser.feed("你好。<ga") == [.text("你好。")])
        #expect(parser.gagNumber == nil)
        #expect(parser.feed("g:G50>").isEmpty)
        #expect(parser.gagNumber == 50)
    }

    @Test func gagFeedbackStillRequiresItsPrefix() {
        for output in ["<gagFeedback:disable><user:calm>好", "<user:calm>好<gagFeedback:dislike>",
                       "<user:calm><gagFeedback:disable>好<gag:G01>", "<gag:G01><user:calm><gagFeedback:dislike>好"] {
            var parser = TagParser()
            #expect(parser.feed(output) == [.userEmotion(.calm), .text("好")])
            #expect(parser.gagNumber == nil && parser.gagFeedback == nil)
        }
    }

    @Test func gagTagsMustBeUniqueAndValid() {
        for body in ["<gag:G01><gag:G01>你好", "<gag:G51>你好", "<gag:bad>你好",
                     "<gag:G01>你好<gag:G02>", "<gag:bad>你好<gag:G01>"] {
            var parser = TagParser()
            #expect(parser.feed("<user:calm>" + body) == [.userEmotion(.calm), .text("你好")])
            #expect(parser.gagNumber == nil)
        }
    }

    @Test func gagSample() {
        struct Zero: RandomNumberGenerator {
            mutating func next() -> UInt64 { 1 }
        }
        var rng = Zero()
        let now = Date()
        func item(_ index: Int, used: Date? = nil, policy: RecallPolicy = .automatic) -> TreasureItemSnapshot {
            .init(id: UUID(), revision: 1, kind: .joke, origin: .userShared, isExplicitlyUserOriginal: false,
                  title: "标题", body: "禁止传递的正文", answer: nil, hint: nil, structureKey: "key",
                  createdAt: now, updatedAt: now, lastUsedAt: now, recallPolicy: policy, policyBeforeDisable: nil,
                  sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: "证据", sourceVersion: 1,
                  assessmentStrategyVersion: "current", isUserLiked: false, isCherished: false,
                  sharedReferenceCount: 0, sharedReferenceSessionIDs: [], lastSharedReferenceSessionID: nil,
                  mutualJoyfulInteractionCount: 0, lastInteractionAt: nil, lastChallengeResult: nil,
                  gag: "月亮打卡第\(index)天", lastGagUsedAt: used)
        }
        let valid = (1...55).map { item($0) }
        let blocked = [item(56, used: now.addingTimeInterval(-604799)), item(57, policy: .explicitOnly),
                       item(58, policy: .disabled)]
        #if DEBUG
        let bypass = TreasureGagDeck(items: blocked, strategy: "current", now: now,
                                     cooldownEnabled: false, using: &rng)
        #expect(bypass.entries.map { $0.key.id } == [blocked[0].id])
        let stale = TreasureGagDeck(items: blocked, strategy: "stale", now: now,
                                    cooldownEnabled: false, using: &rng)
        #expect(stale.entries.isEmpty)
        #endif
        let empty = TreasureGagDeck(items: blocked, strategy: "current", now: now, using: &rng)
        #expect(empty.instructions.isEmpty)
        #expect(TreasureGagDeck.rules.contains("把那个笑点变成一句对眼前情景的俏皮回应"))
        #expect(TreasureGagDeck.rules.contains("没有贴切的就照常回答"))
        #expect(TreasureGagDeck.rules.contains("示范表达方式（不是清单内容，不可照搬）"))
        #expect(TreasureGagDeck.rules.contains("它是不是在你阳台上挑新房呀？"))
        let pool = TreasureGagDeck(items: blocked + valid, strategy: "current", now: now, using: &rng)
        #expect(pool.entries.count == 50)
        #expect(Set(pool.entries.map(\.key)).count == 50)
        #expect(pool.entries.allSatisfy { entry in valid.contains(where: { $0.id == entry.key.id }) })
        #expect(!pool.instructions.contains("禁止传递的正文"))
        #expect(pool.instructions.contains("G50 "))
        let sameCue = TreasureGagDeck(items: [item(1), item(1)], strategy: "current", now: now, using: &rng)
        #expect(sameCue.entries.count == 2)
        for (index, entry) in sameCue.entries.enumerated() {
            #expect(sameCue.key(for: index + 1) == entry.key)
        }
        #expect(sameCue.key(for: nil) == nil)
        #expect(sameCue.key(for: 0) == nil)
        #expect(sameCue.key(for: 3) == nil)
        #expect(Set(sameCue.entries.map(\.key)).count == 2)
        let boundary = item(59, used: now.addingTimeInterval(-604800))
        #expect(boundary.availableGag(strategy: "current", at: now) != nil)
        #expect(boundary.availableGag(strategy: "stale", at: now) == nil)
    }
}

extension TreasureGagTests {
    @Test func gagParserReuse() {
        var parser = TagParser()
        _ = parser.feed("<user:calm><gag:G01>好。")
        #expect(parser.gagNumber == 1)
        parser.reset()
        #expect(parser.gagNumber == nil)
        _ = parser.feed("<user:calm><gagFeedback:disable>好。")
        #expect(parser.gagFeedback == .disabled)
        parser.reset()
        _ = parser.feed("<user:calm><gagFeedback:unclear>嗯。")
        #expect(parser.gagFeedback == nil)
        parser.reset()
        _ = parser.feed("<user:calm><gag:G02")
        #expect(parser.finish().isEmpty)
        #expect(parser.gagNumber == nil)
    }
}

#if DEBUG
extension TreasureGagTests {
    @Test func previewConfirmation() throws {
        let preview = ConversationTurnPreview()
        let first = UUID(), next = UUID()
        let initial = try #require(preview.stage(.init(system: "预设", extra: "额外", rules: "", gags: [], dynamic: "问候")))
        initial.confirm()
        let stale = try #require(preview.stage(.init(system: "旧", extra: "", rules: "", gags: [], dynamic: "")))
        preview.begin(first, limit: 2)
        let update = try #require(preview.stage(.init(system: "新", extra: "", rules: "", gags: [], dynamic: "唱歌")))
        update.confirm()
        stale.confirm()
        preview.begin(next, limit: 2)
        #expect(preview.turn(first)?.context?.dynamic == "问候")
        #expect(preview.turn(first)?.unconfirmed == true)
        #expect(preview.turn(next)?.context?.dynamic == "唱歌")
        #expect(preview.turn(next)?.unconfirmed == false)
        let revoked = try #require(preview.stage(.init(system: "撤销", extra: "", rules: "", gags: [], dynamic: "")))
        preview.setActive(false)
        preview.begin(UUID(), limit: 2)
        #expect(preview.isEmpty)
        preview.setActive(true)
        revoked.confirm()
        preview.begin(first, limit: 2)
        #expect(preview.turn(first)?.context == nil)
    }
}
#endif

#if DEBUG
extension TreasureGagTests {
    @Test func previewConfirmationSections() throws {
        let memory = "附加记忆，含 <cmd:treasure> 但不属于固定指令"
        let extra = try #require(TreasureInstructions.appending(to: memory + "\n\n" + SongInstructions.text,
            enabled: true, daily: true, isolated: false, lookupEnabled: true, challengeEnabled: true))
        let parts = TreasureInstructions.previewSections(extra)
        #expect(parts.memory == memory)
        #expect(parts.song == SongInstructions.text)
        #expect([parts.memory, parts.song, parts.treasure].joined(separator: "\n\n") == extra)
        let quiz = TreasureInstructions.previewSections(TreasureInstructions.waitingForGuess)
        #expect(quiz.memory.isEmpty && quiz.song.isEmpty)
        #expect(quiz.treasure == TreasureInstructions.waitingForGuess)
    }
}
#endif

#if DEBUG
extension TreasureGagTests {
    @Test func gagPreviewStreamInvalidation() throws {
        let preview = ConversationTurnPreview()
        let key = TreasureCandidateKey(id: UUID(), revision: 1)
        let context = ConversationTurnPreview.Context(system: "预设", extra: "", rules: "规则",
            gags: [.init(number: "G01", cue: "线索", id: key.id)], dynamic: "")
        preview.stage(context)?.confirm()
        let id = UUID()
        preview.begin(id, limit: 1)
        var parser = TagParser()
        for (chunk, expected) in [("<user:calm><gag:", ConversationTurnPreview.GagMarker.none),
                                   ("G01>你好", .matched(1)), ("。<gag:G01>", .rejected(.conflict))] {
            _ = parser.feed(chunk)
            preview.append(chunk, to: id, gagNumber: parser.gagNumber, key: key, rejection: parser.gagRejection)
            #expect(preview.turn(id)?.gagMarker == expected)
        }
        #expect(preview.turn(id)?.modelOutput == "<user:calm><gag:G01>你好。<gag:G01>")
        #expect(parser.gagNumber == nil && parser.gagRejection == .conflict)
        parser.reset()
        #expect(parser.gagRejection == nil)
        _ = parser.feed("<user:calm><emo:playful>帽子最怕什么？怕被扣上。<ga")
        #expect(parser.gagRejection == nil)
        _ = parser.feed("g:G01>")
        #expect(parser.gagNumber == 1 && parser.gagRejection == nil)
        parser.reset()
        _ = parser.feed("<user:calm><gag:G01><gagFeedback:disable>")
        #expect(parser.gagNumber == nil && parser.gagFeedback == nil && parser.gagRejection == .conflict)
        parser.reset()
        _ = parser.feed("<user:calm><gagFeedback:dislike>")
        #expect(parser.gagRejection == nil && parser.gagFeedback == .explicitOnly)
        preview.setActive(false)
        preview.append("迟到", to: id, gagNumber: 1, key: key)
        preview.setActive(true)
        #expect(preview.turn(id) == nil)
        let next = UUID()
        preview.begin(next, limit: 1)
        preview.append("<user:calm><gag:G01>", to: next, gagNumber: 1, key: nil)
        #expect(preview.turn(next)?.gagMarker == .unresolved(1))
        preview.clear()
        #expect(preview.isEmpty)
    }
}
#endif
