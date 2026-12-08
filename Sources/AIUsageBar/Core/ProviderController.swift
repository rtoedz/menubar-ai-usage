import Foundation

/// State, polling backoff, cache and history for one provider. The provider
/// only fetches and maps; everything the UI reads lives here.
@MainActor
final class ProviderController: ObservableObject, Identifiable {
    enum AuthState: Equatable {
        case unknown, ok, missing(String?), expired
    }

    let provider: UsageProvider
    nonisolated var id: ProviderID { providerID }
    private nonisolated let providerID: ProviderID

    @Published private(set) var snapshot: ProviderSnapshot?
    @Published private(set) var auth: AuthState = .unknown
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var rateLimitedUntil: Date?
    @Published private(set) var accountName: String?
    @Published private(set) var multipleAccounts = false
    @Published private(set) var modelBuckets: [Bucket] = []
    @Published private(set) var modelsIndexing = false
    @Published private(set) var indexProgress = 0.0
    @Published private(set) var modelsLoadedOnce = false

    /// Called after every fetch so the menu bar title can follow.
    var onChange: (() -> Void)?

    private let mock: Bool
    private var nextAllowedFetch: Date?
    private var rateBackoff: TimeInterval = 0
    private var lastIndexRun: Date?
    // History and the cached response are kept per account. "default" is used
    // until the account is identified, then adopted by the first account.
    private var accountKey: String
    private var history: UsageHistoryStore

    private var accountKeyDefaults: String { "\(providerID.rawValue).currentAccountKey" }
    private var knownAccountsDefaults: String { "\(providerID.rawValue).knownAccounts" }

    init(provider: UsageProvider, mock: Bool) {
        self.provider = provider
        self.providerID = provider.id
        self.mock = mock
        let key = mock ? "mock" : UserDefaults.standard.string(forKey: "\(provider.id.rawValue).currentAccountKey") ?? "default"
        accountKey = key
        history = UsageHistoryStore(fileURL: mock ? nil : Paths.file(Self.historyFileName(provider.id, key)))
        let known = UserDefaults.standard.dictionary(forKey: "\(provider.id.rawValue).knownAccounts") as? [String: String] ?? [:]
        accountName = known[key]
        multipleAccounts = known.count > 1
        if !mock { restoreCache() }
    }

    var hasLoaded: Bool { snapshot != nil }

    /// Expired but still showing usable local data (Codex session logs).
    var showsExpiredFallback: Bool { auth == .expired && expiredHasData && snapshot != nil }
    /// Set when the provider could still offer data while expired (Codex session
    /// logs); the newer of that and the cached response is shown.
    private var expiredHasData = false

    private static func historyFileName(_ id: ProviderID, _ key: String) -> String {
        "\(id.rawValue)-history-\(key).json"
    }

    private static func cacheFileName(_ id: ProviderID, _ key: String) -> String {
        "\(id.rawValue)-last-usage-\(key).json"
    }

    // MARK: Fetch

    /// `force` skips the 45-second minimum gap (manual refresh) but never overrides
    /// a rate-limit wait: asking again while the server said "wait" only prolongs it.
    func fetch(force: Bool = false) async {
        guard !isLoading else { return }
        if let until = rateLimitedUntil, Date() < until { return }
        if !force, let next = nextAllowedFetch, Date() < next { return }
        isLoading = true
        defer { isLoading = false; onChange?() }

        if mock {
            applyMock()
            return
        }

        switch await provider.fetch() {
        case .ok(let snap, let cache):
            auth = .ok
            errorMessage = nil
            rateBackoff = 0
            rateLimitedUntil = nil
            nextAllowedFetch = Date().addingTimeInterval(45)
            accept(snap, cache: cache)
        case .missing(let reason):
            auth = .missing(reason)
            errorMessage = nil
        case .expired(let fallback):
            auth = .expired
            errorMessage = nil
            expiredHasData = fallback != nil
            if let fallback { accept(fallback, cache: nil) }
        case .rateLimited(let retryAfter):
            rateBackoff = retryAfter.map { max($0, 30) } ?? min(max(rateBackoff * 2, 120), 900)
            rateLimitedUntil = Date().addingTimeInterval(rateBackoff)
            errorMessage = nil
        case .failed(let message):
            if auth == .unknown { auth = .ok }
            errorMessage = message
        }
    }

