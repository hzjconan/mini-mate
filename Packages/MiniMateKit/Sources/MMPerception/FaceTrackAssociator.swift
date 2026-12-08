import CoreGraphics

public struct FaceTrackAssociator: Sendable {
    private struct Track: Sendable {
        let rect: CGRect
        var missedFrames = 0
    }

    private struct Match {
        let trackID: Int
        let index: Int
        let score: Double
    }

    private let minIoU: Double
    private let maxMissedFrames: Int
    private var tracks: [Int: Track] = [:]
    private var nextID = 1

    public init(minIoU: Double = 0.3, maxMissedFrames: Int = 3) {
        self.minIoU = minIoU.isFinite ? min(1, max(0, minIoU)) : 0.3
        self.maxMissedFrames = max(0, maxMissedFrames)
    }

    /// Returns one ID per input rectangle, in input order.
    public mutating func assign(_ rects: [CGRect]) -> [Int] {
        let validIndices = rects.indices.filter { Self.isValid(rects[$0]) }
        var candidates: [Match] = []
        for (id, track) in tracks {
            for index in validIndices {
                let score = Self.intersectionOverUnion(track.rect, rects[index])
                if score > 0, score >= minIoU {
                    candidates.append(Match(trackID: id, index: index, score: score))
                }
            }
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.trackID != $1.trackID { return $0.trackID < $1.trackID }
            return $0.index < $1.index
        }

        var idsByIndex: [Int: Int] = [:]
        var nextTracks: [Int: Track] = [:]
        for candidate in candidates {
            guard idsByIndex[candidate.index] == nil, nextTracks[candidate.trackID] == nil else { continue }
            idsByIndex[candidate.index] = candidate.trackID
            nextTracks[candidate.trackID] = Track(rect: rects[candidate.index])
        }
        for (id, var track) in tracks where nextTracks[id] == nil && track.missedFrames < maxMissedFrames {
            track.missedFrames += 1
            nextTracks[id] = track
        }

        let ids = rects.enumerated().map { index, rect in
            if let id = idsByIndex[index] { return id }
            let id = nextID
            nextID += 1
            if Self.isValid(rect) {
                nextTracks[id] = Track(rect: rect)
            }
            return id
        }
        tracks = nextTracks
        return ids
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        let width = rect.size.width
        let height = rect.size.height
        let area = width * height
        return width > 0 && height > 0 && area.isFinite && area > 0
            && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
    }

    private static func intersectionOverUnion(_ first: CGRect, _ second: CGRect) -> Double {
        let overlap = first.intersection(second)
        guard !overlap.isEmpty else { return 0 }
        let intersection = overlap.width * overlap.height
        let firstArea = first.width * first.height
        let secondArea = second.width * second.height
        let union = firstArea + (secondArea - intersection)
        if union.isFinite { return intersection / union }
        let largestArea = max(firstArea, secondArea)
        // Normalize before summing so the union does not overflow for large finite areas.
        let shared = intersection / largestArea
        return shared / (firstArea / largestArea + secondArea / largestArea - shared)
    }
}
