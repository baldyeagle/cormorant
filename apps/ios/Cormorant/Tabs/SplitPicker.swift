import CormorantBrowser
import CormorantCore
import SwiftUI

/// The caret sheet's Split with…: the Space's other tabs that could share the page with the one on
/// screen, most recently viewed first. Choosing one splits the two, the one chosen focused.
struct SplitPicker: View {
    struct Request: Identifiable {
        let tabID: UUID
        var id: UUID { tabID }
    }

    @Environment(BrowserStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let tabID: UUID
    /// After a split: the caret sheet closes, this with it.
    let onSplit: () -> Void

    /// Tabs with a page that `BrowserStore.canSplit(_:beside:)` would put beside `tabID`.
    static func candidates(beside tabID: UUID, in store: BrowserStore) -> [CormorantCore.Tab] {
        guard let tab = store.state.tab(tabID) else { return [] }
        return store.state.tabs
            .filter { $0.spaceID == tab.spaceID && $0.url != nil && store.canSplit($0.id, beside: tabID) }
            .sorted { $0.lastViewedAt > $1.lastViewedAt }
    }

    var body: some View {
        NavigationStack {
            List(Self.candidates(beside: tabID, in: store)) { tab in
                Button {
                    if store.split(with: tab.id, beside: tabID) { onSplit() } else { dismiss() }
                } label: {
                    HStack(spacing: 12) {
                        FaviconView(favicons: store.favicons, url: tab.url, host: tab.url?.displayHost ?? "", side: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tab.displayTitle)
                                .lineLimit(1)
                            Text(tab.url?.displayHost ?? "")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .accessibilityIdentifier("SplitPickerRow")
            }
            .navigationTitle("Split with…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
