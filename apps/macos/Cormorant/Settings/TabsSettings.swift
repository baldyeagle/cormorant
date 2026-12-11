import CormorantBrowser
import CormorantCore
import SwiftUI

/// The sidebar's density (this Mac's alone), then Archive Idle Tabs: one switch that turns
/// auto-archive off (or back on) everywhere, then the time, as the iPhone's Settings has it. With one
/// Space the time is one picker; with several, each Space's (the same `Space.archivePolicy` Edit
/// Space sets). Spaces never archive on their own; only tabs do.
struct TabsSettings: View {
    let store: BrowserStore
    @AppStorage(SidebarDensity.key) private var density = SidebarDensity.standard

    private var state: BrowserState { store.state }

    var body: some View {
        // While off, the times turning it on would bring back, dimmed.
        let shown = Self.timesWhenOn(state).switchableSpaces
        Form {
            Section {
                Picker("Sidebar Density", selection: $density) {
                    ForEach(SidebarDensity.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Compact fits more tabs, with smaller text and icons.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Archive Idle Tabs", isOn: Binding(get: { state.archivesIdleTabs }, set: { store.setArchivesIdleTabs($0) }))
                if shown.count == 1, let home = shown.first {
                    ArchiveTimePicker(store: store, space: home, offersOff: false) { Text("After") }
                        .disabled(!state.archivesIdleTabs)
                } else {
                    ForEach(shown) { space in
                        ArchiveTimePicker(store: store, space: space, offersOff: true) {
                            Label {
                                Text(space.name.isEmpty ? "Untitled Space" : space.name)
                            } icon: {
                                SpaceBadge(space: space, side: 18)
                            }
                        }
                        .disabled(!state.archivesIdleTabs)
                    }
                }
            } footer: {
                Text(Self.footer(state))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    /// The state as it is with the switch on, or as turning it on would leave it.
    static func timesWhenOn(_ state: BrowserState) -> BrowserState {
        guard !state.archivesIdleTabs else { return state }
        var resumed = state
        resumed.resumeArchivingIdleTabs()
        return resumed
    }

    static func footer(_ state: BrowserState) -> String {
        let several = state.switchableSpaces.count > 1
        return switch (state.archivesIdleTabs, several) {
        case (true, false): "Tabs you haven't looked at for this long move to the tab archive."
        case (false, false): "Tabs stay open until you close them."
        case (true, true): "Tabs you haven't looked at for their Space's time move to the tab archive. Spaces never archive on their own."
        case (false, true): "Tabs in every Space stay open until you close them."
        }
    }
}

/// A Space's time as a pop-up of `ArchivePolicy.offered`, without Off beside the switch. A time this
/// build doesn't offer (a newer build's) is kept unless another is chosen.
private struct ArchiveTimePicker<Title: View>: View {
    let store: BrowserStore
    let space: Space
    let offersOff: Bool
    @ViewBuilder let title: Title

    private var choices: [ArchivePolicy] {
        ArchivePolicy.choices(keeping: space.archivePolicy)
            .filter { $0 != .off || offersOff || space.archivePolicy == .off }
    }

    var body: some View {
        Picker(selection: Binding(get: { space.archivePolicy }, set: { store.setArchivePolicy($0, forSpace: space.id) })) {
            ForEach(choices, id: \.self) { Text($0.label).tag($0) }
        } label: {
            title
        }
    }
}
