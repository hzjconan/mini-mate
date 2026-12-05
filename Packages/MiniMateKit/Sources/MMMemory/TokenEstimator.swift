public struct TokenEstimator: Sendable {
    public init() {}

    public func estimate(_ text: String) -> Int {
        let quarters = text.reduce(into: 0) { count, character in
            let scalars = character.unicodeScalars
            count += scalars.count == 1 && scalars.first?.isASCII == true ? 1 : 4
        }
        return (quarters * 11 + 39) / 40
    }
}
