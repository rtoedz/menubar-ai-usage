import AppKit

/// Builds the menu bar title: `[icon] 61%  [icon] 12%`, colored orange from
/// 61% and red from 86%. Icons are tinted for the menu bar's own appearance,
/// so the caller rebuilds the title when that appearance changes.
@MainActor
enum StatusTitle {
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    private static let iconSize: CGFloat = 14

    static func make(store: UsageStore, dark: Bool) -> NSAttributedString {
        let base: NSColor = dark ? .white : .black
        // A service that was never set up (not installed / not signed in) is left
        // out of the title so a Codex-only or Claude-only user sees just theirs.
        // Expired stays visible as "–": it needs attention.
        let enabled = store.active
        let connected = enabled.filter { if case .missing = $0.auth { return false }; return true }
        let active = connected.isEmpty ? enabled : connected
        let out = NSMutableAttributedString()

        func piece(_ c: ProviderController) -> NSAttributedString {
            let s = NSMutableAttributedString()
            s.append(icon(c.id, color: base))
            let (text, color) = value(c, window: store.titleWindow(c.id), withReset: store.showsTimeLeft(c.id))
            s.append(NSAttributedString(string: " " + text, attributes: [
                .font: font, .foregroundColor: color ?? base, .baselineOffset: 0,
            ]))
            return s
        }

        var mode = store.titleMode
        if (mode == .claude && !store.isEnabled(.claude)) || (mode == .codex && !store.isEnabled(.codex)) {
            mode = .both
        }
        if active.count == 1 && mode == .both { mode = .highest }

        switch mode {
        case .both:
            for (i, c) in active.enumerated() {
                if i > 0 { out.append(separator(store.separator, color: base)) }
                out.append(piece(c))
            }
        case .claude, .codex:
            out.append(piece(store.controller(mode == .claude ? .claude : .codex)))
        case .highest:
            let best = active.max { percent($0, store) ?? -1 < percent($1, store) ?? -1 } ?? active.first
            if let best { out.append(piece(best)) }
        }
        return out
    }

    /// A thin dimmed rule or dot between the readings; plain spacing for `.none`.
    private static func separator(_ style: TitleSeparator, color: NSColor) -> NSAttributedString {
        let space = NSAttributedString(string: style == .none ? "   " : "  ", attributes: [.font: font])
        guard style != .none else { return space }
        let dim = color.withAlphaComponent(0.4)
        let out = NSMutableAttributedString(attributedString: space)
        let attachment = NSTextAttachment()
        let height = (font.capHeight + 4).rounded()
        let width: CGFloat = style == .line ? 1 : 3
        let h = style == .line ? height : 3
        attachment.image = NSImage(size: NSSize(width: width, height: h), flipped: false) { rect in
            dim.setFill()
            if style == .line { rect.fill() } else { NSBezierPath(ovalIn: rect).fill() }
            return true
        }
        attachment.bounds = CGRect(x: 0, y: ((font.capHeight - h) / 2).rounded(), width: width, height: h)
        out.append(NSAttributedString(attachment: attachment))
        out.append(space)
        return out
    }

    private static func percent(_ c: ProviderController, _ store: UsageStore) -> Double? {
        guard c.auth != .expired || c.showsExpiredFallback else { return nil }
        if case .missing = c.auth { return nil }
        return c.snapshot.map { snap in
            guard let t = snap.titleWindow(store.titleWindow(c.id)), t.live else { return 0 }
            return t.window.percent
        }
    }

    /// "61%" / "61% · 2h 8m" / "–" / "…", and the warning color, if any.
    private static func value(_ c: ProviderController, window: TitleWindow, withReset: Bool) -> (String, NSColor?) {
        if case .missing = c.auth { return ("–", nil) }
        if c.auth == .expired && !c.showsExpiredFallback { return ("–", nil) }
        guard let snap = c.snapshot else { return ("…", nil) }
        guard let t = snap.titleWindow(window), t.live else { return ("0%", nil) }
        let w = t.window
        var text = "\(Int(w.percent.rounded()))%"
        if withReset, let r = w.resetsAt { text += " · \(Fmt.relativeUntil(r))" }
        let color: NSColor? = w.percent >= 86 ? .systemRed : w.percent >= 61 ? .systemOrange : nil
        return (text, color)
    }

    private static func icon(_ id: ProviderID, color: NSColor) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = ProviderIcons.image(id, size: iconSize, color: color)
        // Center the glyph on the digits.
        let y = (font.capHeight - iconSize) / 2
        attachment.bounds = CGRect(x: 0, y: y.rounded(), width: iconSize, height: iconSize)
        return NSAttributedString(attachment: attachment)
    }
}

/// Monochrome provider glyphs. These are simple original marks, not the
/// companies' logos. To use a different icon locally, drop `claude.pdf` /
/// `codex.pdf` (or `.png`) into `~/Library/Application Support/AIUsageBar/Icons/`
/// or the app's `Contents/Resources/Icons/`; it is used as a template (shape only).
@MainActor
enum ProviderIcons {
    private static var overrides: [ProviderID: NSImage?] = [:]

    static func image(_ id: ProviderID, size: CGFloat, color: NSColor) -> NSImage {
        let custom = override(id)
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            if let custom {
                custom.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
            } else {
                color.set()
                switch id {
                case .claude: drawClaude(in: rect)
                case .codex:  drawCodex(in: rect)
                }
            }
            return true
        }
    }

    private static func override(_ id: ProviderID) -> NSImage? {
        if let cached = overrides[id] { return cached }
        var dirs: [URL] = []
        if let support = Paths.supportDir { dirs.append(support.appendingPathComponent("Icons")) }
        if let res = Bundle.main.resourceURL { dirs.append(res.appendingPathComponent("Icons")) }
        var found: NSImage?
        search: for dir in dirs {
            for ext in ["pdf", "png"] {
                let url = dir.appendingPathComponent("\(id.rawValue).\(ext)")
                if let img = NSImage(contentsOf: url) { found = img; break search }
            }
        }
        overrides[id] = .some(found)
        return found
    }

    /// Six-spoke asterisk with rounded ends.
    private static func drawClaude(in rect: NSRect) {
        let c = NSPoint(x: rect.midX, y: rect.midY)
        let r = rect.width * 0.42
        let path = NSBezierPath()
        path.lineWidth = rect.width * 0.15
        path.lineCapStyle = .round
        for i in 0..<3 {
            let a = CGFloat(i) * .pi / 3 + .pi / 2
            path.move(to: NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r))
            path.line(to: NSPoint(x: c.x - cos(a) * r, y: c.y - sin(a) * r))
        }
        path.stroke()
    }

    /// Rounded terminal frame with a `>_` prompt.
    private static func drawCodex(in rect: NSRect) {
        let w = rect.width
        let frame = NSBezierPath(roundedRect: rect.insetBy(dx: w * 0.06, dy: w * 0.06),
                                 xRadius: w * 0.22, yRadius: w * 0.22)
        frame.lineWidth = w * 0.1
        frame.stroke()

        let prompt = NSBezierPath()
        prompt.lineWidth = w * 0.11
        prompt.lineCapStyle = .round
        prompt.lineJoinStyle = .round
        prompt.move(to: NSPoint(x: w * 0.28, y: w * 0.66))
        prompt.line(to: NSPoint(x: w * 0.45, y: w * 0.5))
        prompt.line(to: NSPoint(x: w * 0.28, y: w * 0.34))
        prompt.move(to: NSPoint(x: w * 0.54, y: w * 0.32))
        prompt.line(to: NSPoint(x: w * 0.74, y: w * 0.32))
        prompt.stroke()
    }
}
