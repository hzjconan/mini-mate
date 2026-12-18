import Foundation
import Testing
@testable import MMCore

struct TreasureLookupTests {
    @Test func phase5fVerdict() {
        func parse(_ raw: String) -> TreasureQuizVerdict? {
            TreasureQuizTicket.verdict(Data(raw.utf8))
        }
        for value in [TreasureQuizVerdict.correct, .incorrect, .uncertain] {
            #expect(parse(#"{"result":"\#(value.rawValue)"}"#) == value)
        }
        for raw in ["{}", "correct", #"{"result":"yes"}"#, #"{"result":true}"#,
                    #"{"result":"correct","result":"incorrect"}"#, #"{"result":"correct","extra":"secret"}"#,
                    #"{"result":"correct",}"#] {
            #expect(parse(raw) == nil)
        }
    }

    @Test func phase5eShelfProtocol() {
        func parse(_ raw: String) -> TreasureLookup.Shelf? { TreasureLookup.shelf(Data(raw.utf8)) }
        #expect(parse(#"{"action":"list","kind":"story"}"#) == .list(.story))
        #expect(parse(#"{"action":"play","kind":"joke"}"#) == .play(.joke))
        #expect(parse(#"{"action":"play","kind":null}"#) == .play(nil))
        #expect(parse(#"{"action":"list","kind":null}"#) == .list(nil))
        #expect(parse(#"{"action":"list","kind":"riddle"}"#) == .list(.riddle))
        for bad in ["{}", #"{"action":"play"}"#, #"{"action":"none","kind":null}"#,
                    #"{"action":"list","kind":"other"}"#, #"{"action":"play","kind":7}"#,
                    #"{"action":"list","action":"play","kind":null}"#, #"{"action":"play","kind":null,"id":1}"#] {
            #expect(parse(bad) == nil)
        }
    }

    @Test func phase5dSelectionProtocol() {
        func parse(_ raw: String) -> TreasureLookup.FollowUp? {
            TreasureLookup.followUp(Data(raw.utf8), text: "迷路的那个")
        }
        #expect(parse(#"{"choice":"quote","quote":"迷路"}"#) == .quote("迷路"))
        #expect(parse(#"{"choice":"first","quote":null}"#) == .first)
        #expect(parse(#"{"choice":"second","quote":null}"#) == .second)
        #expect(parse(#"{"choice":"story","quote":null}"#) == .kind(.story))
        #expect(parse(#"{"choice":"joke","quote":null}"#) == .kind(.joke))
        #expect(parse(#"{"choice":"replay","quote":null}"#) == .replay)
        for invalid in [#"{"choice":"none","quote":null}"#, #"{"choice":"quote","quote":"旅行"}"#,
                        #"{"choice":"quote","quote":""}"#, #"{"choice":"second","quote":"迷路"}"#,
                        #"{"choice":"first","choice":"second","quote":null}"#, #"{"choice":"first"}"#,
                        #"{"choice":"third","quote":null}"#, #"{"choice":"first","id":"x","quote":null}"#] {
            #expect(parse(invalid) == nil)
        }
    }

    @Test func phase5cStrictQuery() {
        for bad in ["{}", #"{"query":null}"#, #"{"query":{"kind":null,"subject":null,"time":null}}"#,
                    #"{"query":{"kind":"story","subject":"dog","time":null}}"#,
                    #"{"query":{"kind":"story","subject":null,"time":"now"}}"#,
                    #"{"query":{"kind":"joke","kind":"story","subject":null,"time":null}}"#] {
            #expect(TreasureLookup.query(Data(bad.utf8)) == nil)
        }
        #expect(TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":" 企鹅 ","time":"latest"}}"#.utf8))?.subject == "企鹅")
    }

    @Test func phase5cStrictSubjectOnly() {
        #expect(TreasureLookup.subject(Data(#"{"subject":" 老和尚 "}"#.utf8)) == "老和尚")
        #expect(TreasureLookup.subject(Data(#"{"subject":"一二三四五六七八九十一二三四五六"}"#.utf8)) != nil)
        for bad in ["{}", #"{"subject":null}"#, #"{"subject":" "}"#, #"{"subject":8}"#,
                    #"{"subject":"熊猫1"}"#, #"{"subject":"一二三四五六七八九十一二三四五六七"}"#,
                    #"{"subject":"熊猫","kind":"story"}"#, #"{"kind":"joke","subject":"熊猫"}"#,
                    #"{"subject":"甲","subject":"乙"}"#, #"{"subject":"熊猫",}"#] {
            #expect(TreasureLookup.subject(Data(bad.utf8)) == nil)
        }
    }

    @Test func phase5cIntersect() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0))!
        let yesterday = now.addingTimeInterval(-3600)
        let items: [TreasureLookup.Entry] = [
            .init(kind: .story, subject: "小熊猫", date: now),
            .init(kind: .story, subject: "熊猫", date: yesterday),
            .init(kind: .story, subject: "熊猫", date: yesterday),
            .init(kind: .story, subject: nil, date: now),
            .init(kind: .joke, subject: "熊猫", date: now)]
        func hits(_ time: String, _ subject: String?) -> [Int] {
            TreasureLookup(kind: .story, subject: subject, time: time).matches(items, now: now, calendar: calendar)
        }
        #expect(hits("latest","熊猫") == [1,2])
        #expect(hits("yesterday","熊猫") == [1,2])
        #expect(hits("today",nil) == [0,3])
        #expect(hits("latest","猫").isEmpty)
    }
}
