import AppKit
import SwiftUI

/// Model for the vertical tab sidebar (`macos-tab-sidebar`).
///
/// Tabs stay native macOS tabs (each tab is an `NSWindow` in an
/// `NSWindowTabGroup`); the sidebar is only a different view of that group.
/// Every window in a group owns its own model and renders its own copy of
/// the sidebar, which is fine because only the selected tab is visible.
final class TerminalTabSidebarModel: ObservableObject {
    struct Tab: Identifiable, Equatable {
        let id: ObjectIdentifier
        let title: String
        let isSelected: Bool
        let index: Int
    }

    @Published private(set) var tabs: [Tab] = []

    private weak var window: NSWindow?
    private weak var observedGroup: NSWindowTabGroup?
    private var groupObservations: [NSKeyValueObservation] = []
    private var titleObservations: [NSKeyValueObservation] = []
    private var notificationTokens: [NSObjectProtocol] = []
    private var refreshScheduled = false

    deinit {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
    }

    func attach(to window: NSWindow) {
        self.window = window

        // Tab membership and selection are KVO-observed on the tab group, but
        // windows can also move between groups (drag a tab out), so we also
        // refresh whenever any window changes key/main state or closes.
        let center = NotificationCenter.default
        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification,
        ] {
            notificationTokens.append(center.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                self?.scheduleRefresh()
            })
        }

        scheduleRefresh()
    }

    // MARK: Actions

    func select(_ id: ObjectIdentifier) {
        guard let target = tabWindow(for: id) else { return }
        target.tabGroup?.selectedWindow = target
        target.makeKeyAndOrderFront(nil)
    }

    func close(_ id: ObjectIdentifier) {
        guard let target = tabWindow(for: id),
              let controller = target.windowController as? TerminalController else { return }

        // Select the tab first so a close confirmation sheet is visible.
        select(id)
        DispatchQueue.main.async {
            controller.closeTab(nil)
        }
    }

    func newTab() {
        guard let window else { return }
        let selected = window.tabGroup?.selectedWindow ?? window
        (selected.windowController as? TerminalController)?.newTab(nil)
    }

    // MARK: Refresh

    private func tabWindow(for id: ObjectIdentifier) -> NSWindow? {
        guard let window else { return nil }
        let windows = window.tabGroup?.windows ?? [window]
        return windows.first { ObjectIdentifier($0) == id }
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true

        // Coalesce bursts of notifications and let AppKit finish updating the
        // tab group before reading it.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        guard let window else {
            tabs = []
            return
        }

        let group = window.tabGroup
        if group !== observedGroup {
            observeGroup(group)
        }

        let windows = group?.windows ?? [window]
        let selected = group?.selectedWindow ?? window
        observeTitles(of: windows)

        let newTabs = windows.enumerated().map { index, tabWindow in
            Tab(
                id: ObjectIdentifier(tabWindow),
                title: tabWindow.title.isEmpty ? "Terminal" : tabWindow.title,
                isSelected: tabWindow === selected,
                index: index
            )
        }
        if newTabs != tabs { tabs = newTabs }

        // AppKit may re-add the native tab bar when the group changes.
        (window as? TerminalWindow)?.hideNativeTabBarIfNeeded()
    }

    private func observeGroup(_ group: NSWindowTabGroup?) {
        observedGroup = group
        groupObservations = []
        guard let group else { return }

        let handler: (NSWindowTabGroup, Any) -> Void = { [weak self] _, _ in
            self?.scheduleRefresh()
        }
        groupObservations = [
            group.observe(\.windows, changeHandler: handler),
            group.observe(\.selectedWindow, changeHandler: handler),
        ]
    }

    private func observeTitles(of windows: [NSWindow]) {
        titleObservations = windows.map { tabWindow in
            tabWindow.observe(\.title) { [weak self] _, _ in
                self?.scheduleRefresh()
            }
        }
    }
}

/// The vertical tab list shown on the left of a terminal window.
struct TerminalTabSidebar: View {
    @ObservedObject var model: TerminalTabSidebarModel
    let foreground: Color
    let background: Color
    let accent: Color
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.tabs) { tab in
                TerminalTabSidebarRow(
                    tab: tab,
                    foreground: foreground,
                    accent: accent,
                    onSelect: { model.select(tab.id) },
                    onClose: { model.close(tab.id) }
                )
            }

            TerminalTabSidebarNewTabRow(foreground: foreground) {
                model.newTab()
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(background)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(foreground.opacity(0.07))
                .frame(width: 1)
        }
    }
}

private struct TerminalTabSidebarRow: View {
    let tab: TerminalTabSidebarModel.Tab
    let foreground: Color
    let accent: Color
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(accent)
                .frame(width: 2, height: 14)
                .opacity(tab.isSelected ? 1 : 0)

            Text(tab.title)
                .font(.system(size: 12, weight: tab.isSelected ? .medium : .regular))
                .foregroundColor(foreground.opacity(tab.isSelected ? 1 : 0.45))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if isHovering {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(foreground.opacity(0.55))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Cerrar pestaña")
            } else if tab.index < 9 {
                Text("\(tab.index + 1)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(foreground.opacity(0.22))
                    .frame(width: 16, height: 16)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(foreground.opacity(tab.isSelected ? 0.07 : (isHovering ? 0.035 : 0)))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(tab.isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct TerminalTabSidebarNewTabRow: View {
    let foreground: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 10)
                Text("Nueva pestaña")
                    .font(.system(size: 12))
                Spacer(minLength: 0)
            }
            .foregroundColor(foreground.opacity(isHovering ? 0.6 : 0.3))
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
