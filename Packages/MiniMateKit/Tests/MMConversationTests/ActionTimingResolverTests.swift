import Foundation
import Testing
import MMAudio
import MMCore
@testable import MMConversation

@Suite("ActionTimingResolverTests")
struct ActionTimingResolverTests {

    @Test("词级时间戳精确匹配、词内单调插值、词间标点归后词、末词后多标点尾单调插值")
    func resolveWithWordMarksAndMonotonicity() {
        // 文本: "好的，转个圈吧！！" (共 9 字符)
        // 索引: 0:好 1:的 2:， 3:转 4:个 5:圈 6:吧 7:！ 8:！
        let text = "好的，转个圈吧！！"
        let marks: [AudioTimeMark] = [
            AudioTimeMark(text: "好的", offsetSeconds: 0.10, charOffset: 0),
            AudioTimeMark(text: "转个圈", offsetSeconds: 0.50, charOffset: 3),
            AudioTimeMark(text: "吧", offsetSeconds: 1.10, charOffset: 6),
        ]
        let total: TimeInterval = 1.40

        // 词首精确等于 mark.offsetSeconds
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 0, sentenceText: text, marks: marks, totalDuration: total) - 0.10) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 3, sentenceText: text, marks: marks, totalDuration: total) - 0.50) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 6, sentenceText: text, marks: marks, totalDuration: total) - 1.10) < 1e-9)

        // 词内线性插值: "好的" (start=0, end=2, t0=0.10, nextT=0.50) -> k=1 得 0.30
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 1, sentenceText: text, marks: marks, totalDuration: total) - 0.30) < 1e-9)
        // "转个圈" (start=3, end=6, t0=0.50, nextT=1.10) -> k=4 得 0.70, k=5 得 0.90
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 4, sentenceText: text, marks: marks, totalDuration: total) - 0.70) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 5, sentenceText: text, marks: marks, totalDuration: total) - 0.90) < 1e-9)

        // 词间逗号 k=2 归下一发声词起点 0.50
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 2, sentenceText: text, marks: marks, totalDuration: total) - 0.50) < 1e-9)

        // 末词后多标点尾单调插值: start=6, span=max(1, 9-6)=3, t0=1.10, endTime=1.40 -> k=7: 1.20, k=8: 1.30, k=9: 1.40
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 7, sentenceText: text, marks: marks, totalDuration: total) - 1.20) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 8, sentenceText: text, marks: marks, totalDuration: total) - 1.30) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 9, sentenceText: text, marks: marks, totalDuration: total) - 1.40) < 1e-9)

        // 全句遍历严格单调 t(k) <= t(k + 1) 且 t(text.count) == totalDuration
        var prev: TimeInterval = -1
        for k in 0...text.count {
            let t = ActionTimingResolver.resolveOffsetSeconds(forCharOffset: k, sentenceText: text, marks: marks, totalDuration: total)
            #expect(t.isFinite && t >= 0 && t <= total)
            #expect(t >= prev)
            prev = t
        }
        #expect(abs(prev - total) < 1e-9)
    }

    @Test("首词前标点对齐首词起点")
    func resolveLeadingPunctuationBeforeFirstMark() {
        let text = "“你好”"
        let marks = [AudioTimeMark(text: "你好", offsetSeconds: 0.15, charOffset: 1)]
        let t0 = ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 0, sentenceText: text, marks: marks, totalDuration: 0.80)
        #expect(abs(t0 - 0.15) < 1e-9)
    }

    @Test("无时间戳或缺失 charOffset 时按字数比例回退")
    func resolveFallbackToCharacterRatio() {
        let text = "你好世界" // 4 chars
        let total: TimeInterval = 2.0

        // 空 marks
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 0, sentenceText: text, marks: [], totalDuration: total) == 0.0)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 2, sentenceText: text, marks: [], totalDuration: total) - 1.0) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 4, sentenceText: text, marks: [], totalDuration: total) - 2.0) < 1e-9)

        // 全部 mark 缺失 charOffset 时回退字数比例
        let dirtyMarks = [
            AudioTimeMark(text: "你好", offsetSeconds: 0.2, charOffset: nil),
            AudioTimeMark(text: "世界", offsetSeconds: 1.2, charOffset: nil),
        ]
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 1, sentenceText: text, marks: dirtyMarks, totalDuration: total) - 0.5) < 1e-9)
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 3, sentenceText: text, marks: dirtyMarks, totalDuration: total) - 1.5) < 1e-9)
    }

    @Test("边界与异常反例：空句、负/越界 charOffset、非法 totalDuration、乱序/重叠 marks")
    func resolveBoundaryAndDirtyInputs() {
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 0, sentenceText: "", marks: [], totalDuration: 1.0) == 0.0)
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 5, sentenceText: "", marks: [], totalDuration: 1.0) == 0.0)

        let text = "测试文本"
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: -10, sentenceText: text, marks: [], totalDuration: 2.0) == 0.0)
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 99, sentenceText: text, marks: [], totalDuration: 2.0) == 2.0)
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 2, sentenceText: text, marks: [], totalDuration: 0.0) == 0.0)
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 2, sentenceText: text, marks: [], totalDuration: -1.0) == 0.0)
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 2, sentenceText: text, marks: [], totalDuration: .nan) == 0.0)
        #expect(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 2, sentenceText: text, marks: [], totalDuration: .infinity) == 0.0)

        // 乱序 + 同 charOffset 重复 + 重叠 marks 仍保证有限且单调不越界
        let messyMarks = [
            AudioTimeMark(text: "文本", offsetSeconds: 0.9, charOffset: 2),
            AudioTimeMark(text: "测试", offsetSeconds: 0.3, charOffset: 0),
            AudioTimeMark(text: "测试重", offsetSeconds: 0.7, charOffset: 0),
            AudioTimeMark(text: "脏", offsetSeconds: 0.5, charOffset: nil),
        ]
        var prev: TimeInterval = -1
        for k in 0...text.count {
            let t = ActionTimingResolver.resolveOffsetSeconds(forCharOffset: k, sentenceText: text, marks: messyMarks, totalDuration: 1.2)
            #expect(t.isFinite && t >= 0 && t <= 1.2)
            #expect(t >= prev)
            prev = t
        }
        // 同 charOffset 保留先到者（offsetSeconds == 0.3）
        #expect(abs(ActionTimingResolver.resolveOffsetSeconds(forCharOffset: 0, sentenceText: text, marks: messyMarks, totalDuration: 1.2) - 0.3) < 1e-9)
    }

    @Test("SentenceActionSchedule 动态校准、去重与 drainRemainingActions")
    func sentenceActionScheduleDynamicCalibrationAndDedup() {
        // 句长 8 字，初估 1.6 s（0.2 s/字）
        let text = "我给你转个圈再挥手"
        let actions = [
            SentenceAction(action: .nod, charOffset: 0),
            SentenceAction(action: .spin, charOffset: 3),
            SentenceAction(action: .wave, charOffset: 7),
        ]
        var schedule = SentenceActionSchedule(
            sentenceText: text,
            actions: actions,
            playbackStartedAt: 10.0,
            estimatedDuration: 1.8
        )
        #expect(schedule.hasPendingActions)
        #expect(abs(schedule.effectiveDuration - 1.8) < 1e-9)

        // 开播瞬间弹出 charOffset == 0 的 .nod
        let atStart = schedule.popDueActions(at: 10.0)
        #expect(atStart == [.nod])
        // 再次调用不重复
        #expect(schedule.popDueActions(at: 10.0).isEmpty)

        // 晚到精确时间戳把 charOffset=3 校准为 0.45 s，charOffset=7 校准为 1.35 s，精确总长 1.50 s
        schedule.update(
            marks: [
                AudioTimeMark(text: "我给你", offsetSeconds: 0.05, charOffset: 0),
                AudioTimeMark(text: "转个圈", offsetSeconds: 0.45, charOffset: 3),
                AudioTimeMark(text: "再", offsetSeconds: 1.05, charOffset: 6),
                AudioTimeMark(text: "挥手", offsetSeconds: 1.35, charOffset: 7),
            ],
            enqueuedDuration: 1.50,
            isComplete: true
        )
        #expect(abs(schedule.effectiveDuration - 1.50) < 1e-9)

        // 在 t = 10.40 尚未到 .spin（还差 0.05 s）
        #expect(schedule.popDueActions(at: 10.40).isEmpty)
        let delay = schedule.nextWakeDelay(at: 10.40)
        #expect(delay != nil && abs(delay! - 0.05) < 1e-9)

        // 在 t = 10.45 弹出 .spin（绝不重复弹出 .nod）
        #expect(schedule.popDueActions(at: 10.45) == [.spin])
        #expect(schedule.popDueActions(at: 10.50).isEmpty)

        // 句播完 drain 仅返回未发的 .wave，再次 drain 为空
        #expect(schedule.drainRemainingActions() == [.wave])
        #expect(!schedule.hasPendingActions)
        #expect(schedule.nextWakeDelay(at: 11.0) == nil)
        #expect(schedule.drainRemainingActions().isEmpty)
    }

    @Test("SentenceActionSchedule 晚到 marks 将动作重排到已过时刻时立即补发且不重发")
    func sentenceActionScheduleLateMarksPastTargetImmediatePopWithoutDuplicate() {
        let text = "我来转个圈啦"
        let actions = [
            SentenceAction(action: .spin, charOffset: 2),
            SentenceAction(action: .wave, charOffset: 5),
        ]
        var schedule = SentenceActionSchedule(
            sentenceText: text,
            actions: actions,
            playbackStartedAt: 20.0,
            estimatedDuration: 2.4 // 初估 charOffset=2 -> 0.80 s, charOffset=5 -> 2.00 s
        )
        #expect(schedule.popDueActions(at: 20.50).isEmpty)

        // 在 elapsed = 0.50 s 时晚到 marks 把 .spin 校准到 0.30 s（已过），.wave 校准到 0.90 s（未到）
        schedule.update(
            marks: [
                AudioTimeMark(text: "我来", offsetSeconds: 0.05, charOffset: 0),
                AudioTimeMark(text: "转个圈", offsetSeconds: 0.30, charOffset: 2),
                AudioTimeMark(text: "啦", offsetSeconds: 0.90, charOffset: 5),
            ],
            enqueuedDuration: 1.10,
            isComplete: true
        )

        // 立刻补发已过的 .spin，且不误发未到的 .wave
        #expect(schedule.popDueActions(at: 20.50) == [.spin])
        // 再次调用或推进到 0.80 s 不重复发射 .spin
        #expect(schedule.popDueActions(at: 20.50).isEmpty)
        #expect(schedule.popDueActions(at: 20.80).isEmpty)
        // 到 0.90 s 仅发射 .wave
        #expect(schedule.popDueActions(at: 20.90) == [.wave])
        #expect(schedule.drainRemainingActions().isEmpty)
    }
}
