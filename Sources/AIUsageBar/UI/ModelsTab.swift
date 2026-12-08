import SwiftUI

enum ModelFilter: String, CaseIterable, Identifiable {
    case all, claude, codex

    var id: String { rawValue }
    var label: String { self == .all ? "All" : (self == .claude ? "Claude" : "Codex") }
    var provider: ProviderID? { self == .all ? nil : ProviderID(rawValue: rawValue) }
}

func modelColor(_ row: ModelRow) -> Color {
    let name = row.name.lowercased()
    switch row.provider {
    case .claude:
        if name.hasPrefix("opus") { return Color(red: 0.69, green: 0.52, blue: 1.00) }
        if name.hasPrefix("sonnet") { return Color(red: 0.35, green: 0.65, blue: 1.00) }
        if name.hasPrefix("haiku") { return Color(red: 0.20, green: 0.80, blue: 0.70) }
        if name.hasPrefix("fable") { return Color(red: 1.00, green: 0.45, blue: 0.65) }
        return Color.white.opacity(0.45)
    case .codex:
        if name.contains("mini") || name.contains("nano") { return Color(red: 0.55, green: 0.90, blue: 0.80) }
        if name.contains("codex") { return Color(red: 0.30, green: 0.70, blue: 0.95) }
        return clTeal
    }
}

struct ModelsTab: View {
    @ObservedObject var store: UsageStore
    @AppStorage("modelRange") private var range: ModelRange = .fiveHour
    @AppStorage("modelFilter") private var filter: ModelFilter = .all
    @State private var showAllProjects = false
    @State private var showAllModels = false
    @AppStorage("collapsed.models") private var modelsCollapsed = false
    @AppStorage("collapsed.projects") private var projectsCollapsed = false

    private static let projectPreview = 3
    private static let modelPreview = 4

    /// The providers this view sums over.
    private var included: [ProviderController] {
        let active = store.active
        if active.count > 1, let p = filter.provider { return active.filter { $0.id == p } }
        return active
    }

    /// "5h" and "Week" follow the provider's own window when only one is shown.
    private func rangeStart(_ range: ModelRange) -> Date {
        let single = included.count == 1 ? included.first : nil
        switch range {
        case .fiveHour:
            return single?.sessionWindow?.lowerBound ?? Date().addingTimeInterval(-5 * 3600)
        case .today:
            return Calendar.current.startOfDay(for: Date())
        case .week:
            return single?.weeklyWindow?.lowerBound ?? Date().addingTimeInterval(-7 * 86400)
        }
    }

    private var footer: String {
        let names = included.map(\.id.toolName).joined(separator: " + ")
        let anyMulti = included.contains { $0.multipleAccounts }
        return anyMulti ? "\(names) activity on this Mac, all accounts" : "\(names) activity on this Mac only"
    }

