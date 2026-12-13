import Foundation

enum Frozen {
  static let current = "corpus1-algorithm1-expansion1-shuffle1-scoring2"
  static let version = "corpus1-algorithm1-expansion1-shuffle1"
  static let seed: UInt64 = 14
  static let revision = 1, dimension = 640
  // Frozen 2026-12-12T10:46:43Z from dev calibration 2026-12-12T10:42:38Z 55338468-BFAA-4110-AC08-FC96D387D5F6. Manual E vs original RRF F.
  // 144 route/size/round cells, 0 passed. No holdout tuning.
  static let parameters: [String: RetrievalParameters] = [
    "B-chat": .init(t: 1, g: 0, w: 0.5),
    "B-similar": .init(t: 1, g: 0, w: 0.5),
    "B-specific": .init(t: 0.05, g: 0.02, w: 0.5),
    "C-chat": .init(t: 1, g: 0, w: 0.5),
    "C-similar": .init(t: 1, g: 0, w: 0.5),
    "C-specific": .init(t: 0.75, g: 0.02, w: 0.5),
    "D-chat": .init(t: 1, g: 0, w: 0.5),
    "D-similar": .init(t: 0.95, g: 0, w: 0.5),
    "D-specific": .init(t: 0.95, g: 0, w: 0.5),
    "DIntent-chat": .init(t: 0.85, g: 0.02, w: 0.5),
    "DIntent-similar": .init(t: 1, g: 0, w: 0.5),
    "DIntent-specific": .init(t: 0.95, g: 0, w: 0.5),
    "DMax-chat": .init(t: 1, g: 0, w: 0.5),
    "DMax-similar": .init(t: 1, g: 0, w: 0.5),
    "DMax-specific": .init(t: 0.95, g: 0, w: 0.5),
    "E-chat": .init(t: 0.2, g: 0, w: 0.5),
    "E-similar": .init(t: 0.05, g: 0, w: 0.5),
    "E-specific": .init(t: 0.05, g: 0, w: 0.5),
    "E1-chat": .init(t: 1, g: 0, w: 0.5),
    "E1-similar": .init(t: 1, g: 0, w: 0.5),
    "E1-specific": .init(t: 0.5, g: 0, w: 0.5),
    "E2-chat": .init(t: 1, g: 0, w: 0.5),
    "E2-similar": .init(t: 1, g: 0, w: 0.5),
    "E2-specific": .init(t: 0.5, g: 0, w: 0.5),
    "E3-chat": .init(t: 0.2, g: 0, w: 0.5),
    "E3-similar": .init(t: 1, g: 0, w: 0.5),
    "E3-specific": .init(t: 0.5, g: 0, w: 0.5),
    "F-chat": .init(t: 0.25, g: 0.02, w: 0.5),
    "F-similar": .init(t: 0.05, g: 0.02, w: 0.5),
    "F-specific": .init(t: 0.85, g: 0.05, w: 0.5),
    "FExpand-chat": .init(t: 0.2, g: 0.02, w: 0.5),
    "FExpand-similar": .init(t: 0.05, g: 0.02, w: 0.5),
    "FExpand-specific": .init(t: 0.9, g: 0.05, w: 0.5),
    "FW-chat": .init(t: 0.3, g: 0.02, w: 0.75),
    "FW-similar": .init(t: 1, g: 0, w: 0.75),
    "FW-specific": .init(t: 0.85, g: 0.05, w: 0.75),
    "FWExpand-chat": .init(t: 1, g: 0, w: 0.75),
    "FWExpand-similar": .init(t: 1, g: 0, w: 0.75),
    "FWExpand-specific": .init(t: 0.9, g: 0.05, w: 0.75),
  ]
  static func matches(_ input: UInt64) -> Bool {
    input == seed && version == current
      && RetrievalRoute.allCases.allSatisfy { r in
        RetrievalIntent.allCases.allSatisfy { parameters[Calibration.key(r, $0)] != nil }
      }
  }
}
