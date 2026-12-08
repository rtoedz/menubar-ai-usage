import Foundation

// ─── Raw API shape ───────────────────────────────────────────────────────────
// Mirrors https://api.anthropic.com/api/oauth/usage. The endpoint is
// undocumented and carries many obfuscated keys, so every optional section is
// decoded with `try?`: an unexpected shape must never take the whole response down.

private struct RawWindow: Decodable {
    let utilization: Double?
    let resets_at: String?
    let limit_dollars: Double?
    let used_dollars: Double?
}

private struct RawLimit: Decodable {
    let kind: String
    let percent: Double?
    let severity: String?
    let resets_at: String?
    let is_active: Bool?
}

private struct RawMoney: Decodable {
    let amount_minor: Double?
    let currency: String?
    let exponent: Int?
}

private struct RawSpend: Decodable {
    let used: RawMoney?
    let limit: RawMoney?
    let balance: RawMoney?
    let enabled: Bool?
}

private struct RawExtraUsage: Decodable {
    let is_enabled: Bool?
    let spend_limit_reached: Bool?
}

private struct RawUsageResponse: Decodable {
    let five_hour: RawWindow
    let seven_day: RawWindow
    let seven_day_opus: RawWindow?
    let seven_day_sonnet: RawWindow?
    let seven_day_cowork: RawWindow?
    let seven_day_oauth_apps: RawWindow?
    let iguana_necktie: RawWindow?
    let extra_usage: RawExtraUsage?
    let limits: [RawLimit]?
    let spend: RawSpend?

    private enum CodingKeys: String, CodingKey {
        case five_hour, seven_day, seven_day_opus, seven_day_sonnet, seven_day_cowork
        case seven_day_oauth_apps, iguana_necktie, extra_usage, limits, spend
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        five_hour = try c.decode(RawWindow.self, forKey: .five_hour)
        seven_day = try c.decode(RawWindow.self, forKey: .seven_day)
        seven_day_opus = try? c.decodeIfPresent(RawWindow.self, forKey: .seven_day_opus)
        seven_day_sonnet = try? c.decodeIfPresent(RawWindow.self, forKey: .seven_day_sonnet)
        seven_day_cowork = try? c.decodeIfPresent(RawWindow.self, forKey: .seven_day_cowork)
        seven_day_oauth_apps = try? c.decodeIfPresent(RawWindow.self, forKey: .seven_day_oauth_apps)
        iguana_necktie = try? c.decodeIfPresent(RawWindow.self, forKey: .iguana_necktie)
        extra_usage = try? c.decodeIfPresent(RawExtraUsage.self, forKey: .extra_usage)
        limits = try? c.decodeIfPresent([RawLimit].self, forKey: .limits)
        spend = try? c.decodeIfPresent(RawSpend.self, forKey: .spend)
    }
}

/// Wraps the cached response with the plan and account it belongs to, so a
/// restored cache shows the same header as a live fetch.
private struct CachedResponse: Codable {
    let raw: Data
    let plan: String?
    let accountKey: String?
    let accountName: String?
}

// ─── Provider ────────────────────────────────────────────────────────────────

@MainActor
final class ClaudeProvider: UsageProvider {
    let id = ProviderID.claude

    private static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    private static let profileEndpoint = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    private static let userAgent = "AIUsageBar/1.0"
    static let sessionLength: TimeInterval = 5 * 3600
    static let weekLength: TimeInterval = 7 * 24 * 3600

    private let indexer: ClaudeIndexer
    private var knownToken: String?
    private var account: AccountInfo?
    private var profileRetryAt: Date?

    init(persistent: Bool) {
        indexer = ClaudeIndexer(persistent: persistent)
    }

    // MARK: Fetch

    func fetch() async -> FetchResult {
        // `security` can block on a Keychain prompt: keep it off the main actor.
        let creds = await Task.detached(priority: .userInitiated) { Self.readCredentials() }.value
        guard let creds else {
            // Credentials present but unreadable (e.g. Keychain locked) is an
            // expired/locked state, not a sign-out: keep them apart.
            let exists = await Task.detached { Self.credentialsExist() }.value
            return exists ? .expired(fallback: nil) : .missing(reason: nil)
        }
        await resolveAccount(token: creds.token)

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(creds.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed("No HTTP response") }
            switch http.statusCode {
            case 200: break
            case 429:
                return .rateLimited(retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init))
            case 401:
                // The token expired: Claude Code refreshes it on next use.
                return .expired(fallback: nil)
            default:
                return .failed("API error \(http.statusCode)")
            }
            let raw = try JSONDecoder().decode(RawUsageResponse.self, from: data)
            let snapshot = Self.map(raw, plan: creds.plan, account: account, at: Date(), source: .live)
            let cache = try? JSONEncoder().encode(CachedResponse(
                raw: data, plan: creds.plan, accountKey: account?.key, accountName: account?.name))
            return .ok(snapshot, cache: cache)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func decodeCache(_ data: Data, savedAt: Date) -> ProviderSnapshot? {
        guard let cached = try? JSONDecoder().decode(CachedResponse.self, from: data),
              let raw = try? JSONDecoder().decode(RawUsageResponse.self, from: cached.raw)
        else { return nil }
        let account = cached.accountKey.map { AccountInfo(key: $0, name: cached.accountName) }
        return Self.map(raw, plan: cached.plan, account: account, at: savedAt, source: .cache)
    }

