import CormorantBrowser
import CormorantCore
import CormorantLiveFolders
import SwiftUI
import UIKit

/// GitHub's device sign-in: the code to enter, large, with Copy, and Open GitHub, which opens
/// github.com/login/device in a tab in the live folder's Space (where GitHub's cookies are) with the
/// code copied for pasting. Signing in carries on there; this sheet closes on its own once it's done.
/// Cancel (or swiping the sheet away) stops it.
struct GitHubSignInSheet: View {
    @Environment(BrowserStore.self) private var store
    @Environment(LiveFolders.self) private var liveFolders
    @Environment(\.dismiss) private var dismiss
    /// Open GitHub closed the sheet: the sign-in goes on without it.
    @State private var handedOff = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
            .navigationTitle("Sign In to GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            // One already under way (its code showing) carries on.
            if liveFolders.signIn == nil || liveFolders.signIn?.error != nil { liveFolders.startSignIn() }
        }
        .onDisappear {
            if !handedOff, liveFolders.signIn != nil { liveFolders.cancelSignIn() }
        }
        .onChange(of: liveFolders.isSignedIn) { _, signedIn in if signedIn { dismiss() } }
    }

    @ViewBuilder
    private var content: some View {
        if let error = liveFolders.signIn?.error {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: LiveFolderWording.signInError(error))
                .multilineTextAlignment(.center)
            Button("Try Again") { liveFolders.startSignIn() }
                .buttonStyle(.borderedProminent)
        } else if let code = liveFolders.signIn?.code {
            Text("Enter this code on GitHub")
                .font(.headline)
            Text(verbatim: code.userCode)
                .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                .textSelection(.enabled)
                .accessibilityLabel(code.userCode.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("GitHubUserCode")
            HStack(spacing: 12) {
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = code.userCode
                    copied = true
                }
                .buttonStyle(.bordered)
                Button("Open GitHub") {
                    UIPasteboard.general.string = code.userCode
                    handedOff = true
                    LiveFolderOpening.openGitHubPage(GitHubDeviceFlow.verificationURL, store: store)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
            Text("Open GitHub copies the code and opens GitHub's sign-in page in a tab in \(spaceName), where you're signed in to GitHub. Paste the code there and approve Cormorant.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ProgressView()
                Text("Waiting for GitHub")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        } else {
            ProgressView()
            Text("Asking GitHub for a code")
                .foregroundStyle(.secondary)
        }
    }

    private var spaceName: String {
        let id = store.state.gitHubLiveFolder?.spaceID ?? store.state.activeSpaceID
        return store.state.spaces.first { $0.id == id && id != Space.incognitoID }?.name ?? "Home"
    }
}
