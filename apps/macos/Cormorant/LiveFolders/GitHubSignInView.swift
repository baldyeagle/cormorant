import AppKit
import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI

/// GitHub's device sign-in: the code to type at github.com/login/device, which opens in a Cormorant
/// tab in the live folder's Space (where GitHub's sign-in cookies are). A small window that floats
/// over the browser rather than a sheet on it, so the page the code goes into can be used meanwhile.
/// Closes itself once signed in; closing it stops signing in.
struct GitHubSignInView: View {
    static let windowID = "github-sign-in"

    let store: BrowserStore
    @State private var copied = false
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let signIn = liveFolders.signIn
        VStack(spacing: 14) {
            Octicon.markGitHub.image(size: 34)
            VStack(spacing: 6) {
                Text("Sign In to GitHub")
                    .font(.title2.weight(.semibold))
                Text("Enter this code on GitHub to let Cormorant read your open pull requests.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if let code = signIn?.code {
                    Text(verbatim: code.userCode)
                        .font(.system(size: 32, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityLabel("Code \(code.userCode.map(String.init).joined(separator: " "))")
                } else if signIn?.error == nil {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 44)
            if let error = signIn?.error {
                VStack(spacing: 8) {
                    Text(LiveFolderWording.signInError(error))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { liveFolders.startSignIn() }
                }
            } else if signIn?.code != nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Waiting for GitHub")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            HStack {
                Button("Cancel") { dismissWindow(id: Self.windowID) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(copied ? "Copied" : "Copy Code") { copyCode() }
                    .disabled(signIn?.code == nil)
                Button("Open GitHub") { openGitHub() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(signIn?.code == nil)
            }
            .padding(.top, 4)
            Text("Cormorant sees pull requests only in the accounts and organizations its GitHub app is installed on.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            if liveFolders.signIn == nil { liveFolders.startSignIn() }
        }
        // Signing in ends with no sign-in in progress (and the folders refreshing).
        .onChange(of: liveFolders.signIn == nil) { _, ended in
            if ended { dismissWindow(id: Self.windowID) }
        }
        .onDisappear { if liveFolders.signIn != nil { liveFolders.cancelSignIn() } }
    }

    private func copyCode() {
        guard let code = liveFolders.signIn?.code?.userCode else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copied = true
    }

    /// GitHub's page for the code, in a tab in the live folder's Space (else the one in front), with
    /// the code on the clipboard to paste there.
    private func openGitHub() {
        copyCode()
        openGitHubPage(GitHubDeviceFlow.verificationURL, store: store, openWindow: openWindow)
    }
}

/// Opens a github.com page (an account's settings, the app's installations) in a Cormorant tab, in
/// the live folder's Space, and brings the browser window up.
@MainActor
func openGitHubPage(_ url: URL, store: BrowserStore, openWindow: OpenWindowAction) {
    let spaceID = store.state.gitHubLiveFolder?.spaceID ?? store.state.activeSpaceID
    store.openLiveFolderRow(url, inSpace: spaceID)
    openWindow(id: "browser")
}
