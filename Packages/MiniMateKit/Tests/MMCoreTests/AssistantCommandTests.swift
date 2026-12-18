import Foundation
import Testing
@testable import MMCore

@Suite("011 AssistantCommand 枚举回归")
struct AssistantCommandTests {
    @Test("rawValue 与 CaseIterable 覆盖 005、011 与 014 全部指令且满足 24 字符标签上限")
    func rawValuesAndCaseIterable() throws {
        #expect(AssistantCommand.allCases == [
            .photo,
            .photoReady,
            .photoCancel,
            .sing,
            .singAgain,
            .treasure, .treasureMention, .treasureReplay, .treasureFollow, .treasureShelf,
            .quizRiddle, .quizBrain, .quizMyRiddle, .quizMyBrain, .quizGuess, .quizHint, .quizReveal, .quizGiveUp, .quizNext, .quizRepeat, .quizRetry, .quizExit,
        ])
        #expect(AssistantCommand.photo.rawValue == "photo")
        #expect(AssistantCommand.photoReady.rawValue == "photoReady")
        #expect(AssistantCommand.photoCancel.rawValue == "photoCancel")
        #expect(AssistantCommand.sing.rawValue == "sing")
        #expect(AssistantCommand.singAgain.rawValue == "singAgain")
        #expect(AssistantCommand.treasure.rawValue == "treasure")
        #expect("<cmd:\(AssistantCommand.treasure.rawValue)>".count == 14)

        for command in AssistantCommand.allCases {
            let encoded = try JSONEncoder().encode(command)
            let decoded = try JSONDecoder().decode(AssistantCommand.self, from: encoded)
            #expect(decoded == command)
            let tag = "<cmd:\(command.rawValue)>"
            #expect(tag.count <= 24)
        }
    }
}
