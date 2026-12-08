import SwiftUI

// ─── One provider's usage: the Claude and Codex tabs ──────────────────────────

struct ProviderUsageTab: View {
    @ObservedObject var c: ProviderController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch c.auth {
            case .missing(let reason):
                SetupView(provider: c.id, reason: reason) { Task { await c.fetch(force: true) } }
            case .expired where !c.showsExpiredFallback:
                ExpiredView(provider: c.id) { Task { await c.fetch(force: true) } }
            default:
                content
            }
        }
    }

    @ViewBuilder private var content: some View {
        ProviderInfoRow(c: c)

        if c.showsExpiredFallback {
            Banner(icon: "clock.arrow.circlepath", color: clOrange,
                   text: "\(c.id.toolName) sign-in expired. Run `codex` once to refresh it. Showing the last numbers seen \(c.lastUpdated).")
        }

        if let snap = c.snapshot {
            if let short = snap.short { SessionCard(c: c, window: short) }
            if let weekly = snap.weekly { WeeklyCard(c: c, window: weekly) }
            if snap.windows.isEmpty {
                Label("No plan limits reported yet", systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.35))
                    .card()
            }
            if !snap.extraRows.isEmpty { LimitRowsCard(rows: snap.extraRows) }
            if snap.credits != nil || snap.allowance != nil {
                CreditsCard(credits: snap.credits, allowance: snap.allowance, provider: c.id)
            }
            if !snap.details.isEmpty { DetailsCard(rows: snap.details) }
        } else {
            WaitingCard(failed: c.errorMessage != nil || c.rateLimitedUntil != nil, isLoading: c.isLoading)
        }

        ProviderStatusNotes(c: c)
    }
}

/// Plan, account and data source above the cards.
private struct ProviderInfoRow: View {
    @ObservedObject var c: ProviderController

    var body: some View {
        if c.snapshot?.plan != nil || (c.multipleAccounts && c.accountName != nil) || c.snapshot?.source == .localLog {
            HStack(spacing: 8) {
                if let plan = c.snapshot?.plan {
                    PlanBadge(text: plan, color: c.id.accent)
                }
                if c.multipleAccounts, let name = c.accountName {
                    Label(name, systemImage: "person.crop.circle")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.4))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let snap = c.snapshot, snap.source == .localLog {
                    Label("Session log · \(Fmt.relativeSince(snap.fetchedAt))", systemImage: "doc.text")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.4))
                        .lineLimit(1)
                        .help("ChatGPT could not be reached, so these numbers come from your last Codex session. They update when you use Codex.")
                }
            }
        }
    }
}

/// Rate limit and error lines under a provider's cards.
struct ProviderStatusNotes: View {
    @ObservedObject var c: ProviderController
    var compact = false

    var body: some View {
        if let until = c.rateLimitedUntil, until > Date() {
            Label(compact ? "Rate limited · retry in \(Fmt.duration(until.timeIntervalSinceNow))"
                          : "Rate limited by \(c.id.vendor) — retrying in \(Fmt.duration(until.timeIntervalSinceNow))",
                  systemImage: "clock")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
        }
        if let error = c.errorMessage {
            Text(error)
                .font(.system(size: 10))
                .foregroundColor(clRed.opacity(0.8))
                .lineLimit(compact ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Banner: View {
    let icon: String
    let color: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(.init(text)).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundColor(color)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.12)))
    }
}

struct WaitingCard: View {
    let failed: Bool
    let isLoading: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: failed ? "wifi.exclamationmark" : "hourglass")
                .font(.system(size: 24, weight: .medium))
                .foregroundColor(failed ? clOrange : .white.opacity(0.4))
            Text(failed ? "Couldn't load usage yet" : "Loading usage…")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
            if failed {
                Text(isLoading ? "Retrying…" : "Retries automatically every 2 minutes, or tap refresh.")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.35))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .background(RoundedRectangle(cornerRadius: 14).fill(bgCard))
    }
}

// ─── Cards ────────────────────────────────────────────────────────────────────

private struct SessionCard: View {
    @ObservedObject var c: ProviderController
    let window: LimitWindow
    @AppStorage("showTrend") private var showTrend = false

    var body: some View {
        let color = usageColor(window.percent, severity: window.severity)
        let limitName = "\(window.hours)-hour limit"

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                RingGauge(percent: window.percent, active: window.active, color: color, label: window.shortTitle)

                VStack(alignment: .leading, spacing: 5) {
                    SectionLabel(text: window.title)
                    if window.active {
                        Text(Fmt.relativeUntil(window.resetsAt))
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.9))
                        Text("until reset")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.35))
                        ProjectionLine(outcome: c.projection, limitName: limitName)
                            .padding(.top, 2)
                    } else {
                        Text("No active \(window.hours)-hour window")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white.opacity(0.55))
                        Text("Start a conversation to begin tracking")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.3))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }

            if window.active, let range = window.range {
                ShowMoreButton(expanded: $showTrend)

                if showTrend {
                    Sparkline(samples: c.sessionSamples, window: range, projection: c.projection, color: color)
                    TrendCaption(window: range, color: color)
                }
            }
        }
        .card()
    }
}

