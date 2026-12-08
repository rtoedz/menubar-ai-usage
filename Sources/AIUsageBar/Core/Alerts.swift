import AppKit

/// Limit alerts without notifications (those need a Developer ID): a short
/// sound and a blinking menu bar item when a window crosses 80% or 95%.
/// Each level fires once per window, remembered across restarts.
@MainActor
final class AlertMonitor {
    struct Event {
        let provider: ProviderID
        let window: LimitWindow
        let level: Int
    }

    nonisolated static let levels = [80, 95]
    private static let firedKey = "alertsFired"

    /// Called for every alert; the AppDelegate blinks the status item.
    var onAlert: ((Event) -> Void)?
    private(set) var fired: [Event] = []

    /// The highest level reached that has not fired yet for this window.
    nonisolated static func levelToFire(percent: Double, alreadyFired: Int) -> Int? {
        levels.filter { percent >= Double($0) && $0 > alreadyFired }.max()
    }

    func check(_ c: ProviderController, enabled: Bool) {
        guard let snap = c.snapshot, snap.source != .cache else { return }
        var stored = UserDefaults.standard.dictionary(forKey: Self.firedKey) as? [String: Int] ?? [:]
        // Forget windows that have reset.
        let now = Date().timeIntervalSince1970
        stored = stored.filter { key, _ in
            (key.split(separator: "|").last.flatMap { Double($0) } ?? 0) > now
        }

        for w in snap.windows where w.active && w.kind != .other {
            guard let reset = w.resetsAt else { continue }
            // Reset times can drift by seconds between responses; round so the same window keeps one key.
            let key = "\(c.id.rawValue)|\(w.kind)|\(Int((reset.timeIntervalSince1970 / 600).rounded()) * 600)"
            guard let level = Self.levelToFire(percent: w.percent, alreadyFired: stored[key] ?? 0) else { continue }
            stored[key] = level
            guard enabled else { continue }
            let event = Event(provider: c.id, window: w, level: level)
            fired.append(event)
            NSSound(named: level >= 95 ? "Sosumi" : "Glass")?.play()
            onAlert?(event)
        }
        UserDefaults.standard.set(stored, forKey: Self.firedKey)
    }
}
