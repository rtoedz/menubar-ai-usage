import Foundation

// ─── Codex (ChatGPT plan) usage ──────────────────────────────────────────────
// Live: GET https://chatgpt.com/backend-api/wham/usage with the ChatGPT tokens
// the Codex CLI keeps in ~/.codex/auth.json. Undocumented, so everything is
// read through JSONSerialization and treated as optional.
// Fallback: the `rate_limits` the CLI writes into its session logs
// (~/.codex/sessions/**/rollout-*.jsonl) after every turn: always available
// offline, but only as fresh as the last Codex turn.
//
// The tokens are only ever read. Refresh tokens rotate: refreshing them here
// would sign the Codex CLI out. When the access token expires the user runs
// `codex` once and the CLI refreshes it.

@MainActor
final class CodexProvider: UsageProvider {
    let id = ProviderID.codex

    private static let endpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    private static let userAgent = "AIUsageBar/1.0"

    private let indexer: CodexIndexer

    init(persistent: Bool) {
        indexer = CodexIndexer(persistent: persistent)
    }

    nonisolated static var home: String {
        if let dir = ProcessInfo.processInfo.environment["CODEX_HOME"], !dir.isEmpty {
            return (dir as NSString).expandingTildeInPath
        }
        return NSHomeDirectory() + "/.codex"
    }

    // MARK: Fetch

    func fetch() async -> FetchResult {
        let auth = await Task.detached { Self.readAuth() }.value
        switch auth {
        case .missing:
            return .missing(reason: nil)
        case .apiKeyOnly:
            return .missing(reason: "Codex is signed in with an API key. API keys have no plan limits to show: run `codex login` and choose Sign in with ChatGPT.")
        case .expired(let account):
            return .expired(fallback: await localSnapshot(account: account))
        case .ok(let auth):
            // Debug aid: `AUB_CODEX_OFFLINE=1` exercises the session-log fallback.
            if Env.has("AUB_CODEX_OFFLINE") {
                return await fallback(account: auth.account, reason: "offline (AUB_CODEX_OFFLINE)")
            }
            return await fetchLive(auth)
        }
    }

