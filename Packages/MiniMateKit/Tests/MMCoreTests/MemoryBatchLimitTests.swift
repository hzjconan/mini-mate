import Testing
import MMCore

struct MemoryBatchLimitTests {
    @Test func normalizedRange() {
        #expect(MemoryBatchLimit.standard == 6000)
        #expect(MemoryBatchLimit.normalized(.min) == 500)
        #expect(MemoryBatchLimit.normalized(749) == 500)
        #expect(MemoryBatchLimit.normalized(750) == 1000)
        #expect(MemoryBatchLimit.normalized(6000) == 6000)
        #expect(MemoryBatchLimit.normalized(.max) == 12000)
    }
}
