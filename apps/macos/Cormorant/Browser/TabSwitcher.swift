import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI

/// ⌃Tab, as Arc's: hold ⌃ and press Tab for the Space's recent tabs (`TabSwitcherList`), the one in
/// front first and the one before it chosen; each Tab moves right, ⇧Tab left, and letting go of ⌃ shows
/// the tab chosen. A quick ⌃Tab goes back to the tab before without the panel coming up: it only shows
/// once the keys are held a moment, or Tab is pressed again. Escape, or a click outside it, puts it
/// away where you were; a click on a card shows that tab. The keys are Settings › Shortcuts' (any key,
/// ⇧ added going back): letting go of any of its modifiers but ⇧ is letting go.
@Observable
final class TabSwitcher {
    /// While its keys are held, from the first press.
    private(set) var list: TabSwitcherList?
    /// The panel is up.
    private(set) var isShown = false
    /// The modifiers that keep it up: its key's, ⇧ aside.
    @ObservationIgnored private var held: KeyCombo.Modifiers = []
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private weak var store: BrowserStore?
    /// Where each card is, in the window (top-left origin, as `.global`), for a click on one.
    @ObservationIgnored var cardFrames: [UUID: CGRect] = [:]

    /// How long the keys are held before the panel comes up, so a quick ⌃Tab back and forth doesn't flash it.
    static let showDelay: Duration = .milliseconds(150)

    var isActive: Bool { list != nil }

    /// Its key, with ⇧ (`backwards`) or without: the panel's first press, or the next tab once it's up.
    /// With nowhere to go (no tabs, or only the one in front) a beep, as for any key that can't act.
    func press(backwards: Bool, key: KeyCombo, store: BrowserStore) {
        if var list {
            list.step(backwards: backwards)
            self.list = list
            show()
            if let title = store.state.tab(list.selectedTabID).map(TabSwitcherPanel.title) {
                AccessibilityNotification.Announcement(title).post()
            }
            return
        }
        guard let list = TabSwitcherList(state: store.state, backwards: backwards) else {
            NSSound.beep()
            return
        }
        self.list = list
        self.store = store
        held = key.modifiers.subtracting(.shift)
        showing = Task { [weak self] in
            try? await Task.sleep(for: Self.showDelay)
            guard !Task.isCancelled else { return }
            self?.show()
        }
    }

    /// A modifier went down or up: once one of its own is up, the tab chosen is shown.
    func modifiersChanged(to flags: NSEvent.ModifierFlags) {
        guard isActive, !holds(flags) else { return }
        finish()
    }

    /// Its keys are held in `flags`. A key press that comes without them means their letting go never
    /// reached the app (let go in Mission Control, say): the caller shows the tab chosen (`finish`).
    func holds(_ flags: NSEvent.ModifierFlags) -> Bool {
        KeyCombo.Modifiers(flags).isSuperset(of: held)
    }

    /// A click (`BrowserWindow`'s `pressTaken`): taken while it's active, showing the card under it or
    /// putting it away.
    func takePress(at point: CGPoint) -> Bool {
        guard isActive else { return false }
        if isShown, let tabID = cardFrames.first(where: { $0.value.contains(point) })?.key {
            choose(tabID)
        } else {
            cancel()
        }
        return true
    }

    /// A card clicked, or pressed with VoiceOver.
    func choose(_ tabID: UUID) {
        list?.select(tabID)
        finish()
    }

    /// Its keys were let go without the app seeing it: shows the tab chosen, as letting go does.
    func letGo() {
        guard isActive else { return }
        finish()
    }

    /// Away, where you were: Escape, a click outside, the window or app no longer in front.
    func cancel() {
        guard isActive else { return }
        end()
    }

    /// Shows the tab chosen, if it's still in the active Space (sync could take it away meanwhile).
    private func finish() {
        guard let list, let store else { return end() }
        end()
        let chosen = list.selectedTabID
        guard chosen != store.state.activeTabID, store.state.tab(chosen)?.spaceID == store.state.activeSpaceID else { return }
        store.activate(chosen)
    }

    private func show() {
        showing?.cancel()
        showing = nil
        guard isActive, !isShown else { return }
        // The tab in front's card shows its page as it is now; a quick ⌃Tab, never shown, needs none.
        store?.snapshotActiveTab()
        isShown = true
    }

