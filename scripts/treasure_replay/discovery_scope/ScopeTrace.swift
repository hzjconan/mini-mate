
// Appended only in a disposable package copy. Never linked into the app.
extension TreasureSharedLibraryTests {
    @Test(arguments: ["normal", "disabled", "clean", "summary", "fact", "both"])
    func discoveryScopeTrace(_ mode: String) async throws {
        let store = try MemoryStore(inMemory: true)
        let marker = "TESTMARKER014"
        let lines = ["一座小城里有一只会飞的邮筒", "它每天只送一张明信片" + marker]
        let withdrawn = mode != "normal" && mode != "disabled"
        let inSummary = mode == "summary" || mode == "both"
        let inFact = mode == "fact" || mode == "both"
        var facts = [["category":"preference", "key":"drink.preference", "content":"合成偏好绿茶"]]
        if inFact {
            facts.append(["category":"event", "key":"session.synthetic", "content":marker])
        }
        let obj: [String: Any] = ["summary":inSummary ? "分享经历" + marker : "分享经历",
                                  "facts":facts, "obsolete":[String]()]
        let synthetic = String(decoding: try JSONSerialization.data(withJSONObject:obj),as:UTF8.self)
        let provider = InlineProvider(envelope: { mode == "normal" ? $0 : synthetic })
        let summaryID = try await run(store, lines, provider: provider, enabled: mode != "disabled") { bridge,id in
            if withdrawn { bridge.restrict(session:id,limit:.disabled) }
        }
        let call = try #require(await provider.calls.first)
        #expect(call.1.contains(marker))
        #expect((call.2 != nil) == (mode == "normal"))
        #expect(try store.treasureSnapshot().items.count == (mode == "normal" ? 1 : 0))
        #expect(try store.treasureEventCount() == (mode == "normal" ? 1 : 0))
        let summary = try #require(store.memorySummaries().first { $0.id == summaryID })
        let session = try #require(try store.memorySession(id:summary.sessionID))
        #expect(session.turns.contains { $0.userText.contains(marker) })
        func verify(summaryHit: Bool, factHit: Bool) throws {
            let facts = try store.memoryFacts()
            let summaries = try store.memorySummaries()
            let context = try SessionContextBuilder().build(personaInstructions:"test",
                facts:facts,summaries:summaries,currentSessionID:nil,moodTrend:nil)
            let archive = try store.exportArchive(now:fixtureDate)
            #expect(summaries.contains { $0.text.contains(marker) } == summaryHit)
            #expect(facts.contains { $0.content.contains(marker) } == factHit)
            #expect((context.extraInstructions?.contains(marker) ?? false) == (summaryHit || factHit))
            #expect(archive.summaries.contains { $0.text.contains(marker) } == summaryHit)
            #expect(archive.facts.contains { $0.content.contains(marker) } == factHit)
            if mode != "normal" {
                #expect(archive.facts.contains { $0.content.contains("绿茶") })
            }
        }
        try verify(summaryHit:inSummary,factHit:inFact)
        try store.deleteSummary(summaryID)
        try verify(summaryHit:false,factHit:inFact)
        if inFact {
            let fact = try #require(store.memoryFacts().first { $0.content.contains(marker) })
            try store.deleteFact(fact.id)
            try verify(summaryHit:false,factHit:false)
        }
        let after = try #require(try store.memorySession(id:summary.sessionID))
        #expect(after.turns.contains { $0.userText.contains(marker) })
    }
}
