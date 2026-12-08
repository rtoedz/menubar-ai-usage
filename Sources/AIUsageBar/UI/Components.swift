import SwiftUI

// ─── Design tokens ────────────────────────────────────────────────────────────

let bgMain   = Color(red: 0.08, green: 0.08, blue: 0.10)
let bgCard   = Color(red: 0.14, green: 0.14, blue: 0.17)

let clGreen  = Color(red: 0.20, green: 0.84, blue: 0.29)
let clOrange = Color(red: 1.00, green: 0.62, blue: 0.04)
let clRed    = Color(red: 1.00, green: 0.27, blue: 0.23)
let clTeal   = Color(red: 0.24, green: 0.80, blue: 0.72)

let popoverWidth: CGFloat = 320

/// `AUB_RENDER` snapshots can't draw a SwiftUI Menu, so a static gear stands in.
let snapshotMode = Env.has("AUB_RENDER")

extension ProviderID {
    var accent: Color { self == .claude ? clOrange : clTeal }
}

/// Colour by usage level; an API `severity` that says otherwise wins.
func usageColor(_ pct: Double, severity: String? = nil) -> Color {
    if let s = severity?.lowercased() {
        if s.contains("crit") || s.contains("danger") || s.contains("high") { return clRed }
        if s.contains("warn") || s.contains("elev") { return clOrange }
    }
    if pct >= 86 { return clRed }
    if pct >= 61 { return clOrange }
    return clGreen
}

extension View {
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(bgCard))
    }
}

struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(.white.opacity(0.4))
            .tracking(1.1)
    }
}

struct PlanBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold))
            .tracking(0.6)
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.15)))
    }
}

// ─── Progress bar ─────────────────────────────────────────────────────────────

struct UsageBar: View {
    let percent: Double
    let active: Bool
    var color: Color? = nil
    var marker: Double? = nil
    var height: CGFloat = 6

    var body: some View {
        let tint = color ?? usageColor(percent)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.07))
                if active {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [tint.opacity(0.65), tint],
                            startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(height, geo.size.width * min(percent, 100) / 100))
                }
                if let marker {
                    Capsule()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: 2, height: height + 4)
                        .offset(x: geo.size.width * min(max(marker, 0), 100) / 100 - 1)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: height + 4)
    }
}

// ─── Ring gauge ───────────────────────────────────────────────────────────────

struct RingGauge: View {
    let percent: Double
    let active: Bool
    let color: Color
    var label = "5H LIMIT"
    var size: CGFloat = 92

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let line = size * 9 / 92
        ZStack {
            Circle().stroke(Color.white.opacity(0.07), lineWidth: line)
            if active {
                Circle()
                    .trim(from: 0, to: max(0.015, min(percent, 100) / 100))
                    .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: percent)
            }
            VStack(spacing: 0) {
                Text(active ? "\(Int(percent.rounded()))%" : "—")
                    .font(.system(size: size * 26 / 92, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(active ? color : .white.opacity(0.25))
                Text(label)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(.white.opacity(0.35))
                    .tracking(0.9)
            }
        }
        .frame(width: size, height: size)
    }
}

// ─── Chart frame: 0–100% axis + gridlines, shared by both trend charts ────────

let chartLeading: CGFloat = 32

struct ChartFrame<Content: View>: View {
    static var height: CGFloat { 96 }
    private static var levels: [Int] { [100, 80, 60, 40, 20, 0] }

    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            GeometryReader { geo in
                ForEach(Self.levels, id: \.self) { level in
                    Text("\(level)%")
                        .font(.system(size: 8, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.3))
                        .frame(width: 26, alignment: .trailing)
                        .position(x: 13, y: min(max(geo.size.height * (1 - CGFloat(level) / 100), 5), geo.size.height - 5))
                }
            }
            .frame(width: 26, height: Self.height)

            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    ForEach(Self.levels, id: \.self) { level in
                        let y = min(max(size.height * (1 - CGFloat(level) / 100), 0.5), size.height - 0.5)
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        .stroke(Color.white.opacity(level == 0 ? 0.12 : 0.06),
                                style: StrokeStyle(lineWidth: 1, dash: level == 0 ? [] : [2, 4]))
                    }
                    content(size)
                }
            }
            .frame(height: Self.height)
        }
    }
}

