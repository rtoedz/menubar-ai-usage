import AppKit
import SwiftUI

/// Borderless panel that can take key focus, so SwiftUI buttons and menus work
/// inside it without activating the app.
private final class UsagePanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private static let panelWidth: CGFloat = 320
    private static let panelGap: CGFloat = 6

    private var statusItem: NSStatusItem!
    private let store = UsageStore()
    private var appearanceObservation: NSKeyValueObservation?

    // The popover is a plain panel positioned once, when it opens, instead of an
    // NSPopover anchored to the status item. NSPopover keeps re-anchoring to the
    // item's window, and whenever the menu bar hides (full-screen apps, auto-hide)
    // that window sits above the screen — so any layout change in the open popover
    // threw it to the top-left corner.
    private var panel: UsagePanel?
    private var clickMonitor: Any?
    private var panelTop: CGFloat = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar-only: no Dock icon. (Info.plist LSUIElement covers the
        // bundled app; this reinforces it for `swift run`.)
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        setupPanel()

        // Debug aid: `AUB_DUMP=1` fetches once, prints what each provider
        // returned (never tokens) and quits.
        if Env.has("AUB_DUMP") {
            Task { await dumpAndQuit() }
            return
        }

        store.onTitleChange = { [weak self] in self?.updateTitle() }
        store.alerts.onAlert = { [weak self] event in self?.blink(event) }
        updateTitle()
        store.start()

        // Debug aid: exercise the login-item registration and log the result.
        if let v = ProcessInfo.processInfo.environment["AUB_TEST_LOGIN"] {
            let result = store.setLaunchAtLogin(v != "0")
            NSLog("AIUsageBar login-item enabled -> %@", String(result))
        }

        if let path = ProcessInfo.processInfo.environment["AUB_RENDER"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.renderPopover(to: path)
            }
        }

        // Debug aid: render the popover UI in a fixed standalone window so it
        // can be screenshotted regardless of the notch / menu-bar crowding.
        if ProcessInfo.processInfo.environment["AUB_DEBUG_POPOVER"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.showDebugWindow()
            }
        }
    }

    private var debugWindow: NSWindow?

    private func dumpAndQuit() async {
        await store.fetchAll(force: true)
        store.pricing.refreshIfNeeded()
        for _ in 0..<150 where store.pricing.updatedAt == nil {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        for c in store.active {
            c.refreshModels()
        }
        while store.active.contains(where: { $0.modelsIndexing }) {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        for c in store.active {
            var lines = ["[\(c.id.rawValue)] auth=\(c.auth) error=\(c.errorMessage ?? "-") rateLimited=\(c.rateLimitedUntil.map { Fmt.relativeUntil($0) } ?? "-")"]
            if let s = c.snapshot {
                lines.append("  source=\(s.source) plan=\(s.plan ?? "-") fetched=\(Fmt.relativeSince(s.fetchedAt))")
                for w in s.windows {
                    lines.append("  window \(w.kind) \(w.percent)% length=\(Int(w.length / 3600))h resets=\(Fmt.relativeUntil(w.resetsAt)) active=\(w.active)")
                }
                for r in s.extraRows { lines.append("  row \(r.title) \(r.percent)%") }
                if let cr = s.credits { lines.append("  credits enabled=\(cr.enabled) balance=\(cr.balance ?? "-") spent=\(cr.spent ?? "-")") }
            }
            let pricing = store.pricing
            let week = ModelsSummary.make(from: [(c.id, c.modelBuckets)], since: Date().addingTimeInterval(-7 * 86400),
                                          price: { pricing.price(for: $0) })
            lines.append("  models(7d) requests=\(week.total.requests) tokens=\(Fmt.tokens(week.total.total)) cacheHit=\(week.cacheHitRate.map(Fmt.percent) ?? "-") apiValue=\(Fmt.dollars(week.cost)) unpriced=\(Fmt.tokens(week.unpricedTokens))")
            for m in week.models.prefix(5) { lines.append("    \(m.name): \(Fmt.tokens(m.counts.total)) / \(m.counts.requests) req / \(m.cost.map(Fmt.dollars) ?? "no price")") }
            for d in c.snapshot?.details ?? [] { lines.append("  detail: \(d.text)") }
            for p in week.projects.prefix(5) { lines.append("    project \(p.name): \(Fmt.tokens(p.tokens))") }
            print(lines.joined(separator: "\n"))
        }
        print("pricing: \(store.pricing.prices.count) models, updated \(store.pricing.updatedAt.map(Fmt.relativeSince) ?? "never")")
        if let advice = Advice.make(store.active) { print("advice: \(advice.text)") }
        let dark = StatusTitle.make(store: store, dark: true).string
        print("title: \(dark.replacingOccurrences(of: "\u{FFFC}", with: "[icon]"))")
        if let path = Env.value("AUB_RENDER_TITLE") { renderTitle(to: path) }
        fflush(stdout)
        NSApp.terminate(nil)
    }

    /// Debug aid: render the popover straight to a PNG (needs no screen-recording
    /// permission) and quit. `AUB_RENDER=/path/out.png`.
    private func renderPopover(to path: String) {
        let renderer = ImageRenderer(content: styled(PopoverView(store: store)).environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { NSLog("AIUsageBar render failed"); NSApp.terminate(nil); return }
        try? png.write(to: URL(fileURLWithPath: path))
        NSApp.terminate(nil)
    }

    /// Debug aid: the menu bar title on a dark and a light bar, for every mode.
    private func renderTitle(to path: String) {
        let modes = TitleMode.allCases
        let rowH: CGFloat = 24, width: CGFloat = 260
        let size = NSSize(width: width * 2, height: rowH * CGFloat(modes.count))
        let saved = store.titleMode
        var rows: [(NSAttributedString, NSAttributedString)] = []
        for m in modes {
            store.titleMode = m
            rows.append((StatusTitle.make(store: store, dark: true), StatusTitle.make(store: store, dark: false)))
        }
        store.titleMode = saved
        let image = NSImage(size: size, flipped: true) { _ in
            for (i, row) in rows.enumerated() {
                let y = CGFloat(i) * rowH
                NSColor(white: 0.12, alpha: 1).setFill()
                NSRect(x: 0, y: y, width: width, height: rowH).fill()
                NSColor(white: 0.93, alpha: 1).setFill()
                NSRect(x: width, y: y, width: width, height: rowH).fill()
                row.0.draw(at: NSPoint(x: 8, y: y + 4))
                row.1.draw(at: NSPoint(x: width + 8, y: y + 4))
            }
            return true
        }
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    private func showDebugWindow() {
        let host = NSHostingController(rootView: PopoverView(store: store))
        host.sizingOptions = [.preferredContentSize]
        let win = NSWindow(contentViewController: host)
        win.styleMask = [.titled, .closable]
        win.title = "AIUsageBar (debug)"
        win.setFrameOrigin(NSPoint(x: 200, y: 400))
        win.makeKeyAndOrderFront(nil)
        win.level = .floating
        debugWindow = win
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
    }

    // MARK: Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.font = StatusTitle.font
        button.imagePosition = .noImage
        // Icons are tinted for the menu bar's appearance (light or dark wallpaper).
        appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.updateTitle() }
        }
        button.action = #selector(handleClick)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.target = self
    }

    /// Blinks the menu bar item a few times and leaves a tooltip naming the limit.
    private func blink(_ event: AlertMonitor.Event) {
        guard let button = statusItem?.button else { return }
        button.toolTip = "\(event.provider.name) \(event.window.title) limit at \(Int(event.window.percent))%"
        var flips = 0
        Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { timer in
            MainActor.assumeIsolated {
                flips += 1
                button.alphaValue = flips % 2 == 1 ? 0.25 : 1
                if flips >= 8 { button.alphaValue = 1; timer.invalidate() }
            }
        }
    }

    private func updateTitle() {
        guard let button = statusItem?.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        button.attributedTitle = StatusTitle.make(store: store, dark: dark)
    }

    @objc private func handleClick() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            closePanel()
            showContextMenu()
        } else {
            togglePanel()
        }
    }

    // MARK: Context menu (right-click)

    private func showContextMenu() {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: "Refresh", action: #selector(refreshData), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit AI Usage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func refreshData() {
        Task { await store.fetchAll(force: true) }
    }

    // MARK: Panel

    private func styled<V: View>(_ content: V) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    }

    private func setupPanel() {
        let host = NSHostingView(rootView: styled(PopoverView(store: store) { [weak self] height in
            self?.resizePanel(to: height)
        }))
        host.sizingOptions = []

        let panel = UsagePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.onCancel = { [weak self] in self?.closePanel() }
        self.panel = panel
    }

    private func togglePanel() {
        if panel?.isVisible == true {
            closePanel()
        } else {
            showPanel()
            Task { await store.fetchAll() }
        }
    }

    private func showPanel() {
        guard let panel, let buttonWindow = statusItem.button?.window else { return }
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens[0]

        // The item's window sits above the screen while the menu bar is hidden, so
        // fall back to the click position for the horizontal anchor.
        let onScreen = buttonWindow.frame.maxY <= screen.frame.maxY + 1
        let anchorX = onScreen ? buttonWindow.frame.midX : NSEvent.mouseLocation.x

        let barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        panelTop = screen.frame.maxY - barHeight - Self.panelGap

        let visible = screen.visibleFrame
        let x = min(max(anchorX - Self.panelWidth / 2, visible.minX + 8),
                    visible.maxX - Self.panelWidth - 8)
        let height = panel.frame.height
        panel.setFrame(NSRect(x: x, y: panelTop - height, width: Self.panelWidth, height: height), display: true)
        panel.orderFrontRegardless()
        panel.makeKey()

        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
    }

    private func closePanel() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        panel?.orderOut(nil)
    }

    /// Keeps the top edge fixed and grows or shrinks downward with the content.
    private func resizePanel(to height: CGFloat) {
        guard let panel else { return }
        let h = ceil(height)
        guard panel.frame.height != h else { return }
        var frame = panel.frame
        let top = panel.isVisible ? panelTop : frame.maxY
        frame.size = NSSize(width: Self.panelWidth, height: h)
        frame.origin.y = top - h
        panel.setFrame(frame, display: true)
    }
}
