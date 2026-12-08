import Foundation

/// One recorded reading. `session` is the short (5-hour) window, `weekly` the
/// weekly window; a provider without a short window records 0 there.
struct UsageSample: Codable {
    let t: TimeInterval
    let session: Double
    let weekly: Double
}

enum UsageProjection {
    enum Outcome: Equatable {
        case collecting
        case idle
        case limitReached
        case lastsPastReset(projectedAtReset: Double)
        case hitsLimit(in: TimeInterval)
    }

    struct Tuning {
        /// How far back the trend line looks.
        let lookback: TimeInterval
        /// Minimum time between the first and last recent sample.
        let minSpan: TimeInterval
        /// Slower than this (percentage points per hour) counts as idle.
        let idlePerHour: Double

        static let short = Tuning(lookback: 45 * 60, minSpan: 300, idlePerHour: 0.1)
        static let weekly = Tuning(lookback: 12 * 3600, minSpan: 3600, idlePerHour: 0.02)
    }

    /// Fits a line through the recent samples and extrapolates to the reset.
    /// `samples` must already be restricted to the current window.
    static func evaluate(samples: [UsageSample], now: Date, resetsAt: Date,
                         value: (UsageSample) -> Double = { $0.session },
                         tuning: Tuning = .short) -> Outcome {
        guard let last = samples.last else { return .collecting }
        let lastValue = value(last)
        if lastValue >= 100 { return .limitReached }

        let cutoff = now.timeIntervalSince1970 - tuning.lookback
        let recent = samples.filter { $0.t >= cutoff }
        guard recent.count >= 2,
              let first = recent.first,
              last.t - first.t >= tuning.minSpan
        else { return .collecting }

        let n = Double(recent.count)
        let meanT = recent.map(\.t).reduce(0, +) / n
        let meanP = recent.map(value).reduce(0, +) / n
        var num = 0.0, den = 0.0
        for s in recent {
            num += (s.t - meanT) * (value(s) - meanP)
            den += (s.t - meanT) * (s.t - meanT)
        }
        guard den > 0 else { return .collecting }

        let perSecond = num / den
        if perSecond * 3600 < tuning.idlePerHour { return .idle }

        let secondsToLimit = (100 - lastValue) / perSecond
        let hitAt = last.t + secondsToLimit
        if hitAt > resetsAt.timeIntervalSince1970 {
            let projected = lastValue + perSecond * (resetsAt.timeIntervalSince1970 - last.t)
            return .lastsPastReset(projectedAtReset: min(projected, 100))
        }
        return .hitsLimit(in: max(0, hitAt - now.timeIntervalSince1970))
    }
}

@MainActor
final class UsageHistoryStore {
    private static let retention: TimeInterval = 8 * 24 * 3600
    private static let minGap: TimeInterval = 30

    private let fileURL: URL?
    private(set) var samples: [UsageSample] = []

    /// `fileURL` nil keeps history in memory only (mock mode).
    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([UsageSample].self, from: data) {
            samples = decoded
        }
    }

    func seed(_ seeded: [UsageSample]) {
        samples = seeded
    }

    func record(session: Double, weekly: Double, at date: Date = Date()) {
        let t = date.timeIntervalSince1970
        if let last = samples.last, t - last.t < Self.minGap { return }
        samples.append(UsageSample(t: t, session: session, weekly: weekly))
        let cutoff = Date().timeIntervalSince1970 - Self.retention
        samples.removeAll { $0.t < cutoff }
        save()
    }

    private func save() {
        guard let fileURL, let data = try? JSONEncoder().encode(samples) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