private struct WeeklyCard: View {
    @ObservedObject var c: ProviderController
    let window: LimitWindow
    @AppStorage("showWeeklyTrend") private var showTrend = false

    /// Without a short window the weekly one is the main limit, so it gets the
    /// projection the 5-hour card would otherwise show.
    private var isMain: Bool { c.short == nil }

    private var paceNote: String? {
        guard let pace = c.weeklyPacePercent, let perDay = c.weeklyPerDayLeft else { return nil }
        let status = window.percent > pace + 10 ? "Ahead of pace"
            : window.percent < pace - 10 ? "Under pace" : "On pace"
        return "\(status) · ~\(Int(perDay.rounded()))%/day left"
    }

    var body: some View {
        let color = usageColor(window.percent, severity: window.severity)

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel(text: "WEEKLY")
                Spacer()
                Text(window.active ? "\(Int(window.percent.rounded()))%" : "0%")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(window.active ? color : .white.opacity(0.2))
            }
            UsageBar(percent: window.percent, active: window.active, color: color, marker: c.weeklyPacePercent)
            if window.active {
                HStack {
                    Text("Resets \(Fmt.absoluteReset(window.resetsAt))")
                    Spacer()
                    if let paceNote { Text(paceNote) }
                }
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.35))
                if isMain {
                    ProjectionLine(outcome: c.weeklyProjection, limitName: "weekly limit")
                }
            } else {
                Label("No weekly usage recorded yet", systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.28))
            }

            if window.active, let range = window.range {
                ShowMoreButton(expanded: $showTrend)

                if showTrend {
                    WeeklyChart(samples: c.weeklySamples, window: range, color: color,
                                projection: isMain ? c.weeklyProjection : nil)
                    WeeklyDaysRow(days: c.weeklyDays)
                    WeeklyCaption(window: range, color: color, showsForecast: isMain)
                }
            }
        }
        .card()
    }
}

private struct DetailsCard: View {
    let rows: [DetailRow]

    private func color(_ tone: DetailRow.Tone) -> Color {
        switch tone {
        case .normal: return .white.opacity(0.6)
        case .good:   return clGreen
        case .warn:   return clOrange
        case .bad:    return clRed
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "PLAN DETAILS")
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: row.icon)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(color(row.tone))
                        .frame(width: 12)
                    Text(row.text)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .card()
    }
}

private struct LimitRowsCard: View {
    let rows: [LimitRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.75))
                        Spacer()
                        Text("\(Int(row.percent.rounded()))%")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(usageColor(row.percent, severity: row.severity))
                    }
                    UsageBar(percent: row.percent, active: row.active || row.percent > 0,
                             color: usageColor(row.percent, severity: row.severity), height: 4)
                    if let reset = row.resetsAt {
                        Text("Resets \(Fmt.absoluteReset(reset))")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.3))
                    }
                }
            }
        }
        .card()
    }
}

private struct CreditsCard: View {
    let credits: CreditsInfo?
    let allowance: AllowanceInfo?
    let provider: ProviderID

    private func dollars(_ v: Double) -> String {
        v.rounded() == v ? "$\(Int(v))" : String(format: "$%.2f", v)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let credits {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        SectionLabel(text: provider == .codex ? "CREDITS" : "USAGE CREDITS")
                        Spacer()
                        Text(credits.enabled ? "ON" : "OFF")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(credits.enabled ? .black : .white.opacity(0.5))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(credits.enabled ? clGreen : Color.white.opacity(0.1)))
                    }
                    if credits.enabled {
                        if let spent = credits.spent ?? (credits.balance == nil ? "$0.00" : nil) {
                            Text(credits.limit.map { "\(spent) of \($0) spent" } ?? "\(spent) spent")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(.white.opacity(0.8))
                        }
                        if let balance = credits.balance {
                            Text("Balance: \(balance)")
                                .font(.system(size: credits.spent == nil ? 13 : 11,
                                              weight: credits.spent == nil ? .semibold : .regular,
                                              design: .rounded))
                                .foregroundColor(.white.opacity(credits.spent == nil ? 0.8 : 0.45))
                        }
                        if credits.limitReached {
                            Label("Spend limit reached", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(clRed)
                        }
                    } else {
                        Text("Covers you when you hit plan limits")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.3))
                    }
                }
            }
            if let allowance {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        SectionLabel(text: "ALLOWANCE")
                        Spacer()
                        Text("\(dollars(allowance.used)) / \(dollars(allowance.limit))")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.75))
                    }
                    let pct = allowance.used / allowance.limit * 100
                    UsageBar(percent: pct, active: pct > 0, height: 4)
                    if let reset = allowance.resetsAt {
                        Text("Resets \(Fmt.absoluteReset(reset))")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.3))
                    }
                }
            }
        }
        .card()
    }
}
