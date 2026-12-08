import SwiftUI

/// Both providers side by side: the main limit as a ring, the weekly limit as
/// a bar, the reset countdown and the plan.
struct OverviewTab: View {
    @ObservedObject var store: UsageStore
    let open: (ProviderID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(store.active) { c in
                    OverviewColumn(c: c)
                        .contentShape(Rectangle())
                        .onTapGesture { open(c.id) }
                }
            }
            if let advice = Advice.make(store.active) {
                AdviceCard(advice: advice)
            }
            ForEach(store.active) { c in
                ProviderStatusNotes(c: c, compact: true)
            }
        }
    }
}

private struct OverviewColumn: View {
    @ObservedObject var c: ProviderController

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(c.id.name)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(c.id.accent)
                Spacer(minLength: 0)
                if let plan = c.snapshot?.plan, c.auth == .ok || c.showsExpiredFallback {
                    PlanBadge(text: plan, color: c.id.accent)
                }
            }

            content
                .frame(maxWidth: .infinity)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 210, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 14).fill(bgCard))
    }

    @ViewBuilder private var content: some View {
        if case .missing = c.auth {
            StateNote(icon: "terminal", title: "Not connected",
                      detail: "Set it up in the \(c.id.name) tab, or hide it in Settings ⚙")
        } else if c.auth == .expired && !c.showsExpiredFallback {
            StateNote(icon: "clock.arrow.circlepath", title: "Sign-in expired",
                      detail: c.id == .claude ? "Run Claude Code to refresh" : "Run `codex` to refresh")
        } else if let snap = c.snapshot {
            usage(snap)
        } else if c.errorMessage != nil || c.rateLimitedUntil != nil {
            StateNote(icon: "wifi.exclamationmark", title: "Couldn't load", detail: "Retrying automatically")
        } else {
            ProgressView().controlSize(.small).frame(height: 120)
        }
    }

    @ViewBuilder private func usage(_ snap: ProviderSnapshot) -> some View {
        // The ring shows the short window when there is one, else the weekly.
        let main = snap.short ?? snap.weekly
        let secondary = snap.short != nil ? snap.weekly : nil

        if let main {
            let color = usageColor(main.percent, severity: main.severity)
            RingGauge(percent: main.percent, active: main.active, color: color, label: main.shortTitle, size: 88)
            Text(main.active ? "resets in \(Fmt.relativeUntil(main.resetsAt))" : "no active window")
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundColor(.white.opacity(0.45))
        } else {
            StateNote(icon: "info.circle", title: "No limits", detail: "None reported yet")
        }

        if let w = secondary {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SectionLabel(text: "WEEKLY")
                    Spacer()
                    Text(w.active ? "\(Int(w.percent.rounded()))%" : "0%")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(w.active ? usageColor(w.percent) : .white.opacity(0.25))
                }
                UsageBar(percent: w.percent, active: w.active, color: usageColor(w.percent), height: 4)
                Text(w.active ? "Resets \(Fmt.absoluteReset(w.resetsAt))" : " ")
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(0.3))
            }
        } else if snap.source == .localLog {
            Text("Session log · \(Fmt.relativeSince(snap.fetchedAt))")
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.35))
        } else if let main, main.kind == .weekly, main.active {
            Text("Resets \(Fmt.absoluteReset(main.resetsAt))")
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.3))
        }
    }
}

private struct StateNote: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundColor(.white.opacity(0.35))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
            Text(.init(detail))
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.35))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 18)
    }
}

// ─── Which one to use now ─────────────────────────────────────────────────────

struct Advice {
    enum Tone { case good, warn, bad }

    let icon: String
    let text: String
    let tone: Tone

    private enum Status: Int { case ok, tight, blocked }

    private struct Reading {
        let c: ProviderController
        let window: LimitWindow
        let status: Status

        var name: String { c.id.name }
        /// "5-hour" / "weekly"
        var span: String { window.kind == .weekly ? "weekly" : "\(window.hours)-hour" }
        var left: Int { max(0, 100 - Int(window.percent.rounded())) }
        var resetIn: String { Fmt.relativeUntil(window.resetsAt) }
    }

    /// Compares the services' main windows. Nil unless at least two are usable.
    @MainActor
    static func make(_ controllers: [ProviderController]) -> Advice? {
        let readings: [Reading] = controllers.compactMap { c in
            guard c.isUsable, let snap = c.snapshot, let w = c.mainWindow else { return nil }
            let full = snap.windows.contains { $0.active && $0.percent >= 100 }
            var status: Status = .ok
            if full {
                status = .blocked
            } else if w.active && w.percent >= 80 {
                status = .tight
            } else if case .hitsLimit(let secs) = c.mainProjection,
                      secs < (w.resetsAt?.timeIntervalSinceNow ?? .infinity) - 15 * 60 {
                // Hitting the limit a few minutes before the reset is not worth a warning.
                status = .tight
            }
            // A full window that is not the main one (e.g. weekly while the 5-hour
            // window is active) blocks too: report that one.
            let window = full ? (snap.windows.first { $0.active && $0.percent >= 100 } ?? w) : w
            return Reading(c: c, window: window, status: status)
        }
        // One signed out: point to the other. A service never set up gets no advice.
        if readings.count == 1, let other = readings.first,
           let expired = controllers.first(where: { $0.auth == .expired && !$0.isUsable }) {
            let run = expired.id == .claude ? "run Claude Code" : "run `codex`"
            return Advice(icon: "arrow.triangle.swap",
                          text: "\(expired.id.name) is signed out (\(run) to refresh). Use \(other.name) meanwhile: \(other.left)% of its \(other.span) limit left.",
                          tone: other.status == .ok ? .warn : .bad)
        }
        guard readings.count >= 2 else { return nil }

        let sorted = readings.sorted { $0.status.rawValue < $1.status.rawValue }
        let best = sorted[0], worst = sorted[sorted.count - 1]

        switch (best.status, worst.status) {
        case (.ok, .ok):
            let parts = readings.map { "\($0.name) \($0.left)% left (\($0.span))" }
            return Advice(icon: "checkmark.circle.fill", text: "Room on both: " + parts.joined(separator: ", ") + ".", tone: .good)
        case (.ok, .blocked), (.tight, .blocked):
            return Advice(icon: "arrow.triangle.swap",
                          text: "\(worst.name) hit its \(worst.span) limit, back in \(worst.resetIn). Use \(best.name) meanwhile: \(best.left)% of its \(best.span) limit left.",
                          tone: .warn)
        case (.ok, .tight):
            var why = "\(worst.name)'s \(worst.span) limit is at \(100 - worst.left)%"
            if case .hitsLimit(let secs) = worst.c.mainProjection { why += ", ~\(Fmt.duration(secs)) to limit at this pace" }
            return Advice(icon: "arrow.triangle.swap",
                          text: "\(why). \(best.name) has \(best.left)% of its \(best.span) limit left.",
                          tone: .warn)
        default:
            let first = readings.min { ($0.window.resetsAt ?? .distantFuture) < ($1.window.resetsAt ?? .distantFuture) }!
            return Advice(icon: "exclamationmark.triangle.fill",
                          text: "Both are close to their limits. \(first.name) resets first, in \(first.resetIn).",
                          tone: .bad)
        }
    }
}

private struct AdviceCard: View {
    let advice: Advice

    var body: some View {
        let color: Color = advice.tone == .good ? clGreen : advice.tone == .warn ? clOrange : clRed
        Banner(icon: advice.icon, color: color, text: advice.text)
    }
}
