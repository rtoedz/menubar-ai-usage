import Foundation

// ─── Shared model ────────────────────────────────────────────────────────────
// Every provider (Claude, Codex) maps its own API shape onto these types, so the
// store, history and UI never need to know which service the numbers came from.

enum ProviderID: String, CaseIterable, Identifiable, Codable {
    case claude, codex

    var id: String { rawValue }

    var name: String {
        switch self {
        case .claude: return "Claude"
        case .codex:  return "Codex"
        }
    }

    /// The local tool whose activity and credentials the app reads.
    var toolName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex:  return "Codex"
        }
    }

    /// Who rate-limits the usage endpoint.
    var vendor: String {
        switch self {
        case .claude: return "Anthropic"
        case .codex:  return "OpenAI"
        }
    }
}

/// One rate-limit window (5-hour, weekly, ...). Kind comes from the window's
/// length, never from the API's field names: Codex's "primary" can be weekly.
struct LimitWindow {
    enum Kind { case short, weekly, other }

    let kind: Kind
    let percent: Double
    let resetsAt: Date?
    let length: TimeInterval
    var severity: String? = nil

    /// False once the window has reset, or when the API reports no window yet.
    var active: Bool { resetsAt.map { $0.timeIntervalSinceNow > 0 } ?? false }

    var range: ClosedRange<Date>? {
        resetsAt.map { $0.addingTimeInterval(-length)...$0 }
    }

    var hours: Int { max(1, Int((length / 3600).rounded())) }

    /// "5-HOUR LIMIT" / "WEEKLY"
    var title: String {
        switch kind {
        case .short:  return "\(hours)-HOUR LIMIT"
        case .weekly: return "WEEKLY"
        case .other:  return length >= 86400 ? "\(hours / 24)-DAY LIMIT" : "\(hours)-HOUR LIMIT"
        }
    }

    /// "5H LIMIT" under the ring gauge.
    var shortTitle: String {
        switch kind {
        case .short:  return "\(hours)H LIMIT"
        case .weekly: return "WEEKLY"
        case .other:  return length >= 86400 ? "\(hours / 24)D LIMIT" : "\(hours)H LIMIT"
        }
    }

    static func kind(forLength seconds: TimeInterval) -> Kind {
        if seconds <= 6 * 3600 { return .short }
        if seconds >= 6 * 86400 && seconds <= 8 * 86400 { return .weekly }
        return .other
    }
}

struct LimitRow: Identifiable {
    let id: String
    let title: String
    let percent: Double
    let resetsAt: Date?
    let active: Bool
    let severity: String?
}

struct CreditsInfo {
    var enabled: Bool
    var spent: String?
    var limit: String?
    var balance: String?
    var limitReached: Bool
}

struct AllowanceInfo {
    var used: Double
    var limit: Double
    var resetsAt: Date?
}

/// A one-line fact about the plan that has no percentage (a locked model,
/// limit resets left, a spend cap).
struct DetailRow: Identifiable {
    enum Tone { case normal, good, warn, bad }

    let id: String
    let icon: String
    let text: String
    var tone: Tone = .normal
}

struct AccountInfo {
    /// Stable id used for the per-account history and cache file names.
    let key: String
    let name: String?
}

struct ProviderSnapshot {
    enum Source { case live, cache, localLog, mock }

    var windows: [LimitWindow]
    var extraRows: [LimitRow] = []
    var credits: CreditsInfo? = nil
    var allowance: AllowanceInfo? = nil
    var details: [DetailRow] = []
    var plan: String? = nil
    var account: AccountInfo? = nil
    var fetchedAt: Date
    var source: Source

    var short: LimitWindow? { windows.first { $0.kind == .short } }
    var weekly: LimitWindow? { windows.first { $0.kind == .weekly } }

    /// The active window closest to its limit: what the menu bar shows.
    var critical: LimitWindow? {
        windows.filter { $0.active && $0.kind != .other }.max { $0.percent < $1.percent }
    }

    /// The window the menu bar shows for `pref`; `nil` means nothing to show yet.
    /// A chosen window that has reset reads as 0% rather than switching to another one.
    func titleWindow(_ pref: TitleWindow) -> (window: LimitWindow, live: Bool)? {
        let chosen: LimitWindow?
        switch pref {
        case .auto:   chosen = nil
        case .short:  chosen = short
        case .weekly: chosen = weekly
        }
        if let chosen { return (chosen, chosen.active) }
        return critical.map { ($0, true) }
    }
}

