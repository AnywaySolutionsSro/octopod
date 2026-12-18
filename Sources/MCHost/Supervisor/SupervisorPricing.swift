import Foundation

/// Token counts of one Messages API response (`usage`).
public struct SupervisorUsage: Codable, Sendable, Equatable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadTokens = 0
    public var cacheCreationTokens = 0

    public init() {}

    static func + (lhs: SupervisorUsage, rhs: SupervisorUsage) -> SupervisorUsage {
        var sum = SupervisorUsage()
        sum.inputTokens = lhs.inputTokens + rhs.inputTokens
        sum.outputTokens = lhs.outputTokens + rhs.outputTokens
        sum.cacheReadTokens = lhs.cacheReadTokens + rhs.cacheReadTokens
        sum.cacheCreationTokens = lhs.cacheCreationTokens + rhs.cacheCreationTokens
        return sum
    }
}

/// Standard global USD per million tokens, including the five-minute cache used by
/// SupervisorAgent. https://claude.com/platform/api (2026-12-16).
struct ModelPrice: Equatable, Sendable {
    let inputPerMTok: Double
    let outputPerMTok: Double
    let cacheReadPerMTok: Double
    var cacheWritePerMTok: Double { inputPerMTok * 1.25 }
    private let variableTier: Bool

    static let sonnet = ModelPrice(inputPerMTok: 2, outputPerMTok: 10, cacheReadPerMTok: 0.10, variableTier: false)
    // Reserve at the higher rate. A byte estimate cannot reliably select a price tier.
    static let haiku = ModelPrice(inputPerMTok: 0.50, outputPerMTok: 2.50, cacheReadPerMTok: 0.05, variableTier: true)
    static let table = ["claude-haiku-5-5": haiku, "claude-sonnet-5-5": sonnet]
    static let fallback = sonnet

    static func of(_ model: String) -> ModelPrice { table[model] ?? fallback }

    func cost(_ usage: SupervisorUsage) -> Double {
        let input = Double(usage.inputTokens)
        let reads = Double(usage.cacheReadTokens)
        let writes = Double(usage.cacheCreationTokens)
        let price = input * inputPerMTok + Double(usage.outputTokens) * outputPerMTok
            + reads * cacheReadPerMTok + writes * cacheWritePerMTok
        let smallHaiku = variableTier && input + reads + writes <= 100_000
        return price / 1_000_000 * (smallHaiku ? 0.2 : 1)
    }

    /// The existing conservative estimate, including a cache write and the entire output allowance.
    func worstCase(requestBytes: Int, maxTokens: Int) -> Double {
        let input = Double(requestBytes / 3 + 1)
        return (input * cacheWritePerMTok + Double(maxTokens) * outputPerMTok) / 1_000_000
    }
}
