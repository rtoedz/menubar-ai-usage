import Foundation

// ─── Token model ─────────────────────────────────────────────────────────────

struct TokenCounts: Codable, Sendable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheCreate = 0
    /// Claude `thinking_tokens` / Codex `reasoning_output_tokens` (part of output).
    var thinking = 0
    var requests = 0
    var subagent = 0

    var total: Int { input + output + cacheRead + cacheCreate }

    static func += (l: inout TokenCounts, r: TokenCounts) {
        l.input += r.input; l.output += r.output
        l.cacheRead += r.cacheRead; l.cacheCreate += r.cacheCreate
        l.thinking += r.thinking; l.requests += r.requests; l.subagent += r.subagent
    }

    static func -= (l: inout TokenCounts, r: TokenCounts) {
        l.input -= r.input; l.output -= r.output
        l.cacheRead -= r.cacheRead; l.cacheCreate -= r.cacheCreate
        l.thinking -= r.thinking; l.requests -= r.requests; l.subagent -= r.subagent
    }
}

struct BucketKey: Codable, Hashable, Sendable {
    let t: Int          // start of a 5-minute bucket, epoch seconds
    let model: String
    let project: String
}

struct Bucket: Codable, Sendable {
    let key: BucketKey
    let counts: TokenCounts
}

// ─── Summaries for the UI ────────────────────────────────────────────────────

struct ModelRow: Identifiable {
    let name: String
    let provider: ProviderID
    let counts: TokenCounts
    /// API list-price value; nil when none of its models has a known price.
    let cost: Double?
    var id: String { "\(provider.rawValue):\(name)" }
}

struct ProjectRow: Identifiable {
    let name: String
    let tokens: Int
    var id: String { name }
}

struct ModelsSummary {
    var total = TokenCounts()
    var models: [ModelRow] = []
    /// API list-price value of the priced part.
    var cost = 0.0
    /// Tokens of models with no known price, left out of `cost`.
    var unpricedTokens = 0
    var costByProvider: [ProviderID: Double] = [:]
    var projects: [ProjectRow] = []

    var isEmpty: Bool { total.requests == 0 }

    /// Share of input tokens served from the prompt cache.
    var cacheHitRate: Double? {
        let denom = total.cacheRead + total.cacheCreate + total.input
        return denom > 0 ? Double(total.cacheRead) / Double(denom) : nil
    }

    var thinkingShare: Double? {
        total.output > 0 ? Double(total.thinking) / Double(total.output) : nil
    }

    var subagentShare: Double? {
        total.requests > 0 ? Double(total.subagent) / Double(total.requests) : nil
    }

    static func make(from sources: [(ProviderID, [Bucket])], since start: Date,
                     price: (String) -> ModelPrice? = { _ in nil }) -> ModelsSummary {
        let startT = Int(start.timeIntervalSince1970)
        var summary = ModelsSummary()
        var byModel: [String: (provider: ProviderID, name: String, counts: TokenCounts, cost: Double?)] = [:]
        var byProject: [String: Int] = [:]
        var priceCache: [String: ModelPrice?] = [:]

        for (provider, buckets) in sources {
            for b in buckets where b.key.t + 300 > startT {
                summary.total += b.counts
                let name = ModelNaming.display(b.key.model, provider: provider)
                let key = "\(provider.rawValue):\(name)"
                var entry = byModel[key] ?? (provider, name, TokenCounts(), nil)
                entry.counts += b.counts
                let p: ModelPrice?
                if let cached = priceCache[b.key.model] { p = cached } else {
                    p = price(b.key.model)
                    priceCache[b.key.model] = p
                }
                if let p {
                    let c = p.cost(b.counts)
                    entry.cost = (entry.cost ?? 0) + c
                    summary.cost += c
                    summary.costByProvider[provider, default: 0] += c
                } else {
                    summary.unpricedTokens += b.counts.total
                }
                byModel[key] = entry
                byProject[b.key.project, default: 0] += b.counts.total
            }
        }
        summary.models = byModel.values.map { ModelRow(name: $0.name, provider: $0.provider, counts: $0.counts, cost: $0.cost) }
            .sorted { $0.counts.total > $1.counts.total }
        summary.projects = byProject.map { ProjectRow(name: $0.key, tokens: $0.value) }
            .sorted { $0.tokens > $1.tokens }
        return summary
    }
}

enum ModelNaming {
    /// Claude: "claude-sonnet-5-5" → "Sonnet 5.5", "claude-haiku-4-5-20251001" → "Haiku 4.5";
    /// non-Claude models routed through Claude Code are grouped as "Other".
    /// Codex: shown as-is ("gpt-6.2-sol").
    static func display(_ raw: String, provider: ProviderID) -> String {
        switch provider {
        case .codex:
            return raw.isEmpty ? "Unknown" : raw
        case .claude:
            guard raw.hasPrefix("claude-") else { return "Other" }
            var parts = raw.dropFirst("claude-".count).split(separator: "-").map(String.init)
            if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) { parts.removeLast() }
            let numbers = parts.filter { $0.allSatisfy(\.isNumber) }
            guard let family = parts.first(where: { !$0.allSatisfy(\.isNumber) }) else { return "Other" }
            let version = numbers.joined(separator: ".")
            return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
        }
    }
}

// ─── Incremental JSONL reading ───────────────────────────────────────────────

enum JSONLTail {
    /// Calls `line` for every complete line after `offset` and returns the
    /// offset just past the last complete line. A trailing partial line is left
    /// for the next run. `needle` skips lines that cannot be relevant before any
    /// JSON decoding happens.
    static func read(path: String, from offset: Int, needles: [Data], line: (Data) -> Void) -> Int {
        guard let handle = FileHandle(forReadingAtPath: path) else { return offset }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset))

        var pending = Data()
        var consumed = offset
        while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            pending.append(chunk)
            guard let lastNewline = pending.lastIndex(of: 10) else { continue }
            let complete = pending[pending.startIndex...lastNewline]
            for l in complete.split(separator: 10, omittingEmptySubsequences: true)
            where needles.contains(where: { l.range(of: $0) != nil }) {
                line(Data(l))
            }
            consumed += complete.count
            pending = Data(pending[pending.index(after: lastNewline)...])
        }
        return consumed
    }

    /// `.jsonl` files under `root` modified since `cutoff` and grown past
    /// their recorded offset.
    static func changedFiles(under root: URL, since cutoff: Date, offsets: (String) -> Int) -> [(path: String, size: Int)] {
        var out: [(String, Int)] = []
        guard let e = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in e where url.pathExtension == "jsonl" {
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let mtime = v.contentModificationDate, mtime >= cutoff,
                  let size = v.fileSize else { continue }
            if size != offsets(url.path) { out.append((url.path, size)) }
        }
        return out
    }
}