enum FetchResult {
    /// `cache` is the raw response to persist for the next launch, if any.
    case ok(ProviderSnapshot, cache: Data?)
    /// No credentials. `reason` replaces the default setup text when set.
    case missing(reason: String?)
    /// Credentials exist but are expired or unreadable. `fallback` is shown
    /// with a warning when the provider still has local data.
    case expired(fallback: ProviderSnapshot?)
    case rateLimited(retryAfter: TimeInterval?)
    case failed(String)
}

struct MockData {
    let snapshot: ProviderSnapshot
    let history: [UsageSample]
    let buckets: [Bucket]
}

@MainActor
protocol UsageProvider: AnyObject {
    var id: ProviderID { get }
    func fetch() async -> FetchResult
    /// Rebuilds a snapshot from a response saved by an earlier `.ok(_, cache:)`.
    func decodeCache(_ data: Data, savedAt: Date) -> ProviderSnapshot?
    /// Indexes local transcripts and returns the retained token buckets.
    func indexModels(progress: @escaping @Sendable (Double) -> Void) async -> [Bucket]
    func mock(now: Date) -> MockData
}

enum ModelRange: String, CaseIterable, Identifiable {
    case fiveHour, today, week

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fiveHour: return "5h"
        case .today:    return "Today"
        case .week:     return "Week"
        }
    }
}

enum TitleMode: String, CaseIterable, Identifiable {
    case both, claude, codex, highest

    var id: String { rawValue }

    var label: String {
        switch self {
        case .both:    return "Both"
        case .claude:  return "Claude only"
        case .codex:   return "Codex only"
        case .highest: return "Highest"
        }
    }
}

/// Which limit window a provider's menu bar reading follows.
enum TitleWindow: String, CaseIterable, Identifiable {
    case auto, short, weekly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto:   return "Most Used"
        case .short:  return "5-Hour"
        case .weekly: return "Weekly"
        }
    }
}

/// What sits between the two readings in the "Both" menu bar mode.
enum TitleSeparator: String, CaseIterable, Identifiable {
    case line, dot, none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .line: return "Line  |"
        case .dot:  return "Dot  ·"
        case .none: return "None"
        }
    }
}

/// One day of the weekly window (days start at the weekly reset time).
struct DayUsage: Identifiable {
    let id: Int
    let start: Date
    /// Percentage points of the weekly limit used that day; nil when nothing was recorded.
    let delta: Double?
    let isToday: Bool
    let isFuture: Bool
}

enum Paths {
    static let appFolder = "AIUsageBar"

    /// `AUB_DATA_DIR` points a debug run at a separate folder, so tests never
    /// touch the real history, cache or index.
    static var supportDir: URL? {
        if let dir = Env.value("AUB_DATA_DIR"), !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(appFolder, isDirectory: true)
    }

    /// A file in the support folder, creating the folder when needed.
    static func file(_ name: String) -> URL? {
        guard let dir = supportDir else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    /// Keeps account ids safe to use in file names.
    static func sanitize(_ key: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return cleaned.isEmpty ? "default" : String(cleaned.prefix(64))
    }
}

enum Env {
    static func has(_ key: String) -> Bool { ProcessInfo.processInfo.environment[key] != nil }
    static func value(_ key: String) -> String? { ProcessInfo.processInfo.environment[key] }

    static var mock: Bool { has("AUB_MOCK") }

    /// `AUB_MOCK_STATE=claude:expired,codex:missing`, or `missing` / `expired` for all.
    static func mockState(for id: ProviderID) -> String? {
        guard let raw = value("AUB_MOCK_STATE") else { return nil }
        for part in raw.split(separator: ",") {
            let kv = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 1 { return kv[0] }
            if kv[0] == id.rawValue { return kv[1] }
        }
        return nil
    }

    /// `AUB_PROVIDERS=claude,codex` overrides the enabled providers for a run.
    static var providers: Set<ProviderID>? {
        guard let raw = value("AUB_PROVIDERS") else { return nil }
        let ids = raw.split(separator: ",").compactMap { ProviderID(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
        return ids.isEmpty ? nil : Set(ids)
    }
}