/// A card title that folds the card away; the chevron shows the state.
struct CollapsibleHeader: View {
    let title: String
    @Binding var collapsed: Bool
    var trailing: String? = nil

    var body: some View {
        Button {
            collapsed.toggle()
        } label: {
            HStack(spacing: 6) {
                SectionLabel(text: title)
                Spacer()
                if collapsed, let trailing {
                    Text(trailing)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.4))
                }
                Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white.opacity(0.4))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ShowMoreButton: View {
    @Binding var expanded: Bool

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(expanded ? "Show less" : "Show more")
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.white.opacity(0.4))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// ─── Trend charts ─────────────────────────────────────────────────────────────

private func chartPoint(_ t: TimeInterval, _ pct: Double, window: ClosedRange<Date>, in size: CGSize) -> CGPoint {
    let span = window.upperBound.timeIntervalSince(window.lowerBound)
    let x = (t - window.lowerBound.timeIntervalSince1970) / span
    return CGPoint(x: size.width * CGFloat(min(max(x, 0), 1)),
                   y: size.height * (1 - CGFloat(min(max(pct, 0), 100)) / 100))
}

/// Area + line of a usage series, with an optional dashed forecast.
private struct SeriesPlot: View {
    let points: [CGPoint]
    let forecast: CGPoint?
    let color: Color
    let size: CGSize

    var body: some View {
        Path { p in
            p.move(to: CGPoint(x: points[0].x, y: size.height))
            points.forEach { p.addLine(to: $0) }
            p.addLine(to: CGPoint(x: points.last!.x, y: size.height))
            p.closeSubpath()
        }
        .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0)],
                             startPoint: .top, endPoint: .bottom))

        Path { p in
            p.move(to: points[0])
            points.dropFirst().forEach { p.addLine(to: $0) }
        }
        .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

        if let forecast {
            Path { p in
                p.move(to: points.last!)
                p.addLine(to: forecast)
            }
            .stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
        }

        Circle().fill(color).frame(width: 6, height: 6).position(points.last!)
    }
}

private struct CollectingText: View {
    var body: some View {
        Text("Collecting history…")
            .font(.system(size: 10))
            .foregroundColor(.white.opacity(0.25))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private func forecastEnd(_ projection: UsageProjection.Outcome, window: ClosedRange<Date>) -> (t: TimeInterval, pct: Double)? {
    switch projection {
    case .hitsLimit(let secs):     return (Date().timeIntervalSince1970 + secs, 100)
    case .lastsPastReset(let pct): return (window.upperBound.timeIntervalSince1970, pct)
    default:                       return nil
    }
}

/// Short (5-hour) window trend.
struct Sparkline: View {
    let samples: [UsageSample]
    let window: ClosedRange<Date>
    let projection: UsageProjection.Outcome
    let color: Color

    var body: some View {
        ChartFrame { size in
            if samples.count >= 2 {
                let pts = samples.map { chartPoint($0.t, $0.session, window: window, in: size) }
                SeriesPlot(points: pts,
                           forecast: forecastEnd(projection, window: window).map { chartPoint($0.t, $0.pct, window: window, in: size) },
                           color: color, size: size)
            } else {
                CollectingText()
            }
        }
    }
}

/// Weekly window trend with day dividers and the even-pace diagonal.
struct WeeklyChart: View {
    let samples: [UsageSample]
    let window: ClosedRange<Date>
    let color: Color
    var projection: UsageProjection.Outcome? = nil

    var body: some View {
        ChartFrame { size in
            ForEach(1..<7, id: \.self) { day in
                Path { p in
                    p.move(to: CGPoint(x: size.width * CGFloat(day) / 7, y: 0))
                    p.addLine(to: CGPoint(x: size.width * CGFloat(day) / 7, y: size.height))
                }
                .stroke(Color.white.opacity(0.06), lineWidth: 1)
            }

            Path { p in
                p.move(to: CGPoint(x: 0, y: size.height))
                p.addLine(to: CGPoint(x: size.width, y: 0))
            }
            .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

            if samples.count >= 2 {
                let pts = samples.map { chartPoint($0.t, $0.weekly, window: window, in: size) }
                SeriesPlot(points: pts,
                           forecast: projection.flatMap { forecastEnd($0, window: window) }
                               .map { chartPoint($0.t, $0.pct, window: window, in: size) },
                           color: color, size: size)
            } else {
                CollectingText()
            }
        }
    }
}

struct WeeklyDaysRow: View {
    let days: [DayUsage]

    private func value(_ day: DayUsage) -> String {
        guard let delta = day.delta else { return day.isFuture ? "" : "–" }
        return delta < 0.5 ? "0%" : "+\(Int(delta.rounded()))%"
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days) { day in
                VStack(spacing: 2) {
                    Text(Fmt.weekdayName(day.start))
                        .font(.system(size: 9, weight: day.isToday ? .bold : .medium))
                        .foregroundColor(.white.opacity(day.isToday ? 0.8 : 0.4))
                    Text(value(day))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(day.delta == nil ? .white.opacity(0.2) : .white.opacity(day.isToday ? 0.9 : 0.65))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(day.isToday ? 0.07 : 0)))
            }
        }
        .padding(.leading, chartLeading)
    }
}

