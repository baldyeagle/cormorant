import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI

/// A split's one sidebar row: a chip per pane, in pane order, a hairline between each two. The split on
/// screen has its row lit and the focused pane's chip white with a ring in the Space's color (the line
/// beside it hidden); hovering the row puts a ✕ on each chip. A tab dragged onto the row opens a place for
/// it at the end the pointer's nearer (`SplitDropSlot`).
struct SplitRow: View {
    let split: Split
    let tabs: [CormorantCore.Tab]
    let context: SidebarContext
    @State private var hovering = false
    @Namespace private var focus
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sidebarRow) private var row

    var body: some View {
        let isShown = tabs.contains { $0.id == context.shownTabID }
        let slot = context.drops.splitSlot(onto: split.id)
        HStack(spacing: 0) {
            if slot == .before {
                SplitDropSlot(context: context).transition(.splitSlot(.leading))
                SplitSeparator(hidden: false)
            }
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                if index > 0 {
                    SplitSeparator(hidden: isShown && (tab.id == context.shownTabID || tabs[index - 1].id == context.shownTabID))
                }
                SplitChip(tab: tab, split: split, panes: tabs.count, context: context, focus: focus,
                          isFocused: tab.id == context.shownTabID, rowIsShown: isShown, rowHovered: hovering)
            }
            if slot == .after {
                SplitSeparator(hidden: false)
                SplitDropSlot(context: context).transition(.splitSlot(.trailing))
            }
        }
        .padding(3)
        .frame(height: row.height)
        .background(background(isShown: isShown, dropping: slot != nil), in: .rect(cornerRadius: 8))
        .animation(.splitMotion, value: tabs.map(\.id))
        .animation(.splitMotion, value: slot)
        .animation(.snappy(duration: 0.22), value: context.shownTabID)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split View")
    }

    private func background(isShown: Bool, dropping: Bool) -> Color {
        let dark = colorScheme == .dark
        if isShown { return dark ? .white.opacity(0.08) : .white.opacity(0.45) }
        if hovering || dropping { return dark ? .white.opacity(0.06) : .black.opacity(0.05) }
        return .clear
    }
}