    private func end() {
        showing?.cancel()
        showing = nil
        list = nil
        isShown = false
        cardFrames = [:]
    }
}

/// The switcher's panel: a row of cards, each the tab's page as last seen with its icon and title
/// under it, the chosen one on the Space's color. Centred over the page.
struct TabSwitcherPanel: View {
    let switcher: TabSwitcher
    let list: TabSwitcherList
    let store: BrowserStore
    /// The room it has, so the cards shrink to fit a narrow window.
    let width: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private static let spacing: CGFloat = 6
    private static let padding: CGFloat = 12
    /// Clear of the edges of the room it's given, each side.
    private static let margin: CGFloat = 24
    private static let cardWidths: ClosedRange<CGFloat> = 96...240

    /// The room `count` cards need at their smallest comfortable width: less, and the panel is
    /// centred over the whole window instead of the page.
    static func comfortableWidth(for count: Int) -> CGFloat {
        let count = CGFloat(max(count, 1))
        return count * 140 + (count - 1) * spacing + 2 * (padding + margin)
    }

    var body: some View {
        let tabs = list.tabIDs.compactMap { store.state.tab($0) }
        let count = CGFloat(max(tabs.count, 1))
        let room = width - 2 * (Self.padding + Self.margin) - (count - 1) * Self.spacing
        let cardWidth = min(Self.cardWidths.upperBound, max(Self.cardWidths.lowerBound, (room / count).rounded(.down)))
        HStack(spacing: Self.spacing) {
            ForEach(tabs) { tab in
                TabSwitcherCard(tab: tab, store: store, width: cardWidth, isSelected: tab.id == list.selectedTabID,
                                tint: tint)
                    // Clicks are taken before SwiftUI sees them (with ⌃ held, a right-click): by frame.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { switcher.cardFrames[tab.id] = $0 }
                    .accessibilityAction { switcher.choose(tab.id) }
            }
        }
        .padding(Self.padding)
        // As the command bar's: nearly opaque, so the page under it never sets its color.
        .background {
            RoundedRectangle(cornerRadius: 18).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 18).fill(surface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.12), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.25), radius: 40, y: 15)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tab Switcher")
    }

    private var tint: Color { store.state.activeSpace.color.color }

    /// What a card is called: a pin's name, else the tab's title.
    static func title(_ tab: CormorantCore.Tab) -> String { tab.isPinned ? tab.pinName : tab.displayTitle }

    private var surface: Color {
        colorScheme == .dark
            ? Color(red: 0.118, green: 0.118, blue: 0.129).opacity(0.94)
            : Color(red: 0.988, green: 0.988, blue: 0.992).opacity(0.94)
    }
}

private struct TabSwitcherCard: View {
    let tab: CormorantCore.Tab
    let store: BrowserStore
    let width: CGFloat
    let isSelected: Bool
    let tint: Color
    @Environment(\.colorScheme) private var colorScheme

    private static let inset: CGFloat = 7

    var body: some View {
        let thumbWidth = width - 2 * Self.inset
        VStack(alignment: .leading, spacing: 8) {
            thumbnail
                .frame(width: thumbWidth, height: (thumbWidth * 0.625).rounded())
                .clipShape(.rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(colorScheme == .dark ? .white.opacity(0.14) : .black.opacity(0.12), lineWidth: 0.5)
                }
            HStack(spacing: 6) {
                Favicon(url: tab.url ?? tab.pinnedURL, store: store, size: 16)
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 2)
        }
        .padding(Self.inset)
        .padding(.bottom, 2)
        .frame(width: width)
        .background(isSelected ? tint.opacity(colorScheme == .dark ? 0.3 : 0.18) : .clear, in: .rect(cornerRadius: 13))
        .contentShape(.rect(cornerRadius: 13))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var title: String { TabSwitcherPanel.title(tab) }

    /// The page as it was last on screen, its top; before it's been seen (since the app opened), its icon.
    @ViewBuilder
    private var thumbnail: some View {
        if let snapshot = store.snapshots[tab.id] {
            Image(decorative: snapshot.content, scale: snapshot.scale)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            Rectangle()
                .fill(.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                .overlay { Favicon(url: tab.url ?? tab.pinnedURL, store: store, size: 32) }
        }
    }
}