    private func accept(_ snap: ProviderSnapshot, cache: Data?) {
        if let account = snap.account { identify(account) }
        // A session log older than what is already shown (cached live response)
        // carries no new information.
        if snap.source == .localLog, let current = snapshot, current.source != .localLog,
           current.fetchedAt > snap.fetchedAt {
            return
        }
        snapshot = snap
        if let cache, let url = Paths.file(Self.cacheFileName(providerID, accountKey)) {
            try? cache.write(to: url, options: .atomic)
        }
        if snap.windows.contains(where: \.active) {
            history.record(session: snap.short?.percent ?? 0, weekly: snap.weekly?.percent ?? 0, at: snap.fetchedAt)
        }
    }

    /// Shows the last good response right away, so a rate-limited or offline launch
    /// displays slightly old numbers (with their real age) instead of an empty state.
    private func restoreCache() {
        guard let url = Paths.file(Self.cacheFileName(providerID, accountKey)),
              let data = try? Data(contentsOf: url),
              let saved = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              let snap = provider.decodeCache(data, savedAt: saved)
        else { return }
        snapshot = snap
    }

    // MARK: Accounts

    private func identify(_ account: AccountInfo) {
        var known = UserDefaults.standard.dictionary(forKey: knownAccountsDefaults) as? [String: String] ?? [:]
        if let name = account.name { known[account.key] = name } else if known[account.key] == nil { known[account.key] = "Account" }
        UserDefaults.standard.set(known, forKey: knownAccountsDefaults)
        multipleAccounts = known.count > 1
        accountName = known[account.key]
        if account.key != accountKey { switchAccount(to: account.key) }
    }

    private func switchAccount(to key: String) {
        if accountKey == "default", let dir = Paths.supportDir {
            // The first identified account adopts what was recorded before.
            let fm = FileManager.default
            for (old, new) in [(Self.historyFileName(providerID, "default"), Self.historyFileName(providerID, key)),
                               (Self.cacheFileName(providerID, "default"), Self.cacheFileName(providerID, key))] {
                let dest = dir.appendingPathComponent(new)
                if !fm.fileExists(atPath: dest.path) {
                    try? fm.moveItem(at: dir.appendingPathComponent(old), to: dest)
                }
            }
        }
        accountKey = key
        UserDefaults.standard.set(key, forKey: accountKeyDefaults)
        history = UsageHistoryStore(fileURL: Paths.file(Self.historyFileName(providerID, key)))
        snapshot = nil
        rateLimitedUntil = nil
        rateBackoff = 0
        nextAllowedFetch = nil
    }

    // MARK: Mock

    private func applyMock() {
        let data = provider.mock(now: Date())
        snapshot = data.snapshot
        history.seed(data.history)
        modelBuckets = data.buckets
        modelsLoadedOnce = true
        errorMessage = nil
        if let name = data.snapshot.account?.name {
            accountName = name
            multipleAccounts = true
        }
        switch Env.mockState(for: providerID) {
        case "missing": auth = .missing(nil)
        case "apikey":
            auth = .missing("Codex is signed in with an API key. API keys have no plan limits to show: run `codex login` and choose Sign in with ChatGPT.")
        case "expired":
            auth = .expired
            if providerID == .codex { snapshot?.source = .localLog; expiredHasData = true } else { snapshot = nil }
        case "error":
            snapshot = nil
            errorMessage = "The network connection was lost."
        case "ratelimited":
            rateLimitedUntil = Date().addingTimeInterval(300)
        case "high", "full":
            let pct: Double = Env.mockState(for: providerID) == "full" ? 100 : 87
            auth = .ok
            if var snap = snapshot, let i = snap.windows.firstIndex(where: { $0.active }) {
                let w = snap.windows[i]
                snap.windows[i] = LimitWindow(kind: w.kind, percent: pct, resetsAt: w.resetsAt, length: w.length)
                snapshot = snap
            }
        default: auth = .ok
        }
    }

    // MARK: Models