private struct SplitChip: View {
    let tab: CormorantCore.Tab
    let split: Split
    let panes: Int
    let context: SidebarContext
    let focus: Namespace.ID
    let isFocused: Bool
    let rowIsShown: Bool
    let rowHovered: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.spaceTint) private var tint

    var body: some View {
        let store = context.store
        HStack(spacing: 5) {
            Favicon(url: tab.url, store: store, size: 14)
            Text(tab.url == nil ? "New Tab" : tab.displayTitle)
                .lineLimit(1)
                .font(.system(size: 12, weight: isFocused ? .medium : .regular))
            Spacer(minLength: 0)
            if rowHovered {
                Button("Close Tab", systemImage: "xmark") { store.close(tab.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // The focused pane's white pill slides from chip to chip as focus moves.
            if isFocused {
                RoundedRectangle(cornerRadius: 6)
                    .fill(colorScheme == .dark ? .white.opacity(0.16) : .white)
                    .strokeBorder(tint.opacity(0.55), lineWidth: 1)
                    .shadow(color: colorScheme == .light ? .black.opacity(0.08) : .clear, radius: 1, y: 1)
                    .matchedGeometryEffect(id: "focus", in: focus)
            } else if rowIsShown {
                RoundedRectangle(cornerRadius: 6).fill(colorScheme == .dark ? .white.opacity(0.04) : .black.opacity(0.04))
            }
        }
        .contentShape(.rect)
        .onTapGesture { store.activate(tab.id) }
        .help(tab.displayTitle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
        .contextMenu {
            SplitMenu(store: store, tabID: tab.id)
            Divider()
            if store.canDuplicate(tab.id) {
                Button("Duplicate Tab") { store.duplicate(tab.id) }
            }
            Button("Close Tab") { store.close(tab.id) }
            Button("Close Split View and Its \(panes) Tabs") { store.closeSplit(split.id) }
        }
        .transition(.splitSlot(.center))
    }
}

/// The hairline between two of a split's chips; kept in place but clear beside the focused chip.
private struct SplitSeparator: View {
    let hidden: Bool

    var body: some View {
        Rectangle()
            .fill(.primary.opacity(hidden ? 0 : 0.16))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}

/// Where a tab dragged onto a tab or split would go in the split it makes: a dashed place in the Space's
/// color, the dragged tab's icon faint in it.
struct SplitDropSlot: View {
    let context: SidebarContext
    @Environment(\.spaceTint) private var tint

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(tint.opacity(0.14))
            .strokeBorder(tint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .overlay {
                if case .tab(let tabID) = context.drops.dragging, let tab = context.store.state.tab(tabID) {
                    Favicon(url: tab.url, store: context.store, size: 14).opacity(0.6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }
}

/// A tab's row while a tab dragged onto it would split them: the row as the split's will be, the tab's
/// chip on one side and the place for the dragged tab (`SplitDropSlot`) springing open on the other.
struct SplitDropPreview: View {
    let tab: CormorantCore.Tab
    let side: SplitSide
    let context: SidebarContext
    @State private var open = false
    @Environment(\.sidebarRow) private var row
    @Environment(\.colorScheme) private var colorScheme

    private enum Part: Hashable, Identifiable {
        case chip, separator, slot
        var id: Self { self }
    }

    var body: some View {
        let parts: [Part] = side == .before ? [.slot, .separator, .chip] : [.chip, .separator, .slot]
        HStack(spacing: 0) {
            ForEach(parts) { part in
                switch part {
                case .chip:
                    HStack(spacing: 5) {
                        Favicon(url: tab.url, store: context.store, size: 14)
                        Text(tab.displayTitle).lineLimit(1).font(.system(size: 12))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .separator:
                    SplitSeparator(hidden: false)
                case .slot:
                    SplitDropSlot(context: context)
                        .frame(maxWidth: open ? .infinity : 0)
                        .opacity(open ? 1 : 0)
                }
            }
        }
        .padding(3)
        .frame(height: row.height)
        .background(colorScheme == .dark ? .white.opacity(0.06) : .black.opacity(0.05), in: .rect(cornerRadius: 8))
        .animation(.splitMotion, value: side)
        .onAppear { withAnimation(.splitMotion) { open = true } }
        .accessibilityHidden(true)
    }
}

extension SidebarDropState {
    /// The side of the tab or split `id` a tab dragged over the list would go, if it's being dropped onto it.
    func splitSlot(onto id: UUID) -> SplitSide? {
        guard isOver, case .split(let target, let side)? = plan?.drop, target == id else { return nil }
        return side
    }
}

extension Animation {
    /// How a split's parts move: a chip or pane coming or going, the place for a dragged tab opening. With
    /// Reduce Motion, a short ease with no overshoot.
    static var splitMotion: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.28, bounce: 0.18)
    }
}

extension AnyTransition {
    /// A chip or the place for a dragged tab growing in from, or shrinking toward, `anchor`.
    static func splitSlot(_ anchor: UnitPoint) -> AnyTransition {
        .opacity.combined(with: .scale(scale: 0.4, anchor: anchor))
    }
}

/// What can be done with a pane, from its toolbar's menu or its chip in the sidebar: Arc's split menu,
/// without Share Split View.
struct SplitMenu: View {
    let store: BrowserStore
    let tabID: UUID

    var body: some View {
        if let split = store.state.shownSplit(of: tabID) {
            let panes = store.panes(ofSplit: split.id).map(\.id)
            let index = panes.firstIndex(of: tabID) ?? 0
            let stacked = split.axis == .stacked
            let canAdd = store.canAddPane(beside: tabID)
            Button(stacked ? "Move Up" : "Move Left", systemImage: stacked ? "arrow.up" : "arrow.left") {
                store.movePane(tabID, by: -1)
            }
            .disabled(index == 0)
            Button(stacked ? "Move Down" : "Move Right", systemImage: stacked ? "arrow.down" : "arrow.right") {
                store.movePane(tabID, by: 1)
            }
            .disabled(index == panes.count - 1)
            Divider()
            Button(stacked ? "Add Split Below" : "Add Split on Right",
                   systemImage: stacked ? "rectangle.split.1x2" : "rectangle.split.2x1") {
                store.addPane(beside: tabID, side: .after)
            }
            .disabled(!canAdd)
            Button(stacked ? "Add Split Above" : "Add Split on Left",
                   systemImage: stacked ? "rectangle.split.1x2" : "rectangle.split.2x1") {
                store.addPane(beside: tabID, side: .before)
            }
            .disabled(!canAdd)
            Divider()
            Button("Separate from Split", systemImage: "rectangle.portrait.and.arrow.right") { store.separate(tabID) }
            Button(stacked ? "Put Side by Side" : "Stack Vertically",
                   systemImage: stacked ? "rectangle.split.2x1" : "rectangle.split.1x2") {
                store.setSplitAxis(split.id, stacked ? .sideBySide : .stacked)
            }
        }
    }
}