    func indexModels(progress: @escaping @Sendable (Double) -> Void) async -> [Bucket] {
        await indexer.refresh(progress: progress)
    }

    // MARK: Account

    /// Identifies the signed-in account through the profile endpoint, so switching
    /// Claude accounts switches to that account's own history instead of mixing
    /// the two. Only runs when the token changes (account switch or token refresh).
    private func resolveAccount(token: String) async {
        guard token != knownToken else { return }
        if let retry = profileRetryAt, Date() < retry { return }
        guard let profile = await Self.fetchProfile(token: token) else {
            profileRetryAt = Date().addingTimeInterval(600)
            return
        }
        profileRetryAt = nil
        knownToken = token
        account = AccountInfo(key: Paths.sanitize(profile.uuid), name: profile.name)
    }

    private static func fetchProfile(token: String) async -> (uuid: String, name: String)? {
        var request = URLRequest(url: profileEndpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = obj["account"] as? [String: Any],
              let uuid = account["uuid"] as? String, !uuid.isEmpty
        else { return nil }
        let display = (account["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let emailName = (account["email"] as? String)?.split(separator: "@").first.map(String.init)
        return (uuid, display ?? emailName ?? "Account")
    }

    // MARK: Mapping

    private static func map(_ raw: RawUsageResponse, plan: String?, account: AccountInfo?,
                            at date: Date, source: ProviderSnapshot.Source) -> ProviderSnapshot {
        // utilization is already a 0–100 percentage, not a 0.0–1.0 fraction.
        let limits = raw.limits ?? []
        func severity(_ kind: String) -> String? { limits.first { $0.kind == kind }?.severity }

        return ProviderSnapshot(
            windows: [
                LimitWindow(kind: .short, percent: raw.five_hour.utilization ?? 0,
                            resetsAt: Fmt.parseDate(raw.five_hour.resets_at),
                            length: sessionLength, severity: severity("session")),
                LimitWindow(kind: .weekly, percent: raw.seven_day.utilization ?? 0,
                            resetsAt: Fmt.parseDate(raw.seven_day.resets_at),
                            length: weekLength, severity: severity("weekly_all")),
            ],
            extraRows: extraRows(raw),
            credits: credits(raw),
            allowance: allowance(raw),
            plan: plan,
            account: account,
            fetchedAt: date,
            source: source)
    }

    /// Per-model and other limit rows. Named `seven_day_*` fields win; any other
    /// `limits[]` entry is shown generically so new limit kinds appear without an update.
    private static func extraRows(_ raw: RawUsageResponse) -> [LimitRow] {
        let named: [(key: String, title: String, window: RawWindow?)] = [
            ("opus", "Opus · weekly", raw.seven_day_opus),
            ("sonnet", "Sonnet · weekly", raw.seven_day_sonnet),
            ("cowork", "Cowork · weekly", raw.seven_day_cowork),
            ("oauth", "OAuth apps · weekly", raw.seven_day_oauth_apps),
        ]
        var rows: [LimitRow] = []
        for item in named {
            guard let w = item.window else { continue }
            let reset = Fmt.parseDate(w.resets_at)
            rows.append(LimitRow(
                id: item.key, title: item.title, percent: w.utilization ?? 0, resetsAt: reset,
                active: reset.map { $0.timeIntervalSinceNow > 0 } ?? false, severity: nil))
        }
        let covered = named.filter { $0.window != nil }.map(\.key)
        for l in raw.limits ?? [] {
            let kind = l.kind.lowercased()
            if kind == "session" || kind == "weekly_all" { continue }
            if covered.contains(where: { kind.contains($0) }) { continue }
            rows.append(LimitRow(
                id: "limit-\(l.kind)",
                title: l.kind.replacingOccurrences(of: "_", with: " ").capitalized,
                percent: l.percent ?? 0, resetsAt: Fmt.parseDate(l.resets_at),
                active: l.is_active ?? true, severity: l.severity))
        }
        return rows
    }

    private static func credits(_ raw: RawUsageResponse) -> CreditsInfo? {
        let enabled = raw.spend?.enabled ?? raw.extra_usage?.is_enabled
        guard let enabled else { return nil }
        return CreditsInfo(
            enabled: enabled,
            spent: raw.spend?.used.flatMap(formatMoney),
            limit: raw.spend?.limit.flatMap(formatMoney),
            balance: raw.spend?.balance.flatMap(formatMoney),
            limitReached: raw.extra_usage?.spend_limit_reached ?? false)
    }

    private static func allowance(_ raw: RawUsageResponse) -> AllowanceInfo? {
        guard let w = raw.iguana_necktie, let limit = w.limit_dollars, limit > 0 else { return nil }
        return AllowanceInfo(used: w.used_dollars ?? 0, limit: limit, resetsAt: Fmt.parseDate(w.resets_at))
    }

    private static func formatMoney(_ m: RawMoney) -> String? {
        guard let minor = m.amount_minor else { return nil }
        let exponent = m.exponent ?? 2
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = m.currency ?? "USD"
        f.locale = Locale(identifier: "en_US")
        f.minimumFractionDigits = exponent
        f.maximumFractionDigits = exponent
        return f.string(from: NSNumber(value: minor / pow(10, Double(exponent))))
    }

    // MARK: Credentials

    private struct Credentials: Sendable {
        let token: String
        let plan: String?
    }

    /// Reads the Claude Code OAuth credentials from the credentials file or the
    /// macOS Keychain. Blocking: call off the main actor.
    nonisolated private static func readCredentials() -> Credentials? {
        for path in credentialFilePaths() {
            if let data = FileManager.default.contents(atPath: path),
               let creds = parseCredentials(data) {
                return creds
            }
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        task.standardOutput = out
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return parseCredentials(data)
    }

    /// Candidate `.credentials.json` locations, in priority order. Honors
    /// `CLAUDE_CONFIG_DIR`, the same override Claude Code itself respects.
    nonisolated private static func credentialFilePaths() -> [String] {
        var paths: [String] = []
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            paths.append((dir as NSString).expandingTildeInPath + "/.credentials.json")
        }
        paths.append(NSHomeDirectory() + "/.claude/.credentials.json")
        return paths
    }

    /// True when a credentials file or the Keychain item exists, even if the
    /// token itself can't currently be read. Reads only the item's metadata
    /// (no `-w`), so it never triggers an unlock prompt.
    nonisolated private static func credentialsExist() -> Bool {
        for path in credentialFilePaths() where FileManager.default.fileExists(atPath: path) {
            return true
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-s", "Claude Code-credentials"]
        task.standardOutput = Pipe()
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return false }
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    nonisolated private static func parseCredentials(_ data: Data) -> Credentials? {
        guard
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let oauth = obj["claudeAiOauth"] as? [String: Any],
            let token = oauth["accessToken"] as? String, !token.isEmpty
        else { return nil }
        // An expired token shows the "Session expired" screen instead of sending
        // a request the API will reject.
        if let raw = oauth["expiresAt"] as? Double {
            // expiresAt may be milliseconds (>1e12) or seconds.
            let secs = raw > 1e12 ? raw / 1000 : raw
            if Date(timeIntervalSince1970: secs) < Date() { return nil }
        }
        return Credentials(
            token: token,
            plan: planLabel(subscription: oauth["subscriptionType"] as? String,
                            tier: oauth["rateLimitTier"] as? String))
    }

    /// "Pro" / "Max 5x" / "Max 20x" from the credential's subscription fields.
    nonisolated private static func planLabel(subscription: String?, tier: String?) -> String? {
        let tier = tier?.lowercased() ?? ""
        if tier.contains("max_20x") { return "Max 20x" }
        if tier.contains("max_5x") { return "Max 5x" }
        guard let subscription, !subscription.isEmpty else { return nil }
        return subscription.capitalized
    }

    // MARK: Mock

    func mock(now: Date) -> MockData {
        let sessionReset = now.addingTimeInterval(2 * 3600 + 8 * 60)
        let weeklyReset = now.addingTimeInterval(3 * 86400 + 4 * 3600)
        let accounts = Env.has("AUB_MOCK_ACCOUNTS")
        let snapshot = ProviderSnapshot(
            windows: [
                LimitWindow(kind: .short, percent: 61, resetsAt: sessionReset, length: Self.sessionLength),
                LimitWindow(kind: .weekly, percent: 38, resetsAt: weeklyReset, length: Self.weekLength),
            ],
            extraRows: [
                LimitRow(id: "opus", title: "Opus · weekly", percent: 72,
                         resetsAt: now.addingTimeInterval(3 * 86400), active: true, severity: nil),
                LimitRow(id: "sonnet", title: "Sonnet · weekly", percent: 21,
                         resetsAt: now.addingTimeInterval(3 * 86400), active: true, severity: nil),
            ],
            credits: CreditsInfo(enabled: true, spent: "$4.20", limit: "$20.00", balance: nil, limitReached: false),
            allowance: AllowanceInfo(used: 12, limit: 100, resetsAt: now.addingTimeInterval(30 * 86400)),
            plan: "Max 5x",
            account: accounts ? AccountInfo(key: "mock-work", name: "Work account") : nil,
            fetchedAt: now,
            source: .mock)

        let sessionStart = now.addingTimeInterval(-172 * 60)
        let history = MockHistory.make(now: now, weekStart: weeklyReset.addingTimeInterval(-Self.weekLength),
                                       weeklyKnots: [(0, 0), (1, 9), (2, 23), (3, 29)], weeklyNow: 38,
                                       session: (start: sessionStart, value: 61))

        let mix: [MockHistory.Mix] = [
            .init(model: "claude-sonnet-5-5", project: "menubar-ai-usage", input: 1_200, output: 90_000, read: 2_100_000, create: 380_000),
            .init(model: "claude-sonnet-5-5", project: "web-dashboard", input: 900, output: 60_000, read: 900_000, create: 210_000),
            .init(model: "claude-opus-5-5", project: "web-dashboard", input: 700, output: 41_000, read: 640_000, create: 150_000),
            .init(model: "claude-haiku-4-5-20251001", project: "ios-app", input: 300, output: 12_000, read: 120_000, create: 40_000),
            .init(model: "deepseek-v4-pro", project: "my-portfolio", input: 400, output: 20_000, read: 0, create: 0),
        ]
        return MockData(snapshot: snapshot, history: history,
                        buckets: MockHistory.buckets(now: now, mix: mix, thinking: 0.12, subagents: true))
    }
}

/// Synthetic history and token buckets for `AUB_MOCK=1`.
enum MockHistory {
    struct Mix {
        let model: String
        let project: String
        let input: Int
        let output: Int
        let read: Int
        let create: Int
    }

    /// Weekly usage follows `weeklyKnots` (day, cumulative %) up to `weeklyNow`;
    /// the short window ramps linearly from its start to `session.value`.
    static func make(now: Date, weekStart: Date, weeklyKnots: [(Double, Double)], weeklyNow: Double,
                     session: (start: Date, value: Double)?) -> [UsageSample] {
        let elapsedDays = now.timeIntervalSince(weekStart) / 86400
        let knots = weeklyKnots + [(elapsedDays, weeklyNow)]
        func weekly(at day: Double) -> Double {
            for (lo, hi) in zip(knots, knots.dropFirst()) where day <= hi.0 {
                return lo.1 + (hi.1 - lo.1) * (day - lo.0) / max(hi.0 - lo.0, 0.001)
            }
            return weeklyNow
        }
        var samples: [UsageSample] = []
        var t = weekStart
        let fineFrom = session?.start ?? now.addingTimeInterval(-6 * 3600)
        while t < now {
            var s = 0.0
            if let session, t >= session.start {
                s = min(session.value * t.timeIntervalSince(session.start) / now.timeIntervalSince(session.start), session.value)
            }
            samples.append(UsageSample(t: t.timeIntervalSince1970, session: s,
                                       weekly: weekly(at: t.timeIntervalSince(weekStart) / 86400)))
            t = t.addingTimeInterval(t < fineFrom ? 3600 : 240)
        }
        return samples
    }

    static func buckets(now: Date, mix: [Mix], thinking: Double, subagents: Bool) -> [Bucket] {
        var out: [Bucket] = []
        for (i, hoursAgo) in [0.5, 1.5, 2.5, 8.0, 30.0, 70.0, 100.0].enumerated() {
            let t = Int(now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970) / 300 * 300
            for (j, m) in mix.enumerated() where (i + j) % 3 != 2 || i < 3 {
                let k = Double(1 + (i + j) % 3)
                out.append(Bucket(
                    key: BucketKey(t: t, model: m.model, project: m.project),
                    counts: TokenCounts(
                        input: Int(Double(m.input) * k), output: Int(Double(m.output) * k),
                        cacheRead: Int(Double(m.read) * k), cacheCreate: Int(Double(m.create) * k),
                        thinking: Int(Double(m.output) * k * thinking), requests: Int(18 * k),
                        subagent: subagents ? Int(5 * k) : 0)))
            }
        }
        return out
    }
}
