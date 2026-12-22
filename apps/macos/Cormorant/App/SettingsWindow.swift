import CormorantBrowser
import CormorantSync
import SwiftUI

/// The Settings window's pages, in its sidebar's order.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, search, tabs, shortcuts, sync, liveFolders

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .search: "Search"
        case .tabs: "Tabs"
        case .shortcuts: "Shortcuts"
        case .sync: "Sync"
        case .liveFolders: "Live Folders"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .search: "magnifyingglass"
        case .tabs: "square.on.square"
        case .shortcuts: "command"
        case .sync: "icloud.fill"
        case .liveFolders: "folder.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: Color(red: 0.557, green: 0.557, blue: 0.576)
        case .search: Color(red: 0, green: 0.533, blue: 1)
        case .tabs: Color(red: 0.949, green: 0.443, blue: 0.11)
        case .shortcuts: Color(red: 0.388, green: 0.435, blue: 0.51)
        case .sync: Color(red: 0.369, green: 0.361, blue: 0.902)
        case .liveFolders: Color(red: 0.039, green: 0.608, blue: 0.659)
        }
    }
}

/// Which page the Settings window shows: a menu elsewhere (a live folder's) can open it on its page.
@Observable
final class SettingsNavigation {
    var page: SettingsPage = .general
}

/// The Settings window (⌘,): its pages down the side, as System Settings has them.
struct SettingsWindow: View {
    let store: BrowserStore
    @Environment(SettingsNavigation.self) private var navigation

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { navigation.page }, set: { if let page = $0 { navigation.page = page } })) {
                ForEach(SettingsPage.allCases) { page in
                    Label {
                        Text(page.title)
                    } icon: {
                        Image(systemName: page.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(page.color.gradient, in: .rect(cornerRadius: 5))
                    }
                    .tag(page)
                }
            }
            .navigationSplitViewColumnWidth(190)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch navigation.page {
                case .general: GeneralSettings(downloads: store.downloads)
                case .search: SearchSettings(settings: store.settings)
                case .tabs: TabsSettings(store: store)
                case .shortcuts: ShortcutsSettings(settings: store.settings)
                case .sync: SyncSettings(store: store)
                case .liveFolders: LiveFoldersSettings(store: store)
                }
            }
            .navigationTitle(navigation.page.title)
        }
        .frame(width: 740, height: 560)
    }
}

/// iCloud sync's switch and how it's going. Where this build can't sync (signing off), it says so.
private struct SyncSettings: View {
    let store: BrowserStore

    var body: some View {
        Form {
            Section {
                if store.canSync {
                    Toggle("Sync Spaces and tabs with iCloud", isOn: Binding(
                        get: { store.settings.syncsWithICloud },
                        set: { store.setSync(on: $0) }
                    ))
                    if let sync = store.sync, let status = SyncStatus(sync.state) {
                        if status.needsAttention {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(status.text).foregroundStyle(.orange)
                                if status.canRetry { Button("Try Again") { store.syncNow() } }
                            }
                        } else {
                            LabeledContent("Status") {
                                if sync.state == .idle, let syncedAt = sync.lastSyncedAt {
                                    // Said again each minute, so it counts on while the window is open.
                                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                                        Text("\(status.text) · synced \(syncedAt.formatted(.relative(presentation: .named)))")
                                    }
                                } else {
                                    Text(status.text)
                                }
                            }
                        }
                    }
                } else {
                    Text("iCloud sync isn't available in this build.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                if store.canSync {
                    Text(SyncStatus.explanation(device: "Mac"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
    }
}
