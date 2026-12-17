import AppKit
import CormorantBrowser
import OSLog
import SwiftUI

/// Whether Cormorant is the Mac's default browser, and a way to make it so (asked again whenever the
/// app comes back to the front: it may have been changed in System Settings meanwhile), and where
/// downloads go.
struct GeneralSettings: View {
    let downloads: DownloadCenter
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
            DownloadLocationSection(downloads: downloads)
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

/// Safari's: Downloads, the folder chosen instead (if one is), and Other… to choose one. A chosen
/// folder that couldn't be found at launch is still shown chosen, with a note that downloads go to
/// Downloads meanwhile; choosing Downloads forgets it.
private struct DownloadLocationSection: View {
    let downloads: DownloadCenter
    /// The menu's own selection, put back after Other… (the panel may be cancelled, or choose the
    /// folder already in use: then nothing else changes to redraw it).
    @State private var selection: Choice = .downloads
    @State private var missingFolderName = DownloadLocation.missingFolderName

    private enum Choice: Hashable {
        case downloads, chosen, other
    }

    private var isDownloads: Bool {
        downloads.directory.standardizedFileURL == DownloadLocation.downloadsFolder.standardizedFileURL
    }

    private var current: Choice { isDownloads && missingFolderName == nil ? .downloads : .chosen }

    private var chosenName: String {
        missingFolderName ?? FileManager.default.displayName(atPath: downloads.directory.path(percentEncoded: false))
    }

    var body: some View {
        Section {
            Picker("Download Location", selection: $selection) {
                Label("Downloads", systemImage: "arrow.down.circle").tag(Choice.downloads)
                if current == .chosen {
                    Label(chosenName, systemImage: "folder").tag(Choice.chosen)
                }
                Divider()
                Text("Other…").tag(Choice.other)
            }
        } footer: {
            Text(missingFolderName.map { "“\($0)” can’t be found, so downloads go to Downloads until it’s back." }
                ?? "Files already downloaded stay where they are.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { selection = current }
        .onChange(of: downloads.directory) { selection = current }
        .onChange(of: selection) { _, choice in
            switch choice {
            case .downloads:
                guard current != .downloads else { return }
                DownloadLocation.reset(for: downloads)
                missingFolderName = nil
            case .chosen:
                break
            case .other:
                // After the menu has closed: the panel is modal.
                DispatchQueue.main.async {
                    DownloadLocation.choose(for: downloads)
                    missingFolderName = DownloadLocation.missingFolderName
                    selection = current
                }
            }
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