// ─── Projection line ──────────────────────────────────────────────────────────

struct ProjectionLine: View {
    let outcome: UsageProjection.Outcome
    /// "5-hour limit" / "weekly limit"
    var limitName = "5-hour limit"

    private var content: (icon: String, text: String, color: Color) {
        switch outcome {
        case .collecting:
            return ("waveform", "Learning your pace…", .white.opacity(0.35))
        case .idle:
            return ("moon.zzz", "Idle — no recent usage", .white.opacity(0.45))
        case .limitReached:
            return ("exclamationmark.octagon.fill", "\(limitName.prefix(1).uppercased() + limitName.dropFirst()) reached", clRed)
        case .lastsPastReset:
            return ("checkmark.circle.fill", "Lasts past reset", clGreen)
        case .hitsLimit(let secs):
            let urgent = secs < 30 * 60
            return ("flame.fill", "~\(Fmt.duration(secs)) to limit", urgent ? clRed : clOrange)
        }
    }

    var body: some View {
        let c = content
        HStack(spacing: 5) {
            Image(systemName: c.icon).font(.system(size: 10))
            Text(c.text).font(.system(size: 11, weight: .medium))
        }
        .foregroundColor(c.color)
    }
}

// ─── Captions ─────────────────────────────────────────────────────────────────

private struct LegendSwatch: View {
    let color: Color
    let dashed: Bool
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            if dashed {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 1))
                    p.addLine(to: CGPoint(x: 12, y: 1))
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                .frame(width: 12, height: 2)
            } else {
                Capsule().fill(color).frame(width: 12, height: 2)
            }
            Text(text)
        }
    }
}

struct TrendCaption: View {
    let window: ClosedRange<Date>
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Window started \(Fmt.time(window.lowerBound))")
                Spacer()
                Text("Resets \(Fmt.time(window.upperBound))")
            }
            .font(.system(size: 9))
            .foregroundColor(.white.opacity(0.3))

            HStack(spacing: 12) {
                LegendSwatch(color: color, dashed: false, text: "Used so far")
                LegendSwatch(color: color.opacity(0.7), dashed: true, text: "Forecast at your current pace")
            }
            .font(.system(size: 9))
            .foregroundColor(.white.opacity(0.4))
        }
    }
}

struct WeeklyCaption: View {
    let window: ClosedRange<Date>
    let color: Color
    var showsForecast = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                LegendSwatch(color: color, dashed: false, text: "Used so far")
                LegendSwatch(color: .white.opacity(0.35), dashed: true, text: "Even pace")
                if showsForecast {
                    LegendSwatch(color: color.opacity(0.7), dashed: true, text: "Forecast")
                }
            }
            .font(.system(size: 9))
            .foregroundColor(.white.opacity(0.4))

            Text("Numbers show how much of your weekly limit each day used. Days start at the weekly reset (\(Fmt.time(window.lowerBound))); days before the app was running show –.")
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.3))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// ─── Tab bars ─────────────────────────────────────────────────────────────────

struct SegmentedBar<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String
    var tint: (Item) -> Color = { _ in .white }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                Button {
                    selection = item
                } label: {
                    Text(label(item))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(selection == item ? tint(item).opacity(0.95) : .white.opacity(0.4))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(selection == item ? Color.white.opacity(0.1) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11).fill(bgCard))
    }
}

struct PillPicker<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                Button {
                    selection = item
                } label: {
                    Text(label(item))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(selection == item ? .black : .white.opacity(0.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(selection == item ? Color.white.opacity(0.85) : Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
