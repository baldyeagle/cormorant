import AppKit
import CormorantBrowser
import OSLog
import SwiftUI

/// Whether Cormorant is the Mac's default browser, and a way to make it so. Asked again whenever the
/// app comes back to the front: it may have been changed in System Settings meanwhile.
struct GeneralSettings: View {
    @State private var isDefault = DefaultBrowser.isCormorant
    @State private var isAsking = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Default Browser") {
                    if isDefault {
                        // Not a `Label`: as a row's value it takes the row's icon layout.
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                            Text("Cormorant")
                        }
                        .foregroundStyle(.green)
                    } else {
                        Button("Make Default Browser…", action: makeDefault)
                            .disabled(isAsking)
                    }
                }
            } footer: {
                Text(isDefault
                    ? "Links you open in other apps, and web pages you open in the Finder, open in Cormorant. To use another browser, choose it in System Settings › Desktop & Dock."
                    : "macOS asks you to confirm. Links you open in other apps, and web pages you open in the Finder, then open in Cormorant.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isDefault = DefaultBrowser.isCormorant
        }
    }

    private func makeDefault() {
        isAsking = true
        Task {
            await DefaultBrowser.makeCormorant()
            isDefault = DefaultBrowser.isCormorant
            isAsking = false
        }
    }
}

/// The app macOS opens web links with.
enum DefaultBrowser {
    private static let link = URL(string: "https://example.com")!

    /// Compared by bundle ID: another copy of Cormorant (a build elsewhere on the Mac) counts.
    static var isCormorant: Bool {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: link) else { return false }
        return Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    /// macOS asks the user first, in a dialog of its own; choosing to keep the other browser is no error.
    static func makeCormorant() async {
        for scheme in ["http", "https"] where !isCormorant {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
            } catch {
                Logger.app.notice("Default browser unchanged (\(scheme, privacy: .public)): \(error, privacy: .public)")
                return
            }
        }
    }
}
