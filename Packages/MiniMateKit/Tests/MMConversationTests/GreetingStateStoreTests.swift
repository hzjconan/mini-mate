import Foundation
import Testing
@testable import MMConversation

@Suite("GreetingStateStore 持久化与隔离")
struct GreetingStateStoreTests {
    private func makeSuiteName() -> String {
        "minimate.greeting.test.\(UUID().uuidString)"
    }

    private func removeSuite(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    @Test("默认状态为未消费且无 lastQuestionID")
    func defaultState() {
        let suite = makeSuiteName()
        defer { removeSuite(suite) }
        let store = UserDefaultsGreetingStateStore(suiteName: suite)
        #expect(store.load() == GreetingStateSnapshot(hasConsumedFirstGreeting: false, lastQuestionID: nil))
    }

    @Test("保存 first 与 lastQuestionID 后同 suite 跨实例可读回")
    func persistsAcrossInstances() {
        let suite = makeSuiteName()
        defer { removeSuite(suite) }
        let first = UserDefaultsGreetingStateStore(suiteName: suite)
        first.saveFirstGreetingConsumed()
        first.saveLastQuestionID("question.today")

        let second = UserDefaultsGreetingStateStore(suiteName: suite)
        #expect(second.load().hasConsumedFirstGreeting)
        #expect(second.load().lastQuestionID == "question.today")
    }

    @Test("reset 清空 first 与 lastQuestionID")
    func resetClearsState() {
        let suite = makeSuiteName()
        defer { removeSuite(suite) }
        let store = UserDefaultsGreetingStateStore(suiteName: suite)
        store.saveFirstGreetingConsumed()
        store.saveLastQuestionID("question.joke")
        store.reset()
        #expect(store.load() == GreetingStateSnapshot())
    }

    @Test("不同独立 suite 互不可见")
    func independentSuitesAreIsolated() {
        let suiteA = makeSuiteName()
        let suiteB = makeSuiteName()
        defer {
            removeSuite(suiteA)
            removeSuite(suiteB)
        }
        let a = UserDefaultsGreetingStateStore(suiteName: suiteA)
        let b = UserDefaultsGreetingStateStore(suiteName: suiteB)
        a.saveFirstGreetingConsumed()
        a.saveLastQuestionID("question.mood")
        #expect(a.load().hasConsumedFirstGreeting)
        #expect(!b.load().hasConsumedFirstGreeting)
        #expect(b.load().lastQuestionID == nil)
    }

    @Test("非法或空 lastQuestionID 不影响 planner 容错选择")
    func invalidLastQuestionIDIsTolerated() {
        let store = InMemoryGreetingStateStore()
        store.saveLastQuestionID("")
        let emptyResult = GreetingPlanner().makeScript(lastQuestionID: store.load().lastQuestionID, selectionIndex: 0)
        #expect(emptyResult.questionID == "question.joke")

        store.saveLastQuestionID("not-a-known-question")
        let unknownResult = GreetingPlanner().makeScript(lastQuestionID: store.load().lastQuestionID, selectionIndex: 0)
        #expect(unknownResult.questionID == "question.joke")
    }

    @Test("InMemory store 默认、写入与 reset 行为一致")
    func inMemoryStore() {
        let store = InMemoryGreetingStateStore()
        #expect(store.load() == GreetingStateSnapshot())
        store.saveFirstGreetingConsumed()
        store.saveLastQuestionID("question.riddle")
        #expect(store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == "question.riddle")
        store.reset()
        #expect(store.load() == GreetingStateSnapshot())
    }
}