    var body: some View {
        let start = rangeStart(range)
        let pricing = store.pricing
        let summary = ModelsSummary.make(from: included.map { ($0.id, $0.modelBuckets) }, since: start,
                                         price: { pricing.price(for: $0) })
        let indexing = included.contains { $0.modelsIndexing }
        let loadedOnce = included.allSatisfy { $0.modelsLoadedOnce }

        VStack(alignment: .leading, spacing: 10) {
            if store.active.count > 1 {
                SegmentedBar(items: ModelFilter.allCases, selection: $filter, label: \.label,
                             tint: { $0.provider?.accent ?? .white })
            }
            HStack(spacing: 6) {
                PillPicker(items: ModelRange.allCases, selection: $range, label: \.label)
                Spacer(minLength: 0)
            }

            if !loadedOnce {
                IndexingCard(progress: included.map(\.indexProgress).min() ?? 0,
                             tools: included.map(\.id.toolName).joined(separator: " and "))
            } else if summary.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 22))
                        .foregroundColor(.white.opacity(0.3))
                    Text("No \(included.map(\.id.toolName).joined(separator: " or ")) activity")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.6))
                    Text(Fmt.since(start))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.3))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(RoundedRectangle(cornerRadius: 14).fill(bgCard))
            } else {
                totals(summary, start: start)
                modelsCard(summary)
                if !summary.projects.isEmpty { projectsCard(summary) }
                statsCard(summary)
            }

            HStack(spacing: 5) {
                if indexing && loadedOnce {
                    ProgressView().controlSize(.mini)
                    Text("Updating…")
                } else {
                    Text(footer)
                }
                Spacer(minLength: 0)
                if let updated = store.pricing.updatedAt {
                    Text("Prices \(Fmt.relativeSince(updated))")
                        .help("API list prices from LiteLLM's public price list, refreshed daily.")
                }
            }
            .font(.system(size: 9))
            .foregroundColor(.white.opacity(0.28))
        }
        .onAppear { store.refreshModels() }
    }

    private func totals(_ s: ModelsSummary, start: Date) -> some View {
        let fresh = s.total.input + s.total.output + s.total.cacheCreate
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.tokens(s.total.total))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.92))
                Text("tokens")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.4))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(s.total.requests) requests")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.6))
                    Text(Fmt.since(start))
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.3))
                }
            }
            Text("New \(Fmt.tokens(fresh)) · Cached \(Fmt.tokens(s.total.cacheRead))")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.35))
            if s.cost > 0 {
                Divider().overlay(Color.white.opacity(0.06)).padding(.vertical, 2)
                HStack(alignment: .firstTextBaseline) {
                    Text("≈ \(Fmt.dollars(s.cost))")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(clGreen)
                    Text("at API prices")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.4))
                    Spacer()
                }
                .help("What this usage would cost on the pay-per-token API, at list prices. Your plan is a flat fee; this shows what it is worth to you.")
                if let value = planValue(s) {
                    Text(value)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }
                if s.unpricedTokens > 0 {
                    Text("\(Fmt.tokens(s.unpricedTokens)) tokens from models without a known price are not counted")
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.3))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .card()
    }

    /// "Your plans ≈ $46/week · usage worth 1.3×": the flat plan fee prorated to the range.
    private func planValue(_ s: ModelsSummary) -> String? {
        let days: Double
        switch range {
        case .fiveHour: return nil
        case .today:    days = 1
        case .week:     days = 7
        }
        var monthly = 0.0
        for c in included {
            guard let price = PlanPrice.monthly(c.id, plan: c.snapshot?.plan) else { return nil }
            monthly += price
        }
        guard monthly > 0 else { return nil }
        let share = monthly * 12 / 365 * days
        let unit = range == .week ? "week" : "day"
        let ratio = s.cost / share
        let times = ratio < 10 ? String(format: "%.1f", ratio) : String(format: "%.0f", ratio)
        return "Your plan\(included.count > 1 ? "s" : "") ≈ $\(Int(share.rounded()))/\(unit) · usage worth \(times)×"
    }

    private func modelsCard(_ s: ModelsSummary) -> some View {
        let mixed = Set(s.models.map(\.provider)).count > 1
        let shown = showAllModels ? s.models : Array(s.models.prefix(Self.modelPreview))
        return VStack(alignment: .leading, spacing: 12) {
            CollapsibleHeader(title: "MODELS", collapsed: $modelsCollapsed,
                              trailing: s.models.count == 1 ? "1 model" : "\(s.models.count) models")
            if !modelsCollapsed {
            ForEach(shown) { row in
                let share = s.total.total > 0 ? Double(row.counts.total) / Double(s.total.total) : 0
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Circle().fill(modelColor(row)).frame(width: 7, height: 7)
                        Text(row.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.8))
                            .lineLimit(1)
                        if mixed {
                            Text(row.provider.name)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(row.provider.accent.opacity(0.8))
                        }
                        Spacer()
                        Text(Fmt.tokens(row.counts.total))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.8))
                        Text(Fmt.percent(share))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.35))
                            .frame(width: 30, alignment: .trailing)
                    }
                    UsageBar(percent: share * 100, active: true, color: modelColor(row), height: 4)
                    Text(row.cost.map { "\(row.counts.requests) requests · ≈ \(Fmt.dollars($0))" }
                         ?? "\(row.counts.requests) requests · no price")
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.28))
                }
            }
            if s.models.count > Self.modelPreview {
                ShowMoreButton(expanded: $showAllModels)
            }
            }
        }
        .card()
    }

    private func projectsCard(_ s: ModelsSummary) -> some View {
        let shown = showAllProjects ? Array(s.projects.prefix(8)) : Array(s.projects.prefix(Self.projectPreview))
        let maxTokens = max(s.projects.first?.tokens ?? 1, 1)
        return VStack(alignment: .leading, spacing: 10) {
            CollapsibleHeader(title: "PROJECTS", collapsed: $projectsCollapsed,
                              trailing: s.projects.count == 1 ? "1 project" : "\(s.projects.count) projects")
            if !projectsCollapsed {
            ForEach(shown) { project in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(project.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.8))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(Fmt.tokens(project.tokens))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white.opacity(0.7))
                    }
                    UsageBar(percent: Double(project.tokens) / Double(maxTokens) * 100, active: true,
                             color: .white.opacity(0.4), height: 3)
                }
            }
            if s.projects.count > Self.projectPreview {
                ShowMoreButton(expanded: $showAllProjects)
            }
            }
        }
        .card()
    }

    private func statsCard(_ s: ModelsSummary) -> some View {
        let codexOnly = included.allSatisfy { $0.id == .codex }
        let stats: [(String, Double?)] = [
            ("CACHE HIT", s.cacheHitRate),
            (codexOnly ? "REASONING" : "THINKING", s.thinkingShare),
            ("SUBAGENTS", codexOnly ? nil : s.subagentShare),
        ]
        return HStack(spacing: 0) {
            ForEach(stats.indices, id: \.self) { i in
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: stats[i].0)
                    Text(stats[i].1.map(Fmt.percent) ?? "–")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card()
    }
}

private struct IndexingCard: View {
    let progress: Double
    let tools: String

    var body: some View {
        VStack(spacing: 10) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(clGreen)
                .frame(maxWidth: 180)
            Text("Reading your \(tools) history…")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.6))
                .multilineTextAlignment(.center)
            Text("First run only — later updates take a moment.")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.3))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .background(RoundedRectangle(cornerRadius: 14).fill(bgCard))
    }
}
