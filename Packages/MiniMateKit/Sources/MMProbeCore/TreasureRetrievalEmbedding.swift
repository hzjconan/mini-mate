import Accelerate
import Foundation
import NaturalLanguage

protocol RetrievalEmbedding {
  var dimension: Int { get }
  var revision: Int { get }
  func vector(_ text: String) -> [Double]?
}
private struct Chinese: RetrievalEmbedding {
  let model: NLEmbedding
  var dimension: Int { model.dimension }
  var revision: Int { model.revision }
  func vector(_ text: String) -> [Double]? { autoreleasepool { model.vector(for: text) } }
}
struct EmbeddingLoader {
  var model: (any RetrievalEmbedding)?
  var attempts = [Int]()
  static func load(revisions: () -> [Int], fetch: (Int?) -> (any RetrievalEmbedding)?) -> Self {
    var result = Self()
    for _ in 0..<2 {
      result.attempts.append(0)
      if let e = fetch(nil) {
        result.model = e
        return result
      }
    }
    for r in revisions().sorted(by: >) {
      result.attempts.append(r)
      if let e = fetch(r) {
        result.model = e
        break
      }
    }
    return result
  }
  static func system() -> Self {
    load(revisions: {
      Array(NLEmbedding.supportedSentenceEmbeddingRevisions(for: .simplifiedChinese))
    }) { r in
      if let r {
        return NLEmbedding.sentenceEmbedding(for: .simplifiedChinese, revision: r).map(Chinese.init)
      }
      return NLEmbedding.sentenceEmbedding(for: .simplifiedChinese).map(Chinese.init)
    }
  }
}

extension RetrievalEmbedding {
  func unit(_ text: String) throws -> Data {
    guard let values = vector(text), values.count == dimension, dimension > 0 else {
      throw RetrievalError.vector
    }
    let length = sqrt(values.reduce(0) { $0 + $1 * $1 })
    guard length.isFinite, length > 0 else { throw RetrievalError.vector }
    return values.map { Float($0 / length) }.withUnsafeBytes { Data($0) }
  }
}
extension Data {
  func cosine(_ other: Data) -> Double {
    withUnsafeBytes { left in
      other.withUnsafeBytes { right in
        var value: Float = 0
        vDSP_dotpr(
          left.bindMemory(to: Float.self).baseAddress!, 1,
          right.bindMemory(to: Float.self).baseAddress!, 1, &value, vDSP_Length(count / 4))
        return Swift.min(1, Double(value))
      }
    }
  }
}

// Shared only by initial builds and rebuilds in one round. Each round starts
// with its own empty dictionary. Query and incremental APIs have no access.
struct DocumentVectors {
  private(set) var fields = [String: Data]()
  init(_ documents: [RetrievalDocument], _ model: any RetrievalEmbedding) throws {
    for d in documents {
      for text in [d.body, d.mechanism, d.scene] where !text.isEmpty && fields[text] == nil {
        fields[text] = try model.unit(text)
      }
    }
  }
}
