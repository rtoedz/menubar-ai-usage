import Foundation

/// USD per token.
struct ModelPrice: Codable, Sendable {
    let input: Double
    let output: Double
    let cacheRead: Double?
    let cacheWrite: Double?

    /// `input` is uncached input for both providers (Codex input is reduced by
    /// its cached part when indexed); reasoning/thinking is part of `output`.
    func cost(_ c: TokenCounts) -> Double {
        let fresh: Double = Double(c.input) * input
        let out: Double = Double(c.output) * output
        let read: Double = Double(c.cacheRead) * (cacheRead ?? input)
        let write: Double = Double(c.cacheCreate) * (cacheWrite ?? input)
        return fresh + out + read + write
    }
}

/// API list prices, used to show what local usage would have cost on the
/// pay-per-token API. Source: LiteLLM's public price list (the one `ccusage`
/// uses), refreshed once a day and cached. Only the price file is downloaded;
/// nothing about the user is sent. A small built-in table covers first launch
/// and offline use.
@MainActor
final class PricingStore: ObservableObject {
    static let sourceURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    private static let refreshInterval: TimeInterval = 24 * 3600

    @Published private(set) var prices: [String: ModelPrice]
    @Published private(set) var updatedAt: Date?

    private struct CacheFile: Codable {
        let fetchedAt: Date
        let prices: [String: ModelPrice]
    }

    private let cacheURL: URL?
    private var fetching = false

    init(persistent: Bool) {
        prices = Self.builtIn
        cacheURL = persistent ? Paths.file("pricing.json") : nil
        if let cacheURL, let data = try? Data(contentsOf: cacheURL),
           let file = try? JSONDecoder().decode(CacheFile.self, from: data) {
            prices = Self.builtIn.merging(file.prices) { $1 }
            updatedAt = file.fetchedAt
        }
    }

    func refreshIfNeeded() {
        guard cacheURL != nil, !fetching else { return }
        if let updatedAt, Date().timeIntervalSince(updatedAt) < Self.refreshInterval { return }
        fetching = true
        Task {
            defer { fetching = false }
            var request = URLRequest(url: Self.sourceURL)
            request.timeoutInterval = 60
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let parsed = await Task.detached(priority: .utility) { Self.parse(data) }.value
            guard !parsed.isEmpty else { return }
            let now = Date()
            prices = Self.builtIn.merging(parsed) { $1 }
            updatedAt = now
            if let cacheURL, let out = try? JSONEncoder().encode(CacheFile(fetchedAt: now, prices: parsed)) {
                try? out.write(to: cacheURL, options: .atomic)
            }
        }
    }

    /// Keeps only first-party Anthropic and OpenAI entries.
    nonisolated private static func parse(_ data: Data) -> [String: ModelPrice] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: ModelPrice] = [:]
        for (key, value) in obj {
            guard !key.contains("/"),
                  let v = value as? [String: Any],
                  let provider = v["litellm_provider"] as? String, provider == "anthropic" || provider == "openai",
                  let input = (v["input_cost_per_token"] as? NSNumber)?.doubleValue,
                  let output = (v["output_cost_per_token"] as? NSNumber)?.doubleValue
            else { continue }
            out[key] = ModelPrice(
                input: input, output: output,
                cacheRead: (v["cache_read_input_token_cost"] as? NSNumber)?.doubleValue,
                cacheWrite: (v["cache_creation_input_token_cost"] as? NSNumber)?.doubleValue)
        }
        return out
    }

    /// Exact id, then without a trailing date ("claude-haiku-4-5-20251001").
    /// No fuzzy matching: pricing "gpt-x-mini" as "gpt-x" would overstate it.
    func price(for model: String) -> ModelPrice? {
        if let p = prices[model] { return p }
        var parts = model.split(separator: "-").map(String.init)
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) {
            parts.removeLast()
            return prices[parts.joined(separator: "-")]
        }
        return nil
    }

    /// Generated from the LiteLLM list on 2026-12-09.
    static let builtIn: [String: ModelPrice] = [
        "claude-opus-5-5": ModelPrice(input: 4e-06, output: 2e-05, cacheRead: 2e-07, cacheWrite: 5e-06),
        "claude-opus-5": ModelPrice(input: 5e-06, output: 2.5e-05, cacheRead: 5e-07, cacheWrite: 6.25e-06),
        "claude-sonnet-5-5": ModelPrice(input: 2e-06, output: 1e-05, cacheRead: 1e-07, cacheWrite: 2.5e-06),
        "claude-sonnet-5": ModelPrice(input: 2e-06, output: 1e-05, cacheRead: 2e-07, cacheWrite: 2.5e-06),
        "claude-haiku-4-5": ModelPrice(input: 1e-06, output: 5e-06, cacheRead: 1e-07, cacheWrite: 1.25e-06),
        "gpt-6.2-sol": ModelPrice(input: 2e-06, output: 1e-05, cacheRead: 1e-07, cacheWrite: 2.5e-06),
        "gpt-6.2-astra": ModelPrice(input: 8e-06, output: 4e-05, cacheRead: 4e-07, cacheWrite: 1e-05),
        "gpt-6.1-sol": ModelPrice(input: 2e-06, output: 1e-05, cacheRead: 1e-07, cacheWrite: 2.5e-06),
        "gpt-6.1-terra": ModelPrice(input: 1e-06, output: 5e-06, cacheRead: 5e-08, cacheWrite: 1.25e-06),
        "gpt-6-sol": ModelPrice(input: 2e-06, output: 1e-05, cacheRead: 2e-07, cacheWrite: 2.5e-06),
        "gpt-6-astra": ModelPrice(input: 1e-05, output: 5e-05, cacheRead: 1e-06, cacheWrite: 1.25e-05),
        "gpt-6-luna": ModelPrice(input: 1e-07, output: 5e-07, cacheRead: 1e-08, cacheWrite: 1.25e-07),
    ]
}

/// Monthly list price of a plan, for the "API value vs plan" comparison.
/// Only plans whose price is published; unknown plans show no comparison.
enum PlanPrice {
    static func monthly(_ provider: ProviderID, plan: String?) -> Double? {
        guard let plan = plan?.lowercased() else { return nil }
        switch provider {
        case .claude:
            switch plan {
            case "pro": return 20
            case "max 5x": return 100
            case "max 20x": return 200
            default: return nil
            }
        case .codex:
            switch plan {
            case "plus": return 20
            case "pro 5x": return 100
            case "pro": return 200
            default: return nil
            }
        }
    }
}
