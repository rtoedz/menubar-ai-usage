import Foundation

/// Date and number formatting shared by providers and UI. Formatters are built
/// once: creating them per call was measurable on every countdown tick.
enum Fmt {
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = format
        return f
    }

    private static let weekdayTime = formatter("EEE h:mm a")
    private static let monthDay = formatter("MMM d")
    private static let clock = formatter("h:mm a")
    private static let weekday = formatter("EEE")
    private static let thousands: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()

    /// Parses ISO-8601 timestamps with or without fractional seconds of any
    /// length (Anthropic emits microseconds: "...:00.377755+00:00").
    static func parseDate(_ string: String?) -> Date? {
        guard let s = string, !s.isEmpty else { return nil }
        if let d = isoPlain.date(from: s) ?? isoFractional.date(from: s) { return d }
        // Strip the fraction (ISO8601DateFormatter only takes up to milliseconds).
        guard let dot = s.firstIndex(of: "."), s[s.index(after: dot)...].first?.isNumber == true else { return nil }
        var end = s.index(after: dot)
        while end < s.endIndex, s[end].isNumber { end = s.index(after: end) }
        return isoPlain.date(from: String(s[..<dot]) + String(s[end...]))
    }

    /// "2h 8m" / "47m" / "3d 4h": time remaining until a Date.
    static func relativeUntil(_ date: Date?) -> String {
        guard let date else { return "—" }
        return duration(date.timeIntervalSinceNow)
    }

    /// "2h 8m" / "47m" / "3d 4h": a length of time.
    static func duration(_ seconds: TimeInterval) -> String {
        let mins = max(0, Int(seconds / 60))
        let h = mins / 60, m = mins % 60
        if h >= 24 { return "\(h / 24)d \(h % 24)h" }
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    /// "Sat 9:00 AM": absolute weekday and time of a reset.
    static func absoluteReset(_ date: Date?) -> String {
        guard let date else { return "—" }
        return (date.timeIntervalSinceNow > 8 * 86400 ? monthDay : weekdayTime).string(from: date)
    }

    /// "just now" / "2m ago" / "1h 30m ago"
    static func relativeSince(_ date: Date) -> String {
        let secs = Int(-date.timeIntervalSinceNow)
        if secs < 10 { return "just now" }
        if secs < 60 { return "\(secs)s ago" }
        let mins = secs / 60
        if mins < 60 { return "\(mins)m ago" }
        let h = mins / 60, m = mins % 60
        if h >= 48 { return "\(h / 24)d ago" }
        return m > 0 ? "\(h)h \(m)m ago" : "\(h)h ago"
    }

    /// "9:41 AM"
    static func time(_ date: Date) -> String { clock.string(from: date) }

    /// "Mon"
    static func weekdayName(_ date: Date) -> String { weekday.string(from: date) }

    /// "since 9:41 AM" / "since Mon 9:41 AM"
    static func since(_ date: Date) -> String {
        "since \((Calendar.current.isDateInToday(date) ? clock : weekdayTime).string(from: date))"
    }

    /// "1.2M" / "340.5K" / "812"
    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.1fB", Double(n) / 1_000_000_000)
        case 1_000_000...:     return String(format: "%.1fM", Double(n) / 1_000_000)
        case 1_000...:         return String(format: "%.1fK", Double(n) / 1_000)
        default:               return "\(n)"
        }
    }

    /// "$0.42" / "$12.30" / "$1,240"
    static func dollars(_ v: Double) -> String {
        if v >= 1000 { return "$" + (thousands.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v))") }
        return String(format: "$%.2f", v)
    }

    /// "<1%" / "42%" from a 0–1 fraction.
    static func percent(_ fraction: Double) -> String {
        let pct = fraction * 100
        return pct > 0 && pct < 1 ? "<1%" : "\(Int(pct.rounded()))%"
    }
}
