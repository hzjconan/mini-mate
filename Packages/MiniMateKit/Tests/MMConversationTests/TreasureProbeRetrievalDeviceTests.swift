#if os(iOS) && !targetEnvironment(simulator)
  import Foundation
  import Testing
  @testable import MMProbeCore

  struct TreasureProbeRetrievalDeviceTests {
    private static var split: TreasureProbeOptions.Split? {
      getenv("MM_R9_DEVICE").flatMap { .init(rawValue: String(cString: $0)) }
    }

    @Test(.enabled(if: Self.split != nil))
    func isolatedPhone() async throws {
      let selected = try #require(Self.split)
      let options = TreasureProbeOptions(
        suite: .retrieval, mode: .local, split: selected, seed: 14, driverID: nil)
      for off in [false, true] {
        let result = await TreasureRetrievalProbe.run(
          options: options, dependencies: .init(forceOff: off))
        let data = Data(result.stdout.utf8)
        Attachment.record(data, named: off ? "r9-off.json" : "r9.json")
        let report = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let batches = try #require(report["batches"] as? [[String: Any]])
        let blocked = try #require(report["blocked"] as? [String])
        #expect(batches.count >= (off ? 8 : 56))
        #expect(batches.allSatisfy { ($0["cases"] as? [Any])?.count == 150 })
        #expect(report["optimization"] as? String == "release")
        #expect(report["frozen"] as? Bool == true)
        let expected: Int32 = blocked.isEmpty ? (report["automatic"] as? Bool == true ? 0 : 1) : 2
        #expect(result.exitCode == expected)
      }
    }
  }
#endif
