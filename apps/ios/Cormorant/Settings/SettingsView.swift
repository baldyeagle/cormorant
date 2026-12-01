import CormorantBrowser
import SwiftUI

struct SettingsView: View {
    @Environment(BrowserStore.self) private var store
    @Environment(DefaultBrowserStatus.self) private var defaultBrowser
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsPage]

    /// `opensLiveFolders`: straight to Settings › Live Folders (a live folder's Live Folder Settings).
    init(opensLiveFolders: Bool = false) {
        _path = State(initialValue: opensLiveFolders ? [.liveFolders] : [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                DefaultBrowserSettings(status: defaultBrowser)
                SyncSettings()
                SpacesSettings()
                TabsSettings()
                LiveFoldersSettingsLink()
                SearchEngineSettings(settings: store.settings)
                HistorySettings()
                AppearanceSettings(settings: store.settings)
                BlockingSettings()
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .liveFolders: LiveFoldersSettings()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Settings' pages that can be opened from elsewhere.
enum SettingsPage: Hashable {
    case liveFolders
}
