import AppKit
import Combine
import Foundation
import ServiceManagement

/// App-wide state: the provider controllers, which ones are enabled, polling
/// timers, launch at login and the menu bar title mode.
@MainActor
final class UsageStore: ObservableObject {
    let controllers: [ProviderController]
    let pricing = PricingStore(persistent: !Env.mock)

    @Published var titleMode: TitleMode {
        didSet {
            UserDefaults.standard.set(titleMode.rawValue, forKey: Self.titleModeKey)
            onTitleChange?()
        }
    }

    @Published var separator: TitleSeparator {
        didSet {
            UserDefaults.standard.set(separator.rawValue, forKey: Self.separatorKey)
            onTitleChange?()
        }
    }

    @Published private(set) var enabled: Set<ProviderID>

    /// Providers whose menu bar reading includes the time until reset
    /// ("61% · 2h 8m"). Claude on by default (5-hour window); Codex off, since
    /// its window is usually weekly and the countdown changes slowly.
    @Published private(set) var timeLeft: Set<ProviderID>

    /// Which window each provider's menu bar reading follows. Claude defaults to
    /// the 5-hour window, Codex to whichever is closest to its limit.
    @Published private(set) var titleWindows: [ProviderID: TitleWindow]
    @Published var alertsOn: Bool {
        didSet { UserDefaults.standard.set(alertsOn, forKey: Self.alertsKey) }
    }
    let alerts = AlertMonitor()

    /// Called whenever the menu bar title may have changed.
    var onTitleChange: (() -> Void)?

    private static let titleModeKey = "titleMode"
    private static let separatorKey = "titleSeparator"
    private static let enabledKey = "enabledProviders"
    private static let timeLeftKey = "timeLeftProviders"
    private static let titleWindowsKey = "titleWindows"
    private static let alertsKey = "limitAlerts"
    private let mock = Env.mock
    private var timer: Timer?
    private var countdownTimer: Timer?
    private var forward: [AnyCancellable] = []
    private var wakeObserver: NSObjectProtocol?

    init() {
        let persistent = !Env.mock
        controllers = [
            ProviderController(provider: ClaudeProvider(persistent: persistent), mock: Env.mock),
            ProviderController(provider: CodexProvider(persistent: persistent), mock: Env.mock),
        ]
        titleMode = UserDefaults.standard.string(forKey: Self.titleModeKey).flatMap(TitleMode.init(rawValue:)) ?? .both
        separator = UserDefaults.standard.string(forKey: Self.separatorKey).flatMap(TitleSeparator.init(rawValue:)) ?? .line
        if let forced = Env.providers {
            enabled = forced
        } else if let stored = UserDefaults.standard.stringArray(forKey: Self.enabledKey) {
            let set = Set(stored.compactMap(ProviderID.init(rawValue:)))
            enabled = set.isEmpty ? Set(ProviderID.allCases) : set
        } else {
            enabled = Set(ProviderID.allCases)
        }
        if let stored = UserDefaults.standard.stringArray(forKey: Self.timeLeftKey) {
            timeLeft = Set(stored.compactMap(ProviderID.init(rawValue:)))
        } else {
            timeLeft = [.claude]
        }
        var windows: [ProviderID: TitleWindow] = [.claude: .short, .codex: .auto]
        if let stored = UserDefaults.standard.dictionary(forKey: Self.titleWindowsKey) as? [String: String] {
            for (k, v) in stored {
                if let id = ProviderID(rawValue: k), let w = TitleWindow(rawValue: v) { windows[id] = w }
            }
        }
        titleWindows = windows
        alertsOn = UserDefaults.standard.object(forKey: Self.alertsKey) as? Bool ?? true
        // Views observe the store; pass every controller change through.
        forward.append(pricing.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        for c in controllers {
            c.onChange = { [weak self, weak c] in
                guard let self else { return }
                if let c, !Env.mock || Env.has("AUB_ALERT_TEST") {
                    self.alerts.check(c, enabled: self.alertsOn && self.isEnabled(c.id))
                }
                self.onTitleChange?()
            }
            forward.append(c.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() })
        }
    }

    func controller(_ id: ProviderID) -> ProviderController {
        controllers.first { $0.id == id }!
    }

    /// Enabled controllers, in the fixed Claude, Codex order.
    var active: [ProviderController] { controllers.filter { enabled.contains($0.id) } }

    func isEnabled(_ id: ProviderID) -> Bool { enabled.contains(id) }

    /// At least one provider always stays on.
    func setEnabled(_ id: ProviderID, _ on: Bool) {
        var next = enabled
        if on { next.insert(id) } else { next.remove(id) }
        guard !next.isEmpty else { return }
        enabled = next
        UserDefaults.standard.set(next.map(\.rawValue).sorted(), forKey: Self.enabledKey)
        if on {
            Task { await controller(id).fetch(force: true) }
            controller(id).refreshModels()
        }
        onTitleChange?()
    }

    func showsTimeLeft(_ id: ProviderID) -> Bool { timeLeft.contains(id) }

    func setTimeLeft(_ id: ProviderID, _ on: Bool) {
        if on { timeLeft.insert(id) } else { timeLeft.remove(id) }
        UserDefaults.standard.set(timeLeft.map(\.rawValue).sorted(), forKey: Self.timeLeftKey)
        onTitleChange?()
    }

    func titleWindow(_ id: ProviderID) -> TitleWindow { titleWindows[id] ?? .auto }

    func setTitleWindow(_ id: ProviderID, _ window: TitleWindow) {
        titleWindows[id] = window
        UserDefaults.standard.set(
            Dictionary(uniqueKeysWithValues: titleWindows.map { ($0.key.rawValue, $0.value.rawValue) }),
            forKey: Self.titleWindowsKey)
        onTitleChange?()
    }

    var isLoading: Bool { active.contains { $0.isLoading } }

    // MARK: Lifecycle

    func start() {
        // Timers do not fire during sleep: refresh as soon as the Mac wakes
        // (after a moment, so the network is back).
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await self?.fetchAll(force: true)
                self?.controllers.forEach { $0.tick() }
                self?.onTitleChange?()
            }
        }
        pricing.refreshIfNeeded()
        Task { await fetchAll() }
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            refreshModels()
        }
        // Fresh data every 2 minutes.
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.fetchAll()
                self?.refreshModels()
                self?.pricing.refreshIfNeeded()
            }
        }
        // Countdowns every 60s without hitting the network.
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.controllers.forEach { $0.tick() }
                self?.onTitleChange?()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
    }

    func fetchAll(force: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for c in active {
                group.addTask { await c.fetch(force: force) }
            }
        }
    }

    func refreshModels() {
        active.forEach { $0.refreshModels() }
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    func setLaunchAtLogin(_ on: Bool) -> Bool {
        do {
            if on {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else {
                if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            }
        } catch {
            NSLog("AIUsageBar login item: %@", error.localizedDescription)
        }
        objectWillChange.send()
        return launchAtLogin
    }
}
