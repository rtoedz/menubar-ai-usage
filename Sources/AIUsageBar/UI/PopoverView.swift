import SwiftUI

enum PopoverTab: String, CaseIterable, Identifiable {
    case overview, claude, codex, models

    var id: String { rawValue }

    var label: String {
        switch self {
        case .overview: return "Overview"
        case .claude:   return "Claude"
        case .codex:    return "Codex"
        case .models:   return "Models"
        }
    }

    var provider: ProviderID? {
        switch self {
        case .claude: return .claude
        case .codex:  return .codex
        default:      return nil
        }
    }

    init(_ id: ProviderID) { self = id == .claude ? .claude : .codex }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    /// Reports the content height so the host can resize the panel itself.
    var onHeightChange: (CGFloat) -> Void = { _ in }

    @AppStorage("popoverTab") private var storedTab: PopoverTab = .overview

    /// `AUB_TAB=overview|claude|codex|models` picks the tab for a render.
    private static let forcedTab = Env.value("AUB_TAB").flatMap(PopoverTab.init(rawValue:))

    private var tabs: [PopoverTab] {
        let providers = store.active.map { PopoverTab($0.id) }
        return (providers.count > 1 ? [.overview] : []) + providers + [.models]
    }

    private var tab: PopoverTab {
        let wanted = Self.forcedTab ?? storedTab
        return tabs.contains(wanted) ? wanted : tabs[0]
    }

    @State private var contentHeight: CGFloat = 0

    /// Room below the menu bar; taller content scrolls instead of running off screen.
    private var maxHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(300, screen - 16)
    }

    var body: some View {
        if snapshotMode {
            content
        } else {
            ScrollView(.vertical, showsIndicators: contentHeight > maxHeight) {
                content
            }
            .frame(width: popoverWidth, height: min(max(contentHeight, 1), maxHeight))
            .background(bgMain)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            SegmentedBar(items: tabs, selection: Binding(get: { tab }, set: { storedTab = $0 }),
                         label: \.label, tint: { $0.provider?.accent ?? .white })

            switch tab {
            case .overview:
                OverviewTab(store: store) { storedTab = PopoverTab($0) }
            case .claude, .codex:
                ProviderUsageTab(c: store.controller(tab.provider!))
            case .models:
                ModelsTab(store: store)
            }

            footer
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(width: popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(bgMain)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            guard height > 0 else { return }
            contentHeight = height
            onHeightChange(min(height, maxHeight))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("AI Usage")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
            Spacer()
            Button {
                Task { await store.fetchAll(force: true) }
            } label: {
                if store.isLoading {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .tint(.white.opacity(0.8))
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.45))
                }
            }
            .buttonStyle(.plain)
            .help("Refresh")
        }
        .padding(.bottom, 2)
    }

    /// The selected provider's age; elsewhere the oldest data shown.
    private var updated: String {
        if let p = tab.provider { return store.controller(p).lastUpdated }
        let dates = store.active.compactMap { $0.snapshot?.fetchedAt }
        return dates.min().map(Fmt.relativeSince) ?? "never"
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Updated \(updated)")
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.28))
            Spacer()
            if snapshotMode {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.55))
            } else {
                Menu {
                    Toggle("Launch at Login", isOn: Binding(
                        get: { store.launchAtLogin },
                        set: { store.setLaunchAtLogin($0) }))
                    Picker("Menu Bar Shows", selection: $store.titleMode) {
                        ForEach(TitleMode.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Separator", selection: $store.separator) {
                        ForEach(TitleSeparator.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Sound at 80% / 95%", isOn: $store.alertsOn)
                    Menu("Menu Bar Limit") {
                        ForEach(ProviderID.allCases) { id in
                            Picker(id.name, selection: Binding(
                                get: { store.titleWindow(id) },
                                set: { store.setTitleWindow(id, $0) })) {
                                ForEach(TitleWindow.allCases) { Text($0.label).tag($0) }
                            }
                        }
                    }
                    Menu("Show Time Left") {
                        ForEach(ProviderID.allCases) { id in
                            Toggle(id.name, isOn: Binding(
                                get: { store.showsTimeLeft(id) },
                                set: { store.setTimeLeft(id, $0) }))
                        }
                    }
                    Divider()
                    ForEach(ProviderID.allCases) { id in
                        Toggle("Show \(id.name)", isOn: Binding(
                            get: { store.isEnabled(id) },
                            set: { store.setEnabled(id, $0) }))
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.55))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
        }
        .padding(.top, 2)
    }
}
