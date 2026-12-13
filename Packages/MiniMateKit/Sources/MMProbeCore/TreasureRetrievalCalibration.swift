import Foundation

enum Calibration {
  static func key(_ r: RetrievalRoute, _ i: RetrievalIntent) -> String {
    r.base.rawValue + "-" + i.rawValue
  }
  static func choose(_ records: [ObservationR9], weighted: Bool) -> RetrievalParameters {
    let rows = records.filter {
      ![RetrievalGroup.unavailable, .inappropriate].contains($0.answer.group)
    }
    var best = [Int]()
    var winner = RetrievalParameters()
    func limit(_ group: RetrievalGroup, _ minimum: Int, _ base: Int = 30) -> Int {
      (rows.filter { $0.answer.group == group }.count * minimum + base - 1) / base
    }
    let outside = rows.filter { $0.answer.group == .outside }.count / 30
    let ambiguous = limit(.ambiguous, 9, 10)
    let named = limit(.named, 29)
    let paraphrase = limit(.paraphrase, 24)
    let context = limit(.context, 24)
    for w in (weighted ? [0.75, 0.5, 0.25] : [0.5]) {
      let lists = rows.map {
        weighted ? RetrievalIndex.weight($0.decision.raw, w) : $0.decision.raw
      }
      for step in (0...20).reversed() {
        let t = Double(step) / 20
        // Only the first three survivors can affect the calibration objective.
        let shortlist = lists.map { Array($0.lazy.filter { $0.evidence >= t }.prefix(3)) }
        for gap in [0.0, 0.02, 0.05, 0.1] {
          let p = RetrievalParameters(t: t, g: gap, w: w)
          var gate = Gate()
          for (i, row) in rows.enumerated() where row.us != nil && row.us! <= 1_000_000 {
            let d = RetrievalDecision(shortlist[i], row.query, p)
            let a = row.answer
            switch a.group {
            case .named: if d.accepted.first?.id == a.target { gate.named += 1 }
            case .paraphrase:
              if d.accepted.contains(where: { $0.id == a.target }) { gate.paraphrase += 1 }
            case .context:
              if d.accepted.contains(where: { $0.id == a.target }) { gate.context += 1 }
            case .outside: if d.operation != .empty { gate.outside += 1 }
            case .ambiguous:
              if d.clarifies(a.pair) {
                gate.ambiguous += 1
              }
            default: break
            }
          }
          let miss =
            max(0, named - gate.named) + max(0, paraphrase - gate.paraphrase)
            + max(0, context - gate.context)
          let objective = [
            max(0, gate.outside - outside), max(0, ambiguous - gate.ambiguous), miss,
            -gate.named - gate.paraphrase - gate.context, -step, Int(gap * 100), -Int(w * 100),
          ]
          if best.isEmpty || objective.lexicographicallyPrecedes(best) {
            best = objective
            winner = p
          }
        }
      }
    }
    return winner
  }
}