    /// Reads any new transcript data in the background. The first run over a
    /// large folder takes a while; later runs only read what was appended.
    func refreshModels() {
        guard !mock, !modelsIndexing else { return }
        if let last = lastIndexRun, Date().timeIntervalSince(last) < 20 { return }
        lastIndexRun = Date()
        modelsIndexing = true
        indexProgress = 0
        Task {
            let buckets = await provider.indexModels { [weak self] fraction in
                Task { @MainActor in self?.indexProgress = fraction }
            }
            modelBuckets = buckets
            modelsIndexing = false
            modelsLoadedOnce = true
        }
    }

    // MARK: Windows, pace and projection

    var short: LimitWindow? { snapshot?.short }
    var weekly: LimitWindow? { snapshot?.weekly }

    var sessionWindow: ClosedRange<Date>? { short?.range }
    var weeklyWindow: ClosedRange<Date>? { weekly?.range }

    var sessionSamples: [UsageSample] {
        guard let w = sessionWindow else { return [] }
        let start = w.lowerBound.timeIntervalSince1970
        return history.samples.filter { $0.t >= start }
    }

    var weeklySamples: [UsageSample] {
        guard let w = weeklyWindow else { return [] }
        let start = w.lowerBound.timeIntervalSince1970
        return history.samples.filter { $0.t >= start }
    }

    var projection: UsageProjection.Outcome {
        guard let s = short, s.active, let r = s.resetsAt else { return .collecting }
        return UsageProjection.evaluate(samples: sessionSamples, now: Date(), resetsAt: r)
    }

    var weeklyProjection: UsageProjection.Outcome {
        guard let w = weekly, w.active, let r = w.resetsAt else { return .collecting }
        return UsageProjection.evaluate(samples: weeklySamples, now: Date(), resetsAt: r,
                                        value: { $0.weekly }, tuning: .weekly)
    }

    /// Per-day weekly usage, from recorded history. Days before the app started
    /// recording have no data.
    var weeklyDays: [DayUsage] {
        guard let w = weeklyWindow else { return [] }
        let samples = weeklySamples
        let now = Date()
        return (0..<7).map { i in
            let start = w.lowerBound.addingTimeInterval(Double(i) * 86400)
            let end = start.addingTimeInterval(86400)
            let inDay = samples.filter { $0.t >= start.timeIntervalSince1970 && $0.t < end.timeIntervalSince1970 }
            var delta: Double?
            if let first = inDay.first, let last = inDay.last {
                let baseline = samples.last { $0.t < start.timeIntervalSince1970 } ?? first
                delta = max(0, last.weekly - baseline.weekly)
            }
            return DayUsage(id: i, start: start, delta: delta,
                            isToday: start <= now && now < end, isFuture: start > now)
        }
    }

    /// 0–100: how far through the weekly window we are, for the pace marker.
    var weeklyPacePercent: Double? {
        guard let w = weekly, w.active, let r = w.resetsAt else { return nil }
        let elapsed = w.length - max(0, r.timeIntervalSinceNow)
        return min(100, max(0, elapsed / w.length * 100))
    }

    /// Percent of the weekly limit that can be spent per remaining day.
    var weeklyPerDayLeft: Double? {
        guard let w = weekly, w.active, let r = w.resetsAt else { return nil }
        let days = r.timeIntervalSinceNow / 86400
        guard days > 0.04 else { return nil }
        return max(0, 100 - w.percent) / days
    }

    /// The window to plan around: the short one while it is active, else the weekly.
    var mainWindow: LimitWindow? {
        if let s = short, s.active { return s }
        return weekly ?? short
    }

    var mainProjection: UsageProjection.Outcome {
        guard let w = mainWindow else { return .collecting }
        return w.kind == .short ? projection : weeklyProjection
    }

    /// Usable right now with data to judge by.
    var isUsable: Bool { (auth == .ok || showsExpiredFallback) && snapshot != nil }

    var lastUpdated: String {
        snapshot.map { Fmt.relativeSince($0.fetchedAt) } ?? "never"
    }

    /// Republishes so countdowns and "Updated 3m ago" stay current.
    func tick() { objectWillChange.send() }
}