    private func fetchLive(_ auth: CodexAuth) async -> FetchResult {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(auth.accessToken)", forHTTPHeaderField: "Authorization")
        if let accountID = auth.accountID {
            request.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let account = auth.account
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                guard let snapshot = Self.mapLive(data, account: account, at: Date(), source: .live) else {
                    return await fallback(account: account, reason: "Unexpected response from ChatGPT")
                }
                return .ok(snapshot, cache: Self.wrapCache(data, account: account))
            case 401:
                return .expired(fallback: await localSnapshot(account: account))
            case 429:
                let retry = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                return .rateLimited(retryAfter: retry)
            default:
                // 403 (Cloudflare) / 5xx: fall back to the session logs quietly.
                return await fallback(account: account, reason: "ChatGPT error \(status)")
            }
        } catch {
            return await fallback(account: account, reason: error.localizedDescription)
        }
    }

    private func fallback(account: AccountInfo?, reason: String) async -> FetchResult {
        if let local = await localSnapshot(account: account) { return .ok(local, cache: nil) }
        return .failed(reason)
    }

    private func localSnapshot(account: AccountInfo?) async -> ProviderSnapshot? {
        guard let event = await Task.detached(priority: .utility, operation: { Self.latestRateLimits() }).value
        else { return nil }
        return Self.mapLocal(event.rateLimits, at: event.date, account: account)
    }

    func indexModels(progress: @escaping @Sendable (Double) -> Void) async -> [Bucket] {
        await indexer.refresh(progress: progress)
    }

    // MARK: Cache

    private struct CachedResponse: Codable {
        let raw: Data
        let accountKey: String?
        let accountName: String?
    }

    private static func wrapCache(_ data: Data, account: AccountInfo?) -> Data? {
        try? JSONEncoder().encode(CachedResponse(raw: data, accountKey: account?.key, accountName: account?.name))
    }

    func decodeCache(_ data: Data, savedAt: Date) -> ProviderSnapshot? {
        guard let cached = try? JSONDecoder().decode(CachedResponse.self, from: data) else { return nil }
        let account = cached.accountKey.map { AccountInfo(key: $0, name: cached.accountName) }
        return Self.mapLive(cached.raw, account: account, at: savedAt, source: .cache)
    }

    // MARK: Live mapping

    static func mapLive(_ data: Data, account: AccountInfo?, at date: Date,
                                source: ProviderSnapshot.Source) -> ProviderSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rate = obj["rate_limit"] as? [String: Any]
        guard rate != nil || obj["plan_type"] != nil else { return nil }

        var windows: [LimitWindow] = []
        var extra: [LimitRow] = []
        for key in ["primary_window", "secondary_window"] {
            guard let w = liveWindow(rate?[key], now: date) else { continue }
            if w.kind == .other || windows.contains(where: { $0.kind == w.kind }) {
                extra.append(row(w, id: key, title: "Codex"))
            } else {
                windows.append(w)
            }
        }
        if let review = obj["code_review_rate_limit"] as? [String: Any] {
            for key in ["primary_window", "secondary_window"] {
                if let w = liveWindow(review[key], now: date) {
                    extra.append(row(w, id: "review-\(key)", title: "Code review"))
                }
            }
        }
        extra += additionalLimits(obj["additional_rate_limits"], now: date)

        return ProviderSnapshot(
            windows: windows.sorted { $0.length < $1.length },
            extraRows: extra,
            credits: credits(obj["credits"] as? [String: Any]),
            details: details(obj, now: date),
            plan: planLabel(obj["plan_type"] as? String),
            account: account,
            fetchedAt: date,
            source: source)
    }

    /// `model_usage`, `rate_limit_reset_credits`, `spend_control`.
    static func details(_ obj: [String: Any], now: Date) -> [DetailRow] {
        var rows: [DetailRow] = []
        if let models = obj["model_usage"] as? [String: Any] {
            for (name, any) in models.sorted(by: { $0.key < $1.key }) {
                guard let m = any as? [String: Any] else { continue }
                if m["available"] as? Bool == false {
                    var text = "\(name) locked"
                    if let at = number(m["available_at"]) {
                        let date = Date(timeIntervalSince1970: at > 1e12 ? at / 1000 : at)
                        text += " · back in \(Fmt.relativeUntil(date))"
                    } else if let s = m["available_at"] as? String, let date = Fmt.parseDate(s) {
                        text += " · back in \(Fmt.relativeUntil(date))"
                    }
                    if m["credits_would_enable"] as? Bool == true { text += " · credits unlock it" }
                    rows.append(DetailRow(id: "model-\(name)", icon: "lock.fill", text: text, tone: .warn))
                } else {
                    rows.append(DetailRow(id: "model-\(name)", icon: "checkmark.circle", text: "\(name) available", tone: .good))
                }
            }
        }
        if let resets = obj["rate_limit_reset_credits"] as? [String: Any],
           let count = number(resets["available_count"]).map(Int.init) {
            let usable = number(resets["applicable_available_count"]).map(Int.init) ?? count
            var text = count == 1 ? "1 limit reset available" : "\(count) limit resets available"
            if usable != count { text += " (\(usable) usable now)" }
            rows.append(DetailRow(id: "resets", icon: "arrow.counterclockwise.circle", text: text,
                                  tone: count > 0 ? .good : .normal))
        }
        if let spend = obj["spend_control"] as? [String: Any] {
            if spend["reached"] as? Bool == true {
                rows.append(DetailRow(id: "spend", icon: "exclamationmark.triangle.fill", text: "Spend limit reached", tone: .bad))
            } else if let cap = number(spend["individual_limit"]) {
                rows.append(DetailRow(id: "spend", icon: "dollarsign.circle", text: "Spend limit \(formatCredits(cap))"))
            }
        }
        return rows
    }

    /// `{ used_percent, limit_window_seconds, reset_after_seconds, reset_at }`
    private static func liveWindow(_ any: Any?, now: Date) -> LimitWindow? {
        guard let w = any as? [String: Any], let used = number(w["used_percent"]) else { return nil }
        let length = number(w["limit_window_seconds"]) ?? number(w["window_minutes"]).map { $0 * 60 } ?? 0
        guard length > 0 else { return nil }
        var reset: Date?
        if let at = number(w["reset_at"] ?? w["resets_at"]) {
            reset = Date(timeIntervalSince1970: at > 1e12 ? at / 1000 : at)
        } else if let after = number(w["reset_after_seconds"]) {
            reset = now.addingTimeInterval(after)
        }
        return LimitWindow(kind: LimitWindow.kind(forLength: length), percent: used, resetsAt: reset, length: length)
    }

    /// Shape unknown (null on the accounts seen so far): accept an array or a
    /// dictionary of entries that hold a window directly or under `rate_limit`.
    private static func additionalLimits(_ any: Any?, now: Date) -> [LimitRow] {
        var entries: [(String?, [String: Any])] = []
        if let list = any as? [[String: Any]] {
            entries = list.map { (nil, $0) }
        } else if let dict = any as? [String: Any] {
            entries = dict.compactMap { k, v in (v as? [String: Any]).map { (k, $0) } }
        }
        var rows: [LimitRow] = []
        for (i, (key, entry)) in entries.enumerated() {
            let name = (entry["limit_name"] as? String) ?? (entry["name"] as? String)
                ?? (entry["metered_feature"] as? String) ?? key ?? "Limit \(i + 1)"
            let title = name.replacingOccurrences(of: "_", with: " ").capitalized
            let container = (entry["rate_limit"] as? [String: Any]) ?? entry
            for wKey in ["primary_window", "secondary_window"] {
                if let w = liveWindow(container[wKey], now: now) {
                    rows.append(row(w, id: "extra-\(i)-\(wKey)", title: title))
                }
            }
            if container["primary_window"] == nil, let w = liveWindow(container, now: now) {
                rows.append(row(w, id: "extra-\(i)", title: title))
            }
        }
        return rows
    }

    private static func row(_ w: LimitWindow, id: String, title: String) -> LimitRow {
        let span = w.kind == .weekly ? "weekly" : w.length >= 86400 ? "\(w.hours / 24)d" : "\(w.hours)h"
        return LimitRow(id: id, title: "\(title) · \(span)", percent: w.percent, resetsAt: w.resetsAt,
                        active: w.active, severity: nil)
    }

    private static func credits(_ c: [String: Any]?) -> CreditsInfo? {
        guard let c else { return nil }
        let unlimited = c["unlimited"] as? Bool ?? false
        let has = c["has_credits"] as? Bool ?? false
        let balance = number(c["balance"]) ?? 0
        guard has || unlimited || balance > 0 else { return nil }
        let text = unlimited ? "Unlimited" : "\(formatCredits(balance)) credits"
        return CreditsInfo(enabled: has || unlimited, spent: nil, limit: nil, balance: text,
                           limitReached: c["overage_limit_reached"] as? Bool ?? false)
    }

    private static func formatCredits(_ v: Double) -> String {
        v.rounded() == v ? "\(Int(v))" : String(format: "%.2f", v)
    }

    /// "prolite" → "Pro 5x" (the $100 Pro plan; OpenAI calls both Pro tiers "Pro",
    /// and "prolite" is only its internal id), "plus" → "Plus"
    nonisolated static func planLabel(_ raw: String?) -> String? {
        guard let raw = raw?.lowercased(), !raw.isEmpty else { return nil }
        let known = ["prolite": "Pro 5x", "pro": "Pro", "plus": "Plus", "free": "Free", "team": "Team",
                     "business": "Business", "enterprise": "Enterprise", "edu": "Edu", "go": "Go"]
        return known[raw] ?? raw.replacingOccurrences(of: "_", with: " ").capitalized
    }

    nonisolated private static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    // MARK: Local session logs

    private struct LocalEvent: @unchecked Sendable {
        let date: Date
        let rateLimits: [String: Any]
    }

    /// The newest `token_count` event that carries `rate_limits`, from the most
    /// recently modified session logs. Only the tail of each file is read.
    nonisolated private static func latestRateLimits() -> LocalEvent? {
        let root = URL(fileURLWithPath: home + "/sessions", isDirectory: true).resolvingSymlinksInPath()
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        var files: [(URL, Date)] = []
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                  options: [.skipsHiddenFiles]) {
            for case let url as URL in e where url.pathExtension == "jsonl" {
                if let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   m >= cutoff {
                    files.append((url, m))
                }
            }
        }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        for (url, mtime) in files.sorted(by: { $0.1 > $1.1 }).prefix(6) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            let tail: UInt64 = 2 << 20
            try? handle.seek(toOffset: size > tail ? size - tail : 0)
            guard let data = try? handle.readToEnd() else { continue }
            for line in data.split(separator: 10).reversed() where line.range(of: Data("rate_limits".utf8)) != nil {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let payload = obj["payload"] as? [String: Any],
                      payload["type"] as? String == "token_count",
                      let limits = payload["rate_limits"] as? [String: Any]
                else { continue }
                let date = (obj["timestamp"] as? String).flatMap { parser.date(from: $0) } ?? mtime
                return LocalEvent(date: date, rateLimits: limits)
            }
        }
        return nil
    }

    /// `rate_limits`: `primary` / `secondary` → `{used_percent, window_minutes, resets_at}`.
    static func mapLocal(_ r: [String: Any], at date: Date, account: AccountInfo?) -> ProviderSnapshot {
        var windows: [LimitWindow] = []
        var extra: [LimitRow] = []
        for key in ["primary", "secondary"] {
            guard let w = r[key] as? [String: Any], let used = number(w["used_percent"]),
                  let minutes = number(w["window_minutes"]), minutes > 0 else { continue }
            let length = minutes * 60
            var reset = number(w["resets_at"]).map { Date(timeIntervalSince1970: $0 > 1e12 ? $0 / 1000 : $0) }
            var percent = used
            // The log is only as fresh as the last turn: a window that has reset since
            // then starts again at 0%, and its next reset time is unknown.
            if let r = reset, r <= Date() { percent = 0; reset = nil }
            let window = LimitWindow(kind: LimitWindow.kind(forLength: length), percent: percent,
                                     resetsAt: reset, length: length)
            if window.kind == .other || windows.contains(where: { $0.kind == window.kind }) {
                extra.append(row(window, id: key, title: "Codex"))
            } else {
                windows.append(window)
            }
        }
        return ProviderSnapshot(
            windows: windows.sorted { $0.length < $1.length },
            extraRows: extra,
            credits: credits(r["credits"] as? [String: Any]),
            plan: planLabel(r["plan_type"] as? String),
            account: account,
            fetchedAt: date,
            source: .localLog)
    }

    // MARK: Auth

    private struct CodexAuth: Sendable {
        let accessToken: String
        let accountID: String?
        let email: String?

        var account: AccountInfo? {
            guard let accountID else { return nil }
            return AccountInfo(key: Paths.sanitize(accountID),
                               name: email?.split(separator: "@").first.map(String.init))
        }
    }

    private enum AuthState: Sendable {
        case missing, apiKeyOnly, expired(AccountInfo?), ok(CodexAuth)
    }

    nonisolated private static func readAuth() -> AuthState {
        guard let data = FileManager.default.contents(atPath: home + "/auth.json"),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .missing }

        let mode = (obj["auth_mode"] as? String)?.lowercased()
        let tokens = obj["tokens"] as? [String: Any]
        guard let access = tokens?["access_token"] as? String, !access.isEmpty, mode != "apikey" else {
            let key = obj["OPENAI_API_KEY"] as? String
            return (key?.isEmpty == false || mode == "apikey") ? .apiKeyOnly : .missing
        }
        let idClaims = (tokens?["id_token"] as? String).flatMap(jwtClaims)
        let accountID = (tokens?["account_id"] as? String)
            ?? ((idClaims?["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_account_id"] as? String)
        let auth = CodexAuth(accessToken: access, accountID: accountID, email: idClaims?["email"] as? String)

        if let exp = jwtClaims(access)?["exp"] as? Double, Date(timeIntervalSince1970: exp) < Date() {
            return .expired(auth.account)
        }
        return .ok(auth)
    }

    /// Decodes a JWT's payload locally (no verification: only `exp` and the
    /// email are read, and the token is never sent anywhere but chatgpt.com).
    nonisolated private static func jwtClaims(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    // MARK: Mock

    func mock(now: Date) -> MockData {
        let weeklyReset = now.addingTimeInterval(4 * 86400 + 2 * 3600)
        let weekLength: TimeInterval = 7 * 86400
        let snapshot = ProviderSnapshot(
            windows: [LimitWindow(kind: .weekly, percent: 24, resetsAt: weeklyReset, length: weekLength)],
            credits: CreditsInfo(enabled: true, spent: nil, limit: nil, balance: "120 credits", limitReached: false),
            details: [
                DetailRow(id: "model-gpt-6-astra", icon: "lock.fill",
                          text: "gpt-6-astra locked · back in 2h 10m", tone: .warn),
                DetailRow(id: "resets", icon: "arrow.counterclockwise.circle",
                          text: "1 limit reset available", tone: .good),
            ],
            plan: "Pro 5x",
            fetchedAt: now,
            source: Env.has("AUB_MOCK_LOCAL") ? .localLog : .mock)
        let history = MockHistory.make(now: now, weekStart: weeklyReset.addingTimeInterval(-weekLength),
                                       weeklyKnots: [(0, 0), (1, 6), (2, 15)], weeklyNow: 24, session: nil)
        let mix: [MockHistory.Mix] = [
            .init(model: "gpt-6.2-sol", project: "menubar-ai-usage", input: 3_000, output: 40_000, read: 1_600_000, create: 0),
            .init(model: "gpt-6.2-sol", project: "web-dashboard", input: 1_500, output: 22_000, read: 700_000, create: 0),
            .init(model: "gpt-6.2-sol-mini", project: "ios-app", input: 800, output: 9_000, read: 160_000, create: 0),
        ]
        return MockData(snapshot: snapshot, history: history,
                        buckets: MockHistory.buckets(now: now, mix: mix, thinking: 0.3, subagents: false))
    }
}
