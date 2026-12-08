import CoreGraphics
import MMPerception
import Testing

struct FaceTrackAssociatorTests {
    private func box(_ x: Double, _ y: Double = 0) -> CGRect {
        CGRect(x: x, y: y, width: 3, height: 3)
    }

    @Test func preservesIDsAcrossReorderingAndCrossingPaths() {
        var tracks = FaceTrackAssociator()
        #expect(tracks.assign([]) == [])
        #expect(tracks.assign([box(0, 0), box(6, 3)]) == [1, 2])
        #expect(tracks.assign([box(5, 3), box(1, 0)]) == [2, 1])
        #expect(tracks.assign([box(2, 0), box(4, 3)]) == [1, 2])
        #expect(tracks.assign([box(3, 3), box(3, 0)]) == [2, 1])
        #expect(tracks.assign([box(4, 0), box(2, 3)]) == [1, 2])
    }

    @Test func missingTrackExpiresOnlyAfterLimit() {
        var tracks = FaceTrackAssociator()
        #expect(tracks.assign([box(0)]) == [1])
        for _ in 0..<3 { #expect(tracks.assign([]) == []) }
        #expect(tracks.assign([box(0)]) == [1])
        for _ in 0..<4 { #expect(tracks.assign([]) == []) }
        #expect(tracks.assign([box(0)]) == [2])
    }

    @Test func resolvesEqualScoresInTrackAndInputOrderWithoutReusingIDs() {
        var tracks = FaceTrackAssociator()
        #expect(tracks.assign([box(0), box(0)]) == [1, 2])
        #expect(tracks.assign([box(0), box(0), box(0)]) == [1, 2, 3])
        #expect(tracks.assign([box(0)]) == [1])
        var competition = FaceTrackAssociator()
        #expect(competition.assign([box(0)]) == [1])
        #expect(competition.assign([box(-1), box(1)]) == [1, 2])
    }

    @Test func thresholdIsInclusiveAndZeroIntersectionIsNeverAMatch() {
        var tracks = FaceTrackAssociator(minIoU: 0.5)
        #expect(tracks.assign([box(0)]) == [1])
        #expect(tracks.assign([box(1)]) == [1])  // (2×3) / (4×3) = 0.5
        var disjoint = FaceTrackAssociator(minIoU: 0, maxMissedFrames: 0)
        #expect(disjoint.assign([box(0)]) == [1])
        #expect(disjoint.assign([box(3)]) == [2])
    }

    @Test func invalidRectanglesConsumeOnlyTransientIDs() {
        var tracks = FaceTrackAssociator()
        #expect(tracks.assign([.zero, box(0), .null]) == [1, 2, 3])
        #expect(tracks.assign([.zero, box(0), .infinite]) == [4, 2, 5])
        #expect(tracks.assign([CGRect(x: 0, y: 0, width: -3, height: 3), box(0)]) == [6, 2])
    }
}
