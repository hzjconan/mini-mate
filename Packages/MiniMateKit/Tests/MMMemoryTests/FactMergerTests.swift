import Foundation
import Testing
@testable import MMMemory

struct FactMergerTests {
    @Test func confirmationReplacementAndObsoletePriority() throws {
        let old = fixtureFact(), source = UUID(), newID = UUID(), now = fixtureDate.addingTimeInterval(1)
        let same = FactMerger().merge(existing: [old], extracted: [ExtractedFact(category:"other",key:" PET ",content:"猫叫团子")], obsolete:[],sourceSessionID:source,now:now)
        #expect(same.facts.count == 1)
        #expect(same.facts[0].id == old.id)
        #expect(same.facts[0].sourceSessionID == old.sourceSessionID)
        #expect(same.facts[0].lastConfirmedAt == now)
        let changed = FactMerger().merge(existing:[old],extracted:[ExtractedFact(category:"unknown",key:"pet",content:"新内容")],obsolete:[],sourceSessionID:source,now:now,makeID:{newID})
        #expect(changed.facts.count == 2)
        #expect(changed.facts.first{$0.id == old.id}?.isObsolete == true)
        #expect(changed.facts.first{$0.id == newID}?.category == "other")
        let obsolete = FactMerger().merge(existing:[old],extracted:[ExtractedFact(category:"event",key:"pet",content:"新")],obsolete:[" PET "],sourceSessionID:source,now:now)
        #expect(obsolete.facts.count == 1 && obsolete.facts[0].isObsolete)
    }
    @Test func duplicatesLastWinsEmptyDiscardAndHistoryDoesNotRevive() {
        let old = fixtureFact(obsolete:true), id = UUID()
        let result = FactMerger().merge(existing:[old],extracted:[ExtractedFact(category:"event",key:"pet",content:"旧"),ExtractedFact(category:"event",key:"pet",content:"猫叫团子"),ExtractedFact(category:"event",key:" ",content:"空"),ExtractedFact(category:"event",key:"empty",content:" ")],obsolete:[],sourceSessionID:UUID(),now:fixtureDate,makeID:{id})
        #expect(result.facts.count == 2)
        #expect(result.facts.first{$0.id == id}?.content == "猫叫团子")
        #expect(result.facts.map(\.id) == result.facts.map(\.id).sorted{$0.uuidString < $1.uuidString})
    }
}
