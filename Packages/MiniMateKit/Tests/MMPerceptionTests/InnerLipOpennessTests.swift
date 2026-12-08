import CoreGraphics
import MMPerception
import Testing

struct InnerLipOpennessTests {
    private func contour(gap: Double) -> [CGPoint] {
        [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 2, y: gap / 2),
            CGPoint(x: 4, y: 0),
            CGPoint(x: 2, y: -gap / 2),
        ]
    }

    @Test(arguments: [0.0, 1.0, 2.0, 3.0])
    func normalizesAndClampsMidlineGap(_ gap: Double) throws {
        let openness = try #require(InnerLipOpenness.compute(innerLips: contour(gap: gap)))
        #expect(abs(openness - Float(min(gap / 2, 1))) <= 1e-6)
    }

    @Test func reversalTranslationScaleAndClosurePreserveOpenness() throws {
        let original = contour(gap: 1)
        let transformed = original.reversed().map { CGPoint(x: $0.x * 3 + 10, y: 5 - $0.y * 3) }
        let closure = try #require(transformed.first)
        let openness = try #require(InnerLipOpenness.compute(innerLips: transformed + [closure]))
        #expect(abs(openness - 0.5) <= 1e-6)
    }

    @Test func samplesTheCenterlineRatherThanTheMaximumGapAwayFromCenter() throws {
        let points = [
            CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 4, y: 0),
            CGPoint(x: 3, y: -1),
        ]
        let openness = try #require(InnerLipOpenness.compute(innerLips: points))
        #expect(abs(openness - (2.0 / 3.0)) <= 1e-6)
    }

    @Test func invalidContoursHaveNoOpenness() {
        #expect(InnerLipOpenness.compute(innerLips: Array(contour(gap: 1).prefix(3))) == nil)
        #expect(InnerLipOpenness.compute(innerLips: contour(gap: 1).map { CGPoint(x: 0, y: $0.y) }) == nil)
        #expect(InnerLipOpenness.compute(innerLips: contour(gap: 1) + [CGPoint(x: CGFloat.nan, y: 0)]) == nil)
    }
}
