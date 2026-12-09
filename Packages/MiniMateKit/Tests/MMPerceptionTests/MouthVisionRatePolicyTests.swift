import Foundation
@testable import MMPerception
import Testing

struct MouthVisionRatePolicyTests {
    @Test func thermalStateRatesMatchPhotoProbeBudget() {
        #expect(MouthVisionRatePolicy.rate(for: .nominal) == 12)
        #expect(MouthVisionRatePolicy.rate(for: .fair) == 12)
        #expect(MouthVisionRatePolicy.rate(for: .serious) == 8)
        #expect(MouthVisionRatePolicy.rate(for: .critical) == 0)
    }
}
